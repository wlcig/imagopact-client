import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/feedback.dart';
import '../../core/gallery_api.dart';
import '../../core/keyboard.dart';
import '../../core/media_refresh.dart';
import '../../core/media_url.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/thumb_size.dart';
import '../../models/filter_condition.dart';
import '../../models/image_brief.dart';
import '../../widgets/capsule_toast.dart';
import '../../widgets/loader_cat.dart';
import '../../widgets/pager_bar.dart';
import '../detail/image_detail_page.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 全部图片（前端需求 2 · 浏览的网格形态）：
/// `GET /api/images` 按入库顺序整库分页，只回 ids，前端再按 id 批量取元数据。
/// 与「浏览」的推荐流解耦——这里是顺序浏览，筛选条件直接下推到后端。
class AllImagesPage extends ConsumerStatefulWidget {
  const AllImagesPage({super.key, this.active = true});

  /// 未显示的页不取图，切到本页时才发起第一轮请求。
  final bool active;

  @override
  ConsumerState<AllImagesPage> createState() => _AllImagesPageState();
}

class _AllImagesPageState extends ConsumerState<AllImagesPage> {
  static const _pageSize = 60;

  late final GalleryApi _api = GalleryApi(ref.read(apiClientProvider));
  final ScrollController _scroll = ScrollController();

  final List<ImageBrief> _items = [];
  final Set<String> _orientations = {};
  final TextEditingController _path = TextEditingController();

  String _sort = 'id_desc';
  bool _animatedOnly = false;
  bool _filtersOpen = false;

  /// 每页起始游标栈：`_cursors[0]` 恒为 null（第一页），翻到第 N 页就用它的游标。
  final List<String?> _cursors = <String?>[null];
  int _pageIndex = 0;

  /// 当前页返回的下一页游标（null = 没有下一页）。
  String? _nextCursor;
  int _total = 0;
  bool _loading = false;
  ApiException? _failure;
  String? _loadedFor;

  /// 请求序号：只由最后一次发起的请求负责落地结果与复位 [_loading]。
  int _requestSeq = 0;

  bool get _hasPrev => _pageIndex > 0;
  bool get _hasNext => _nextCursor != null;

  FilterCondition get _include => FilterCondition(
    orientation: _orientations.toList(),
    isAnimated: _animatedOnly ? true : null,
    pathContains: _path.text.trim().isEmpty ? null : _path.text.trim(),
  );

  @override
  void initState() {
    super.initState();
    if (widget.active) _load(reset: true);
  }

  @override
  void didUpdateWidget(covariant AllImagesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && _items.isEmpty) {
      _load(reset: true);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _path.dispose();
    super.dispose();
  }

  /// 触发条件变了：清空重来。`_loadedFor` 记住当前条件是哪份结果，
  /// 避免条件切换后仍用旧游标继续翻页。
  String get _filterKey => '$_sort|${_include.activeCount}|${_include.summary}';

  Future<void> _load({bool reset = false}) async {
    final key = _filterKey;
    // 只有「继续翻页」需要等当前请求；条件变更（reset）必须能打断在途请求，
    // 否则加载中切筛选会被静默丢弃，列表与筛选条从此对不上。
    if (!reset) {
      if (_loading) return;
      if (_loadedFor != key) return;
    }
    final requestId = ++_requestSeq;
    setState(() {
      _loading = true;
      _failure = null;
      if (reset) {
        _items.clear();
        _cursors
          ..clear()
          ..add(null);
        _pageIndex = 0;
        _nextCursor = null;
        _total = 0;
      }
    });
    final cursor = _cursors[_pageIndex];
    try {
      final page = await _api.images(
        limit: _pageSize,
        cursor: cursor,
        // 跳页落到没有缓存游标的位置：直接按页码问后端（v1.73.3），
        // 与 cursor 互斥。顺序翻页仍走游标（后端提示深页码是全表扫描）。
        page: cursor == null && _pageIndex > 0 ? _pageIndex + 1 : null,
        sort: _sort,
        include: _include,
      );
      final briefs = await _api.batchBriefs(page.ids);
      // 被更新的请求取代（切了筛选 / 又下拉了一次）：整条响应丢弃，
      // 否则旧条件的结果会盖在新条件上。
      if (!mounted || requestId != _requestSeq) return;
      setState(() {
        _total = page.total;
        _nextCursor = page.cursor;
        _items
          ..clear()
          ..addAll(briefs);
        _loadedFor = key;
        _loading = false;
        // 下一页的起始游标进栈：翻回上一页时直接命中缓存，不重新问后端。
        if (page.cursor != null) {
          if (_pageIndex + 1 < _cursors.length) {
            _cursors[_pageIndex + 1] = page.cursor;
            _cursors.removeRange(_pageIndex + 2, _cursors.length);
          } else {
            _cursors.add(page.cursor);
          }
        } else if (_pageIndex + 1 < _cursors.length) {
          _cursors.removeRange(_pageIndex + 1, _cursors.length);
        }
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } on Object catch (e) {
      if (!mounted || requestId != _requestSeq) return;
      setState(() {
        _loading = false;
        _failure = toApiException(e);
      });
    }
  }

  /// 翻页：只按游标前进 / 后退，不滚动自动加载。
  Future<void> _turnPage(bool forward) async {
    if (_loading) return;
    final next = _pageIndex + (forward ? 1 : -1);
    if (next < 0) return;
    if (forward && (_nextCursor == null || next >= _cursors.length)) return;
    setState(() {
      _pageIndex = next;
      _failure = null;
    });
    await _load();
  }

  /// 页码直达：目标页已有缓存游标就复用；中间没走过的页游标为空，
  /// [_load] 会改用 page 参数向后端要。
  Future<void> _jumpToPage(int target) async {
    if (_loading) return;
    final idx = target - 1;
    if (idx < 0 || idx == _pageIndex) return;
    setState(() {
      while (_cursors.length <= idx) {
        _cursors.add(null);
      }
      _pageIndex = idx;
      _failure = null;
    });
    await _load();
  }

  void _reload() {
    _loadedFor = null;
    _load(reset: true);
  }

  /// 下拉刷新要等到请求真的结束，否则指示器一闪就收（原来 _reload 是同步
  /// void，Future 立刻完成）。
  Future<void> _refresh() {
    _loadedFor = null;
    return _load(reset: true);
  }

  /// 打开详情：收藏 / 不喜欢都写在共享反馈里，回来不用同步。
  Future<void> _openDetail(ImageBrief brief) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImageDetailPage(imageId: brief.id),
      ),
    );
  }

  /// 签名过期（401）时按 id 换新签名 URL，同一缓存键内重试。
  Future<MediaRef?> _refreshThumbRef(int imageId) => refreshSignedThumb(
    client: _api.client,
    api: _api,
    imageId: imageId,
    size: thumbGridSize,
  );

  Future<void> _toggleLike(ImageBrief brief) async {
    try {
      await ref.read(feedbackProvider.notifier).toggleLike(brief.id);
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('操作失败：${e.message}', error: true);
    }
  }

  void _snack(String text, {bool error = false}) {
    showCapsuleToast(context, text, error: error);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('全部图片'),
        actions: [
          IconButton(
            tooltip: _filtersOpen ? '收起筛选' : '展开筛选',
            onPressed: () => setState(() => _filtersOpen = !_filtersOpen),
            icon: Icon(
              _filtersOpen ? LucideIcons.filter : LucideIcons.filter,
              color: _filtersOpen ? AppColors.accent : null,
            ),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _reload,
            icon: const Icon(LucideIcons.refreshCw),
          ),
        ],
      ),
      body: Column(
        children: [
          _filterBar(),
          const Divider(height: 1),
          Expanded(child: _body(ref.watch(feedbackProvider))),
        ],
      ),
    );
  }

  Widget _filterBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Chip(
                icon: LucideIcons.library,
                label: _total > 0 ? '共 $_total 张' : '已加载 ${_items.length} 张',
              ),
              const SizedBox(width: 10),
              PopupMenuButton<String>(
                tooltip: '排序',
                initialValue: _sort,
                onSelected: (value) {
                  if (value == _sort) return;
                  setState(() => _sort = value);
                  _reload();
                },
                itemBuilder: (context) => [
                  for (final entry in GalleryApi.sortLabels.entries)
                    PopupMenuItem(value: entry.key, child: Text(entry.value)),
                ],
                child: _Chip(
                  icon: LucideIcons.arrowUpDown,
                  label: GalleryApi.sortLabels[_sort] ?? _sort,
                  trailing: LucideIcons.chevronDown,
                ),
              ),
              const Spacer(),
              if (_include.activeCount > 0) ...[
                _Chip(
                  icon: LucideIcons.filter,
                  label: '筛选中 ${_include.activeCount} 项',
                  emphasize: true,
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _orientations.clear();
                      _animatedOnly = false;
                      _path.clear();
                    });
                    _reload();
                  },
                  child: const Text('清除'),
                ),
              ],
            ],
          ),
          if (_filtersOpen) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final option in _orientationOptions)
                  FilterChip(
                    label: Text(option.$2),
                    selected: _orientations.contains(option.$1),
                    onSelected: (selected) {
                      setState(() {
                        if (selected) {
                          _orientations.add(option.$1);
                        } else {
                          _orientations.remove(option.$1);
                        }
                      });
                      _reload();
                    },
                  ),
                FilterChip(
                  label: const Text('仅动图'),
                  selected: _animatedOnly,
                  onSelected: (selected) {
                    setState(() => _animatedOnly = selected);
                    _reload();
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _path,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _reload(),
              decoration: InputDecoration(
                isDense: true,
                hintText: '文件名 / 路径片段，回车筛选',
                prefixIcon: const Icon(LucideIcons.search, size: 18),
                suffixIcon: _path.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(LucideIcons.x, size: 18),
                        onPressed: () {
                          _path.clear();
                          _reload();
                        },
                      ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static const _orientationOptions = <(String, String)>[
    ('landscape', '横图'),
    ('portrait', '竖图'),
    ('square', '方图'),
    ('wide', '宽幅'),
    ('panorama', '全景'),
  ];

  Widget _body(Map<int, FeedbackType?> marks) {
    if (_items.isEmpty) {
      return _StatusView(
        loading: _loading,
        error: _failure,
        emptyIcon: LucideIcons.scan,
        emptyTitle: '没有符合条件的图片',
        emptyMessage: _include.activeCount > 0 ? '试试放宽筛选条件' : '后端可能还没索引到图片',
        onRetry: _reload,
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      color: AppColors.accent,
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 300,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.35,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                final brief = _items[index];
                return _ImageTile(
                  brief: brief,
                  client: _api.client,
                  // 标记只看共享反馈：任何一处改了这里立刻跟着变。
                  liked: marks[brief.id] == FeedbackType.like,
                  disliked: marks[brief.id] == FeedbackType.dislike,
                  onExpired: () => _refreshThumbRef(brief.id),
                  onTap: () => _openDetail(brief),
                  onLike: () => _toggleLike(brief),
                );
              }, childCount: _items.length),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 36),
              child: _pager(),
            ),
          ),
        ],
      ),
    );
  }

  /// 分页条：上一页 / 页码（可点跳转）/ 下一页（不滚动自动加载，由按钮驱动）。
  Widget _pager() {
    final pages = _total > 0 ? (_total / _pageSize).ceil() : null;
    return Column(
      children: [
        if (_failure != null) ...[
          Text(
            _failure!.message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
        ],
        PagerBar(
          page: _pageIndex + 1,
          pageCount: pages,
          total: _total > 0 ? _total : null,
          pageSize: _pageSize,
          loading: _loading,
          onPrev: _hasPrev ? () => _turnPage(false) : null,
          onNext: _hasNext ? () => _turnPage(true) : null,
          onJump: pages != null && pages > 1 ? _jumpToPage : null,
        ),
        const SizedBox(height: 8),
        Text(
          _hasNext ? '每页 $_pageSize 张，点页码可直达' : '已经是最后一页',
          style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
        ),
      ],
    );
  }
}

class _ImageTile extends StatelessWidget {
  const _ImageTile({
    required this.brief,
    required this.client,
    required this.liked,
    required this.disliked,
    required this.onTap,
    required this.onLike,
    this.onExpired,
  });

  final ImageBrief brief;
  final ApiClient client;
  final bool liked;
  final bool disliked;
  final VoidCallback onTap;
  final VoidCallback onLike;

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
          child: Stack(
            fit: StackFit.expand,
            children: [
              _TileImage(brief: brief, client: client, onExpired: onExpired),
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
              // 尺寸文案和点赞按钮放在同一个 Row 里居中对齐：
              // 之前两者各自 Positioned，文字按 bottom:8 贴底、按钮按自身 48dp
              // 高度贴底，视觉上文字比图标低一截。
              Positioned(
                left: 10,
                right: 4,
                bottom: 4,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Text(
                        '${brief.id} · ${brief.dimensionLabel}'
                        '${brief.isAnimated ? ' · 动图' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          height: 1.2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      onPressed: onLike,
                      tooltip: liked ? '取消喜欢' : '喜欢',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                      iconSize: 18,
                      icon: Icon(
                        disliked
                            ? LucideIcons.thumbsDown
                            : LucideIcons.thumbsUp,
                        size: 18,
                        color: disliked
                            ? AppColors.dislike
                            : liked
                            ? AppColors.like
                            : Colors.white,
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

class _TileImage extends StatelessWidget {
  const _TileImage({required this.brief, required this.client, this.onExpired});

  final ImageBrief brief;
  final ApiClient client;

  /// 签名过期（401）时换新 URL；同一缓存键内重试，图片自动恢复。
  final Future<MediaRef?> Function()? onExpired;

  @override
  Widget build(BuildContext context) {
    // 请求的仍然是 800（中档）缩略图，但**按格子的实际物理像素解码**：
    // 平板格子约 220dp 宽，DPR 2 → 约 440px，而 800 档原尺寸解码是 1.7MB/张，
    // 一页 60 张直接顶满 100MB 图片缓存，滚动时反复淘汰 + 重新解码才会卡。
    // 夹到格子宽度后画面完全一样（本来就要缩到这个尺寸显示），单张内存约 1/3。
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // v1.72：签名 URL 优先（缓存键稳定，URL 轮换不失效缓存）。
        // 解码宽度由 gridThumbImage 内部按 logicalWidth × dpr 量化，这里不重复算。
        return Image(
          image: gridThumbImage(
            ref: MediaUrls.thumbOf(brief, client, size: thumbGridSize),
            client: client,
            logicalWidth: width.isFinite && width > 0 ? width : 0,
            devicePixelRatio: dpr,
            onExpired: onExpired,
          ),
          fit: BoxFit.cover,
          gaplessPlayback: false,
          // 换页后旧帧不保留：先灰底 + 猫咪动效，出帧再换成图。
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) return child;
            return const LoaderCat();
          },
          errorBuilder: (context, error, stack) => const Center(
            child: Icon(
              LucideIcons.imageOff,
              color: AppColors.textTertiary,
              size: 28,
            ),
          ),
        );
      },
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.icon,
    required this.label,
    this.emphasize = false,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final bool emphasize;
  final IconData? trailing;

  @override
  Widget build(BuildContext context) {
    final color = emphasize ? AppColors.accent : AppColors.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: emphasize ? AppColors.accentSoft : AppColors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: color, fontSize: 12)),
          if (trailing != null) ...[
            const SizedBox(width: 2),
            Icon(trailing, size: 15, color: color),
          ],
        ],
      ),
    );
  }
}

/// 加载 / 错误 / 空态统一视图（与其它页保持一致的观感）。
class _StatusView extends StatelessWidget {
  const _StatusView({
    required this.loading,
    required this.error,
    required this.emptyIcon,
    required this.emptyTitle,
    required this.emptyMessage,
    required this.onRetry,
  });

  final bool loading;
  final ApiException? error;
  final IconData emptyIcon;
  final String emptyTitle;
  final String emptyMessage;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final e = error;
    final (icon, title, message) = loading
        ? (LucideIcons.loader, '正在加载…', '首次进入需要一点时间')
        : e == null
        ? (emptyIcon, emptyTitle, emptyMessage)
        : (
            e.isNetworkIssue ? LucideIcons.cloudOff : LucideIcons.alertCircle,
            e.isNetworkIssue ? '服务未连接' : '加载失败（${e.code}）',
            e.message,
          );
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading)
              const CircularProgressIndicator()
            else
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
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(LucideIcons.refreshCw),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}
