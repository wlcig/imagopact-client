import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/gallery_api.dart';
import '../../core/keyboard.dart';
import '../../core/layout.dart';
import '../../core/library_api.dart';
import '../../core/media_refresh.dart';
import '../../core/media_url.dart';
import '../../core/providers.dart';
import '../../core/system_api.dart';
import '../../core/theme.dart';
import '../../models/image_brief.dart';
import '../../models/tag.dart';
import '../../widgets/capsule_toast.dart';
import '../../widgets/drag_through.dart';
import '../../widgets/grid_thumb.dart';
import '../../widgets/pager_bar.dart';
import '../common/text_prompt_dialog.dart';
import '../detail/image_detail_page.dart';
import '../settings/pages/tagging_settings_page.dart';
import '../settings/server_settings.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 标签管理页（前端需求 2 · 标签管理）。
///
/// 查看自动 / 手动标签、重命名 / 合并 / 全局删除、查看某标签下的图片，
/// 以及零样本候选的只读预览（写入仍走图片详情页）。
class TagsPage extends ConsumerStatefulWidget {
  const TagsPage({super.key});

  @override
  ConsumerState<TagsPage> createState() => _TagsPageState();
}

class _TagsPageState extends ConsumerState<TagsPage> {
  // 页面自己持有 API（客户端来自 provider），不引入全局单例。
  late final LibraryApi _api = LibraryApi(ref.read(apiClientProvider));
  final TextEditingController _search = TextEditingController();

  List<TagCount> _tags = const [];
  bool _loading = true;
  bool _creating = false;
  ApiException? _error;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// 拉标签列表。
  ///
  /// [silent] 用于「别处改了标签，切回来时追一下」：不把整页打回 loading、
  /// 失败了也保留旧列表，避免一次后台刷新把用户正在看的东西清空。
  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final tags = await _api.tags();
      if (!mounted) return;
      setState(() {
        _tags = tags;
        _loading = false;
        _error = null;
      });
    } on Object catch (e) {
      if (!mounted) return;
      if (silent && _tags.isNotEmpty) return;
      setState(() {
        // 用 Object 兜住：模型解析抛的是 TypeError，只 catch ApiException 时
        // 它会穿透，_loading 永远停在 true（整页空白且没有重试入口）。
        _error = toApiException(e);
        _loading = false;
      });
    }
  }

  /// 本地按标签名过滤（不发请求）。
  List<TagCount> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _tags;
    return [
      for (final t in _tags)
        if (t.tag.toLowerCase().contains(q)) t,
    ];
  }

  void _toast(String message, {bool error = false}) {
    showCapsuleToast(context, message, error: error);
  }

  /// 统一的写操作：成功 → 提示 + 通知各页刷新；失败 → 提示错误。
  ///
  /// 刷新走 [tagRevisionProvider] 而不是直接 `_load()`：设置页的候选集也 watch
  /// 同一个信号，这样「标签页新建 → 设置页候选集跟着出现」是自动的。
  Future<void> _run(Future<void> Function() action, String success) async {
    try {
      await action();
      if (!mounted) return;
      _toast(success);
      ref.read(tagRevisionProvider.notifier).bump();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('操作失败：${e.message}', error: true);
    }
  }

  // ---------------- 动作 ----------------

  Future<void> _onAction(_TagAction action, TagCount item) async {
    switch (action) {
      case _TagAction.images:
        await _openTagImages(item.tag);
      case _TagAction.rename:
        await _promptRename(item);
      case _TagAction.merge:
        await _promptMerge(item);
      case _TagAction.edit:
        await _editTag(item);
      case _TagAction.delete:
        await _confirmDelete(item);
    }
  }

  Future<void> _openTagImages(String tag) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _TagImagesPage(client: _api.client, tag: tag),
      ),
    );
  }

  /// 重命名 / 合并共用的文本输入弹窗：返回去掉首尾空格的目标标签名。
  ///
  /// 用 [TextPromptDialog] 而不是自己建 controller：`await showDialog(...)`
  /// 之后立刻 `dispose()` 会在关闭动画（约 150–200ms）期间继续重建对话框，
  /// debug 下必现「TextEditingController was used after being disposed」。
  Future<String?> _promptTagName({
    required String title,
    required String description,
    required String hint,
    required String confirmLabel,
    String initial = '',
  }) async {
    final raw = await TextPromptDialog.show(
      context,
      title: title,
      description: description,
      initialText: initial,
      hintText: hint,
      confirmLabel: confirmLabel,
    );
    return raw?.trim();
  }

  Future<void> _promptRename(TagCount item) async {
    final to = await _promptTagName(
      title: '重命名标签',
      description: '把「${item.tag}」改为新的标签名：',
      hint: '新标签名',
      confirmLabel: '保存',
      initial: item.tag,
    );
    if (to == null || to.isEmpty || to == item.tag) return;
    await _run(() => _api.renameTag(item.tag, to), '已重命名为「$to」');
  }

  Future<void> _promptMerge(TagCount item) async {
    final to = await _promptTagName(
      title: '合并标签',
      description:
          '把「${item.tag}」合并到目标标签。'
          '合并后源标签会被删除，图片标签改为目标标签。',
      hint: '目标标签名',
      confirmLabel: '合并',
    );
    if (to == null || to.isEmpty || to == item.tag) return;
    await _run(() => _api.mergeTags([item.tag], to), '已合并到「$to」');
  }

  /// 多源合并：勾选多个标签并入一个目标（后端 `sources` 本来就是列表）。
  ///
  /// 单标签合并走条目菜单里的「合并到…」；这里覆盖「一堆相似说法收拢成一个
  /// 展示名」的场景（黑丝 / 黑色丝袜 / 透视黑袜 → 黑丝），一次请求完成。
  Future<void> _multiMerge() async {
    if (_tags.isEmpty) return;
    final result = await showDialog<_MergeResult>(
      context: context,
      builder: (_) => _MergeTagsDialog(tags: _tags),
    );
    if (result == null || !mounted) return;
    final names = result.sources.length == 1
        ? '「${result.sources.first}」'
        : '${result.sources.length} 个标签';
    await _run(
      () => _api.mergeTags(result.sources, result.target),
      '已把$names合并到「${result.target}」',
    );
  }

  /// 编辑单个标签的全部候选参数（三点菜单「编辑候选…」）。
  ///
  /// min_score / 模板快照都挂在词表行上：先按标签名找到候选行，再用与设置页
  /// 同一个编辑对话框（含阈值试算、继承开关）。不在候选集的纯手动标签没有
  /// 候选参数可编辑。
  Future<void> _editTag(TagCount item) async {
    VocabularyItem? found;
    var globalTemplate = systemTagPromptTemplate;
    var globalMin = 0.1;
    try {
      final vocab = await _api.vocabulary();
      for (final v in vocab) {
        if (v.tag == item.tag) {
          found = v;
          break;
        }
      }
      final settings = await SystemApi(ref.read(apiClientProvider))
          .taggingSettings();
      final t = settings.promptTemplate.trim();
      if (t.isNotEmpty) globalTemplate = t;
      globalMin = settings.minScore;
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('读取打标参数失败：${e.message}', error: true);
      return;
    }
    if (!mounted) return;
    if (found == null) {
      _toast('「${item.tag}」不在打标候选集中，无候选参数可编辑');
      return;
    }
    final vocabItem = found;
    final edited = await showDialog<VocabularyEditResult>(
      context: context,
      builder: (_) => VocabularyEditDialog(
        client: _api.client,
        item: vocabItem,
        globalTemplate: globalTemplate,
        globalMinScore: globalMin,
      ),
    );
    if (edited == null || !mounted) return;
    try {
      // 与设置页同一套提交语义：inherit_* 为 true 时对应值字段不下发（互斥）。
      final tagJob = await _api.updateVocabulary(
        vocabItem.id,
        tag: edited.tag,
        embeddingText: edited.embeddingText,
        promptTemplate: edited.inheritPromptTemplate
            ? null
            : edited.promptTemplate,
        minScore: edited.minScore,
        inheritMinScore: edited.inheritMinScore ? true : null,
        inheritPromptTemplate: edited.inheritPromptTemplate ? true : null,
      );
      if (!mounted) return;
      _toast(
        tagJob.isNotEmpty
            ? '已保存「${edited.tag}」，后台正在重算该标签'
            : '已保存「${edited.tag}」',
      );
      ref.read(tagRevisionProvider.notifier).bump();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('保存失败：${e.message}', error: true);
    }
  }

  Future<void> _confirmDelete(TagCount item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('全局删除标签'),
        content: Text('确定删除「${item.tag}」吗？\n会从所有图片上移除该标签，且无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() => _api.deleteTag(item.tag), '已删除标签「${item.tag}」');
  }

  /// 新建标签：往标签候选集里加一条。
  ///
  /// 模板两级生效：留空 = 后端取当时全局模板写入本行快照（v1.74.1，此后改
  /// 全局不影响该标签）；填了只对这个标签生效，且必须含 `{label}`。
  /// 编码文本（v1.66）留空 = 直接用标签名参与比对。
  Future<void> _createTag() async {
    // 先取当前全局模板，把它**预填**进对话框：用户能直接看见默认长什么样、
    // 也能就地改。取不到（离线 / 老后端）就退回系统内置默认值，不阻塞新建。
    var globalTemplate = systemTagPromptTemplate;
    try {
      final settings = await SystemApi(ref.read(apiClientProvider))
          .taggingSettings();
      final current = settings.promptTemplate.trim();
      if (current.isNotEmpty) globalTemplate = current;
    } on ApiException {
      // 忽略：拿不到全局模板时用系统默认。
    }
    if (!mounted) return;

    final result = await showDialog<_NewTag>(
      context: context,
      builder: (_) => _NewTagDialog(globalTemplate: globalTemplate),
    );
    if (result == null || !mounted) return;
    setState(() => _creating = true);
    try {
      final created = await _api.addVocabulary(
        result.tag,
        promptTemplate: result.promptTemplate,
        embeddingText: result.embeddingText,
      );
      if (!mounted) return;
      setState(() => _creating = false);
      _toast(created.summary(result.tag));
      ref.read(tagRevisionProvider.notifier).bump();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _creating = false);
      _toast('新建失败：${e.message}', error: true);
    }
  }

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    // 别处（设置页的候选集）改了标签就静默追一下：本页在 IndexedStack 里
    // 一直活着，既不重建也不会重新 initState，只能靠信号触发重拉。
    ref.listen<int>(
      tagRevisionProvider,
      (previous, next) => unawaited(_load(silent: true)),
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('标签管理'),
        actions: [
          IconButton(
            onPressed: _tags.isEmpty ? null : _multiMerge,
            icon: const Icon(LucideIcons.merge),
            tooltip: '多选合并',
          ),
          IconButton(
            onPressed: _load,
            icon: const Icon(LucideIcons.refreshCw),
            tooltip: '刷新',
          ),
          // 候选标签 / 提示模板 / 打标参数在设置里，这里给个直达入口。
          IconButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const TaggingSettingsPage(),
              ),
            ),
            icon: const Icon(LucideIcons.settings),
            tooltip: '打标与候选集设置',
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null && _tags.isEmpty) {
      return _StatusView(
        icon: error.isNetworkIssue
            ? LucideIcons.cloudOff
            : LucideIcons.alertCircle,
        title: error.isNetworkIssue ? '服务未连接' : '加载失败（${error.code}）',
        message: error.message,
        onRetry: _load,
      );
    }
    return Column(
      children: [
        _header(),
        Expanded(child: _buildList()),
      ],
    );
  }

  /// 顶部信息条：标签总数 + 本地搜索 +「新建标签」入口。
  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
      child: Row(
        children: [
          _Chip(icon: LucideIcons.tag, label: '共 ${_tags.length} 个标签'),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: '搜索标签名',
                prefixIcon: const Icon(LucideIcons.search, size: 18),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        onPressed: _clearQuery,
                        icon: const Icon(LucideIcons.x, size: 16),
                        tooltip: '清除',
                      ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.tonalIcon(
            onPressed: _creating ? null : _createTag,
            icon: _creating
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.plus, size: 18),
            label: const Text('新建标签'),
          ),
        ],
      ),
    );
  }

  void _clearQuery() {
    _search.clear();
    setState(() => _query = '');
  }

  Widget _buildList() {
    if (_tags.isEmpty) {
      return const _StatusView(
        icon: LucideIcons.tag,
        title: '还没有标签',
        message: '扫描并完成打标后，自动标签会出现在这里。',
      );
    }
    final items = _filtered;
    if (items.isEmpty) {
      return const _StatusView(
        icon: LucideIcons.searchX,
        title: '没有匹配的标签',
        message: '换一个关键词试试。',
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // 限宽折进 padding：滚动视图铺满整宽，两侧空白也能划动。
        final inset = centeredInset(constraints.maxWidth, 960);
        return ListView.builder(
          padding: EdgeInsets.fromLTRB(20 + inset, 4, 20 + inset, 28),
          itemCount: items.length,
          itemBuilder: (context, index) => _tagTile(items[index]),
        );
      },
    );
  }

  Widget _tagTile(TagCount item) {
    final manual = item.isManual;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _openTagImages(item.tag),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 6, 10),
            child: Row(
              children: [
                const Icon(
                  LucideIcons.hash,
                  size: 18,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.tag,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Text(
                            '共 ${item.count} 张',
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(width: 10),
                          _SourceTag(
                            label: manual ? '手动' : '自动',
                            color: manual ? AppColors.accent : AppColors.pink,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<_TagAction>(
                  tooltip: '标签操作',
                  onSelected: (action) => _onAction(action, item),
                  itemBuilder: (context) => [
                    _menuEntry(
                      LucideIcons.library,
                      '查看该标签的图片',
                      _TagAction.images,
                    ),
                    _menuEntry(LucideIcons.pencil, '重命名', _TagAction.rename),
                    _menuEntry(LucideIcons.merge, '合并到…', _TagAction.merge),
                    _menuEntry(
                      LucideIcons.settings2,
                      '编辑候选…',
                      _TagAction.edit,
                    ),
                    _menuEntry(
                      LucideIcons.trash2,
                      '全局删除',
                      _TagAction.delete,
                      danger: true,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  PopupMenuItem<_TagAction> _menuEntry(
    IconData icon,
    String label,
    _TagAction value, {
    bool danger = false,
  }) {
    final color = danger ? AppColors.danger : AppColors.textPrimary;
    return PopupMenuItem<_TagAction>(
      value: value,
      child: Row(
        children: [
          Icon(
            icon,
            size: 18,
            color: danger ? AppColors.danger : AppColors.textSecondary,
          ),
          const SizedBox(width: 10),
          Text(label, style: TextStyle(color: color, fontSize: 13.5)),
        ],
      ),
    );
  }
}

/// 标签项的操作项。
enum _TagAction { images, rename, merge, edit, delete }

/// 某个标签下的图片网格：`tagImages` 取 id → `batchBriefs` → 点开详情。
class _TagImagesPage extends StatefulWidget {
  const _TagImagesPage({required this.client, required this.tag});

  final ApiClient client;
  final String tag;

  @override
  State<_TagImagesPage> createState() => _TagImagesPageState();
}

class _TagImagesPageState extends State<_TagImagesPage> {
  /// 每页张数：跟后端默认窗口一致（后端上限 500，60 在平板上约两屏）。
  static const int _pageSize = 60;

  late final LibraryApi _library = LibraryApi(widget.client);
  late final GalleryApi _gallery = GalleryApi(widget.client);

  /// 图片网格的控制器：底部分页条要把落在自己身上的垂直拖拽转发给它。
  final ScrollController _scroll = ScrollController();

  List<ImageBrief> _items = const [];
  int _page = 1;
  int _total = 0;
  int _totalPages = 0;
  bool _loading = true;
  ApiException? _error;

  bool get _hasPrev => _page > 1;
  bool get _hasNext => _page < _totalPages;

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

  /// 按页码取数：只取这一页的 id，再批量换 brief。
  Future<void> _load({int? page}) async {
    final target = page ?? _page;
    if (target < 1) return;
    // 真正换了页才回顶；同页静默刷新（标签变动信号）不该把视口拽走。
    final paged = target != _page;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final resp = await _library.tagImages(
        widget.tag,
        limit: _pageSize,
        page: target,
      );
      final briefs = await _gallery.batchBriefs(resp.ids);
      if (!mounted) return;
      setState(() {
        _items = briefs;
        _page = resp.page > 0 ? resp.page : target;
        _total = resp.total;
        _totalPages = resp.totalPages;
        _loading = false;
      });
      if (paged && _scroll.hasClients) _scroll.jumpTo(0);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e);
        _loading = false;
      });
    }
  }

  /// 页码直达。
  Future<void> _jumpToPage(int target) => _load(page: target);

  Future<void> _openDetail(ImageBrief brief) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImageDetailPage(imageId: brief.id),
      ),
    );
  }

  /// 签名过期（401）时按 id 换新签名 URL，同一缓存键内重试。
  Future<MediaRef?> _refreshThumbRef(int imageId) => refreshSignedThumb(
    client: widget.client,
    api: _gallery,
    imageId: imageId,
    size: 800,
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('标签 ${widget.tag}'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(LucideIcons.refreshCw),
            tooltip: '刷新',
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    final error = _error;
    if (error != null && _items.isEmpty) {
      return _StatusView(
        icon: error.isNetworkIssue
            ? LucideIcons.cloudOff
            : LucideIcons.alertCircle,
        title: error.isNetworkIssue ? '服务未连接' : '加载失败（${error.code}）',
        message: error.message,
        onRetry: _load,
      );
    }
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_items.isEmpty) {
      return _StatusView(
        icon: LucideIcons.imageOff,
        title: _total == 0 ? '该标签下暂无图片' : '这一页是空的',
        message: _total == 0 ? '图片被删除或标签被移除后，这里会自动更新。' : '共 $_total 张，回上一页看看。',
        onRetry: _hasPrev ? () => _load(page: _page - 1) : null,
      );
    }
    return Column(
      children: [
        Expanded(
          child: GridView.builder(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 300,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.35,
            ),
            itemCount: _items.length,
            itemBuilder: (context, index) {
              final brief = _items[index];
              return _PhotoTile(
                brief: brief,
                client: widget.client,
                onExpired: () => _refreshThumbRef(brief.id),
                onTap: () => _openDetail(brief),
              );
            },
          ),
        ),
        // 分页条贴底占满整宽，手指落在上面上下划时也要能带动网格。
        ScrollDragThrough(controller: _scroll, child: _pager()),
      ],
    );
  }

  /// 分页条：页码分页，total_pages 判断有没有下一页；页码可点直达。
  Widget _pager() {
    final from = (_page - 1) * _pageSize + 1;
    final to = (_page - 1) * _pageSize + _items.length;
    final pages = _totalPages > 0 ? _totalPages : null;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.outline)),
      ),
      child: Column(
        children: [
          PagerBar(
            page: _page,
            pageCount: pages,
            total: _total > 0 ? _total : null,
            pageSize: _pageSize,
            loading: _loading,
            onPrev: _hasPrev ? () => _load(page: _page - 1) : null,
            onNext: _hasNext ? () => _load(page: _page + 1) : null,
            onJump: pages != null && pages > 1 ? _jumpToPage : null,
          ),
          if (_total > 0) ...[
            const SizedBox(height: 6),
            Text(
              '$from–$to / 共 $_total 张',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textTertiary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 网格缩略图：底部黑色渐层承载「#id · 尺寸」。
class _PhotoTile extends StatelessWidget {
  const _PhotoTile({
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
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Material(
        color: AppColors.surface,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              GridThumb(
                ref: MediaUrls.thumbOf(brief, client, size: 800),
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
                right: 12,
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
      ),
    );
  }
}

/// 小胶囊信息条（总数等）。
class _Chip extends StatelessWidget {
  const _Chip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: AppColors.textSecondary),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}

/// 来源标记：手动 = accent，自动 = pink。
class _SourceTag extends StatelessWidget {
  const _SourceTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(color: AppColors.textPrimary, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

/// 空态 / 错误态统一视图。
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

/// 多源合并对话框的返回值。
class _MergeResult {
  const _MergeResult({required this.sources, required this.target});

  /// 被合并的标签名（合并后删除，图片标签并入目标）。
  final List<String> sources;

  /// 目标标签名（不存在时后端自动创建候选）。
  final String target;
}

/// 多选合并：勾选若干标签 + 填目标名，一次请求合并。
///
/// 列表复用整页数据（含张数），带本地搜索；目标名可以填已有标签，
/// 也可以填新名字（后端自动建候选）。
class _MergeTagsDialog extends StatefulWidget {
  const _MergeTagsDialog({required this.tags});

  final List<TagCount> tags;

  @override
  State<_MergeTagsDialog> createState() => _MergeTagsDialogState();
}

class _MergeTagsDialogState extends State<_MergeTagsDialog> {
  final TextEditingController _search = TextEditingController();
  final TextEditingController _target = TextEditingController();

  final Set<String> _selected = {};
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    _target.dispose();
    super.dispose();
  }

  List<TagCount> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.tags;
    return [
      for (final t in widget.tags)
        if (t.tag.toLowerCase().contains(q)) t,
    ];
  }

  bool get _targetValid {
    final target = _target.text.trim();
    return target.isNotEmpty && !_selected.contains(target);
  }

  bool get _canSubmit => _selected.isNotEmpty && _targetValid;

  void _submit() {
    if (!_canSubmit) return;
    Navigator.of(context).pop(
      _MergeResult(
        sources: _selected.toList()..sort(),
        target: _target.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    return AlertDialog(
      title: const Text('多选合并标签'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '勾选要合并的标签（可多选），填入目标标签名；合并后源标签被删除，'
              '图片标签改为目标标签。',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: '搜索标签名',
                prefixIcon: const Icon(LucideIcons.search, size: 18),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                        icon: const Icon(LucideIcons.x, size: 16),
                        tooltip: '清除',
                      ),
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: items.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(
                          '没有匹配的标签',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.textTertiary,
                          ),
                        ),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final checked = _selected.contains(item.tag);
                        return CheckboxListTile(
                          dense: true,
                          value: checked,
                          controlAffinity: ListTileControlAffinity.leading,
                          onChanged: (value) => setState(() {
                            if (value == true) {
                              _selected.add(item.tag);
                            } else {
                              _selected.remove(item.tag);
                            }
                          }),
                          title: Text(
                            item.tag,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5),
                          ),
                          subtitle: Text(
                            '${item.count} 张',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppColors.textTertiary,
                            ),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: 12),
            TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _target,
              autofocus: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: '目标标签名',
                hintText: '合并到哪个标签',
                helperText: _selected.isEmpty
                    ? '先在上方勾选至少一个源标签'
                    : '已选 ${_selected.length} 个源标签；目标名不能与源标签相同',
                errorText:
                    _target.text.trim().isNotEmpty &&
                        _selected.contains(_target.text.trim())
                    ? '目标名与已选源标签重复'
                    : null,
                prefixIcon: const Icon(LucideIcons.merge, size: 18),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _canSubmit ? _submit : null,
          child: Text(
            _selected.isEmpty ? '合并' : '合并 ${_selected.length} 个标签',
          ),
        ),
      ],
    );
  }
}

/// 新建标签对话框的返回值。
class _NewTag {
  const _NewTag({
    required this.tag,
    required this.promptTemplate,
    this.embeddingText = '',
  });

  final String tag;
  final String promptTemplate;

  /// 参与打标比对的文本；空 = 与 [tag] 相同。
  final String embeddingText;
}

/// 新建标签：标签名 +（可选）编码文本 / 自定义提示模板。
///
/// 标签名是图片上显示的**展示名**；编码文本才是填进 `{label}` 跟图片比对的文字。
/// 想让多种说法命中同一个展示名时才需要填它（如展示名「黑丝」→ 编码「黑色的丝袜」）。
///
/// 提示模板**预填当前全局模板**：看得见默认长什么样，也能就地改。
/// 提交时如果没改过（等于 [globalTemplate]）仍然送空串 —— v1.74.1 起后端
/// 取当前全局值写入本行快照（此后改全局模板不会影响这一行）。
class _NewTagDialog extends StatefulWidget {
  const _NewTagDialog({required this.globalTemplate});

  final String globalTemplate;

  @override
  State<_NewTagDialog> createState() => _NewTagDialogState();
}

class _NewTagDialogState extends State<_NewTagDialog> {
  final TextEditingController _tag = TextEditingController();
  final TextEditingController _encoding = TextEditingController();
  late final TextEditingController _template = TextEditingController(
    text: widget.globalTemplate,
  );
  bool _advanced = false;
  String? _error;

  @override
  void dispose() {
    _tag.dispose();
    _encoding.dispose();
    _template.dispose();
    super.dispose();
  }

  void _submit() {
    final tag = _tag.text.trim();
    if (tag.isEmpty) {
      setState(() => _error = '标签名不能为空');
      return;
    }
    final typed = _template.text.trim();
    // 没动过就送空串（v1.74.1：后端取当前全局模板写入本行快照）。
    final template = typed == widget.globalTemplate.trim() ? '' : typed;
    if (template.isNotEmpty && !template.contains('{label}')) {
      setState(() => _error = '自定义模板必须含 {label} 占位符');
      return;
    }
    Navigator.of(context).pop(
      _NewTag(
        tag: tag,
        promptTemplate: template,
        embeddingText: _encoding.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建标签'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '新标签会加入候选集，并按当前打标参数直接绑定到全库合格图片'
                '（毫秒到秒级，不再排队全量重打）。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                onTapOutside: dismissKeyboardOnTapOutside,
                controller: _tag,
                autofocus: true,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  labelText: '标签名',
                  hintText: '例如：赛博朋克',
                  prefixIcon: Icon(LucideIcons.tag, size: 18),
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 12),
              if (!_advanced)
                TextButton.icon(
                  onPressed: () => setState(() => _advanced = true),
                  icon: const Icon(LucideIcons.chevronDown, size: 16),
                  label: const Text('编码文本 / 提示模板（可选）'),
                )
              else ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => setState(() => _advanced = false),
                    icon: const Icon(LucideIcons.chevronUp, size: 16),
                    label: const Text('收起编码文本 / 提示模板'),
                  ),
                ),
                const SizedBox(height: 4),
                TextField(
                  onTapOutside: dismissKeyboardOnTapOutside,
                  controller: _encoding,
                  decoration: const InputDecoration(
                    labelText: '编码文本',
                    hintText: '例如 黑色的丝袜',
                    helperText: '打标时拿去跟图片比对的文字；留空 = 与标签名相同',
                    helperMaxLines: 2,
                    prefixIcon: Icon(LucideIcons.scanText, size: 18),
                  ),
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  onTapOutside: dismissKeyboardOnTapOutside,
                  controller: _template,
                  minLines: 1,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '提示模板',
                    hintText: systemTagPromptTemplate,
                    helperText: '已填入当前全局模板；v1.74.1 起提交后即为本标签的快照，之后改全局模板不再影响它',
                    helperMaxLines: 2,
                    prefixIcon: Icon(LucideIcons.terminal, size: 18),
                  ),
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.danger,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('新建')),
      ],
    );
  }
}
