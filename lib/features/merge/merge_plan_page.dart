import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../widgets/capsule_toast.dart';
import '../../widgets/id_thumb.dart';
import '../../widgets/pager_bar.dart';
import '../../core/api_client.dart';
import '../../core/layout.dart';
import '../../core/media_url.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../models/image_brief.dart';
import '../../models/merge.dart';
import '../../features/browse/widgets/zoom_viewer.dart';
import 'merge_jobs_page.dart';

/// 合并预览（L2）与执行。
///
/// 分工（后端文档 §4）：
/// - **锚定式 N 路配对**：以锚定目录为基准，其余目录各与它做一次**一对一**
///   配对，保证「每个源目录在每组里至多一张」。连通分量做不到这点——
///   它会让「A 的两张照片被压成一张」，静默丢内容；
/// - **硬阈值**：距离超阈值的配对一律不成立（不是「配了但很勉强」）。
///
/// 保留项交互**全在本地**：点缩略图 / 整组保留只改本地状态与高亮，
/// 不请求后端、不刷新任何卡片。保留项参与 plan_hash（v1.74.8），所以
/// 执行时若有过未同步的决策，先静默重预览拿一致哈希，再创建任务——
/// 用户核对的始终是眼前这份预览，不会出现「点一下等一圈转完才变紫」。
/// 簇预览**分页**展示——只看前 20 个的话，后面的误判会导致图片被永久
/// 跳过核对。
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
  /// 每页展示的簇数（分页浏览全部簇，不截断）。
  static const _clustersPerPage = 12;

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

  /// 簇预览当前页（从 0 计）。
  int _clusterPage = 0;

  /// 保留项覆盖：cluster index → 决策。只装**改动过的**组。
  ///
  /// 点缩略图时**静默更新**（不 setState）——卡片自己刷新自己，
  /// 页面其余部分（尤其是缩略图）完全不动。
  final Map<int, MergeKeepDecision> _keep = {};

  /// 保留决策改过但还没跟后端对过账（plan_hash 里的 keep 还是旧的）。
  /// 执行时据此先静默重预览一次。
  bool _keepDirty = false;

  /// 目录 / 阈值改动后预览已过期（保留项也作废——组的构成变了）。
  bool _stale = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  List<MergeKeepDecision> get _keepList => _keep.values.toList();

  /// 预览前的候选名：各参与目录的末段名（最自然的产物名）。
  /// 预览后再并入服务端给的候选（更全）。
  List<String> get _localCandidates {
    final names = <String>[];
    if (widget.suggestedName.isNotEmpty) names.add(widget.suggestedName);
    for (final dir in widget.dirs) {
      final segs = dir.split('/').where((s) => s.isNotEmpty).toList();
      if (segs.isNotEmpty) names.add(segs.last);
    }
    return names.toSet().toList();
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
            keep: _keepList,
          );
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _stale = false;
        _busy = false;
        _keepDirty = false;
        _clusterPage = 0;
        // 服务端算出的候选名比本地猜测更全，并入候选列表。
        if (plan.nameCandidates.isNotEmpty && !_name.text.contains('/')) {
          final wanted = plan.nameCandidates.firstWhere(
            (c) => c == _name.text.trim(),
            orElse: () => _name.text.trim(),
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

  /// 点候选名芯片：只改名字并标记过期（预览结果留在原地看），
  /// 重新预览由用户点「预览」触发——不偷偷发请求。
  void _pickCandidate(String candidate) {
    if (_name.text.trim() == candidate) return;
    setState(() {
      _name.text = candidate;
      _stale = true;
    });
  }

  /// 改了目录勾选 / 阈值：组构成会变，预览与保留项一起作废。
  void _invalidatePlan() {
    setState(() {
      _stale = true;
      _plan = null;
      _keep.clear();
      _keepDirty = false;
      _clusterPage = 0;
    });
  }

  /// 卡片回调：保留决策变了。**只记账不 setState**——高亮由卡片本地刷新，
  /// 页面其它部分（缩略图、统计）纹丝不动。
  void _onDecision(int clusterIndex, MergeKeepDecision? decision) {
    if (decision == null) {
      _keep.remove(clusterIndex);
    } else {
      _keep[clusterIndex] = decision;
    }
    _keepDirty = true;
  }

  /// 执行：带 plan_hash 与 keep 创建任务。图库变化导致计划不同 → 409。
  ///
  /// 保留决策参与 plan_hash：若决策改过还没重预览，先静默重预览一次
  /// 拿一致哈希（用户核对的预览就是这份），再创建任务。
  Future<void> _execute() async {
    if (_busy || _plan == null || _stale) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_keepDirty) {
        final synced = await ref
            .read(apiClientProvider)
            .mergePlan(
              dirs: _selected,
              outputName: _name.text.trim(),
              primary: _primary,
              threshold: _threshold,
              keep: _keepList,
            );
        if (!mounted) return;
        _plan = synced;
        _keepDirty = false;
      }
      final plan = _plan!;
      final job = await ref
          .read(apiClientProvider)
          .createMergeJob(
            dirs: _selected,
            outputName: _name.text.trim(),
            planHash: plan.planHash,
            primary: _primary,
            threshold: _threshold,
            keep: _keepList,
          );
      if (!mounted) return;
      setState(() => _busy = false);
      showCapsuleToast(context, '合并任务 #${job.id} 已开始');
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
                if (_stale && plan != null) ...[
                  _staleBanner(),
                  const SizedBox(height: 12),
                ],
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
                  label: Text(plan == null ? '预览' : '重新预览'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  // 改了产物名 / 目录后必须重预览（plan_hash 变了）。
                  onPressed:
                      _busy || _plan == null || _stale ? null : _execute,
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

  Widget _staleBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Row(
        children: [
          Icon(LucideIcons.info, size: 16, color: AppColors.accent),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              '参数已改动，下面的预览已过期（plan_hash 会变）。'
              '点「重新预览」按新参数重算后再执行。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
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
              onPressed: () =>
                  setState(() {
                    _primary = selectedIndex;
                    _invalidatePlan();
                  }),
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
    });
    _invalidatePlan();
  }

  Widget _optionsCard() {
    // 候选名在预览前就有（本地按目录名推），预览后再并入服务端的候选。
    final current = _name.text.trim();
    final candidates = {
      ..._localCandidates,
      ...?_plan?.nameCandidates,
    }.where((c) => c.isNotEmpty && c != current).toList();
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
                  onChangeEnd: (_) => _invalidatePlan(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _name,
            decoration: InputDecoration(
              labelText: '产物目录名（必填）',
              helperText: _plan == null
                  ? '先填名字再预览；产物名参与计划哈希，改了要重新预览'
                  : '写入 ${_plan!.outputDir.isEmpty ? '服务端合并目录' : _plan!.outputDir}',
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) {
              // 名字是计划的一部分：改动只标记过期（预览结果保留可见）。
              if (!_stale) setState(() => _stale = true);
            },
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
                    onPressed: () => _pickCandidate(candidate),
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
    // 手动保留组数用本地决策实时算（执行前的静默对账不改眼前的数字）。
    final manual = _keep.length;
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
          if (manual > 0 || plan.keepApplied > 0)
            _statRow(
              '手动保留',
              '${manual > 0 ? manual : plan.keepApplied} 组按你的选择执行',
            ),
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

  /// 簇预览：**分页**展示全部簇（不截断前 20），每簇缩略图并排对比。
  ///
  /// 卡片带 ValueKey 且保留状态在卡片内部：点选高亮只重建这一张卡，
  /// 其余卡片与缩略图不动。
  Widget _clustersCard(MergePlan plan) {
    final clusters = plan.clusters;
    final pageCount = clusters.isEmpty
        ? 1
        : (clusters.length / _clustersPerPage).ceil();
    if (_clusterPage >= pageCount) _clusterPage = pageCount - 1;
    final start = _clusterPage * _clustersPerPage;
    final end = (start + _clustersPerPage).clamp(0, clusters.length);
    final page = clusters.sublist(start, end);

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
            '簇预览（第 ${_clusterPage + 1} / $pageCount 页 · 共 ${clusters.length} 个）',
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '点缩略图换保留项（紫框 = 当前保留，再点一次紫框撤销、回到算法默认）；'
            '长按或点放大镜看大图；「整组保留」= 判错了、每张各留一份，再点取消。',
            style: TextStyle(fontSize: 11.5, height: 1.5, color: AppColors.textTertiary),
          ),
          const SizedBox(height: 8),
          for (final cluster in page) ...[
            _ClusterCard(
              key: ValueKey('cluster-${cluster.index}'),
              cluster: cluster,
              decision: _keep[cluster.index],
              client: _client,
              busy: _busy,
              onDecision: _onDecision,
            ),
            const SizedBox(height: 12),
          ],
          if (pageCount > 1)
            PagerBar(
              page: _clusterPage + 1,
              pageCount: pageCount,
              total: clusters.length,
              pageSize: _clustersPerPage,
              loading: _busy,
              dense: true,
              onPrev: _clusterPage > 0
                  ? () => setState(() => _clusterPage--)
                  : null,
              onNext: _clusterPage + 1 < pageCount
                  ? () => setState(() => _clusterPage++)
                  : null,
            ),
        ],
      ),
    );
  }

  ApiClient get _client => ref.read(apiClientProvider);
}

/// 一个簇：缩略图并排 + 点选保留项 / 整组保留。
///
/// 保留状态放在**卡片内部**：点选只 setState 这张卡（紫框 / 角标即时变化），
/// 决策通过 [onDecision] 静默记账到父级——不发请求、不重建其它卡片。
/// [decision] 是父级已记账的决策（重建时以此恢复状态）。
class _ClusterCard extends StatefulWidget {
  const _ClusterCard({
    super.key,
    required this.cluster,
    required this.decision,
    required this.client,
    required this.busy,
    required this.onDecision,
  });

  final MergePlanCluster cluster;
  final MergeKeepDecision? decision;
  final ApiClient client;
  final bool busy;
  final void Function(int clusterIndex, MergeKeepDecision? decision) onDecision;

  @override
  State<_ClusterCard> createState() => _ClusterCardState();
}

class _ClusterCardState extends State<_ClusterCard> {
  late bool _keepAll;
  late int _keepId;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _ClusterCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 簇数据或父级决策变了（重新预览 / 翻页重建）才重同步；
    // 本地点选引起的父级记账与本地状态一致，不会触发多余刷新。
    if (oldWidget.cluster.index != widget.cluster.index ||
        oldWidget.cluster.keepId != widget.cluster.keepId ||
        oldWidget.cluster.keepAll != widget.cluster.keepAll ||
        oldWidget.decision != widget.decision) {
      _sync();
    }
  }

  void _sync() {
    final decision = widget.decision;
    final cluster = widget.cluster;
    _keepAll = decision?.keepAll ?? cluster.keepAll;
    _keepId = decision?.imageId ?? cluster.keepId;
  }

  /// 点缩略图：换保留项 / 撤销手动决策（再点当前紫框那张 = 回到算法默认）。
  void _pick(MergePlanItem item) {
    if (widget.busy) return;
    final cluster = widget.cluster;
    if (_keepAll) {
      // 整组保留中：点某张 = 取消整组保留、改留这张。
      setState(() {
        _keepAll = false;
        _keepId = item.id;
      });
      widget.onDecision(
        cluster.index,
        MergeKeepDecision(cluster: cluster.index, imageId: item.id),
      );
      return;
    }
    if (_keepId == item.id) {
      if (widget.decision == null) return; // 本来就是算法默认，无操作
      // 点回当前紫框：撤销手动决策，回到算法默认（紫框消失）。
      setState(() => _keepId = cluster.keepId);
      widget.onDecision(cluster.index, null);
      return;
    }
    setState(() => _keepId = item.id);
    widget.onDecision(
      cluster.index,
      MergeKeepDecision(cluster: cluster.index, imageId: item.id),
    );
  }

  /// 整组保留开关：开着再点 = 撤销（回到算法默认，紫框消失）。
  void _toggleKeepAll() {
    if (widget.busy) return;
    final cluster = widget.cluster;
    if (_keepAll) {
      setState(() {
        _keepAll = cluster.keepAll;
        _keepId = cluster.keepId;
      });
      widget.onDecision(cluster.index, null);
    } else {
      setState(() => _keepAll = true);
      widget.onDecision(
        cluster.index,
        MergeKeepDecision(cluster: cluster.index, keepAll: true),
      );
    }
  }

  /// 大图查看：本地弹出缩放窗口（自己拉签名 URL），不碰预览状态。
  Future<void> _zoom(MergePlanItem item) {
    final brief = ImageBrief(
      id: item.id,
      width: item.width,
      height: item.height,
      fileSize: item.fileSize,
      thumbnailUrl: item.thumbnailUrl,
    );
    return showZoomViewer(
      context,
      imageId: item.id,
      client: widget.client,
      thumbSize: 800,
      thumbRef: MediaUrls.thumbOf(brief, widget.client, size: 800),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cluster = widget.cluster;
    final items = cluster.items;
    final manual = widget.decision != null;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _keepAll
            ? AppColors.accentSoft.withValues(alpha: 0.5)
            : AppColors.surfaceHigh.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: manual ? AppColors.accent : AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Badge(
                cluster.exact ? '字节级' : '相似 ${cluster.maxDistance}',
                cluster.exact ? AppColors.danger : AppColors.accent,
              ),
              const SizedBox(width: 6),
              Text(
                '${items.length} 份 · #${cluster.index}',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
              if (manual) ...[
                const SizedBox(width: 6),
                const _Badge('已手动指定', AppColors.accent),
              ],
              const Spacer(),
              // 整组保留：判错兜底，组内每张各输出一份。再点取消。
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _toggleKeepAll,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _keepAll
                            ? LucideIcons.squareCheckBig
                            : LucideIcons.squareCheck,
                        size: 14,
                        color: _keepAll
                            ? AppColors.accent
                            : AppColors.textTertiary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _keepAll ? '整组保留中（点取消）' : '整组保留',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: _keepAll
                              ? AppColors.accent
                              : AppColors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // 缩略图并排：一眼判断「是不是真的同一张」。
          SizedBox(
            height: 148,
            child: Row(
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(child: _itemThumb(items[i])),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 单张缩略图：当前保留项画紫框 + 角标；点它换保留项，长按/放大镜看大图。
  Widget _itemThumb(MergePlanItem item) {
    final isKeep = _keepAll || _keepId == item.id;
    final brief = ImageBrief(
      id: item.id,
      width: item.width,
      height: item.height,
      fileSize: item.fileSize,
      thumbnailUrl: item.thumbnailUrl,
    );
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: widget.busy ? null : () => _pick(item),
      onLongPress: () => _zoom(item),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isKeep ? AppColors.accent : Colors.transparent,
            width: 2,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: AppColors.surfaceHigh),
              IdThumb(
                imageId: item.id,
                client: widget.client,
                brief: brief,
                size: 800,
              ),
              // 放大镜：看大图入口（点缩略图本体是换保留项）。
              Positioned(
                top: 4,
                left: 4,
                child: _ZoomButton(onTap: () => _zoom(item)),
              ),
              if (isKeep && !_keepAll)
                const Positioned(
                  top: 4,
                  right: 4,
                  child: _KeepMark(),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 缩略图左上角的放大镜按钮：点开大图（不影响保留项选择）。
class _ZoomButton extends StatelessWidget {
  const _ZoomButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.45),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.all(4),
          child: Icon(
            LucideIcons.zoomIn,
            size: 12,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}

/// 保留项右上角的对勾角标。
class _KeepMark extends StatelessWidget {
  const _KeepMark();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: const BoxDecoration(
        color: AppColors.accent,
        shape: BoxShape.circle,
      ),
      child: const Icon(LucideIcons.check, size: 10, color: Colors.white),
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

class _Badge extends StatelessWidget {
  const _Badge(this.text, this.color);

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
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
