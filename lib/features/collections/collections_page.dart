import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/keyboard.dart';
import '../../core/library_api.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/thumb_size.dart';
import '../../models/collection.dart';
import '../../models/filter_condition.dart';
import '../../widgets/capsule_toast.dart';
import '../../widgets/id_thumb.dart';
import '../common/text_prompt_dialog.dart';
import 'collection_detail_page.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 智能图集可选方向（后端 `orientation` 枚举）。
const Map<String, String> _orientationLabels = {
  'landscape': '横图',
  'portrait': '竖图',
  'square': '方图',
  'wide': '宽幅',
  'panorama': '全景',
};

/// 图集列表（前端需求 2 · 组织）：新建（手动 / 智能）、搜索、分组、归档、
/// 置顶、播放参数、删除。点进列表项打开详情。
class CollectionsPage extends ConsumerStatefulWidget {
  const CollectionsPage({super.key});

  @override
  ConsumerState<CollectionsPage> createState() => _CollectionsPageState();
}

class _CollectionsPageState extends ConsumerState<CollectionsPage> {
  late final LibraryApi _api = LibraryApi(ref.read(apiClientProvider));

  final TextEditingController _search = TextEditingController();

  /// 封面兜底：`cover_image_id` 为空时取第一张成员图。
  /// value 为 null 表示「已尝试过但图集没有成员」。
  final Map<int, int?> _covers = {};
  final Set<int> _resolving = {};

  List<CollectionBrief> _items = const [];
  bool _loading = true;
  ApiException? _error;

  bool _includeArchived = false;
  String? _group;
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

  // ---------------- 数据 ----------------

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _api.collections(
        archived: _includeArchived ? null : false,
        limit: 200,
      );
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
        // 选中的分组被清掉后要回落到「全部分组」，否则 Dropdown 会断言失败。
        if (_group != null && !items.any((c) => c.groupName == _group)) {
          _group = null;
        }
      });
      // 封面补齐放到后台做：不阻塞列表首帧，也不会一次打几十个请求。
      unawaited(_resolveCovers(items));
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = toApiException(e);
      });
    }
  }

  /// 给没有封面的图集补一张封面。
  ///
  /// 后端没有批量接口，只能逐个问 `/collections/{id}/images?limit=1`（N+1）。
  /// 原来是 for 循环全发出去：几十个图集同时打，每个响应回来还各自
  /// `setState` 一次（整页 SliverGrid 重建几十遍）。这里限并发 3、
  /// 攒完一批再统一通知一次。
  Future<void> _resolveCovers(List<CollectionBrief> items) async {
    final pending = [
      for (final item in items)
        if (item.coverImageId == null &&
            !_covers.containsKey(item.id) &&
            !_resolving.contains(item.id))
          item,
    ];
    if (pending.isEmpty) return;
    _resolving.addAll(pending.map((item) => item.id));

    final queue = List<CollectionBrief>.of(pending);
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final item = queue.removeAt(0);
        int? cover;
        try {
          final page = await _api.collectionImages(item.id, limit: 1);
          cover = page.ids.isEmpty ? null : page.ids.first;
        } on Object {
          // 拿不到封面就当没有：列表照常显示占位，不打断其它图集。
          cover = null;
        }
        // 记成 null 也是「已解析」，避免下次刷新重复问。
        _covers[item.id] = cover;
        _resolving.remove(item.id);
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    if (!mounted) return;
    setState(() {});
  }

  List<String> get _groups {
    final groups = <String>{
      for (final item in _items)
        if (item.groupName != null && item.groupName!.isNotEmpty)
          item.groupName!,
    };
    return groups.toList()..sort();
  }

  List<CollectionBrief> get _visible {
    final query = _query.trim().toLowerCase();
    return [
      for (final item in _items)
        if ((_includeArchived || !item.archived) &&
            (_group == null || item.groupName == _group) &&
            (query.isEmpty || item.name.toLowerCase().contains(query)))
          item,
    ];
  }

  // ---------------- 操作 ----------------

  void _snack(String message, {bool error = false}) {
    showCapsuleToast(context, message, error: error);
  }

  String _errorText(ApiException e) => e.isNetworkIssue ? '服务未连接' : e.message;

  Future<void> _patch(
    int id, {
    String? name,
    bool? pinned,
    bool? archived,
    String? group,
    bool clearGroup = false,
    String? playMode,
    int? playInterval,
  }) async {
    try {
      await _api.patchCollection(
        id,
        name: name,
        pinned: pinned,
        archived: archived,
        group: group,
        clearGroup: clearGroup,
        playMode: playMode,
        playInterval: playInterval,
      );
      if (!mounted) return;
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    }
  }

  Future<void> _openDetail(CollectionBrief item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CollectionDetailPage(collectionId: item.id),
      ),
    );
    if (!mounted) return;
    await _load();
  }

  Future<void> _onAction(CollectionBrief item, _CollectionAction action) async {
    switch (action) {
      case _CollectionAction.rename:
        await _rename(item);
      case _CollectionAction.pin:
        await _patch(item.id, pinned: !item.pinned);
      case _CollectionAction.archive:
        await _patch(item.id, archived: !item.archived);
      case _CollectionAction.play:
        await _editPlay(item);
      case _CollectionAction.delete:
        await _confirmDelete(item);
    }
  }

  Future<void> _rename(CollectionBrief item) async {
    final name = await TextPromptDialog.show(
      context,
      title: '重命名图集',
      labelText: '名称',
      initialText: item.name,
    );
    if (!mounted) return;
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == item.name) return;
    await _patch(item.id, name: trimmed);
  }

  Future<void> _editPlay(CollectionBrief item) async {
    final choice = await showDialog<_PlayChoice>(
      context: context,
      builder: (context) => const _PlayDialog(),
    );
    if (!mounted || choice == null) return;
    await _patch(item.id, playMode: choice.mode, playInterval: choice.interval);
  }

  Future<void> _confirmDelete(CollectionBrief item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除图集'),
        content: Text('确定删除「${item.name}」吗？\n图集内的图片不会被删除，只是不再归入这个图集。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    try {
      await _api.deleteCollection(item.id);
      if (!mounted) return;
      _snack('已删除「${item.name}」');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    }
  }

  Future<void> _openCreate({String type = 'manual'}) async {
    final request = await showDialog<_NewCollectionRequest>(
      context: context,
      builder: (context) => _NewCollectionDialog(initialType: type),
    );
    if (!mounted || request == null) return;
    try {
      await _api.createCollection(
        name: request.name,
        type: request.type,
        smartFilter: request.filter,
      );
      if (!mounted) return;
      _snack('已创建「${request.name}」');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e), error: true);
    }
  }

  // ---------------- 构建 ----------------

  static const double _pad = 20;

  bool get _filtered =>
      _query.trim().isNotEmpty || _group != null || _includeArchived;

  void _clearFilters() {
    _search.clear();
    setState(() {
      _query = '';
      _group = null;
      _includeArchived = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('图集'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(LucideIcons.refreshCw),
            tooltip: '刷新',
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 16),
            child: FilledButton.tonalIcon(
              onPressed: () => _openCreate(),
              icon: const Icon(LucideIcons.plus, size: 18),
              label: const Text('新建图集'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 42),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ],
      ),
      body: _body(),
    );
  }

  /// M3 outlined card：零阴影，靠描边与圆角分层（与搜索页、设置页一致）。
  Widget _card({
    required Widget child,
    double radius = 22,
    Color? color,
    Color? border,
  }) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: color ?? AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: border ?? AppColors.outline),
      ),
      child: child,
    );
  }

  /// 顶部概览：三张小卡，窄屏自动退化成竖排数字，不挤图标。
  Widget _overview() {
    final total = _items.length;
    final smart = _items.where((item) => item.isSmart).length;
    final pinned = _items.where((item) => item.pinned).length;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 480;
        Widget tile(
          IconData icon,
          String label,
          int value, {
          bool accent = false,
          String? tooltip,
        }) => Tooltip(
          message: tooltip ?? label,
          waitDuration: const Duration(milliseconds: 500),
          child: _StatTile(
            icon: icon,
            label: label,
            value: value,
            accent: accent,
            compact: compact,
          ),
        );
        return Row(
          children: [
            Expanded(
              child: tile(LucideIcons.layers, '图集', total, accent: true),
            ),
            const SizedBox(width: 10),
            // TODO(智能图集扩展)：这里只统计了「智能图集数量」， creation 入口也
            // 只有方向/关键词等裸条件；后期要扩成条件模板（收藏相似度、时间范围、
            // 标签组合等可保存/复用的规则），当前实现太简陋，需求记录见
            // docs/前端需求文档.md「图集」一节。
            Expanded(
              child: tile(
                LucideIcons.sparkles,
                '智能',
                smart,
                tooltip: '智能图集数量：按条件自动收图的图集（后期扩展条件模板）',
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: tile(LucideIcons.pin, '置顶', pinned)),
          ],
        );
      },
    );
  }

  /// 筛选卡：搜索框去边框贴卡里，下面一行是分组 / 归档 / 清除。
  Widget _filterCard() {
    final groups = _groups;
    return _card(
      radius: 24,
      child: Padding(
        // 搜索行上下等距（此前上 2 下 12，hint 看起来整行偏上、不居中）。
        padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _searchField(),
            if (groups.isNotEmpty || _filtered)
              Padding(
                padding: const EdgeInsets.only(left: 14, top: 4),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (groups.isNotEmpty) _groupSelector(groups),
                    FilterChip(
                      avatar: Icon(
                        LucideIcons.package,
                        size: 15,
                        color: _includeArchived
                            ? AppColors.accent
                            : AppColors.textTertiary,
                      ),
                      label: const Text('显示归档'),
                      selected: _includeArchived,
                      onSelected: (value) =>
                          setState(() => _includeArchived = value),
                      backgroundColor: AppColors.surface,
                      selectedColor: AppColors.accentSoft,
                      side: const BorderSide(color: AppColors.outline),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      labelStyle: TextStyle(
                        fontSize: 13,
                        fontWeight: _includeArchived
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: _includeArchived
                            ? AppColors.textPrimary
                            : AppColors.textSecondary,
                      ),
                    ),
                    if (_filtered)
                      TextButton.icon(
                        onPressed: _clearFilters,
                        icon: const Icon(LucideIcons.x, size: 15),
                        label: const Text('清除筛选'),
                        style: TextButton.styleFrom(
                          foregroundColor: AppColors.textSecondary,
                          textStyle: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _searchField() {
    return TextField(
      onTapOutside: dismissKeyboardOnTapOutside,
      controller: _search,
      textInputAction: TextInputAction.search,
      onChanged: (value) => setState(() => _query = value),
      decoration: InputDecoration(
        hintText: '按名称搜索图集',
        filled: false,
        isDense: true,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        // prefixIcon 用自己的 Padding 而不是默认约束：默认 48 高的图标区会把
        // 文本行顶得上下不对称，看起来「上松下紧」。
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        prefixIcon: const Padding(
          padding: EdgeInsets.only(left: 12, right: 8),
          child: Icon(LucideIcons.search, size: 19),
        ),
        prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: '清空',
                onPressed: () {
                  _search.clear();
                  setState(() => _query = '');
                },
                icon: const Icon(LucideIcons.x, size: 18),
              ),
      ),
    );
  }

  Widget _groupSelector(List<String> groups) {
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outline),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: _group,
          isDense: true,
          borderRadius: BorderRadius.circular(14),
          icon: const Icon(LucideIcons.chevronDown, size: 16),
          hint: const Text(
            '全部分组',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          items: [
            const DropdownMenuItem<String?>(
              value: null,
              child: Text('全部分组', style: TextStyle(fontSize: 13)),
            ),
            for (final group in groups)
              DropdownMenuItem<String?>(
                value: group,
                child: Text(group, style: const TextStyle(fontSize: 13)),
              ),
          ],
          onChanged: (value) => setState(() => _group = value),
        ),
      ),
    );
  }

  Widget _sectionHeader(int count) {
    return Row(
      children: [
        Text(
          _filtered ? '筛选结果' : '全部图集',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: AppColors.accentSoft,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            '$count 个',
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: AppColors.accent,
            ),
          ),
        ),
        const Spacer(),
        Text(
          _filtered ? '已按条件筛选' : '点卡片进入详情',
          style: const TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
        ),
      ],
    );
  }

  /// 空态 / 错误态卡片：图标、标题、说明、可选操作。
  Widget _noteCard({
    required IconData icon,
    required String title,
    required String message,
    Widget? action,
  }) {
    return _card(
      radius: 24,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: const BoxDecoration(
                color: AppColors.accentSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 26, color: AppColors.accent),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: AppColors.textSecondary,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 20), action],
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null && _items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(_pad),
        children: [
          _noteCard(
            icon: error.isNetworkIssue
                ? LucideIcons.cloudOff
                : LucideIcons.alertCircle,
            title: error.isNetworkIssue ? '服务未连接' : '加载失败（${error.code}）',
            message: error.message,
            action: FilledButton.icon(
              onPressed: _load,
              icon: const Icon(LucideIcons.refreshCw, size: 18),
              label: const Text('重试'),
            ),
          ),
        ],
      );
    }
    final items = _visible;
    return RefreshIndicator(
      onRefresh: _load,
      color: AppColors.accent,
      child: CustomScrollView(
        // 3.50 起 ScrollPhysics 提供统一工厂入口，行为与旧构造函数一致。
        physics: const ScrollPhysics.alwaysScrollable(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(_pad, 12, _pad, 0),
            sliver: SliverToBoxAdapter(child: _overview()),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(_pad, 12, _pad, 0),
            sliver: SliverToBoxAdapter(child: _filterCard()),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(_pad, 22, _pad, 12),
            sliver: SliverToBoxAdapter(child: _sectionHeader(items.length)),
          ),
          if (items.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(_pad, 0, _pad, 40),
              sliver: SliverToBoxAdapter(
                child: _noteCard(
                  icon: LucideIcons.album,
                  title: _items.isEmpty ? '还没有图集' : '没有匹配的图集',
                  message: _items.isEmpty
                      ? '手动图集自己挑图，智能图集按条件自动收集；\n也可以先浏览喜欢的照片，再归进来。'
                      : '换个关键词、分组，或打开「显示归档」再看看。',
                  action: _items.isEmpty
                      ? Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.icon(
                              onPressed: () => _openCreate(),
                              icon: const Icon(LucideIcons.plus, size: 18),
                              label: const Text('新建图集'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _openCreate(type: 'smart'),
                              icon: const Icon(LucideIcons.sparkles, size: 18),
                              label: const Text('智能图集'),
                            ),
                          ],
                        )
                      : TextButton(
                          onPressed: _clearFilters,
                          child: const Text('清除筛选'),
                        ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(_pad, 0, _pad, 40),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 320,
                  mainAxisSpacing: 14,
                  crossAxisSpacing: 14,
                  mainAxisExtent: 248,
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  final item = items[index];
                  return _CollectionCard(
                    item: item,
                    coverId: item.coverImageId ?? _covers[item.id],
                    client: _api.client,
                    onTap: () => _openDetail(item),
                    onAction: (action) => _onAction(item, action),
                  );
                }, childCount: items.length),
              ),
            ),
        ],
      ),
    );
  }
}

/// 图集卡片上的菜单动作。
enum _CollectionAction { rename, pin, archive, play, delete }

/// 图集卡片：上半是封面（类型徽标 + 更多操作压在图上），下半是名称与元信息。
class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    required this.item,
    required this.coverId,
    required this.client,
    required this.onTap,
    required this.onAction,
  });

  final CollectionBrief item;
  final int? coverId;
  final ApiClient client;
  final VoidCallback onTap;
  final ValueChanged<_CollectionAction> onAction;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.outline),
      ),
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: _cover(context)),
            _info(),
          ],
        ),
      ),
    );
  }

  Widget _cover(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final id = coverId;
            if (id == null) return const _CoverPlaceholder();
            final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1;
            // 卡片宽约 300dp：按物理像素解码，别让整张 800 档常驻内存。
            final cacheWidth = (constraints.maxWidth * dpr).round().clamp(
              160,
              1200,
            );
            // v1.72：封面只有 id，由 IdThumb 拉一次详情换签名 URL。
            return IdThumb(
              imageId: id,
              client: client,
              size: thumbGridSize,
              decodeWidth: cacheWidth,
              errorBuilder: (context, error, stack) =>
                  const _CoverPlaceholder(),
            );
          },
        ),
        // 顶部轻渐变，让徽标落在亮封面上也读得清。
        const Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 56,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x33000000), Color(0x00000000)],
                ),
              ),
            ),
          ),
        ),
        // 喜欢 / 不喜欢是内置反馈图集，不挂类型徽标：用户自建的图集顶部
        // 并没有对应标识，顶着两枚大拇指徽标反而像缺了什么。
        if (!item.isFeedback)
          Positioned(left: 10, top: 10, child: _TypeBadge(item: item)),
        Positioned(right: 8, top: 8, child: _menu()),
      ],
    );
  }

  Widget _info() {
    final group = item.groupName;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              if (item.pinned)
                const Padding(
                  padding: EdgeInsets.only(left: 6),
                  child: Icon(
                    LucideIcons.pin,
                    size: 14,
                    color: AppColors.accent,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(
                '${item.imageCount} 张',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              if (group != null && group.isNotEmpty)
                Expanded(
                  child: Row(
                    children: [
                      const Icon(
                        LucideIcons.folder,
                        size: 12,
                        color: AppColors.textTertiary,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          group,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textTertiary,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                const Spacer(),
              if (item.archived)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceHigh,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    '已归档',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 右上角更多操作：白底圆钮，压在封面上也看得清，也不跟卡片点击抢手势。
  Widget _menu() {
    // 喜欢 / 不喜欢是内置反馈图集：名称、置顶、归档、删除都由反馈数据决定，
    // 后端不支持手改，菜单里以禁用态呈现（而不是藏掉，免得用户找按钮）。
    final locked = item.isFeedback;
    return PopupMenuButton<_CollectionAction>(
      tooltip: '更多操作',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      onSelected: onAction,
      itemBuilder: (context) => [
        _menuItem(
          _CollectionAction.rename,
          LucideIcons.pencil,
          '重命名',
          enabled: !locked,
        ),
        _menuItem(
          _CollectionAction.pin,
          item.pinned ? LucideIcons.pinOff : LucideIcons.pin,
          item.pinned ? '取消置顶' : '置顶',
          enabled: !locked,
        ),
        _menuItem(
          _CollectionAction.archive,
          item.archived ? LucideIcons.archiveRestore : LucideIcons.package,
          item.archived ? '取消归档' : '归档',
          enabled: !locked,
        ),
        _menuItem(_CollectionAction.play, LucideIcons.playCircle, '播放参数'),
        _menuItem(
          _CollectionAction.delete,
          LucideIcons.trash2,
          '删除',
          enabled: !locked,
          danger: true,
        ),
      ],
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.94),
          shape: BoxShape.circle,
        ),
        child: const Icon(
          LucideIcons.moreHorizontal,
          size: 18,
          color: AppColors.textPrimary,
        ),
      ),
    );
  }

  PopupMenuItem<_CollectionAction> _menuItem(
    _CollectionAction action,
    IconData icon,
    String label, {
    bool danger = false,
    bool enabled = true,
  }) {
    final color = danger ? AppColors.danger : AppColors.textSecondary;
    return PopupMenuItem<_CollectionAction>(
      value: action,
      enabled: enabled,
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Text(label, style: TextStyle(color: color)),
          // 禁用项说明原因，用户不用猜为什么点不动。
          if (!enabled) ...[
            const SizedBox(width: 8),
            Text(
              '反馈图集不支持',
              style: TextStyle(fontSize: 10.5, color: AppColors.textTertiary),
            ),
          ],
        ],
      ),
    );
  }
}

class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder();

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
        child: Icon(LucideIcons.album, color: AppColors.textTertiary, size: 30),
      ),
    );
  }
}

/// 封面左上角的类型徽标：智能 / 手动 / 喜欢 / 不喜欢。
class _TypeBadge extends StatelessWidget {
  const _TypeBadge({required this.item});

  final CollectionBrief item;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (item.type) {
      'smart' => (LucideIcons.sparkles, AppColors.accent),
      'feedback' =>
        item.feedbackKind == 'dislike'
            ? (LucideIcons.thumbsDown, AppColors.dislike)
            : (LucideIcons.thumbsUp, AppColors.like),
      _ => (LucideIcons.images, AppColors.textSecondary),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            item.typeLabel,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶部概览小卡：图标 + 数字 + 说明；窄屏去掉图标只留竖排数字。
class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.icon,
    required this.label,
    required this.value,
    this.accent = false,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final int value;
  final bool accent;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final number = Text(
      '$value',
      style: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        height: 1.15,
        color: AppColors.textPrimary,
      ),
    );
    final caption = Text(
      label,
      style: const TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
    );
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 14,
        vertical: compact ? 12 : 13,
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.outline),
      ),
      child: compact
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [number, const SizedBox(height: 3), caption],
            )
          : Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: accent ? AppColors.accent : AppColors.accentSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    icon,
                    size: 17,
                    color: accent ? Colors.white : AppColors.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [number, const SizedBox(height: 2), caption],
                  ),
                ),
              ],
            ),
    );
  }
}

/// 菜单「播放参数」的返回结果。
class _PlayChoice {
  const _PlayChoice({required this.mode, required this.interval});

  final String mode;
  final int interval;
}

class _PlayDialog extends StatefulWidget {
  const _PlayDialog();

  @override
  State<_PlayDialog> createState() => _PlayDialogState();
}

class _PlayDialogState extends State<_PlayDialog> {
  static const List<int> _intervals = [3, 5, 10, 20, 30];

  String _mode = 'sequence';
  int _interval = 5;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('播放参数'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '播放模式',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'sequence', label: Text('顺序')),
              ButtonSegment(value: 'random', label: Text('随机')),
            ],
            selected: {_mode},
            onSelectionChanged: (value) => setState(() => _mode = value.first),
            showSelectedIcon: false,
          ),
          const SizedBox(height: 18),
          const Text(
            '间隔',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: [
              for (final seconds in _intervals)
                ButtonSegment(value: seconds, label: Text('$seconds 秒')),
            ],
            selected: {_interval},
            onSelectionChanged: (value) =>
                setState(() => _interval = value.first),
            showSelectedIcon: false,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            _PlayChoice(mode: _mode, interval: _interval),
          ),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 新建图集的请求（在对话框里收集，回到页面后落库）。
class _NewCollectionRequest {
  const _NewCollectionRequest({
    required this.name,
    required this.type,
    this.filter,
  });

  final String name;
  final String type;
  final FilterCondition? filter;
}

class _NewCollectionDialog extends StatefulWidget {
  const _NewCollectionDialog({this.initialType = 'manual'});

  /// 从空态的两个按钮进来时可以直接落在「智能」上。
  final String initialType;

  @override
  State<_NewCollectionDialog> createState() => _NewCollectionDialogState();
}

class _NewCollectionDialogState extends State<_NewCollectionDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _path = TextEditingController();
  final Set<String> _orientations = {};

  late String _type = widget.initialType;

  @override
  void dispose() {
    _name.dispose();
    _path.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      showCapsuleToast(context, '请先填写名称', error: true);
      return;
    }
    FilterCondition? filter;
    if (_type == 'smart') {
      final path = _path.text.trim();
      filter = FilterCondition(
        orientation: _orientations.toList(),
        pathContains: path.isEmpty ? null : path,
      );
    }
    Navigator.pop(
      context,
      _NewCollectionRequest(name: name, type: _type, filter: filter),
    );
  }

  @override
  Widget build(BuildContext context) {
    final smart = _type == 'smart';
    return AlertDialog(
      title: const Text('新建图集'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                onTapOutside: dismissKeyboardOnTapOutside,
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '名称',
                  hintText: '例如：旅行精选',
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                '类型',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'manual', label: Text('手动')),
                  ButtonSegment(value: 'smart', label: Text('智能')),
                ],
                selected: {_type},
                onSelectionChanged: (value) =>
                    setState(() => _type = value.first),
                showSelectedIcon: false,
              ),
              if (smart) ...[
                const SizedBox(height: 16),
                const Text(
                  '智能条件（留空 = 全部图片）',
                  style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final entry in _orientationLabels.entries)
                      FilterChip(
                        label: Text(entry.value),
                        selected: _orientations.contains(entry.key),
                        onSelected: (value) => setState(() {
                          if (value) {
                            _orientations.add(entry.key);
                          } else {
                            _orientations.remove(entry.key);
                          }
                        }),
                        backgroundColor: AppColors.surface,
                        selectedColor: AppColors.accentSoft,
                        side: const BorderSide(color: AppColors.outline),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                TextField(
                  onTapOutside: dismissKeyboardOnTapOutside,
                  controller: _path,
                  decoration: const InputDecoration(
                    labelText: '文件名片段',
                    hintText: '例如：IMG_2024',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('创建')),
      ],
    );
  }
}
