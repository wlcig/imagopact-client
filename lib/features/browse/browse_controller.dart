import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import '../../core/api_client.dart';
import '../../core/gallery_api.dart';
import '../../models/image_brief.dart';

/// 推荐浏览的取图状态机：**跟着服务端游标一直往前取**，拿到 ids 再批量补元数据。
///
/// 取图状态只有一个：[cursor]。`/api/images/suggestion` 的游标是无状态、
/// 永不为 null 的连续流游标（一轮刷完服务端自动换新一轮，游标依旧非空），
/// 客户端把它原样带回去就是一条连续不断的流。
///
/// 所以这里**不做**这些事：
/// - 记「已看过哪些 id」去重 —— 换轮后重洗的是同一个池，全量去重会让新一轮
///   第一页 100% 命中历史，当场判定「没有更多」；
/// - 自己算 offset / 判断轮次 / 空页就丢游标重开 —— 游标本身就是轮次，空页也是
///   有效响应，得照样把新游标接住。
///
/// 曾经加过上面那套自造的终止条件，结果是把流砍成一批：到底后不再请求，
/// `PageView` 的 itemCount 定死，表现就是「滑到底划不动，接着又回到第一张」。
class BrowseController extends ChangeNotifier {
  BrowseController({
    required this.api,
    this.pageSize = 20,
    this.deviceId = '',
    this.cursorStore = const BrowseCursorStore(),
  });

  final GalleryApi api;

  /// 一页 20 张：`count=1` 高频轮询会让服务端每张都跑一遍窗口 CTE + HNSW
  /// 取样 + 打分，取一页本地排队上屏才是对的。
  final int pageSize;
  final String deviceId;

  /// 游标持久化（重启后接着看）。测试可换成内存实现。
  final BrowseCursorStore cursorStore;

  final List<ImageBrief> items = [];

  /// 唯一的取图状态：上一页响应里的 cursor。null = 还没取过（首页）。
  ///
  /// 空页也要接住新游标——服务端在空页里照样推进游标，丢了就只能从头再来。
  String? _cursor;

  /// 首次取图时接上次的游标（重启后接着看）。
  bool _resumePending = true;

  List<String> _orientations = const [];
  int _generation = 0;

  /// 请求排队：同一时刻只有一次请求在飞。
  ///
  /// 同一个 cursor 并发发两次会拿回同一页（还重复写浏览日志），所以刷新 /
  /// 翻页 / 自动轮播的取图请求全部串到这条 Future 链上，不并发。
  Future<void> _queue = Future<void>.value();

  bool _loading = false;
  ApiException? _error;
  int _roundTotal = 0;

  List<String> get orientations => List.unmodifiable(_orientations);
  bool get isLoading => _loading;
  ApiException? get error => _error;

  /// 服务端给出的本轮候选池规模（仅用于状态展示）。
  int get roundTotal => _roundTotal;

  /// 方向变化（设备旋转 / 模式切换）时重新开一轮出图。
  ///
  /// 首次确定方向不算「改了筛选」：接着上次的游标继续看；之后的任何变化都
  /// 等于换条件，游标必须作废（旧游标是按旧方向洗出来的）。
  void setOrientations(List<String> next) {
    if (listEquals(next, _orientations)) return;
    final firstTime = _orientations.isEmpty;
    _orientations = List.of(next);
    _reload(resume: firstTime);
  }

  /// 丢弃游标重开一轮（「清空重看」/ 换方向 / 换连接）。
  Future<void> refresh() => _reload(resume: false);

  /// 只换签名 URL：按当前 items 的 ids 重拉元数据、原地替换
  /// （v1.72 媒体签名 5 分钟有效，[mediaEpochProvider] 到点调用）。
  ///
  /// 不重新出图、不动游标、不进请求队列的尾端——这是保鲜不是取图。
  /// 失败无所谓：旧签名还能撑到下一轮，加载器撞 401 也有被动重试兜底。
  Future<void> refreshMediaUrls() async {
    if (items.isEmpty || _loading) return;
    final ids = [for (final brief in items) brief.id];
    try {
      final fresh = await api.batchBriefs(ids);
      // 条数对不上说明池被别处改过（撤销 / 重新登录顶掉），交给正常流程处理。
      if (fresh.length != items.length) return;
      for (var i = 0; i < items.length; i++) {
        items[i] = fresh[i];
      }
      notifyListeners();
    } on Object {
      // 静默：下一次 epoch 或被动重试会补上。
    }
  }

  Future<void> _reload({required bool resume}) async {
    _generation++;
    items.clear();
    _cursor = null;
    _error = null;
    _roundTotal = 0;
    _resumePending = resume;
    if (!resume) unawaited(cursorStore.clear());
    notifyListeners();
    await loadMore();
  }

  /// 取下一段：带着游标发一次请求，把 ids 补成元数据后追加。
  Future<void> loadMore() {
    final next = _queue.then((_) => _fetch());
    // 链不能因为一次失败断掉，否则后面所有取图都被吞。
    _queue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _fetch() async {
    final generation = _generation;

    if (_resumePending) {
      _resumePending = false;
      await _restoreCursor();
    }

    _loading = true;
    _error = null;
    notifyListeners();

    try {
      await _loadPage(generation);
    } on ApiException catch (e) {
      if (generation == _generation) _error = e;
    } on Object catch (e) {
      if (generation == _generation) _error = toApiException(e);
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// 取一页并追加。游标无条件接住——空页也是有效响应（它可能已经换到新一轮）。
  Future<void> _loadPage(int generation) async {
    late SuggestionPage page;
    try {
      page = await _requestPage();
    } on ApiException catch (e) {
      // 带游标却失败（400 游标非法 / 5xx：游标被拒或服务端出错）：**不能一直
      // 复用它**，否则每次请求都失败，界面永远停在那一格。丢掉游标、换新一轮
      // 重取一次。只重试一次——真故障时不要把重试放大成请求风暴。
      //
      // 网络类失败（拿不到响应，statusCode 为空）**不丢游标**：位置本身没问题，
      // 断了网就扔只会让用户回来时从头开始。
      final status = e.statusCode;
      final resetCursor =
          _cursor != null &&
          (status == 400 || (status != null && status >= 500));
      if (generation != _generation || !resetCursor) rethrow;
      _cursor = null;
      unawaited(cursorStore.clear());
      page = await _requestPage();
    }
    if (generation != _generation) return;

    final nextCursor = page.cursor;
    _cursor = nextCursor;
    _roundTotal = page.total;
    if (nextCursor != null && nextCursor.isNotEmpty) {
      unawaited(
        cursorStore.save(
          cursor: nextCursor,
          orientations: _orientations,
          scope: storageScope,
        ),
      );
    }

    if (page.ids.isEmpty) return;
    final briefs = await api.batchBriefs(page.ids);
    if (generation != _generation) return;
    items.addAll(briefs);
  }

  Future<SuggestionPage> _requestPage() => api.suggestion(
    count: pageSize,
    cursor: _cursor,
    orientations: _orientations,
    deviceId: deviceId,
  );

  /// 游标只在**同一个连接**下有意义：换了服务地址或设备 ID，offset 对应的
  /// 候选池就是另一批图，拿旧游标接着翻会重复或漏图。
  @visibleForTesting
  String get storageScope => '${api.client.baseUrl}|$deviceId';

  /// 接上次的游标：**筛选条件 / 连接变了就作废**（游标是按旧条件洗出来的）。
  Future<void> _restoreCursor() async {
    try {
      final saved = await cursorStore.read();
      if (saved == null) return;
      if (saved.scope != storageScope ||
          !listEquals(saved.orientations, _orientations)) {
        await cursorStore.clear();
        return;
      }
      _cursor = saved.cursor;
    } on Object {
      // 本地存储不可用就当作没有：从头开始，不影响出图。
    }
  }
}

/// 游标持久化：重启后接着上次的流往下看。
///
/// 游标是自包含的（`{seed, offset, 轮次开始毫秒}`），服务端重启也不影响它；
/// 但**改了筛选条件或换了连接必须丢掉**，否则是拿别的条件下的游标继续翻。
class BrowseCursorStore {
  const BrowseCursorStore();

  static const _boxName = 'browse_feed';
  static const _kCursor = 'cursor';
  static const _kScopes = 'scopes';
  static const _kScope = 'scope';

  Future<Box<dynamic>?> _box() async {
    try {
      return await Hive.openBox(_boxName);
    } on Object {
      return null; // 没 init / 打不开就退化成不持久化
    }
  }

  Future<({String cursor, List<String> orientations, String scope})?>
  read() async {
    final box = await _box();
    if (box == null) return null;
    final cursor = box.get(_kCursor) as String?;
    if (cursor == null || cursor.isEmpty) return null;
    final scopes =
        (box.get(_kScopes) as List?)?.cast<String>() ?? const <String>[];
    // 老版本只存了 cursor + scopes：scope 缺失按「不匹配」处理，安全起见重开一轮。
    final scope = box.get(_kScope) as String? ?? '';
    return (cursor: cursor, orientations: scopes, scope: scope);
  }

  Future<void> save({
    required String cursor,
    required List<String> orientations,
    required String scope,
  }) async {
    final box = await _box();
    if (box == null) return;
    await box.put(_kCursor, cursor);
    await box.put(_kScopes, orientations);
    await box.put(_kScope, scope);
  }

  Future<void> clear() async {
    final box = await _box();
    if (box == null) return;
    await box.delete(_kCursor);
    await box.delete(_kScopes);
    await box.delete(_kScope);
  }
}
