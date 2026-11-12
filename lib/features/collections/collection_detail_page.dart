import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport, RenderBox;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/gallery_api.dart';
import '../../core/library_api.dart';
import '../../core/media_refresh.dart';
import '../../core/media_url.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../models/collection.dart';
import '../../models/image_brief.dart';
import '../../widgets/capsule_toast.dart';
import '../../widgets/grid_thumb.dart';
import '../../widgets/id_thumb.dart';
import '../../widgets/pager_bar.dart';
import '../common/text_prompt_dialog.dart';
import '../detail/image_detail_page.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 分页控件锚点（测试用；与 `chromeKey` 同风格，避免测试依赖私有 Widget）。
const Key collectionPagerKey = ValueKey('collection-pager');
const Key collectionPrevPageKey = ValueKey('collection-prev-page');
const Key collectionNextPageKey = ValueKey('collection-next-page');

/// 图集详情（前端需求 2 · 组织）：
/// 属性与播放参数、成员增删（智能图集移除后可撤销）、智能图集排除列表、
/// 以及自实现的简版播放。
///
/// 成员网格**按页取 brief**：全量只保留 id（int，上万张也就几十 KB），
/// 每次仅拉当前页的元数据，底部用「上一页 / 下一页」显式翻页——不做滚动自动加载。
class CollectionDetailPage extends ConsumerStatefulWidget {
  const CollectionDetailPage({
    super.key,
    required this.collectionId,
    this.pageSize = defaultPageSize,
  });

  /// 每页成员数。60 在平板上约 4 行（3 列）或 5 行（2 列），一屏上下够看。
  static const int defaultPageSize = 60;

  final int collectionId;

  /// 每页成员数（默认 [defaultPageSize]；测试可调小以免翻十几屏）。
  final int pageSize;

  @override
  ConsumerState<CollectionDetailPage> createState() =>
      _CollectionDetailPageState();
}

class _CollectionDetailPageState extends ConsumerState<CollectionDetailPage> {
  late final ApiClient _client = ref.read(apiClientProvider);
  late final LibraryApi _api = LibraryApi(_client);
  late final GalleryApi _gallery = GalleryApi(_client);

  CollectionDetail? _detail;

  /// 全量成员 id（顺序与服务端一致）。只存 int，不存 brief。
  List<int> _memberIds = const [];

  /// 当前页的 brief（只这一页，进内存的图片对象数与页大小同阶）。
  List<ImageBrief> _members = const [];
  List<ImageBrief> _exclusions = const [];

  /// 当前页码，1 起。
  int _page = 1;
  bool _pageLoading = false;

  /// 成员区起点在滚动视图里的偏移，翻页后回到这里。
  /// 头部滑出视口后 sliver 子节点会被回收，所以要在可见时记下来备用。
  double? _membersOffset;

  final ScrollController _scroll = ScrollController();
  final GlobalKey _membersKey = GlobalKey();

  bool _loading = true;
  bool _busy = false;
  ApiException? _error;

  int get _total => _memberIds.length;

  int get _pageCount => _pagesOf(_total);

  int _pagesOf(int total) =>
      total <= 0 ? 1 : (total - 1) ~/ widget.pageSize + 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  // ---------------- 数据 ----------------

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _page = 1;
    });
    try {
      final detail = await _api.collection(widget.collectionId);
      final ids = await _fetchMemberIds();
      final briefs = await _briefsOfPage(ids, 1);
      final exclusions = detail.isSmart
          ? await _loadExclusions()
          : const <ImageBrief>[];
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _memberIds = ids;
        _members = briefs;
        _exclusions = exclusions;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = toApiException(e);
      });
    }
  }

  /// 取第 [page] 页的 brief（1 起）。越界返回空。
  Future<List<ImageBrief>> _briefsOfPage(List<int> ids, int page) {
    final start = (page - 1) * widget.pageSize;
    if (start >= ids.length) return Future.value(const []);
    final end = min(start + widget.pageSize, ids.length);
    return _gallery.batchBriefs(ids.sublist(start, end));
  }

  /// 把所有成员 id 拉全（智能图集可能有上万张）。
  ///
  /// 只取 id，不取元数据，所以内存与耗时都很轻（上万张 ≈ 50 次 id 请求）。
  /// 加了三个护栏：游标必须真的前进（后端若返回同一个游标就是死循环，
  /// 会无限请求把内存吃满）、页数上限、以及不重复累加同一页的 id。
  Future<List<int>> _fetchMemberIds() async {
    const maxPages = 500;
    final ids = <int>[];
    final seen = <String>{};
    String? cursor;
    var pages = 0;
    do {
      if (pages++ >= maxPages) {
        throw ApiException(
          'pagination_loop',
          '成员过多，已加载前 $maxPages 页（${ids.length} 张）',
        );
      }
      final page = await _api.collectionImages(
        widget.collectionId,
        limit: 200,
        cursor: cursor,
      );
      ids.addAll(page.ids);
      final next = page.ids.isEmpty ? null : page.cursor;
      // 游标没前进（或重复出现）说明分页实现有问题，直接停下，别死循环。
      if (next == null || next.isEmpty || !seen.add(next)) break;
      cursor = next;
    } while (true);
    return ids;
  }

  Future<List<ImageBrief>> _loadExclusions() async {
    final ids = await _api.collectionExclusions(widget.collectionId);
    return _gallery.batchBriefs(ids);
  }

  /// 成员或排除项变动后重新拉一次（属性里的成员数也要跟着变）。
  ///
  /// 只重新取 id 与**当前页**的 brief；成员被删后当前页可能越界，自动收敛到末页。
  /// [goLast] 用于「添加成员」——新图在末尾，直接翻到最后一页给用户看。
  Future<void> _reloadMembers({bool goLast = false}) async {
    try {
      final detail = await _api.collection(widget.collectionId);
      final ids = await _fetchMemberIds();
      final target = goLast ? _pagesOf(ids.length) : _page;
      final pages = _pagesOf(ids.length);
      final page = target < 1 ? 1 : (target > pages ? pages : target);
      final briefs = await _briefsOfPage(ids, page);
      final exclusions = detail.isSmart
          ? await _loadExclusions()
          : const <ImageBrief>[];
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _memberIds = ids;
        _members = briefs;
        _exclusions = exclusions;
        _page = page;
      });
      _scrollToMembers();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    }
  }

  // ---------------- 翻页 ----------------

  /// 显式翻页（不做滚动自动加载）：只拉目标页的 brief。
  Future<void> _goToPage(int page) async {
    if (_pageLoading) return;
    final pages = _pageCount;
    final target = page < 1 ? 1 : (page > pages ? pages : page);
    if (target == _page) return;
    setState(() => _pageLoading = true);
    try {
      final briefs = await _briefsOfPage(_memberIds, target);
      if (!mounted) return;
      setState(() {
        _page = target;
        _members = briefs;
        _pageLoading = false;
      });
      _scrollToMembers();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _pageLoading = false);
      _snack(_errorText(e), error: true);
    }
  }

  /// 翻页后把视口拉回成员区开头，否则会停在上一页的中间位置。
  void _scrollToMembers() {
    if (!_scroll.hasClients) return;
    final offset = _membersOffset;
    if (offset == null) return;
    final max = _scroll.position.maxScrollExtent;
    _scroll.animateTo(
      offset > max ? max : offset,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  /// 成员区可见时记下它距滚动起点的偏移（滑出视口后 sliver 子节点会被回收，
  /// 那时 `_membersKey.currentContext` 为 null，只能靠这份缓存）。
  void _syncMembersOffset() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _membersKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      _membersOffset = viewport.getOffsetToReveal(box, 0).offset;
    });
  }

  // ---------------- 操作 ----------------

  void _snack(String message, {bool error = false}) {
    showCapsuleToast(context, message, error: error);
  }

  String _errorText(ApiException e) => e.isNetworkIssue ? '服务未连接' : e.message;

  Future<void> _patch({
    String? name,
    bool? pinned,
    bool? archived,
    String? group,
    bool clearGroup = false,
    int? coverImageId,
    String? playMode,
    int? playInterval,
  }) async {
    try {
      await _api.patchCollection(
        widget.collectionId,
        name: name,
        pinned: pinned,
        archived: archived,
        group: group,
        clearGroup: clearGroup,
        coverImageId: coverImageId,
        playMode: playMode,
        playInterval: playInterval,
      );
      final detail = await _api.collection(widget.collectionId);
      if (!mounted) return;
      setState(() => _detail = detail);
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    }
  }

  Future<void> _recompute() async {
    setState(() => _busy = true);
    try {
      await _api.recomputeCollection(widget.collectionId);
      if (!mounted) return;
      _snack('已触发重算');
      await _reloadMembers();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addMembers() async {
    final text = await TextPromptDialog.show(
      context,
      title: '添加成员',
      description: '填库内图片 id，会追加到图集末尾；智能图集里手动加过的图会被排除，不会自动补回。',
      labelText: '图片 id',
      hintText: '用逗号分隔，例如：12, 34, 56',
      confirmLabel: '添加',
      maxLines: 3,
    );
    if (!mounted || text == null) return;
    final ids = <int>[];
    for (final part in text.split(RegExp(r'[,\s，、]+'))) {
      final value = int.tryParse(part.trim());
      if (value != null) ids.add(value);
    }
    if (ids.isEmpty) {
      _snack('没有解析到有效的图片 id', error: true);
      return;
    }
    try {
      await _api.addCollectionImages(widget.collectionId, ids);
      if (!mounted) return;
      _snack('已添加 ${ids.length} 张');
      // 新加的图在末尾，直接翻到最后一页，省得用户自己找。
      await _reloadMembers(goLast: true);
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    }
  }

  Future<void> _removeMember(ImageBrief brief) async {
    final smart = _detail?.isSmart ?? false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除成员'),
        content: Text(
          smart
              ? '确定把 #${brief.id} 移出本图集吗？\n智能图集移除后会记入「已排除」，不会再自动回来，但可随时撤销。'
              : '确定把 #${brief.id} 移出本图集吗？\n图片本身不会被删除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    try {
      await _api.removeCollectionImage(widget.collectionId, brief.id);
      if (!mounted) return;
      _snack(smart ? '已移除 #${brief.id}，可在「已排除」里撤销' : '已移除 #${brief.id}');
      await _reloadMembers();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    }
  }

  Future<void> _undoExclusion(ImageBrief brief) async {
    try {
      await _api.undoCollectionExclusion(widget.collectionId, brief.id);
      if (!mounted) return;
      _snack('已恢复 #${brief.id}');
      await _reloadMembers();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    }
  }

  Future<void> _openImage(ImageBrief brief) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImageDetailPage(imageId: brief.id),
      ),
    );
  }

  /// 签名过期（401）时按 id 换新签名 URL，同一缓存键内重试。
  Future<MediaRef?> _refreshThumbRef(int imageId) => refreshSignedThumb(
    client: _client,
    api: _gallery,
    imageId: imageId,
    size: 800,
  );

  /// 已加载成员里按 id 找 brief（播放页 / 封面复用签名 URL 用）。
  ImageBrief? _briefOf(int id) {
    for (final brief in _members) {
      if (brief.id == id) return brief;
    }
    return null;
  }

  void _play() {
    final detail = _detail;
    if (detail == null || _memberIds.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _CollectionPlayerPage(
          client: _client,
          ids: List.of(_memberIds),
          intervalSeconds: detail.playInterval,
          mode: detail.playMode,
          // 已加载页的 brief 直接复用（带签名 URL）；没加载的自己拉详情。
          briefsOf: _briefOf,
        ),
      ),
    );
  }

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    // 成员区每次重建都记一次偏移（头部滑出视口后拿不到它的 RenderBox）。
    if (detail != null) _syncMembersOffset();
    return Scaffold(
      appBar: AppBar(
        title: Text(detail?.name ?? '图集'),
        actions: [
          if (detail != null && detail.isSmart)
            IconButton(
              onPressed: _busy ? null : _recompute,
              icon: const Icon(LucideIcons.calculator),
              tooltip: '重算成员',
            ),
          IconButton(
            onPressed: _total == 0 ? null : _play,
            icon: const Icon(LucideIcons.play),
            tooltip: '播放',
          ),
        ],
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    final detail = _detail;
    if (detail == null) {
      return _StatusView(
        icon: (error?.isNetworkIssue ?? false)
            ? LucideIcons.cloudOff
            : LucideIcons.alertCircle,
        title: (error?.isNetworkIssue ?? false)
            ? '服务未连接'
            : '加载失败（${error?.code}）',
        message: error?.message ?? '图集不存在或已删除',
        onRetry: _load,
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: AppColors.accent,
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            sliver: SliverToBoxAdapter(child: _hero(detail)),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            sliver: SliverToBoxAdapter(child: _properties(detail)),
          ),
          if (detail.isSmart)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              sliver: SliverToBoxAdapter(child: _exclusionSection()),
            ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
            sliver: SliverToBoxAdapter(
              child: KeyedSubtree(key: _membersKey, child: _membersHeader()),
            ),
          ),
          if (_total == 0)
            const SliverToBoxAdapter(child: _EmptyMembers())
          else ...[
            if (_pageLoading)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20),
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 300,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.35,
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  final brief = _members[index];
                  return _MemberTile(
                    brief: brief,
                    client: _client,
                    onExpired: () => _refreshThumbRef(brief.id),
                    onTap: () => _openImage(brief),
                    onRemove: () => _removeMember(brief),
                  );
                }, childCount: _members.length),
              ),
            ),
            // 底部显式分页：只点按钮翻页，不随滚动自动加载。只有一页时不显示。
            if (_pageCount > 1)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 40),
                sliver: SliverToBoxAdapter(child: _pager()),
              )
            else
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
        ],
      ),
    );
  }

  /// 顶部概览卡：封面 + 名称 + 类型 / 张数 / 分组等徽标。
  Widget _hero(CollectionDetail detail) {
    final cover = detail.coverImageId;
    final (icon, color) = switch (detail.type) {
      'smart' => (LucideIcons.sparkles, AppColors.accent),
      'feedback' =>
        detail.feedbackKind == 'dislike'
            ? (LucideIcons.thumbsDown, AppColors.dislike)
            : (LucideIcons.thumbsUp, AppColors.like),
      _ => (LucideIcons.images, AppColors.textSecondary),
    };
    final group = detail.groupName;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: const BorderSide(color: AppColors.outline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                width: 108,
                height: 96,
                child: cover == null
                    ? const _HeroCoverPlaceholder()
                    : IdThumb(
                        imageId: cover,
                        client: _client,
                        brief: _briefOf(cover),
                        decodeWidth: 320,
                        errorBuilder: (context, error, stack) =>
                            const _HeroCoverPlaceholder(),
                      ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    detail.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _HeroPill(
                        icon: icon,
                        label: _typeLabel(detail),
                        color: color,
                      ),
                      _HeroPill(
                        icon: LucideIcons.images,
                        label: '${detail.imageCount} 张',
                      ),
                      if (group != null && group.isNotEmpty)
                        _HeroPill(icon: LucideIcons.folder, label: group),
                      if (detail.pinned)
                        const _HeroPill(
                          icon: LucideIcons.pin,
                          label: '置顶',
                          color: AppColors.accent,
                        ),
                      if (detail.archived)
                        const _HeroPill(
                          icon: LucideIcons.package,
                          label: '已归档',
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _properties(CollectionDetail detail) {
    return SettingsSection(
      title: '属性',
      children: [
        _Card(
          child: Column(
            children: [
              _InfoRow(label: '版本', value: 'v${detail.manifestVersion}'),
              const Divider(),
              _InfoRow(label: '创建时间', value: _formatTime(detail.createdAt)),
              const Divider(),
              _InfoRow(label: '更新时间', value: _formatTime(detail.updatedAt)),
              // 分组只展示不编辑：「设置分组」不在需求内，入口已随列表菜单一并移除。
              if (detail.groupName != null && detail.groupName!.isNotEmpty) ...[
                const Divider(),
                _InfoRow(label: '分组', value: detail.groupName!),
              ],
              const Divider(),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: detail.pinned,
                onChanged: (value) => _patch(pinned: value),
                title: const Text('置顶', style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  '置顶后排在列表最前',
                  style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: detail.archived,
                onChanged: (value) => _patch(archived: value),
                title: const Text('归档', style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  '归档后默认收进「显示归档」里',
                  style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const _FieldLabel('播放模式'),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'sequence', label: Text('顺序')),
            ButtonSegment(value: 'random', label: Text('随机')),
          ],
          selected: {detail.playMode},
          onSelectionChanged: (value) => _patch(playMode: value.first),
          showSelectedIcon: false,
        ),
        const SizedBox(height: 18),
        const _FieldLabel('播放间隔'),
        const SizedBox(height: 8),
        SegmentedButton<int>(
          segments: [
            for (final seconds in _intervalOptions(detail))
              ButtonSegment(value: seconds, label: Text('$seconds 秒')),
          ],
          selected: {detail.playInterval},
          onSelectionChanged: (value) => _patch(playInterval: value.first),
          showSelectedIcon: false,
        ),
        const SizedBox(height: 8),
        const Text(
          '自动播放时每张图停留多久。',
          style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
        ),
      ],
    );
  }

  Widget _exclusionSection() {
    return SettingsSection(
      title: '已排除 ${_exclusions.length} 张',
      description: '这些图片被移出后不会再自动回到本图集，点「撤销」可恢复。',
      children: [
        if (_exclusions.isEmpty)
          const Text(
            '暂无排除记录',
            style: TextStyle(color: AppColors.textTertiary, fontSize: 13),
          )
        else
          SizedBox(
            height: 158,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _exclusions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              // Flutter 3.50：separated 也支持 itemExtentBuilder。卡片固定 130、
              // 间隔固定 10，改用 SliverVariedExtentList 后不必为离屏子项做布局。
              // index 是「item + separator」交错下标（偶数是 item，奇数是间隔）。
              itemExtentBuilder: (index, _) {
                if (index >= _exclusions.length * 2 - 1) return null;
                return index.isEven ? 130.0 : 10.0;
              },
              // 3.50 新增：返回的是**item** 下标（不含间隔，框架内部会乘 2）。
              // 撤销排除后列表重排，按 id 复用原 Element，缩略图不用重新加载。
              findItemIndexCallback: (key) {
                if (key is! ValueKey<int>) return null;
                for (var i = 0; i < _exclusions.length; i++) {
                  if (_exclusions[i].id == key.value) return i;
                }
                return null;
              },
              itemBuilder: (context, index) {
                final brief = _exclusions[index];
                return _ExclusionTile(
                  key: ValueKey(brief.id),
                  brief: brief,
                  client: _client,
                  onExpired: () => _refreshThumbRef(brief.id),
                  onUndo: () => _undoExclusion(brief),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _membersHeader() {
    final pages = _pageCount;
    return Row(
      children: [
        const Text(
          '成员',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 8),
        Text(
          pages > 1 ? '共 $_total 张 · 第 $_page / $pages 页' : '共 $_total 张',
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
        ),
        const Spacer(),
        FilledButton.icon(
          onPressed: _addMembers,
          icon: const Icon(LucideIcons.plus, size: 18),
          label: const Text('添加成员'),
        ),
      ],
    );
  }

  /// 底部分页条：上一页 / 页码 / 下一页。
  ///
  /// 刻意不给「滚动到底自动加载」——成员多时自动加载会一直往下吞内存，
  /// 也让用户失去「我在第几页」的空间感。样式与「全部图片」页保持一致。
  Widget _pager() {
    final pages = _pageCount;
    final atFirst = _page <= 1;
    final atLast = _page >= pages;
    // 成员 id 已全部在内存里，任意页都能直接取，不用逐页走。
    return PagerBar(
      key: collectionPagerKey,
      prevKey: collectionPrevPageKey,
      nextKey: collectionNextPageKey,
      page: _page,
      pageCount: pages,
      total: _total,
      loading: _pageLoading,
      onPrev: atFirst ? null : () => _goToPage(_page - 1),
      onNext: atLast ? null : () => _goToPage(_page + 1),
      // 成员 id 全在内存里，任意页都能直接取，跳页是纯客户端行为。
      onJump: pages > 1 ? _goToPage : null,
    );
  }

  static List<int> _intervalOptions(CollectionDetail detail) =>
      {3, 5, 10, 20, 30, detail.playInterval}.toList()..sort();

  static String _typeLabel(CollectionDetail detail) {
    if (detail.isSmart) return '智能';
    if (detail.isFeedback) {
      return detail.feedbackKind == 'dislike' ? '不喜欢' : '喜欢';
    }
    return '手动';
  }

  static String _formatTime(DateTime? time) {
    if (time == null) return '-';
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }
}

/// 属性卡片容器：留白 + 描边分层。
///
/// 内层套一层透明 `Material`：带底色的 `Container` 会挡住 `SwitchListTile`
/// 的水波纹（debug 下还会直接抛断言），加一层最近的 Material 祖先即可。
class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.outline),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}

/// 概览卡上的小徽标：类型 / 张数 / 分组 / 置顶 / 归档。
class _HeroPill extends StatelessWidget {
  const _HeroPill({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? AppColors.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color == null
            ? AppColors.surfaceHigh
            : color!.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: fg),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroCoverPlaceholder extends StatelessWidget {
  const _HeroCoverPlaceholder();

  @override
  Widget build(BuildContext context) {
    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.surfaceHigh, AppColors.accentSoft],
        ),
      ),
      child: Center(
        child: Icon(LucideIcons.album, size: 26, color: AppColors.textTertiary),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
  );
}

class _EmptyMembers extends StatelessWidget {
  const _EmptyMembers();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 36),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.library, size: 46, color: AppColors.textTertiary),
            SizedBox(height: 14),
            Text(
              '还没有成员',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            SizedBox(height: 6),
            Text(
              '点「添加成员」输入图片 id，或智能图集点右上角重算。',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    required this.brief,
    required this.client,
    required this.onTap,
    required this.onRemove,
    this.onExpired,
  });

  final ImageBrief brief;
  final ApiClient client;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  /// 签名过期（401）时换新 URL；同一缓存键内重试，图片自动恢复。
  final Future<MediaRef?> Function()? onExpired;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Material(
        color: AppColors.surface,
        child: InkWell(
          onTap: onTap,
          onLongPress: onRemove,
          child: Stack(
            fit: StackFit.expand,
            children: [
              GridThumb(
                ref: MediaUrls.thumbOf(brief, client, size: 800),
                client: client,
                onExpired: onExpired,
                errorBuilder: (context, error, stack) => const ColoredBox(
                  color: AppColors.surfaceHigh,
                  child: Center(
                    child: Icon(
                      LucideIcons.imageOff,
                      color: AppColors.textTertiary,
                      size: 28,
                    ),
                  ),
                ),
              ),
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 56,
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
              Positioned(
                left: 10,
                right: 40,
                bottom: 8,
                child: Text(
                  '#${brief.id}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              Positioned(
                right: 0,
                top: 0,
                child: PopupMenuButton<String>(
                  tooltip: '成员操作',
                  icon: const Icon(
                    LucideIcons.moreHorizontal,
                    color: Colors.white,
                    size: 20,
                  ),
                  onSelected: (value) {
                    if (value == 'remove') onRemove();
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem<String>(
                      value: 'remove',
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.minusCircle,
                            size: 18,
                            color: AppColors.danger,
                          ),
                          SizedBox(width: 10),
                          Text('移除成员'),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExclusionTile extends StatelessWidget {
  const _ExclusionTile({
    super.key,
    required this.brief,
    required this.client,
    required this.onUndo,
    this.onExpired,
  });

  final ImageBrief brief;
  final ApiClient client;
  final VoidCallback onUndo;

  /// 签名过期（401）时换新 URL；同一缓存键内重试，图片自动恢复。
  final Future<MediaRef?> Function()? onExpired;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 130,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GridThumb(
                    ref: MediaUrls.thumbOf(brief, client, size: 800),
                    client: client,
                    onExpired: onExpired,
                    errorBuilder: (context, error, stack) => const ColoredBox(
                      color: AppColors.surfaceHigh,
                      child: Center(
                        child: Icon(
                          LucideIcons.imageOff,
                          color: AppColors.textTertiary,
                          size: 22,
                        ),
                      ),
                    ),
                  ),
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 34,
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
                  Positioned(
                    left: 6,
                    right: 6,
                    bottom: 5,
                    child: Text(
                      '#${brief.id}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 2),
          TextButton(
            onPressed: onUndo,
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size.fromHeight(30),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('撤销', style: TextStyle(fontSize: 12.5)),
          ),
        ],
      ),
    );
  }
}

/// 自实现的简版播放页：全屏黑底、左右滑动、按间隔自动切换、点按切换界面。
class _CollectionPlayerPage extends StatefulWidget {
  const _CollectionPlayerPage({
    required this.client,
    required this.ids,
    required this.intervalSeconds,
    required this.mode,
    required this.briefsOf,
  });

  final ApiClient client;
  final List<int> ids;
  final int intervalSeconds;

  /// sequence / random。
  final String mode;

  /// 按 id 找已加载的 brief（没有返回 null，由 _PlayerThumb 自己拉详情）。
  final ImageBrief? Function(int id) briefsOf;

  @override
  State<_CollectionPlayerPage> createState() => _CollectionPlayerPageState();
}

class _CollectionPlayerPageState extends State<_CollectionPlayerPage> {
  final PageController _controller = PageController();
  final Random _random = Random();

  /// 随机模式剩下的待播下标（播完一轮再补满）。
  late List<int> _pending;
  Timer? _timer;
  int _index = 0;
  bool _visible = true;

  bool get _randomMode => widget.mode == 'random';

  int get _intervalSeconds =>
      widget.intervalSeconds < 1 ? 3 : widget.intervalSeconds;

  @override
  void initState() {
    super.initState();
    _pending = _othersThan(0);
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  List<int> _othersThan(int current) => [
    for (var i = 0; i < widget.ids.length; i++)
      if (i != current) i,
  ];

  void _start() {
    _timer?.cancel();
    if (widget.ids.length < 2) return;
    _timer = Timer.periodic(
      Duration(seconds: _intervalSeconds),
      (_) => _advance(),
    );
  }

  void _advance() {
    if (!mounted || !_controller.hasClients) return;
    _controller.animateToPage(
      _nextIndex(),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeInOut,
    );
  }

  int _nextIndex() {
    if (_randomMode) {
      if (_pending.isEmpty) _pending = _othersThan(_index);
      if (_pending.isEmpty) return _index;
      return _pending.removeAt(_random.nextInt(_pending.length));
    }
    return (_index + 1) % widget.ids.length;
  }

  void _onPageChanged(int index) {
    setState(() {
      _index = index;
      _pending.remove(index);
    });
    _start();
  }

  void _toggleUi() => setState(() => _visible = !_visible);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.viewer,
      body: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onTap: _toggleUi,
            child: PageView.builder(
              controller: _controller,
              onPageChanged: _onPageChanged,
              itemCount: widget.ids.length,
              itemBuilder: (context, index) => IdThumb(
                imageId: widget.ids[index],
                client: widget.client,
                brief: widget.briefsOf(widget.ids[index]),
                errorBuilder: (context, error, stack) => const Center(
                  child: Icon(
                    LucideIcons.imageOff,
                    color: Colors.white54,
                    size: 42,
                  ),
                ),
              ),
            ),
          ),
          if (_visible) ...[
            SafeArea(
              child: Align(
                alignment: Alignment.topLeft,
                child: IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(LucideIcons.arrowLeft, color: Colors.white),
                  tooltip: '返回',
                ),
              ),
            ),
            Align(alignment: Alignment.bottomCenter, child: _infoBar()),
          ],
        ],
      ),
    );
  }

  Widget _infoBar() {
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.all(16),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '#${widget.ids[_index]} · ${_index + 1}/${widget.ids.length}',
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
            Icon(
              _randomMode ? LucideIcons.shuffle : LucideIcons.playCircle,
              color: Colors.white70,
              size: 18,
            ),
            const SizedBox(width: 6),
            Text(
              '${_randomMode ? '随机' : '顺序'} · $_intervalSeconds 秒',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

/// 加载 / 空 / 错误态。
class _StatusView extends StatelessWidget {
  const _StatusView({
    required this.icon,
    required this.title,
    required this.message,
    this.onRetry,
  });

  final IconData icon;
  final String title;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 46, color: AppColors.textTertiary),
            const SizedBox(height: 18),
            Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(LucideIcons.refreshCw),
                label: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
