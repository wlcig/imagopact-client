import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/gallery_api.dart';
import '../../core/library_api.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/thumb_size.dart';
import '../../models/collection.dart';
import '../../models/image_brief.dart';
import '../../widgets/grid_thumb.dart';
import '../common/text_prompt_dialog.dart';
import '../detail/image_detail_page.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 图集详情（前端需求 2 · 组织）：
/// 属性与播放参数、成员增删（智能图集移除后可撤销）、智能图集排除列表、
/// 以及自实现的简版播放。
class CollectionDetailPage extends ConsumerStatefulWidget {
  const CollectionDetailPage({super.key, required this.collectionId});

  final int collectionId;

  @override
  ConsumerState<CollectionDetailPage> createState() =>
      _CollectionDetailPageState();
}

class _CollectionDetailPageState extends ConsumerState<CollectionDetailPage> {
  late final ApiClient _client = ref.read(apiClientProvider);
  late final LibraryApi _api = LibraryApi(_client);
  late final GalleryApi _gallery = GalleryApi(_client);

  CollectionDetail? _detail;
  List<int> _memberIds = const [];
  List<ImageBrief> _members = const [];
  List<ImageBrief> _exclusions = const [];

  bool _loading = true;
  bool _busy = false;
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // ---------------- 数据 ----------------

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await _api.collection(widget.collectionId);
      final ids = await _fetchMemberIds();
      final briefs = await _gallery.batchBriefs(ids);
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

  /// 把所有成员 id 拉全（智能图集可能有上万张）。
  ///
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
  Future<void> _reloadMembers() async {
    try {
      final detail = await _api.collection(widget.collectionId);
      final ids = await _fetchMemberIds();
      final briefs = await _gallery.batchBriefs(ids);
      final exclusions = detail.isSmart
          ? await _loadExclusions()
          : const <ImageBrief>[];
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _memberIds = ids;
        _members = briefs;
        _exclusions = exclusions;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e));
    }
  }

  // ---------------- 操作 ----------------

  void _snack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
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
      _snack(_errorText(e));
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
      _snack(_errorText(e));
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
      _snack('没有解析到有效的图片 id');
      return;
    }
    try {
      await _api.addCollectionImages(widget.collectionId, ids);
      if (!mounted) return;
      _snack('已添加 ${ids.length} 张');
      await _reloadMembers();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack(_errorText(e));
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
      _snack(_errorText(e));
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
      _snack(_errorText(e));
    }
  }

  Future<void> _openImage(ImageBrief brief) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImageDetailPage(imageId: brief.id),
      ),
    );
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
        ),
      ),
    );
  }

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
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
            onPressed: _members.isEmpty ? null : _play,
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
            sliver: SliverToBoxAdapter(child: _membersHeader()),
          ),
          if (_members.isEmpty)
            const SliverToBoxAdapter(child: _EmptyMembers())
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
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
                    onTap: () => _openImage(brief),
                    onRemove: () => _removeMember(brief),
                  );
                }, childCount: _members.length),
              ),
            ),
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
                    : Image.network(
                        _client.thumbUri(cover, size: thumbGridSize).toString(),
                        headers: _client.imageHeaders,
                        fit: BoxFit.cover,
                        cacheWidth: 320,
                        gaplessPlayback: true,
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
              itemBuilder: (context, index) {
                final brief = _exclusions[index];
                return _ExclusionTile(
                  brief: brief,
                  client: _client,
                  onUndo: () => _undoExclusion(brief),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _membersHeader() {
    return Row(
      children: [
        const Text(
          '成员',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 8),
        Text(
          '${_members.length} 张',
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
      child: child,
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
  });

  final ImageBrief brief;
  final ApiClient client;
  final VoidCallback onTap;
  final VoidCallback onRemove;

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
                uri: client.thumbUri(brief.id, size: 800),
                headers: client.imageHeaders,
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
    required this.brief,
    required this.client,
    required this.onUndo,
  });

  final ImageBrief brief;
  final ApiClient client;
  final VoidCallback onUndo;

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
                    uri: client.thumbUri(brief.id, size: 800),
                    headers: client.imageHeaders,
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
  });

  final ApiClient client;
  final List<int> ids;
  final int intervalSeconds;

  /// sequence / random。
  final String mode;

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
              itemBuilder: (context, index) => GridThumb(
                uri: widget.client.thumbUri(
                  widget.ids[index],
                  size: thumbGridSize,
                ),
                headers: widget.client.imageHeaders,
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
