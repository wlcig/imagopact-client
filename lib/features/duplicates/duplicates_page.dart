import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/api_client.dart';
import '../../core/layout.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../models/duplicate.dart';
import '../../widgets/id_thumb.dart';
import '../../widgets/pager_bar.dart';
import '../merge/folder_groups_page.dart';

/// 重复图片清理（前端需求 §2.4）。
///
/// 只检测、不删除：后端没有删除接口，UI 展示分组、keep 建议与路径，
/// 清理由用户按 `file_path` 手动执行。「不是重复」走人工排除，
/// 排除后这些对不再因彼此合并（仍可能经第三张连通，见 `skipped_pairs`）。
class DuplicatesPage extends ConsumerStatefulWidget {
  const DuplicatesPage({super.key});

  @override
  ConsumerState<DuplicatesPage> createState() => _DuplicatesPageState();
}

enum _SortMode {
  count('count', '按张数'),
  distance('distance', '按相似度'),
  size('size', '按可回收'),
  path('path', '按目录');

  const _SortMode(this.value, this.label);
  final String value;
  final String label;
}

class _DuplicatesPageState extends ConsumerState<DuplicatesPage> {
  static const _pageSize = 20;

  /// 组内最少张数（后端默认 2，UI 暂不暴露该旋钮）。
  static const _minCount = 2;

  DuplicatePage? _page;
  DuplicateExclusionPage? _exclusions;
  bool _loading = true;
  String? _error;

  /// 查询参数（改任意一项都重新拉取）。
  ///
  /// 默认 1，**不跟服务端契约的 10 走**：64 位 pHash 在距离 10 上会把
  /// 「同场景连拍 / 同机位换角度」也并进同一组（这类画面距离普遍落在 8–12），
  /// 7 万张的库里误报组会把真正的副本淹掉。1 只收「几乎逐位相同」的副本
  /// （重编码通常落在 0–2，重压缩/裁剪留给用户自己把滑杆推上去）——宁可漏，不可吵。
  int _threshold = 1;
  _SortMode _sort = _SortMode.count;
  bool _includeMissing = false;
  int _offset = 0;

  /// 进行中的写入操作描述（按钮转圈用）。
  String? _busy;

  /// 整页滚动控制器：翻页后要回到顶部。
  final ScrollController _scroll = ScrollController();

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

  /// 翻页并回顶：分页条在页面底部，不回顶就停在上一页的位置。
  Future<void> _turnPage(int delta) async {
    final next = (_offset + delta).clamp(0, 1 << 30);
    if (next == _offset) return;
    setState(() => _offset = next);
    await _load();
    if (!mounted || !_scroll.hasClients) return;
    _scroll.jumpTo(0);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final client = ref.read(apiClientProvider);
    try {
      final results = await Future.wait([
        client.duplicates(
          threshold: _threshold,
          minCount: _minCount,
          limit: _pageSize,
          offset: _offset,
          sort: _sort.value,
          includeMissing: _includeMissing,
        ),
        client.duplicateExclusions(limit: 50),
      ]);
      if (!mounted) return;
      setState(() {
        _page = results[0] as DuplicatePage;
        _exclusions = results[1] as DuplicateExclusionPage;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.display;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e).display;
        _loading = false;
      });
    }
  }

  /// 「不是重复」：对 keep 项与组内其余项分别建对写入排除。
  Future<void> _excludeGroup(DuplicateGroup group) async {
    final keep = group.keepImage;
    if (keep == null) return;
    final pairs = <List<int>>[
      for (final other in group.cleanupImages) [keep.id, other.id],
    ];
    if (pairs.isEmpty) return;
    setState(() => _busy = 'exclude:${group.index}');
    try {
      final result = await ref
          .read(apiClientProvider)
          .addDuplicateExclusions(pairs);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已标记 ${result.added} 对为「不是重复」'
              '${result.ignored > 0 ? '（${result.ignored} 对已存在）' : ''}'),
        ),
      );
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.display)),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(toApiException(e).display)),
      );
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// 撤销排除：这些对重新参与分组。
  Future<void> _unexclude(List<List<int>> pairs) async {
    if (pairs.isEmpty) return;
    setState(() => _busy = 'unexclude');
    try {
      await ref.read(apiClientProvider).deleteDuplicateExclusions(pairs);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已撤销，这些图片重新参与检测')),
      );
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.display)),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(toApiException(e).display)),
      );
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _copyPaths(List<String> paths) async {
    final text = paths.where((p) => p.isNotEmpty).join('\n');
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已复制 ${paths.where((p) => p.isNotEmpty).length} 个路径')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;

    return Scaffold(
      appBar: AppBar(
        title: const Text('重复图片'),
        actions: [
          IconButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const MergeFolderGroupsPage(),
              ),
            ),
            icon: const Icon(LucideIcons.folderSync, size: 20),
            tooltip: '目录聚合（按文件夹查重）',
          ),
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(LucideIcons.refreshCw, size: 20),
            tooltip: '刷新',
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inset = centeredInset(constraints.maxWidth, 860);
            return ListView(
              controller: _scroll,
              padding: EdgeInsets.fromLTRB(20 + inset, 12, 20 + inset, 48),
              children: [
                Text(
                  '按感知哈希（pHash）把「看起来是同一张」的图片聚成组。'
                  '服务端只做检测，删除请按路径手动执行。',
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                _filterBar(),
                const SizedBox(height: 14),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 48),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_error != null)
                  _ErrorBox(message: _error!, onRetry: _load)
                else if (page == null || page.items.isEmpty)
                  const _EmptyState()
                else ...[
                  _summary(page),
                  if (page.phashMissing > 0) ...[
                    const SizedBox(height: 10),
                    _phashHint(page.phashMissing),
                  ],
                  const SizedBox(height: 14),
                  for (final group in page.items)
                    _GroupCard(
                      group: group,
                      client: ref.watch(apiClientProvider),
                      busy: _busy == 'exclude:${group.index}',
                      onExclude: () => _excludeGroup(group),
                      onCopyPaths: () => _copyPaths(
                        group.cleanupImages.map((e) => e.filePath).toList(),
                      ),
                    ),
                  if (page.groupTotal > _pageSize) _pager(page),
                  const SizedBox(height: 20),
                  _exclusionsSection(),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  // ---------------- 汇总 / 提示 / 分页 ----------------

  Widget _summary(DuplicatePage page) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '共 ${page.groupTotal} 组 · ${page.imageTotal} 张 · '
            '可回收 ${_formatBytes(page.reclaimableBytes)}',
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '阈值 ${page.threshold} · 已生效人工排除 ${page.excludedPairs} 对'
            '${page.updatedAt == null ? '' : ' · 统计于 ${_formatDateTime(page.updatedAt)}'}',
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _phashHint(int missing) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(LucideIcons.info, size: 16, color: AppColors.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '还有 $missing 张图未计算感知哈希，检测结果不完整。'
              '可在「索引 → 处理任务」创建 phash 任务补齐。',
              style: const TextStyle(
                fontSize: 12,
                height: 1.55,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pager(DuplicatePage page) {
    final hasPrev = _offset > 0;
    final hasNext = page.hasMore;
    final pages = page.groupTotal > 0
        ? (page.groupTotal / _pageSize).ceil()
        : null;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        children: [
          PagerBar(
            page: _offset ~/ _pageSize + 1,
            pageCount: pages,
            total: page.groupTotal > 0 ? page.groupTotal : null,
            pageSize: _pageSize,
            loading: _loading,
            dense: true,
            onPrev: hasPrev ? () => _turnPage(-_pageSize) : null,
            onNext: hasNext ? () => _turnPage(_pageSize) : null,
          ),
          const SizedBox(height: 4),
          Text(
            '本页 ${page.items.length} 组 · 共 ${page.groupTotal} 组',
            style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }

  // ---------------- 筛选栏 ----------------

  Widget _filterBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '相似度阈值',
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '$_threshold',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const Spacer(),
              SizedBox(
                width: 150,
                child: Slider(
                  value: _threshold.toDouble(),
                  min: 0,
                  max: 12,
                  divisions: 12,
                  label: '$_threshold',
                  onChanged: (value) =>
                      setState(() => _threshold = value.round()),
                  onChangeEnd: (_) => _load(),
                ),
              ),
            ],
          ),
          Text(
            _threshold <= 4
                ? '只抓字节级 / 极相似的副本'
                : _threshold <= 8
                    ? '重新压缩、轻微编辑的副本'
                    : '缩放、转格式的副本也会聚进来（默认）',
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textTertiary,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final mode in _SortMode.values)
                ChoiceChip(
                  label: Text(mode.label),
                  selected: _sort == mode,
                  onSelected: (_) {
                    setState(() => _sort = mode);
                    _load();
                  },
                ),
              FilterChip(
                label: const Text('含已缺失文件'),
                selected: _includeMissing,
                onSelected: (value) {
                  setState(() => _includeMissing = value);
                  _load();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------- 已忽略列表 ----------------

  Widget _exclusionsSection() {
    final exclusions = _exclusions;
    if (exclusions == null || exclusions.items.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '已忽略（人工判定不是重复）',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          '撤销后这些对重新参与检测。',
          style: TextStyle(
            fontSize: 11.5,
            color: AppColors.textTertiary,
          ),
        ),
        const SizedBox(height: 10),
        for (final item in exclusions.items)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.outline),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '#${item.imageIdA} ↔ #${item.imageIdB}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _exclusionPaths(item),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.4,
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: _busy == null
                      ? () => _unexclude([
                          [item.imageIdA, item.imageIdB],
                        ])
                      : null,
                  child: const Text('撤销'),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _busy == null
                ? () => _unexclude([
                    for (final item in exclusions.items)
                      [item.imageIdA, item.imageIdB],
                  ])
                : null,
            icon: const Icon(LucideIcons.rotateCcw, size: 15),
            label: const Text('撤销本页全部'),
          ),
        ),
      ],
    );
  }

  String _exclusionPaths(DuplicateExclusion item) {
    final a = item.filePathA.isEmpty ? '（图片已删除）' : item.filePathA;
    final b = item.filePathB.isEmpty ? '（图片已删除）' : item.filePathB;
    return '$a\n$b';
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 48),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.copyCheck, size: 44, color: AppColors.textTertiary),
            SizedBox(height: 14),
            Text(
              '没有发现重复图片',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            SizedBox(height: 6),
            Text(
              '换个更低的相似度阈值试试',
              style: TextStyle(
                fontSize: 12,
                color: AppColors.textTertiary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({
    required this.group,
    required this.client,
    required this.busy,
    required this.onExclude,
    required this.onCopyPaths,
  });

  final DuplicateGroup group;
  final ApiClient client;
  final bool busy;
  final VoidCallback onExclude;
  final VoidCallback onCopyPaths;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '第 ${group.index} 组',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              _badge(
                group.exact ? '字节级一致' : '相似 ${group.maxDistance}',
                group.exact ? AppColors.danger : AppColors.accent,
              ),
              const SizedBox(width: 6),
              Text(
                '${group.count} 张',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              const Spacer(),
              Text(
                '可回收 ${_formatBytes(group.reclaimableBytes)}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.danger,
                ),
              ),
            ],
          ),
          if (group.dir.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                const Icon(
                  LucideIcons.folder,
                  size: 13,
                  color: AppColors.textTertiary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    group.dir,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (group.skippedPairs > 0) ...[
            const SizedBox(height: 6),
            Text(
              '组内 ${group.skippedPairs} 对已标记「不是重复」，'
              '但仍经其他图片连通——这是一条相似链，需要再排除链上的对才能拆开。',
              style: const TextStyle(
                fontSize: 11,
                height: 1.5,
                color: AppColors.textTertiary,
              ),
            ),
          ],
          const SizedBox(height: 10),
          for (final image in group.images)
            _ImageRow(image: image, client: client),
          const SizedBox(height: 4),
          Row(
            children: [
              TextButton.icon(
                onPressed: busy ? null : onExclude,
                icon: busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(LucideIcons.copyCheck, size: 15),
                label: const Text('不是重复'),
              ),
              TextButton.icon(
                onPressed: onCopyPaths,
                icon: const Icon(LucideIcons.copy, size: 15),
                label: const Text('复制待清理路径'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ImageRow extends StatelessWidget {
  const _ImageRow({required this.image, required this.client});

  final DuplicateImage image;
  final ApiClient client;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 56,
              height: 56,
              child: IdThumb(
                imageId: image.id,
                client: client,
                size: 200,
                errorBuilder: (context, error, stack) => Container(
                  color: AppColors.surfaceHigh,
                  child: const Icon(
                    LucideIcons.imageOff,
                    size: 18,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (image.keep)
                      _badge('建议保留', AppColors.accent)
                    else
                      _badge('可清理', AppColors.textTertiary),
                    const SizedBox(width: 6),
                    Text(
                      image.keep ? '距离 0' : '距离 ${image.distance}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    if (image.isMissing) ...[
                      const SizedBox(width: 6),
                      _badge('文件缺失', AppColors.danger),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '#${image.id} · ${image.dimensionLabel} · ${_formatBytes(image.fileSize)}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  image.filePath.isEmpty ? '（路径未知）' : image.filePath,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    height: 1.35,
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: image.filePath.isEmpty
                ? null
                : () async {
                    await Clipboard.setData(
                      ClipboardData(text: image.filePath),
                    );
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('路径已复制')),
                    );
                  },
            icon: const Icon(LucideIcons.copy, size: 15),
            tooltip: '复制路径',
            color: AppColors.textTertiary,
          ),
        ],
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.danger),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            message,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: AppColors.danger,
            ),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(LucideIcons.refreshCw, size: 15),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

Widget _badge(String text, Color color) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w600,
        color: color,
      ),
    ),
  );
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = value >= 100 || unit == 0 ? 0 : 1;
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

String _formatDateTime(DateTime? time) {
  if (time == null) return '—';
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
