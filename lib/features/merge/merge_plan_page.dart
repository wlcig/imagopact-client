import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/api_client.dart';
import '../../core/layout.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../models/merge.dart';
import 'merge_jobs_page.dart';

/// 合并预览（L2）与执行。
///
/// 分工（后端文档 §4）：
/// - **锚定式 N 路配对**：以锚定目录为基准，其余目录各与它做一次**一对一**
///   配对，保证「每个源目录在每组里至多一张」。连通分量做不到这点——
///   它会让「A 的两张照片被压成一张」，静默丢内容；
/// - **硬阈值**：距离超阈值的配对一律不成立（不是「配了但很勉强」）。
///
/// 计划与执行分离：预览返回 [MergePlan.planHash]，执行时带上它，服务端重算
/// 比对——两次请求之间图库被扫描过就返回 409，而不是按用户没看过的配对执行。
class MergePlanPage extends ConsumerStatefulWidget {
  const MergePlanPage({
    super.key,
    required this.dirs,
    this.suggestedName = '',
  });

  /// 参与合并的图集目录（2–16 个）。
  final List<String> dirs;

  /// 产物名的初始建议（通常是第一个目录的末段名）。
  final String suggestedName;

  @override
  ConsumerState<MergePlanPage> createState() => _MergePlanPageState();
}

class _MergePlanPageState extends ConsumerState<MergePlanPage> {
  /// 勾选参与合并的目录（顺序即语义：第一个通常是正本）。
  late final List<String> _selected = [...widget.dirs];

  /// 锚定目录下标（在 [_selected] 里的位置）。
  int _primary = 0;

  /// pHash 汉明距离阈值（后端默认 2）。
  int _threshold = 2;

  late final TextEditingController _name = TextEditingController(
    text: widget.suggestedName,
  );

  MergePlan? _plan;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _preview() async {
    if (_selected.length < 2) {
      setState(() => _error = '至少要选两个目录才能合并');
      return;
    }
    if (_name.text.trim().isEmpty) {
      setState(() => _error = '产物目录名不能为空');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final plan = await ref
          .read(apiClientProvider)
          .mergePlan(
            dirs: _selected,
            outputName: _name.text.trim(),
            primary: _primary,
            threshold: _threshold,
          );
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _busy = false;
        // 服务端算出的候选名比用户手填的更全，回填一次。
        if (plan.nameCandidates.isNotEmpty && !_name.text.contains('/')) {
          final wanted = plan.nameCandidates.firstWhere(
            (c) => c == _name.text.trim(),
            orElse: () => plan.nameCandidates.first,
          );
          _name.text = wanted;
        }
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.display;
        _busy = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e).display;
        _busy = false;
      });
    }
  }

  /// 执行：带 plan_hash 创建任务。图库变化导致计划不同 → 409，重预览即可。
  Future<void> _execute() async {
    final plan = _plan;
    if (plan == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final job = await ref
          .read(apiClientProvider)
          .createMergeJob(
            dirs: _selected,
            outputName: _name.text.trim(),
            planHash: plan.planHash,
            primary: _primary,
            threshold: _threshold,
          );
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('合并任务 #${job.id} 已开始')),
      );
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const MergeJobsPage()),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.statusCode == 409
            ? '目录内容已变化（可能被扫描过），请重新预览后再执行。'
            : e.display;
        _busy = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e).display;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;

    return Scaffold(
      appBar: AppBar(title: const Text('合并预览')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inset = centeredInset(constraints.maxWidth, 860);
            return ListView(
              padding: EdgeInsets.fromLTRB(20 + inset, 12, 20 + inset, 48),
              children: [
                const Text(
                  '合并只读源图、只写产物目录：源文件不会被删除、移动或改名，'
                  '落选副本由你自己核对后手工删除。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                _dirsCard(),
                const SizedBox(height: 12),
                _optionsCard(),
                const SizedBox(height: 12),
                if (_error != null) _ErrorBox(message: _error!),
                if (_error != null) const SizedBox(height: 12),
                if (plan != null) ...[
                  _statsCard(plan),
                  const SizedBox(height: 12),
                  _clustersCard(plan),
                ],
              ],
            );
          },
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _preview,
                  icon: _busy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(LucideIcons.eye, size: 16),
                  label: const Text('预览'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy || plan == null ? null : _execute,
                  icon: const Icon(LucideIcons.play, size: 16),
                  label: const Text('开始合并'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dirsCard() {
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
          Row(
            children: [
              const Text(
                '参与合并的目录',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                '已选 ${_selected.length} / ${widget.dirs.length}',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            '勾选框决定「哪些目录参与」，单选按钮选「正本」——'
            '锚定目录的图优先作为簇的基准，胜者并列时也偏向它。',
            style: TextStyle(fontSize: 11.5, height: 1.5, color: AppColors.textTertiary),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < widget.dirs.length; i++)
            _dirRow(i),
        ],
      ),
    );
  }

  Widget _dirRow(int index) {
    final dir = widget.dirs[index];
    final selectedIndex = _selected.indexOf(dir);
    final isPrimary = selectedIndex >= 0 && selectedIndex == _primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Checkbox(
            value: selectedIndex >= 0,
            onChanged: (value) => _toggleDir(dir, value ?? false),
            visualDensity: VisualDensity.compact,
          ),
          Expanded(
            child: Text(
              dir,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          ),
          if (selectedIndex >= 0)
            IconButton(
              onPressed: () => setState(() => _primary = selectedIndex),
              visualDensity: VisualDensity.compact,
              icon: Icon(
                isPrimary
                    ? LucideIcons.circleDot
                    : LucideIcons.circle,
                size: 18,
                color: isPrimary ? AppColors.accent : AppColors.textTertiary,
              ),
              tooltip: isPrimary ? '正本（锚定目录）' : '设为正本',
            ),
        ],
      ),
    );
  }

  void _toggleDir(String dir, bool on) {
    setState(() {
      if (on) {
        if (!_selected.contains(dir)) _selected.add(dir);
      } else {
        final index = _selected.indexOf(dir);
        if (index >= 0) _selected.removeAt(index);
      }
      if (_primary >= _selected.length) _primary = 0;
      // 计划与目录集合绑定：改了勾选就作废旧预览。
      _plan = null;
    });
  }

  Widget _optionsCard() {
    final candidates = _plan?.nameCandidates ?? const <String>[];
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
                  onChanged: (value) => setState(() => _threshold = value.round()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: '产物目录名（必填）',
              helperText: '只能是一段名字，不能含 / 或 \\；产物写到服务端的合并目录',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() => _plan = null),
          ),
          if (candidates.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final candidate in candidates)
                  ActionChip(
                    label: Text(candidate),
                    onPressed: () => setState(() {
                      _name.text = candidate;
                      _plan = null;
                    }),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _statsCard(MergePlan plan) {
    final stats = plan.stats;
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
          const Text(
            '预览结果',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          _statRow('源', '${stats.sourceFiles} 张 · ${_formatBytes(stats.sourceBytes)}'),
          _statRow(
            '产物',
            '${stats.outputFiles} 张 · ${_formatBytes(stats.outputBytes)}',
          ),
          _statRow('少掉的文件', '${stats.duplicateFiles} 张'),
          _statRow('可回收', _formatBytes(stats.reclaimableBytes)),
          _statRow('簇', '${stats.clusterCount} 个（跨目录配成 ${stats.mergedClusters} 个）'),
          if (plan.unmatched.isNotEmpty)
            _statRow('未配对（原样带出）', '${plan.unmatched.length} 张'),
          if (plan.outputDir.isNotEmpty)
            _statRow('写入位置', plan.outputDir),
          if (plan.degraded) ...[
            const SizedBox(height: 8),
            const Text(
              '⚠ 本次配对规模超限，降级为贪心：仍是一对一，但总距离不是全局最优。',
              style: TextStyle(fontSize: 11.5, height: 1.5, color: AppColors.danger),
            ),
          ],
          for (final warning in plan.warnings) ...[
            const SizedBox(height: 4),
            Text(
              '· $warning',
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 12, color: AppColors.textPrimary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _clustersCard(MergePlan plan) {
    final preview = plan.clusters.take(20).toList();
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
            '簇预览（共 ${plan.clusters.length} 个${plan.clusters.length > 20 ? '，显示前 20 个' : ''}）',
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '每个簇里每个目录至多一张——这是「不丢内容」的关键。'
            '★ 是被写出的那一份（胜者）。',
            style: TextStyle(fontSize: 11.5, height: 1.5, color: AppColors.textTertiary),
          ),
          const SizedBox(height: 8),
          for (final cluster in preview)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _badge(
                        cluster.exact ? '字节级' : '相似 ${cluster.maxDistance}',
                        cluster.exact ? AppColors.danger : AppColors.accent,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${cluster.items.length} 份',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  for (var i = 0; i < cluster.items.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(left: 6, top: 2),
                      child: Text(
                        '${i == cluster.winner ? '★' : '·'} '
                        '${cluster.items[i].relPath} · '
                        '${cluster.items[i].width}×${cluster.items[i].height} · '
                        '${_formatBytes(cluster.items[i].fileSize)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.4,
                          color: i == cluster.winner
                              ? AppColors.textPrimary
                              : AppColors.textTertiary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.danger),
      ),
      child: Text(
        message,
        style: const TextStyle(
          fontSize: 12.5,
          height: 1.5,
          color: AppColors.danger,
        ),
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
