import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/api_client.dart';
import '../../core/file_paths.dart';
import '../../core/gallery_api.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/thumb_size.dart';
import '../../widgets/capsule_toast.dart';
import '../../widgets/id_thumb.dart';
import '../../widgets/pager_bar.dart';
import '../detail/image_detail_page.dart';

/// 目录下的图片网格：`GET /api/search/folder`（后端 v1.74.18 新增）。
///
/// 这是文件夹搜索的第二步：`mode=folders` 只回目录，点进来才取该目录的
/// 图片 id。统计口径与目录卡片上的「N 张」一致（默认含子目录）。
class FolderImagesPage extends ConsumerStatefulWidget {
  const FolderImagesPage({super.key, required this.path, this.title});

  /// 目录绝对路径（直接来自 `folders[].path`）。
  final String path;

  /// 标题；不传则取路径末段。
  final String? title;

  @override
  ConsumerState<FolderImagesPage> createState() => _FolderImagesPageState();
}

class _FolderImagesPageState extends ConsumerState<FolderImagesPage> {
  static const _pageSize = 60;

  late final ApiClient _client = ref.read(apiClientProvider);
  late final GalleryApi _api = GalleryApi(_client);
  final ScrollController _scroll = ScrollController();

  final List<int> _ids = [];

  /// 每页起始游标栈：`_cursors[0]` 恒为 null（第一页）。
  final List<String?> _cursors = <String?>[null];
  int _pageIndex = 0;
  String? _nextCursor;
  int _total = 0;
  bool _recursive = true;
  bool _loading = false;
  ApiException? _failure;

  /// 请求序号：只由最后一次发起的请求负责落地结果。
  int _requestSeq = 0;

  bool get _hasPrev => _pageIndex > 0;
  bool get _hasNext => _nextCursor != null;

  /// 标题：优先用调用方给的目录名，否则取路径末段（兼容 `/` 与 `\`）。
  String get _title {
    final given = widget.title?.trim();
    if (given != null && given.isNotEmpty) return given;
    final base = fileNameOf(widget.path);
    return base.isEmpty ? widget.path : base;
  }

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool reset = false, bool? recursive}) async {
    // 只有「继续翻页」需要等当前请求；reset（下拉刷新 / 切筛选）必须能打断。
    if (!reset && _loading) return;
    final requestId = ++_requestSeq;
    // 档位的旧值：请求失败时回滚图标，避免「图标说仅本级、列表却是含子目录」。
    final previousRecursive = _recursive;
    final wantRecursive = recursive ?? _recursive;
    setState(() {
      _loading = true;
      _failure = null;
      // 乐观更新图标，响应回来后再以服务端回显为准。
      _recursive = wantRecursive;
      if (reset) {
        // 这里**故意不清空 _ids / _total**：清空会让整块网格消失、再重新长出来，
        // 切「含子目录」这种数据根本没变的操作也会闪一下。旧内容留到新结果
        // 落地时被一次性替换，视觉上就是原地换图。
        _cursors
          ..clear()
          ..add(null);
        _pageIndex = 0;
        _nextCursor = null;
      }
    });
    final cursor = _cursors[_pageIndex];
    try {
      final page = await _api.folderImages(
        path: widget.path,
        recursive: wantRecursive,
        limit: _pageSize,
        cursor: cursor,
        // 跳页落到没有缓存游标的位置时按页码问后端（与 cursor 互斥）。
        page: cursor == null && _pageIndex > 0 ? _pageIndex + 1 : null,
      );
      // 被更新的请求取代：整条响应丢弃，避免旧结果盖在新条件上。
      if (!mounted || requestId != _requestSeq) return;
      // 内容是否原样返回（目录没有子目录时两档结果完全一致）。
      final sameIds = _sameIds(_ids, page.ids);
      setState(() {
        _total = page.total;
        _recursive = page.recursive;
        _nextCursor = page.cursor;
        _ids
          ..clear()
          ..addAll(page.ids);
        _loading = false;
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
      // 内容没变就不跳顶：用户可能正停在中段，切档位只是确认「没有下级」，
      // 把他甩回第一张纯属干扰。
      if (!sameIds && _scroll.hasClients) _scroll.jumpTo(0);
    } on Object catch (e) {
      if (!mounted || requestId != _requestSeq) return;
      final failure = toApiException(e);
      if (_ids.isEmpty) {
        setState(() {
          _loading = false;
          _failure = failure;
        });
      } else {
        // 已有内容时不清屏：保留上一档的结果 + 一条提示，比整页变错误页温和。
        setState(() {
          _loading = false;
          _recursive = previousRecursive;
        });
        showCapsuleToast(
          context,
          '切换失败：${failure.message}',
          severity: CapsuleSeverity.error,
        );
      }
    }
  }

  /// 两份 id 列表是否完全相同（逐位比较，长度不同直接 false）。
  static bool _sameIds(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _goPrev() {
    if (!_hasPrev || _loading) return;
    setState(() => _pageIndex--);
    _load();
  }

  void _goNext() {
    if (!_hasNext || _loading) return;
    setState(() => _pageIndex++);
    _load();
  }

  Future<void> _goJump(int page) async {
    if (_loading) return;
    final target = page - 1;
    if (target < 0 || target == _pageIndex) return;
    // 目标页没有缓存游标 → 由 page 参数直达（后端支持页码跳页）。
    while (_cursors.length <= target) {
      _cursors.add(null);
    }
    setState(() => _pageIndex = target);
    await _load();
  }

  void _toggleRecursive() {
    final next = !_recursive;
    // 这个开关只换图标和颜色，状态语义不自解释：单击立即给一条文字反馈，
    // 否则用户点完只看到图标细微变化，会以为按钮没生效（tooltip 需长按才出）。
    showCapsuleToast(
      context,
      next ? '含子目录 · 连同下级一起显示' : '仅本级 · 不含子目录',
      severity: CapsuleSeverity.info,
      icon: next ? LucideIcons.folders : LucideIcons.folder,
    );
    // 目标档位交给 _load：图标在那里乐观更新、失败时还能回滚。
    _load(reset: true, recursive: next);
  }

  void _openDetail(int imageId) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImageDetailPage(imageId: imageId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_title),
            Text(
              widget.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w400,
                color: AppColors.textTertiary,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _recursive
                ? '当前含子目录 · 点击改为仅本级'
                : '当前仅本级 · 点击改为含子目录',
            // 不禁用：切换期间图标变灰本身就是一次视觉跳变；重复请求由
            // _requestSeq 丢弃旧的，连点不会错位。
            onPressed: _toggleRecursive,
            icon: Icon(
              _recursive ? LucideIcons.folders : LucideIcons.folder,
              color: _recursive ? AppColors.accent : null,
            ),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: () => _load(reset: true),
            icon: const Icon(LucideIcons.refreshCw),
          ),
        ],
        // 已有内容时的加载指示：2px 细线，不挤掉网格也不制造空白。
        bottom: _loading && _ids.isNotEmpty
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: AppColors.accent,
                  backgroundColor: Colors.transparent,
                ),
              )
            : null,
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_ids.isEmpty) {
      if (_loading) {
        return const Center(child: CircularProgressIndicator());
      }
      if (_failure != null) {
        return _statusView(
          icon: LucideIcons.circleAlert,
          title: '加载失败',
          message: _failure!.message,
          action: TextButton(
            onPressed: () => _load(reset: true),
            child: const Text('重试'),
          ),
        );
      }
      return _statusView(
        icon: LucideIcons.folderX,
        title: '这个目录下没有图片',
        message: _recursive ? '试试只看本级目录' : '该目录为空或索引尚未完成',
        action: TextButton(
          onPressed: _toggleRecursive,
          child: Text(_recursive ? '只看本级' : '包含子目录'),
        ),
      );
    }
    final pageCount = _total > 0 ? (_total / _pageSize).ceil() : null;
    // 横屏 4 列、竖屏 3 列：竖屏逻辑宽只有 600 左右，4 列会把 132 宽的格子
    // 再压到 110，缩略图细节看不出来；3 列给它留出 176，视觉密度更均衡。
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      color: AppColors.accent,
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            sliver: SliverGrid(
              // 固定列数：平板竖屏按 maxCrossAxisExtent=300 只能排 2 列，缩略图
              // 大得离谱；固定后竖向 3 列、横向 4 列，两种握持方向都够密。
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: landscape ? 4 : 3,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.35,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                final id = _ids[index];
                return InkWell(
                  onTap: () => _openDetail(id),
                  borderRadius: BorderRadius.circular(12),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: IdThumb(
                      imageId: id,
                      client: _client,
                      size: thumbGridSize,
                      errorBuilder: (context, error, stack) => Container(
                        color: AppColors.accentSoft,
                        child: const Icon(
                          LucideIcons.imageOff,
                          size: 22,
                          color: AppColors.accent,
                        ),
                      ),
                    ),
                  ),
                );
              }, childCount: _ids.length),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              child: PagerBar(
                page: _pageIndex + 1,
                pageCount: pageCount,
                total: _total,
                pageSize: _pageSize,
                loading: _loading,
                onPrev: _hasPrev ? _goPrev : null,
                onNext: _hasNext ? _goNext : null,
                onJump: _goJump,
                jumpHint: '页码',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusView({
    required IconData icon,
    required String title,
    required String message,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: AppColors.textTertiary),
            const SizedBox(height: 14),
            Text(
              title,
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
              ),
            ),
            if (action != null) ...[const SizedBox(height: 10), action],
          ],
        ),
      ),
    );
  }
}
