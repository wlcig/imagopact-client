import 'package:material_ui/material_ui.dart';
// 只为 RenderAbstractViewport（把「结果区顶部」换算成滚动偏移）。
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/api_client.dart';
import '../../core/gallery_api.dart';
import '../../core/keyboard.dart';
import '../../core/media_refresh.dart';
import '../../core/media_url.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/thumb_size.dart';
import '../../models/image_brief.dart';
import '../../widgets/capsule_toast.dart';
import '../../widgets/id_thumb.dart';
import '../../widgets/drag_through.dart';
import '../../widgets/grid_thumb.dart';
import '../../widgets/pager_bar.dart';
import '../detail/image_detail_page.dart';
import 'folder_images_page.dart';

/// 搜索方式：先点卡片选中一种（默认语义），再点「搜索」执行。
enum SearchMode {
  semantic('语义', 'SigLIP 文本向量检索，按画面内容排序，不看文件名。', '按画面内容找图，不看文件名'),
  hybrid('混合', '路径 pg_trgm + 语义两路召回，RRF 融合排序。', '路径 + 语义两路召回融合'),
  path(
    '路径',
    '按文件名 / 路径片段找图；「按文件夹」按目录层级合并（同一级命中全部关键词，深层子目录并入计数），带封面和命中张数，用来判断图集下过没有。',
    '文件名 / 路径片段匹配，或按文件夹查重',
  ),
  image('图搜图', '上传一张图（或以库内图片为基准），按视觉相似度检索。', '以一张图找视觉相似的图');

  const SearchMode(this.label, this.description, this.short);

  final String label;
  final String description;

  /// 卡片里的两行说明（完整描述在卡片下方补一行）。
  final String short;

  /// 是否需要现场跑模型：语义 / 混合 / 图搜图都要过 SigLIP，
  /// 首屏第一次调用可能在加载权重，比纯路径搜索慢得多。
  bool get needsModel => this != SearchMode.path;
}

/// 搜索页（M3 卡片版）。
///
/// 版面自上而下：搜索卡片 → 四张方式卡 → （图搜图时）基准图卡片 → 结果。
/// 整页是一个滚动视图，搜索区会随结果一起滚走；分页条固定在底部。
/// 结果按「页」加载：路径搜索按页码翻 / 跳（v1.74.3），其余方式走游标栈，
/// 不做无限滚动。
///
/// 交互：方式卡片只负责**选中**（默认选中语义），真正发请求的是搜索按钮，
/// 这样切换方式不会立刻清空上一次的结果，也能先选图搜图再挑基准图。
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key, this.active = true, this.initialImageId});

  /// 未显示的页不做事；搜索只在提交时请求。
  final bool active;

  /// 以图搜图：打开即用该图作基准。
  final int? initialImageId;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  static const _pageSize = 48;

  /// 文件夹模式每页条数（后端默认 50、最大 200）。
  static const _folderPageSize = 50;

  /// 空态里的快捷搜索词：点一下即按语义搜索。
  static const _suggestions = ['海边', '花朵', '城市', '夜景'];

  late final ApiClient _client = ref.read(apiClientProvider);
  late final GalleryApi _api = GalleryApi(_client);
  final TextEditingController _query = TextEditingController();
  final ScrollController _scroll = ScrollController();

  /// 结果区顶部的零高度锚点：结果落地后靠它把这一块滚进视野（见 [_revealResults]）。
  final GlobalKey _resultAnchor = GlobalKey();

  /// 当前选中的搜索方式，默认语义；点卡片只切换，不发请求。
  SearchMode _mode = SearchMode.semantic;
  bool _searched = false;
  bool _loading = false;
  ApiException? _error;
  String? _note;

  /// 当前这一批结果是哪种方式搜出来的（切换卡片后用于提示结果还没更新）。
  SearchMode? _resultMode;

  /// 这批结果实际使用的关键词快照（用户改了输入框但没重新搜时，结果头仍显示它）。
  String _resultQuery = '';

  /// 每页起始游标栈：栈顶 = 当前页的起始游标（首页为 null）。
  /// 仅游标型搜索（语义 / 混合 / 图搜图）使用；路径搜索走页码（v1.74.3）。
  final List<String?> _cursors = [null];
  int _pageIndex = 0;
  String? _nextCursor;
  List<ImageBrief> _items = const [];

  /// 本轮搜索的总数（后端 total，翻页时不重置；接口没给就显示 0 当无）。
  int _resultTotal = 0;

  /// 后端下发的总页数（路径搜索 v1.74.3 起附带；其余方式为 0）。
  int _resultTotalPages = 0;

  /// 路径搜索翻页 / 跳页的目标页（0 计）。请求成功才落 [_pageIndex]，
  /// 失败或取消时页码与内容保持一致——与游标栈「成功才动」同口径。
  int? _pendingPathPage;

  /// 路径搜索的「按文件夹」视图：走后端 `mode=folders`（逐词 AND、服务端聚合），
  /// 结果只有目录路径 + 张数 + 封面 id，用于下载前判断这个图集是否已经下过。
  /// 后端返回的是**目录层级**（命中段那一级，更深层子目录合并统计），
  /// 所以一个图集通常只占一行，不会被几十个子目录刷屏。
  ///
  /// 与「按图片」不是同一套结果：那个是 `mode=images` 的 OR 召回，所以切换时
  /// 必须重新请求，不能只换渲染方式。默认走「按图片」——路径搜索的第一诉求是
  /// 找到具体图片；要判断某个图集下过没有，手动切到「按文件夹」。
  bool _folderView = false;

  /// 文件夹模式的当前页结果。
  List<FolderHit> _folders = const [];

  /// 这批结果是不是文件夹模式搜出来的（切了方式卡片但仍展示旧结果时，按旧视图渲染）。
  bool _resultFolderView = false;

  int? _imageId;
  Uint8List? _imageBytes;
  String? _imageName;
  bool _picking = false;

  /// 搜索代际：每次「取消」或「新一轮搜索」都 +1。
  ///
  /// HTTP 请求发出去就收不回来（语义 / 图搜图可能正卡在服务端加载模型），
  /// 所以取消不能真的掐断连接，只能让在途响应作废：响应回来时发现代际对不上，
  /// 就整条丢弃——不写结果、不报错。翻页同理。
  int _generation = 0;

  /// 上一轮搜索被用户取消，且当时没有可展示的结果 —— 用「已取消」状态卡兜底，
  /// 否则会被误判成「没有找到匹配的图片」。
  bool _canceled = false;

  bool get _isImageMode => _mode == SearchMode.image;
  @override
  void initState() {
    super.initState();
    final seed = widget.initialImageId;
    if (seed != null) {
      _imageId = seed;
      _mode = SearchMode.image;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _run(SearchMode.image);
      });
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ---------------- 搜索 ----------------

  Future<void> _submit() async {
    final mode = _mode;
    if (mode == SearchMode.image) {
      // 图搜图：输入框里是纯数字就当「以库内图片 id 为基准」，否则弹选择器。
      final typed = int.tryParse(_query.text.trim());
      if (typed != null && typed > 0) {
        _imageId = typed;
        _imageBytes = null;
        _imageName = null;
      }
      if (_imageId == null && _imageBytes == null) {
        await _pick();
        if (_imageId == null && _imageBytes == null) return;
      }
    } else if (_query.text.trim().isEmpty) {
      _snack('先输入要搜索的内容', severity: CapsuleSeverity.info);
      return;
    }
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    await _run(mode);
  }

  /// 选中一种方式：只改高亮与图搜图区域，不发请求。
  void _selectMode(SearchMode mode) {
    if (_loading || _mode == mode) return;
    setState(() => _mode = mode);
    if (mode == SearchMode.image && _imageId == null && _imageBytes == null) {
      _snack('图搜图需要一个基准图：输入库内 id，或点「选择图片」',
          severity: CapsuleSeverity.info);
    }
  }

  Future<void> _run(SearchMode mode) async {
    if (_loading) return;
    // 新一轮搜索：作废所有在途响应（例如上次取消后服务端才返回的那条）。
    _generation++;
    setState(() {
      _mode = mode;
      _resultMode = mode;
      _resultFolderView = _folderView;
      _searched = true;
      _loading = true;
      _error = null;
      _note = null;
      _canceled = false;
      _pageIndex = 0;
      _cursors
        ..clear()
        ..add(null);
      _nextCursor = null;
      _items = const [];
      _folders = const [];
      _resultTotal = 0;
      _resultTotalPages = 0;
      _pendingPathPage = null;
      // 把这次实际用的关键词快照下来：结果头的「关键词」必须是搜过的那一个，
      // 否则用户改了输入框却没重新搜，标题会显示成没搜过的词。
      _resultQuery = _query.text.trim();
    });
    await _fetch(null);
    if (!mounted) return;
    // 结果（或错误 / 空结果状态卡）已经落到结果区，把它带到用户眼前。
    if (!_loading) _revealResults();
  }

  /// 把结果区滚到视野里。
  ///
  /// 手机竖屏首屏被「搜索卡片 + 4 张方式卡 + 说明」占满，点完「搜索」后结果其实
  /// 已经出来了，但用户看到的还是那几张卡，容易误以为没搜到、再点一次。
  ///
  /// **无条件滚**：把结果区顶部对到视口顶部，内容不够长滚不了那么远就停在最大
  /// 可滚位置。以前按「结果区露没露出来」判断要不要滚，结果只露出半行时到底
  /// 动不动全看阈值，用户根本猜不到下一次会不会跳 —— 现在每次搜完都归位。
  void _revealResults() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final anchor = _resultAnchor.currentContext?.findRenderObject();
      if (anchor is! RenderBox || !anchor.attached) return;
      final position = _scroll.position;
      final double reveal;
      try {
        reveal = RenderAbstractViewport.of(anchor)
            .getOffsetToReveal(anchor, 0)
            .offset;
      } on Object {
        // 锚点不在这个视口里（极少数重建时序）→ 这轮不滚，别把页面滚飞。
        return;
      }
      // 内容比一屏短时 maxScrollExtent 为 0，这里自然收敛成「原地不动」。
      final target = reveal.clamp(0.0, position.maxScrollExtent);
      if ((target - position.pixels).abs() < 0.5) return;
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    });
  }

  /// 取消进行中的搜索：立刻把界面还给用户。
  ///
  /// 首屏取消 → 出「已取消」状态卡；翻页取消 → 保留上一次的结果与页码。
  void _cancel() {
    if (!_loading) return;
    _generation++;
    final noResultYet = _items.isEmpty && _folders.isEmpty;
    setState(() {
      _loading = false;
      _error = null;
      // 挂起的翻页 / 跳页目标一并作废：页码停留在已展示的这一页。
      _pendingPathPage = null;
      if (noResultYet) {
        _canceled = true;
        _nextCursor = null;
        _resultTotal = 0;
      }
    });
    _snack(
      noResultYet ? '已取消这次搜索' : '已取消，仍显示上一次的结果',
      severity: CapsuleSeverity.info,
    );
  }

  /// 路径搜索（v1.74.3 起带页码）是否有下一页。
  bool get _pathHasNext =>
      _resultTotalPages > 0
          ? _pageIndex + 1 < _resultTotalPages
          : _nextCursor != null;

  Future<void> _turnPage(bool forward) async {
    if (_loading) return;
    // 路径搜索按页码翻：不依赖游标栈，页码直达与顺序翻页同一套口径。
    if (_mode == SearchMode.path) {
      final next = _pageIndex + (forward ? 1 : -1);
      if (next < 0) return;
      if (forward && !_pathHasNext) return;
      setState(() => _loading = true);
      _pendingPathPage = next;
      await _fetchPathPage();
    } else if (forward) {
      final next = _nextCursor;
      if (next == null) return;
      // 翻页也走 loading：分页按钮禁用，主按钮变「取消」，用户能中止。
      setState(() => _loading = true);
      // 游标栈等请求成功再动：失败或被取消时页码与内容仍然对得上。
      await _fetch(next, pushCursor: true);
    } else {
      if (_cursors.length <= 1) return;
      setState(() => _loading = true);
      await _fetch(_cursors[_cursors.length - 2], popCursor: true);
    }
    // 翻页后把结果区拉回视野顶部：分页条在页面底部，不回顶就得手动
    // 往上划一整屏才知道新一页长什么样。
    if (!_loading) _revealResults();
  }

  /// 页码直达（仅路径搜索）。
  Future<void> _jumpToPage(int target) async {
    if (_loading) return;
    if (target < 1 || target == _pageIndex + 1) return;
    setState(() => _loading = true);
    _pendingPathPage = target - 1;
    await _fetchPathPage();
    if (!mounted) return;
    if (!_loading) _revealResults();
  }

  Future<void> _fetch(
    String? cursor, {
    bool pushCursor = false,
    bool popCursor = false,
  }) async {
    final mode = _mode;
    final gen = _generation;
    // 路径搜索：v1.74.3 起按页码取数（images / folders 两种视图同口径），
    // 不再走游标栈。
    if (mode == SearchMode.path) {
      await _fetchPathPage(gen: gen);
      return;
    }
    try {
      final result = await _queryPage(cursor);
      final page = result.page;
      final note = result.note;
      final briefs = await _api.batchBriefs(page.ids);
      if (!mounted || gen != _generation) return;
      setState(() {
        _applyCursorStack(cursor, pushCursor: pushCursor, popCursor: popCursor);
        _items = briefs;
        _folders = const [];
        _nextCursor = page.cursor;
        _resultTotal = page.total;
        _note = note;
        _loading = false;
        _canceled = false;
        _error = null;
      });
    } on Object catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _loading = false;
        _error = toApiException(e);
        _items = const [];
        _folders = const [];
        _nextCursor = null;
        _resultTotal = 0;
      });
    }
  }

  /// 路径搜索的一页（目标页取 `_pendingPathPage`，没挂起就取当前页）：
  /// 按图片 = `mode=images` 批量换 brief；按文件夹 = `mode=folders` 只回目录。
  /// 成功才把目标页落进 [_pageIndex]——失败 / 取消时页码与内容保持一致。
  Future<void> _fetchPathPage({int? gen}) async {
    final g = gen ?? _generation;
    final target = _pendingPathPage ?? _pageIndex;
    final page = target + 1;
    try {
      if (_folderView) {
        final resp = await _api.searchFolders(
          _query.text.trim(),
          limit: _folderPageSize,
          page: page,
        );
        if (!mounted || g != _generation) return;
        setState(() {
          _pageIndex = target;
          _pendingPathPage = null;
          _folders = resp.folders;
          _items = const [];
          _nextCursor = resp.cursor;
          _resultTotal = resp.total;
          _resultTotalPages = resp.totalPages;
          _note = null;
          _loading = false;
          _canceled = false;
          _error = null;
        });
      } else {
        final resp = await _api.searchPath(
          _query.text.trim(),
          limit: _pageSize,
          page: page,
        );
        final briefs = await _api.batchBriefs(resp.ids);
        if (!mounted || g != _generation) return;
        setState(() {
          _pageIndex = target;
          _pendingPathPage = null;
          _items = briefs;
          _folders = const [];
          _nextCursor = resp.cursor;
          _resultTotal = resp.total;
          _resultTotalPages = resp.totalPages;
          _note = null;
          _loading = false;
          _canceled = false;
          _error = null;
        });
      }
    } on Object catch (e) {
      if (!mounted || g != _generation) return;
      setState(() {
        _loading = false;
        _error = toApiException(e);
        _items = const [];
        _folders = const [];
        _nextCursor = null;
        _resultTotal = 0;
        _resultTotalPages = 0;
      });
    }
  }

  /// 取一页原始结果（还没换 brief）。抽出来是为了让「跳页补游标」和正常
  /// 翻页走同一套口径——换 limit 或换分支都可能让页边界漂移。
  Future<({SuggestionPage page, String? note})> _queryPage(
    String? cursor, {
    int? limit,
  }) async {
    final size = limit ?? _pageSize;
    switch (_mode) {
      case SearchMode.path:
        return (
          page: await _api.searchPath(
            _query.text.trim(),
            limit: size,
            cursor: cursor,
          ),
          note: null,
        );
      case SearchMode.semantic:
        return (
          page: await _api.searchSemantic(
            _query.text.trim(),
            limit: size,
            cursor: cursor,
          ),
          note: null,
        );
      case SearchMode.hybrid:
        final result = await _api.searchHybrid(
          _query.text.trim(),
          limit: size,
          cursor: cursor,
        );
        return (
          page: SuggestionPage(
            ids: result.ids,
            cursor: result.cursor,
            total: result.total,
          ),
          note: result.degraded ? '向量覆盖率不足，本次已退化为路径搜索' : null,
        );
      case SearchMode.image:
        final bytes = _imageBytes;
        final id = _imageId;
        if (bytes != null) {
          return (
            page: await _api.searchByUpload(
              bytes,
              _imageName ?? 'query.jpg',
              limit: size,
              cursor: cursor,
            ),
            note: null,
          );
        }
        if (id != null) {
          return (
            page: await _api.searchByImageId(id, limit: size, cursor: cursor),
            note: null,
          );
        }
        throw ApiException('invalid_param', '还没有选择查询图片');
    }
  }

  /// 请求成功后才真正移动游标栈，保证页码与展示的内容始终对得上。
  void _applyCursorStack(
    String? cursor, {
    required bool pushCursor,
    required bool popCursor,
  }) {
    if (pushCursor && cursor != null) _cursors.add(cursor);
    if (popCursor && _cursors.length > 1) _cursors.removeLast();
    _pageIndex = _cursors.length - 1;
  }

  Future<void> _pick() async {
    setState(() => _picking = true);
    try {
      final file = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (!mounted) return;
      if (file == null) {
        setState(() => _picking = false);
        return;
      }
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      setState(() {
        _imageBytes = bytes;
        _imageName = file.name;
        _imageId = null;
        _picking = false;
      });
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() => _picking = false);
      _snack('选择图片失败：$e', error: true);
    }
  }

  void _snack(String text, {bool error = false, CapsuleSeverity? severity}) {
    showCapsuleToast(context, text, error: error, severity: severity);
  }

  /// 空态卡片里的快捷词：填进输入框，然后按**当前选中的方式**搜。
  ///
  /// 建议词只是文本关键词，所以要跟着已选的方式走（选了路径就按路径查）；
  /// 只有「图搜图」不吃关键词（要的是基准图），退回语义。
  Future<void> _runSuggestion(String text) async {
    setState(() => _query.text = text);
    FocusScope.of(context).unfocus();
    final mode = _mode == SearchMode.image ? SearchMode.semantic : _mode;
    await _run(mode);
  }

  void _openDetail(int imageId) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImageDetailPage(imageId: imageId),
      ),
    );
  }

  /// 打开目录图片网格：`GET /api/search/folder`（后端 v1.74.18 新增）。
  ///
  /// 文件夹模式只回目录，点卡片进这里才取该目录下的图片 id。
  /// 传 `hit.name` 作为标题，避免页面里再解析一次路径。
  void _openFolder(FolderHit hit) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FolderImagesPage(path: hit.path, title: hit.name),
      ),
    );
  }

  /// 签名过期（401）时按 id 换新签名 URL。
  ///
  /// 媒体签名只有 5 分钟 TTL，而搜索结果里的 briefs 是搜出来那一刻的快照。
  /// 放着不管的话，过期后页面上每张图都会 401，且**每次重建都重发一次
  /// 请求**——就是「一滑动后台就一堆请求」。这里换新 URL 后在同一个缓存键
  /// 内重试，图片自动恢复，缓存也不分裂。
  Future<MediaRef?> _refreshThumbRef(int imageId) => refreshSignedThumb(
    client: _client,
    api: _api,
    imageId: imageId,
    size: thumbGridSize,
  );

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('搜索')),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: CustomScrollView(
                controller: _scroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    sliver: SliverToBoxAdapter(child: _searchCard()),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                    sliver: SliverToBoxAdapter(child: _modeSection()),
                  ),
                  if (_isImageMode)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                      sliver: SliverToBoxAdapter(child: _benchmarkCard()),
                    ),
                  ..._resultSlivers(),
                ],
              ),
            ),
            // 文件夹模式没有图片条目（_items 恒空），所以判据要把 _folders
            // 一起看：否则命中几十个目录时，用户永远翻不到第 2 页，
            // 而「这是否已经下过这套图」正是这个视图的用途。
            // 分页条贴底占满整宽，手指落在上面上下划时也要能带动结果列表。
            if (_searched && (_items.isNotEmpty || _folders.isNotEmpty))
              ScrollDragThrough(controller: _scroll, child: _pager()),
          ],
        ),
      ),
    );
  }

  /// M3 outlined card：零阴影，靠描边与圆角分层（与全站观感一致）。
  Widget _card({
    required Widget child,
    double radius = 20,
    Color? color,
    Color? border,
    VoidCallback? onTap,
  }) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(color: border ?? AppColors.outline),
    );
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: color ?? AppColors.surface,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? child
          : InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(radius),
              child: child,
            ),
    );
  }

  /// 搜索卡片：输入框去边框贴在卡片里，右侧跟一个主操作按钮。
  Widget _searchCard() {
    return _card(
      radius: 26,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
        child: Row(
          children: [
            const SizedBox(width: 8),
            const Icon(
              LucideIcons.search,
              size: 20,
              color: AppColors.textTertiary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                onTapOutside: dismissKeyboardOnTapOutside,
                controller: _query,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  hintText: '搜索图片：关键词 / 文件名 / 库内 id',
                  filled: false,
                  isDense: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 16),
                  suffixIcon: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _query,
                    // 只让这一小块随输入刷新。原来 onChanged 里 setState 整个
                    // 页面，每敲一个字都要重建 4 张方式卡 + 结果网格，中文
                    // 候选上屏时会明显发涩。
                    builder: (context, value, _) => value.text.isEmpty
                        ? const SizedBox.shrink()
                        : IconButton(
                            tooltip: '清空',
                            onPressed: _query.clear,
                            icon: const Icon(LucideIcons.x, size: 18),
                          ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            // 搜索中同一个位置变成「取消」：语义 / 图搜图可能卡在服务端加载模型，
            // 用户不该被迫干等（最长要几十秒）。
            if (_loading)
              OutlinedButton(
                onPressed: _cancel,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: const Text('取消'),
              )
            else
              FilledButton(
                onPressed: _submit,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: const Text('搜索'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _modeSection() {
    final mode = _mode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              '搜索方式',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const Spacer(),
            Text(
              _loading ? '搜索中…可点右侧取消' : '先选方式，再点搜索',
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textTertiary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final columns = width >= 640 ? 4 : (width >= 400 ? 2 : 1);
            const gap = 12.0;
            final itemWidth = (width - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final item in SearchMode.values)
                  SizedBox(
                    width: itemWidth,
                    height: 132,
                    child: _ModeCard(
                      mode: item,
                      selected: mode == item,
                      onPressed: _loading ? null : () => _selectMode(item),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        Text(
          mode.description,
          style: const TextStyle(
            fontSize: 12,
            color: AppColors.textTertiary,
            height: 1.5,
          ),
        ),
        // 路径搜索的「按图片 / 按文件夹」放在这里而不是结果卡片里：
        // 原来这组开关只随结果卡渲染，零命中时整块消失——用户搜不到东西
        // 反而切换不了视图，只能改关键词再试，正好卡在最需要切换的时刻。
        if (mode == SearchMode.path) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              const Text(
                '结果形态',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 10),
              _viewToggle(
                '按文件夹',
                LucideIcons.folder,
                _folderView,
                () => _switchFolderView(true),
              ),
              const SizedBox(width: 8),
              _viewToggle(
                '按图片',
                LucideIcons.images,
                !_folderView,
                () => _switchFolderView(false),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _folderView
                ? '只列「全部关键词都命中同一级目录」的文件夹（更深层子目录合并计数），点一下复制完整路径。'
                : '逐词模糊召回图片，命中词数多的排前面。',
            style: const TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ],
    );
  }

  /// 图搜图的基准图卡片：有图就显示缩略图 + 换图，没有就引导选图。
  Widget _benchmarkCard() {
    final id = _imageId;
    final bytes = _imageBytes;
    final hasImage = id != null || bytes != null;
    return _card(
      color: AppColors.accentSoft.withValues(alpha: 0.55),
      border: AppColors.accent.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            _BenchmarkThumb(imageId: id, bytes: bytes, client: _client),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    hasImage
                        ? (id != null ? '基准图 #$id' : (_imageName ?? '已选图片'))
                        : '还没有基准图',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  const Text(
                    '以这张图的视觉特征检索相似图片',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _picking ? null : _pick,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 40),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              icon: const Icon(LucideIcons.imagePlus, size: 16),
              label: Text(hasImage ? '换图' : '选择图片'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _resultSlivers() {
    return [
      // 零高度锚点，标记「结果区从这里开始」。它本身不占位，纯粹给
      // [_revealResults] 一个可换算成滚动偏移的位置。
      SliverToBoxAdapter(child: SizedBox(height: 0, key: _resultAnchor)),
      ..._resultBody(),
    ];
  }

  List<Widget> _resultBody() {
    if (!_searched) {
      return [
        _stateSliver(
          icon: LucideIcons.search,
          title: '选好方式后开始搜索',
          message:
              '先点一张方式卡片选中（默认语义），输入内容后点搜索；'
              '直接点下面的词会按当前方式搜。点结果卡片进详情。',
          // 图搜图要的是基准图，文本建议词对它没意义。
          suggestions: _mode != SearchMode.image,
        ),
      ];
    }
    if (_loading && _items.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 56),
            child: Column(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(
                  // 后端模型空闲一段时间会自动卸载省内存（见后端需求文档模型生命周期），
                  // 不只是"首次"——任何间隔较久后的搜索都可能赶上重新加载。
                  _mode.needsModel ? '正在搜索…模型未驻留内存，正在按需加载，可能要等十几秒' : '正在搜索…',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textTertiary,
                  ),
                ),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  onPressed: _cancel,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  icon: const Icon(LucideIcons.x, size: 16),
                  label: const Text('取消'),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    if (_canceled) {
      return [
        _stateSliver(
          icon: LucideIcons.circleSlash2,
          title: '已取消搜索',
          message: '这次搜索被中止了（服务端可能还会自己算完，结果不再展示）。换个关键词，或重新搜一次。',
          onRetry: () => _run(_mode),
          retryLabel: '重新搜索',
          suggestions: _mode != SearchMode.image,
        ),
      ];
    }
    final error = _error;
    if (error != null) {
      return [
        _stateSliver(
          icon: error.isNetworkIssue
              ? LucideIcons.cloudOff
              : LucideIcons.alertCircle,
          title: error.isNetworkIssue ? '服务未连接' : '搜索失败（${error.code}）',
          message: error.message,
          onRetry: _retryLast,
        ),
      ];
    }
    if (_resultFolder) {
      if (_folders.isEmpty) {
        return [
          _stateSliver(
            icon: LucideIcons.folderX,
            title: '没有找到对应的文件夹',
            message: '文件夹模式要求关键词全部命中同一级目录；换成更短的词，或改用「按图片」模糊查。',
            // 零命中时也给一条出路：直接切视图重查，不必回去改关键词。
            onRetry: () => _switchFolderView(false),
            retryLabel: '改看图片',
          ),
        ];
      }
      return [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
          sliver: SliverToBoxAdapter(child: _resultHeader()),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((context, index) {
              final last = index == _folders.length - 1;
              return Padding(
                padding: EdgeInsets.only(bottom: last ? 0 : 10),
                child: _folderCard(_folders[index]),
              );
            }, childCount: _folders.length),
          ),
        ),
      ];
    }
    if (_items.isEmpty) {
      return [
        _stateSliver(
          icon: LucideIcons.searchX,
          title: '没有找到匹配的图片',
          message: _resultMode == SearchMode.path
              ? '换一种说法，或改用「按文件夹」看有没有同名目录。'
              : '换一种说法，或改用其它搜索方式。',
          // 路径搜索零命中：同样是「最需要切换视图」的时刻，直接给按钮。
          onRetry: _resultMode == SearchMode.path
              ? () => _switchFolderView(true)
              : null,
          retryLabel: '改看文件夹',
        ),
      ];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
        sliver: SliverToBoxAdapter(child: _resultHeader()),
      ),
      if (_note != null)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          sliver: SliverToBoxAdapter(
            child: _card(
              radius: 14,
              color: AppColors.pinkSoft,
              border: AppColors.pink.withValues(alpha: 0.6),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    const Icon(
                      LucideIcons.info,
                      size: 16,
                      color: AppColors.danger,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _note!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textPrimary,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 300,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 1.3,
          ),
          delegate: SliverChildBuilderDelegate((context, index) {
            final brief = _items[index];
            return _ResultCard(
              brief: brief,
              client: _client,
              onExpired: () => _refreshThumbRef(brief.id),
              onTap: () => _openDetail(brief.id),
            );
          }, childCount: _items.length),
        ),
      ),
    ];
  }

  /// 这批结果是不是文件夹模式搜出来的（切了方式卡片但仍展示旧结果时，按旧视图渲染）。
  bool get _resultFolder => _resultMode == SearchMode.path && _resultFolderView;

  /// 文件夹卡片：封面 + 目录名 + 完整路径 + 命中张数。
  ///
  /// 三个命中区各干一件事（下载前比对、翻图集两个用途都照顾到）：
  /// - 左：封面 → 打开这张图的大图详情，先确认是不是要找的那套；
  /// - 中：目录名 / 路径 → 复制**目录名**（粘到本地新建文件夹时最常用）；
  /// - 右：复制按钮 → 复制**完整路径**。
  ///
  /// v1.68 后端在 `mode=folders` 里带了 `cover_image_id`（该目录下按文件名升序
  /// 第一张），所以这里能直接出缩略图——一眼认出是哪个图集，比只看路径名快得多。
  /// 老后端没有这个字段（为 0）时退回原来的文件夹图标，此时左侧不可点。
  Widget _folderCard(FolderHit hit) {
    final cover = hit.coverImageId;
    return _card(
      radius: 16,
      child: Row(
        children: [
          // 左：封面 → 该目录的图片网格（原先是进封面单图详情）。
          InkWell(
            onTap: () => _openFolder(hit),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 0, 10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(13),
                child: SizedBox(
                  width: 56,
                  height: 56,
                  child: cover > 0
                      ? IdThumb(
                          imageId: cover,
                          client: _client,
                          size: thumbBackdropSize,
                          errorBuilder: (context, error, stack) =>
                              _folderIcon(),
                        )
                      : _folderIcon(),
                ),
              ),
            ),
          ),
          // 中：目录名 / 路径 → 复制目录名。
          Expanded(
            child: InkWell(
              onTap: () => _copyText(hit.name, '目录名'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hit.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hit.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _Pill(icon: LucideIcons.images, label: '${hit.imageCount} 张'),
          // 右：复制完整路径。
          IconButton(
            tooltip: '复制完整路径',
            onPressed: () => _copyText(hit.path, '路径'),
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            color: AppColors.textTertiary,
            icon: const Icon(LucideIcons.copy, size: 17),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  /// 没有封面（老后端 / 取图失败）时的方块图标占位。
  Widget _folderIcon() => Container(
    decoration: BoxDecoration(
      color: AppColors.accentSoft,
      borderRadius: BorderRadius.circular(13),
    ),
    child: const Icon(LucideIcons.folder, size: 26, color: AppColors.accent),
  );

  /// 复制到剪贴板并给一条顶部胶囊提示。[label] 是提示里的名词（路径 / 目录名）。
  Future<void> _copyText(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showCapsuleToast(context, '已复制$label：$text');
  }

  /// 结果卡片头：用的哪种方式 + 本页张数 + 关键词；
  /// 切换了方式但还没重新搜索时，第二行提示当前结果仍是旧方式的。
  Widget _resultHeader() {
    final resultMode = _resultMode;
    final stale = resultMode != null && resultMode != _mode;
    final keyword = _resultQuery;
    return _card(
      radius: 16,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  LucideIcons.listFilter,
                  size: 16,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(width: 8),
                const Text(
                  '搜索结果',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(width: 10),
                if (resultMode != null)
                  Flexible(
                    child: _Pill(
                      icon: LucideIcons.searchCheck,
                      label: '${resultMode.label}搜索',
                    ),
                  ),
                const Spacer(),
                // 张数这枚药丸在窄屏（4.7 寸手机、分屏）上会把整行挤爆，
                // 所以和左边的「语义搜索」一样走 Flexible，超长靠省略号收。
                Flexible(
                  child: _Pill(
                    icon: _resultFolder
                        ? LucideIcons.folder
                        : LucideIcons.images,
                    // total 为 0 视为接口没给（老后端），退回只显示本页数量。
                    label: _resultFolder
                        ? (_resultTotal > 0
                              ? '共 $_resultTotal 个文件夹 · 本页 ${_folders.length} 个'
                              : '本页 ${_folders.length} 个文件夹')
                        : (_resultTotal > 0
                              ? '共 $_resultTotal 张 · 本页 ${_items.length} 张'
                              : '本页 ${_items.length} 张'),
                  ),
                ),
              ],
            ),
            if (resultMode == SearchMode.path) ...[
              const SizedBox(height: 6),
              Text(
                _resultFolder ? '视图：按文件夹' : '视图：按图片',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textTertiary,
                ),
              ),
            ],
            if (stale) ...[
              const SizedBox(height: 6),
              Text(
                '当前是「${resultMode.label}搜索」的结果，已切换到「${_mode.label}」，点搜索重新查。',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.danger,
                  height: 1.4,
                ),
              ),
            ] else if (!_isImageMode && keyword.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '“$keyword”',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 切换路径搜索的展示视图。
  ///
  /// 两种视图是**不同的后端模式**：图片模式逐词 OR 召回、按命中数排序；
  /// 文件夹模式逐词 AND、只在路径里同时出现全部关键词的目录才返回。
  /// 结果集不一样，所以切换后要重新请求，不能只换渲染方式。
  Future<void> _switchFolderView(bool folder) async {
    if (_folderView == folder) return;
    // 正在搜索时不让切：否则视图与实际发出去的模式会对不上。
    if (_loading) return;
    setState(() => _folderView = folder);
    // 还没搜过路径结果时只记住偏好，等用户点搜索再按该模式查。
    if (_resultMode != SearchMode.path) return;
    await _run(SearchMode.path);
  }

  /// 聚合 / 逐张视图切换的小圆角按钮。
  Widget _viewToggle(
    String label,
    IconData icon,
    bool selected,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? AppColors.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? AppColors.accent : AppColors.outline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: selected ? AppColors.accent : AppColors.textTertiary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                color: selected ? AppColors.accent : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 加载 / 失败 / 空态：一张居中的状态卡片，空态再带几个快捷词。
  Widget _stateSliver({
    required IconData icon,
    required String title,
    required String message,
    VoidCallback? onRetry,
    String retryLabel = '重试',
    bool suggestions = false,
  }) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
      sliver: SliverToBoxAdapter(
        child: _card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 28, 28, 24),
            child: Column(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: const BoxDecoration(
                    color: AppColors.accentSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon, size: 26, color: AppColors.accent),
                ),
                const SizedBox(height: 16),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                    height: 1.5,
                  ),
                ),
                if (onRetry != null) ...[
                  const SizedBox(height: 18),
                  FilledButton.tonalIcon(
                    onPressed: onRetry,
                    icon: const Icon(LucideIcons.refreshCw, size: 18),
                    label: Text(retryLabel),
                  ),
                ],
                if (suggestions) ...[
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      for (final word in _suggestions)
                        ActionChip(
                          avatar: const Icon(LucideIcons.sparkles, size: 15),
                          label: Text(word),
                          onPressed: () => _runSuggestion(word),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 失败重试：路径搜索按当前页码重取，其余按游标重取。
  Future<void> _retryLast() async {
    if (_loading) return;
    if (_mode == SearchMode.path) {
      setState(() => _loading = true);
      await _fetchPathPage();
      if (!mounted) return;
      if (!_loading) _revealResults();
    } else {
      await _fetch(_cursors.last);
    }
  }

  /// 分页条：一张贴底的卡片，上一页 / 页码 / 下一页。
  ///
  /// 路径搜索（v1.74.3）按页码分页：页码胶囊可点直达；其余方式只有
  /// 游标顺序翻页，页码胶囊只作展示。
  Widget _pager() {
    final pathPaged = _mode == SearchMode.path;
    final size = _resultFolder ? _folderPageSize : _pageSize;
    final pages = _resultTotalPages > 0
        ? _resultTotalPages
        : (_resultTotal > 0 ? (_resultTotal / size).ceil() : null);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
      child: _card(
        radius: 20,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Column(
            children: [
              PagerBar(
                page: _pageIndex + 1,
                pageCount: pages,
                total: _resultTotal > 0 ? _resultTotal : null,
                pageSize: size,
                loading: _loading,
                dense: true,
                onPrev: pathPaged
                    ? (_pageIndex > 0 ? () => _turnPage(false) : null)
                    : (_cursors.length <= 1 ? null : () => _turnPage(false)),
                onNext: pathPaged
                    ? (_pathHasNext ? () => _turnPage(true) : null)
                    : (_nextCursor == null ? null : () => _turnPage(true)),
                onJump:
                    pathPaged && pages != null && pages > 1
                        ? _jumpToPage
                        : null,
              ),
              const SizedBox(height: 4),
              Text(
                _resultFolder
                    ? '本页 ${_folders.length} 个文件夹'
                        '${_resultTotal > 0 ? ' · 共 $_resultTotal 个' : ''}'
                    : '本页 ${_items.length} 张'
                        '${_resultTotal > 0 ? ' · 共 $_resultTotal 张' : ''}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 搜索方式卡片：M3 卡片 + 图标 + 两行说明；选中时换主色底与描边。
class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.mode,
    required this.selected,
    required this.onPressed,
  });

  final SearchMode mode;
  final bool selected;
  final VoidCallback? onPressed;

  IconData get _icon => switch (mode) {
    SearchMode.semantic => LucideIcons.compass,
    SearchMode.hybrid => LucideIcons.sparkles,
    SearchMode.path => LucideIcons.folder,
    SearchMode.image => LucideIcons.scan,
  };

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accent;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: selected ? AppColors.accentSoft : AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: selected ? accent : AppColors.outline,
          width: selected ? 1.6 : 1,
        ),
      ),
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: selected
                          ? accent.withValues(alpha: 0.18)
                          : AppColors.surfaceHigh,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      _icon,
                      size: 19,
                      color: selected ? accent : AppColors.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  if (selected)
                    Icon(LucideIcons.circleCheck, size: 17, color: accent),
                ],
              ),
              const Spacer(),
              Text(
                mode.label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? AppColors.textPrimary
                      : AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                mode.short,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  height: 1.35,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 基准图缩略图：库内 id 走缩略图接口，上传的图直接读内存。
class _BenchmarkThumb extends StatelessWidget {
  const _BenchmarkThumb({
    required this.imageId,
    required this.bytes,
    required this.client,
  });

  final int? imageId;
  final Uint8List? bytes;
  final ApiClient client;

  @override
  Widget build(BuildContext context) {
    final id = imageId;
    final data = bytes;
    Widget child;
    if (data != null) {
      child = Image.memory(data, fit: BoxFit.cover, gaplessPlayback: true);
    } else if (id != null) {
      child = IdThumb(
        imageId: id,
        client: client,
        size: thumbGridSize,
        errorBuilder: (context, error, stack) => const Icon(
          LucideIcons.imageOff,
          size: 20,
          color: AppColors.textTertiary,
        ),
      );
    } else {
      child = const Icon(
        LucideIcons.image,
        size: 20,
        color: AppColors.textTertiary,
      );
    }
    return Container(
      width: 56,
      height: 56,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outline),
      ),
      child: child,
    );
  }
}

/// 结果卡片：图片铺满 + 底部渐变条上的 id / 尺寸，点开进详情。
class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.brief,
    required this.client,
    required this.onTap,
    this.onExpired,
  });

  final ImageBrief brief;
  final ApiClient client;
  final VoidCallback onTap;

  /// 签名过期（401）时换新 URL；同一缓存键内重试，图片自动恢复。
  final Future<MediaRef?> Function()? onExpired;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: AppColors.outline),
      ),
      child: InkWell(
        onTap: onTap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // GridThumb 内部按格子物理像素解码，避免 800 档原尺寸铺满整页缓存。
            GridThumb(
              ref: MediaUrls.thumbOf(brief, client, size: thumbGridSize),
              client: client,
              onExpired: onExpired,
              errorBuilder: (context, error, stack) => const Center(
                child: Icon(
                  LucideIcons.imageOff,
                  color: AppColors.textTertiary,
                  size: 28,
                ),
              ),
            ),
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 52,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x00000000), Color(0xB3000000)],
                    ),
                  ),
                ),
              ),
            ),
            if (brief.isAnimated)
              Positioned(
                right: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    '动图',
                    style: TextStyle(color: Colors.white, fontSize: 10.5),
                  ),
                ),
              ),
            Positioned(
              left: 10,
              right: 10,
              bottom: 8,
              child: Text(
                '#${brief.id} · ${brief.dimensionLabel}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 11.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    const color = AppColors.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          // 放进 Flexible 让药丸能在窄屏里收窄，否则整行会横向溢出。
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: color, fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }
}
