import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/api_client.dart';
import '../../core/layout.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../models/merge.dart';
import '../../widgets/pager_bar.dart';
import 'merge_jobs_page.dart';
import 'merge_plan_page.dart';

/// 目录对聚合（L1）：把「看起来是同一套图集的几份拷贝」的目录聚成组。
///
/// 与「重复图片」（L3，按文件分组）是两个维度：
/// - 重复图片回答「哪些文件是副本」，单位是组；
/// - 目录聚合回答「哪些目录是同一套」，单位是**目录组**，直接是合并的输入。
///
/// 判定口径由后端统一（双射配对数 ≥ min_shared，且两侧覆盖率最小值 ≥
/// min_coverage），取最小值是为了排除「包含关系」——300 张的图集完全包含在
/// 3000 张的图集里时，后者覆盖率只有 0.1，那是「包含」不是「重复」。
class MergeFolderGroupsPage extends ConsumerStatefulWidget {
  const MergeFolderGroupsPage({super.key, this.initialDirs});

  /// 从别处带过来的目录（预勾选）。
  final List<String>? initialDirs;

  @override
  ConsumerState<MergeFolderGroupsPage> createState() =>
      _MergeFolderGroupsPageState();
}

class _MergeFolderGroupsPageState extends ConsumerState<MergeFolderGroupsPage> {
  static const _pageSize = 20;

  MergeFolderPage? _page;
  bool _loading = true;
  String? _error;
  int _pageNo = 1;

  /// pHash 汉明距离阈值（后端默认 2）。放宽到 4 以上时同场景连拍会互相
  /// 「看起来很重复」，因此默认保守。
  int _threshold = 2;

  /// 覆盖率下限（后端默认 0.6）。
  double _minCoverage = 0.6;

  /// 是否把「一侧被另一侧包含」也作为一组（v1.74.6，默认关）。
  bool _includeContainment = false;

  /// 两目录最少配对数（后端默认 3）。
  static const int _minShared = 3;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await ref
          .read(apiClientProvider)
          .duplicateFolders(
            threshold: _threshold,
            minShared: _minShared,
            minCoverage: _minCoverage,
            includeContainment: _includeContainment,
            limit: _pageSize,
            page: _pageNo,
          );
      if (!mounted) return;
      setState(() {
        _page = page;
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

  Future<void> _goToPage(int target) async {
    setState(() => _pageNo = target < 1 ? 1 : target);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;

    return Scaffold(
      appBar: AppBar(
        title: const Text('目录聚合'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(LucideIcons.refreshCw, size: 20),
            tooltip: '刷新',
          ),
          IconButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const MergeJobsPage(),
              ),
            ),
            icon: const Icon(LucideIcons.listChecks, size: 20),
            tooltip: '合并任务',
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inset = centeredInset(constraints.maxWidth, 860);
            return ListView(
              padding: EdgeInsets.fromLTRB(20 + inset, 12, 20 + inset, 48),
              children: [
                const Text(
                  '把「看起来是同一套图集的几份拷贝」的目录聚成组。'
                  '判定用双向一对一配对（不是各看各的相似图数量），'
                  '配对数与覆盖率同时达标才连边。',
                  style: TextStyle(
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
                    _FolderGroupCard(
                      group: group,
                      onMerge: () => _openPlan(group),
                    ),
                  if (page.total > _pageSize) _pager(page),
                ],              ],
            );
          },
        ),
      ),
    );
  }

  void _openPlan(MergeFolderGroup group) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MergePlanPage(
          dirs: group.dirs,
          suggestedName: group.sets.isEmpty ? '' : group.sets.first.basename,
        ),
      ),
    );
  }

  Widget _summary(MergeFolderPage page) {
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
            '共 ${page.total} 个目录组',
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '阈值 ${page.threshold} · 最少配对 $_minShared · '
            '覆盖率下限 ${(page.minCoverage * 100).round()}%'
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
              '还有 $missing 张图未计算感知哈希，目录组可能少判。'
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

  Widget _pager(MergeFolderPage page) {
    final pages =
        page.totalPages > 0 ? page.totalPages : (page.total / _pageSize).ceil();
    return Column(
      children: [
        PagerBar(
          page: page.page > 0 ? page.page : _pageNo,
          pageCount: pages,
          total: page.total > 0 ? page.total : null,
          pageSize: _pageSize,
          loading: _loading,
          dense: true,
          onJump: _goToPage,
          onPrev: _pageNo > 1 ? () => _goToPage(_pageNo - 1) : null,
          onNext: page.hasMore ? () => _goToPage(_pageNo + 1) : null,
        ),
        const SizedBox(height: 4),
        Text(
          '本页 ${page.items.length} 组 · 共 ${page.total} 组',
          style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
        ),
      ],
    );
  }

  Widget _filterBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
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
                style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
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
                  onChanged: (value) {
                    setState(() {
                      _threshold = value.round();
                      _pageNo = 1;
                    });
                  },
                  onChangeEnd: (_) => _load(),
                ),
              ),
            ],
          ),
          Row(
            children: [
              const Text(
                '覆盖率下限',
                style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
              ),
              const SizedBox(width: 10),
              Text(
                '${(_minCoverage * 100).round()}%',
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
                  value: _minCoverage,
                  min: 0.1,
                  max: 1,
                  divisions: 18,
                  label: '${(_minCoverage * 100).round()}%',
                  onChanged: (value) {
                    setState(() {
                      _minCoverage = value;
                      _pageNo = 1;
                    });
                  },
                  onChangeEnd: (_) => _load(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Switch(
                value: _includeContainment,
                onChanged: (value) {
                  setState(() {
                    _includeContainment = value;
                    _pageNo = 1;
                  });
                  _load();
                },
              ),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  '包含「包含关系」组（一侧被另一侧包含；'
                  '这类组只能合并被包含的那几张，不会整组并成一份）',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.5,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
            ],
          ),
          const Text(
            '阈值越高越宽松（重压缩、轻微编辑也算同一张），但同场景连拍会被误并；'
            '覆盖率是两侧的较小值——它用来区分「同一套」与「包含关系」。',
            style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.textTertiary),
          ),
        ],
      ),
    );
  }
}

class _FolderGroupCard extends StatelessWidget {
  const _FolderGroupCard({required this.group, required this.onMerge});

  final MergeFolderGroup group;
  final VoidCallback onMerge;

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
              _badge('${group.sets.length} 个目录', AppColors.accent),
              if (group.isContainment) ...[
                const SizedBox(width: 6),
                _badge('包含关系', AppColors.pink),
              ],
              const SizedBox(width: 6),
              _badge(
                '覆盖 ${(group.coverage * 100).round()}%',
                group.coverage >= 0.6 ? AppColors.ok : AppColors.textTertiary,
              ),
              if (group.degraded) ...[
                const SizedBox(width: 6),
                _badge('降级配对', AppColors.danger),
              ],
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
          const SizedBox(height: 10),
          for (final set in group.sets)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    LucideIcons.folder,
                    size: 14,
                    color: AppColors.textTertiary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          set.basename,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        Text(
                          set.dir,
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
                  const SizedBox(width: 8),
                  Text(
                    '${set.files} 张 · ${_formatBytes(set.bytes)}'
                    '${set.onlyFiles > 0 ? ' · 独有 ${set.onlyFiles}' : ''}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          if (group.pairs.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final pair in group.pairs)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(
                  '${_basename(pair.a)} ↔ ${_basename(pair.b)}：'
                  '${pair.kind == 'containment'
                      ? '包含（大侧 ${_basename(pair.superset)}）'
                      : '配对'} ${pair.shared} 张 · 覆盖 '
                  '${(pair.coverageA * 100).round()}% / ${(pair.coverageB * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
          ],
          const SizedBox(height: 6),
          Text(
            '源 ${group.totalFiles} 张 → 产物 ${group.outputFiles} 张'
            '（少 ${group.duplicateFiles} 张 · 合并簇 ${group.mergedClusters}）',
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: onMerge,
              icon: const Icon(LucideIcons.folderSync, size: 16),
              // containment 组合并只会带走被包含的那几张，标签上说明白。
              label: Text(group.isContainment ? '预览（合并被包含部分）' : '合并预览'),
            ),
          ),
        ],
      ),
    );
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
            Icon(LucideIcons.folderX, size: 44, color: AppColors.textTertiary),
            SizedBox(height: 14),
            Text(
              '没有发现重复的文件夹',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            SizedBox(height: 6),
            Text(
              '换个更低的覆盖率下限试试',
              style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
            ),
          ],
        ),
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

String _basename(String path) {
  final parts = path.split('/').where((p) => p.isNotEmpty).toList();
  return parts.isEmpty ? path : parts.last;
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
