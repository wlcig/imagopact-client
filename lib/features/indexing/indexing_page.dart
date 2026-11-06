import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:clock/clock.dart';

import '../../core/api_client.dart';
import '../../core/keyboard.dart';
import '../../core/providers.dart';
import '../../core/system_api.dart';
import '../../core/theme.dart';
import '../../models/scan.dart';
import '../../models/task.dart';
import '../../widgets/pager_bar.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 索引与进度页（前端需求 2）：分阶段进度（扫描 → 色彩 → 向量 → 打标 → 图集重算）、
/// 手动触发扫描（增量 / 全量 / 单目录）、扫描根目录管理、任务列表与取消。
class IndexingPage extends ConsumerStatefulWidget {
  const IndexingPage({super.key, this.active = true});

  /// 页面是否可见：不可见时停止轮询，避免后台空转。
  final bool active;

  @override
  ConsumerState<IndexingPage> createState() => _IndexingPageState();
}

class _IndexingPageState extends ConsumerState<IndexingPage>
    with WidgetsBindingObserver {
  late final SystemApi _api = ref.read(systemApiProvider);

  Timer? _pollTimer;

  /// 有一轮静默刷新正在飞：慢网下别把请求堆起来（否则旧响应还会盖新进度）。
  bool _refreshing = false;

  /// 应用是否在前台。熄屏 / 切到后台时停轮询，回来再补一次。
  bool _foreground = true;

  /// 轮询节拍计数：空闲时降频到约 9 秒一次。
  int _tick = 0;

  ScanStatus? _status;
  List<ScanJob> _jobs = const [];
  List<ScanRoot> _roots = const [];

  // ---------------- 处理任务 ----------------
  List<ProcessJob> _processJobs = const [];
  TaskType _jobType = TaskType.metadata;
  TaskScope _jobScope = TaskScope.failed;

  // ---------------- 失败明细 ----------------
  /// 每页条数（需求：10 条一页）。
  static const int _failurePageSize = 10;

  TaskType? _failureType;

  TaskFailureSummary _failureSummary = const TaskFailureSummary();
  List<TaskFailure> _failures = const [];

  /// 接口只给「下一页」的游标，回看上一页要靠把每页入口游标记下来：
  /// `_failureCursors[0]` 恒为 null（第一页），每加载完一页就把下一页游标压进去。
  final List<String?> _failureCursors = [null];
  int _failurePage = 0;

  int _failureTotal = 0;
  bool _failureLoading = false;
  bool _failureBusy = false;
  ApiException? _failureError;

  /// 失败明细的代际：切类型 / 重置分页时 +1，用来丢弃在途的旧响应。
  int _failureGen = 0;
  int? _failureInFlightGen;

  // ---------------- 未入库文件 ----------------
  /// 最近一次**已结束**扫描任务里「扫到但未能入库」的文件明细。
  ///
  /// 走便捷入口 `GET /api/scan/skipped`（v1.72.18）：后端自己挑最近一次
  /// 非 running 的任务——运行中任务的明细还在陆续写入，拿它当答案只会
  /// 得到半成品，所以不再由客户端从任务列表里挑 id。
  static const int _skippedPageSize = 10;

  /// 明细所属的扫描任务 id（响应带回）；0 表示还没有任何扫描历史。
  int _skippedJobId = 0;

  /// 该任务的状态标签（success / cancelled / failed）。
  String _skippedJobStatus = '';

  /// 计数有、明细没有：任务跑在明细功能（v1.72.13）之前的版本上。
  bool _skippedDetailIncomplete = false;
  List<ScanSkippedFile> _skippedFiles = const [];
  int _skippedPage = 0;
  int _skippedTotal = 0;

  /// 任务的 skipped_count（计数永远准确；与 total 的差值即未留痕部分）。
  int _skippedCount = 0;
  bool _skippedTruncated = false;
  bool _skippedLoading = false;
  ApiException? _skippedError;

  /// 接口只给「下一页」游标，回看上一页要自己记每页入口游标。
  final List<String?> _skippedCursors = [null];

  /// 在途响应的代际：任务切换 / 重置分页时 +1。
  int _skippedGen = 0;
  int? _skippedInFlightGen;

  bool get _skippedHasPrev => _skippedPage > 0;

  bool get _skippedHasNext =>
      (_skippedPage + 1) * _skippedPageSize < _skippedTotal;

  bool get _failureHasPrev => _failurePage > 0;

  /// 末页判定**只看总数**：后端在最后一页也会照常返回游标，
  /// 只看游标会多出一个「下一页」，点下去是空页。
  bool get _failureHasNext =>
      (_failurePage + 1) * _failurePageSize < _failureTotal;

  bool _loading = true;
  ApiException? _error;

  /// 有触发 / 取消 / 增删等写操作在飞，期间禁用按钮避免重复提交。
  bool _actionBusy = false;

  /// 已发出取消请求、等后端真正停下。
  ///
  /// 取消是「请求」不是「立即停」：后端要把手头这批处理完才退出，
  /// 期间 `/api/scan/status` 仍是 busy，按钮若照旧可点就会让人反复点。
  bool _cancelRequested = false;

  /// 本地「取消中」的开始时刻。配合 [_cancelConfirmWindow] 做超时兜底，
  /// 避免请求没送达后端时（网络异常 / 后端挂了）按钮被永久锁死。
  DateTime? _cancelRequestedAt;

  /// 本地取消标记的确认窗口：后端真收到取消的话，任务列表的
  /// `cancel_requested` 会在一两轮轮询内出现（取消请求本身 6s 超时 +
  /// 轮询 3s，留足余量）。超窗仍未见 → 判定请求未送达，恢复操作按钮。
  static const _cancelConfirmWindow = Duration(seconds: 15);

  /// 取消是否正在生效：本地标记，或任务列表里已有 `cancel_requested`。
  bool get _cancelling =>
      _cancelRequested ||
      _jobs.any((job) => job.running && job.cancelRequested);

  /// 后端是否已确认收到取消（任务列表里可见）。
  bool get _backendCancelling =>
      _jobs.any((job) => job.running && job.cancelRequested);

  /// 本地「取消中」是否已超窗仍未获后端确认。
  bool get _cancelTimedOut {
    if (!_cancelRequested || _backendCancelling) return false;
    final at = _cancelRequestedAt;
    if (at == null) return false;
    return clock.now().difference(at) > _cancelConfirmWindow;
  }

  static const _pollInterval = Duration(seconds: 3);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadAll());
    if (widget.active) _startPolling();
  }

  @override
  void didUpdateWidget(covariant IndexingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      if (_foreground) _startPolling();
      unawaited(_refreshLive());
    } else if (!widget.active && oldWidget.active) {
      _stopPolling();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 原来没有这个回调：按 Home / 熄屏后仍然每 3 秒打三个请求，
    // 既费电又在回前台时留下一堆排队响应。
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (foreground) {
      if (widget.active) {
        _startPolling();
        unawaited(_refreshLive());
      }
    } else {
      _stopPolling();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopPolling();
    super.dispose();
  }

  // ---------------- 轮询 ----------------

  void _startPolling() {
    _pollTimer?.cancel();
    _tick = 0;
    _pollTimer = Timer.periodic(_pollInterval, (_) => _onTick());
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _onTick() {
    _tick++;
    if (_actionBusy) return;
    // busy 为 false（空闲）时放慢到约 9 秒刷新一次，省电又够用。
    final busy = _status?.busy ?? true;
    if (!busy && _tick % 3 != 0) return;
    unawaited(_refreshLive());
  }

  /// 轮询用的静默刷新：只取进度与任务列表，失败不打扰用户。
  Future<void> _refreshLive() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final wasBusy = _status?.busy ?? false;
      // 三个请求并发：原来逐个 await，一轮就是 3×RTT，慢网下进度条会「一跳一跳」。
      final values = await Future.wait<Object>([
        _api.scanStatus(),
        _api.scanJobs(),
        _api.processJobs(limit: 20),
      ]);
      if (!mounted) return;
      final status = values[0] as ScanStatus;
      var cancelExpired = false;
      setState(() {
        _status = status;
        _jobs = values[1] as List<ScanJob>;
        _processJobs = values[2] as List<ProcessJob>;
        // 任务真的停下（完成 / 取消生效）→ 清掉「取消中」。
        if (!status.busy) {
          _cancelRequested = false;
          _cancelRequestedAt = null;
        }
        // 超窗兜底：本地标记迟迟没等来后端 cancel_requested，多半是
        // 请求没送达（网络异常 / 后端没跑起来）。恢复按钮让用户能重试，
        // 而不是永远盯着「取消中…」。后端已确认（_backendCancelling）则
        // 不受窗口限制——那是在等当前批次跑完，属正常等待。
        if (_cancelTimedOut) {
          _cancelRequested = false;
          _cancelRequestedAt = null;
          cancelExpired = true;
        }
      });
      if (cancelExpired) {
        _snack('取消请求未生效（后端未确认），已恢复操作，可重试取消', error: true);
      }
      // 失败明细不再每轮补拉：原来用 `_failures.isEmpty` 当条件，没有失败时
      // 它永远是空 —— 于是每 3 秒多打一个永不变的请求。现在只在
      // 「busy 由 true 翻 false」那一拍统一补齐（含根目录统计）。
      if (wasBusy && !status.busy) unawaited(_afterTaskStopped());
    } on Object {
      // 轮询失败保持上一次状态，避免界面闪烁。这里连解析错误一起吞：
      // 静默刷新不该因为字段形状变化把异常抛到 zone 里。
      // 但「取消中」不能被网络故障无限期锁住：超窗即恢复操作。
      if (mounted && _cancelTimedOut) {
        setState(() {
          _cancelRequested = false;
          _cancelRequestedAt = null;
        });
        _snack('网络异常，取消请求未确认，已恢复操作，可重试', error: true);
      }
    } finally {
      _refreshing = false;
    }
  }

  /// 任务刚结束 / 刚被取消：补齐轮询里不包含的数据。
  Future<void> _afterTaskStopped() async {
    await _refreshRoots();
    if (!mounted) return;
    // 这一轮可能新增了失败图片 / 未入库文件，重置到第一页重新取。
    _resetFailures();
    await _loadFailurePage(0, quiet: true);
    await _syncSkippedFiles(quiet: true);
  }

  // ---------------- 加载 / 刷新 ----------------

  Future<void> _loadAll() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await _refreshAll();
    // 兜底：任何路径都不能让页面永久停在加载态。
    if (mounted && _loading) setState(() => _loading = false);
  }

  Future<void> _refreshAll() async {
    try {
      final values = await Future.wait<Object>([
        _api.scanStatus(),
        _api.scanJobs(),
        _api.scanRoots(),
        _api.processJobs(limit: 20),
      ]);
      if (!mounted) return;
      setState(() {
        _status = values[0] as ScanStatus;
        _jobs = values[1] as List<ScanJob>;
        _roots = values[2] as List<ScanRoot>;
        _processJobs = values[3] as List<ProcessJob>;
        _error = null;
        _loading = false;
      });
      _resetFailures();
      unawaited(_loadFailurePage(0, quiet: true));
      unawaited(_syncSkippedFiles(quiet: true));
    } on ApiException catch (e) {
      if (!mounted) return;
      if (_status == null) {
        setState(() {
          _error = e;
          _loading = false;
        });
      } else {
        setState(() => _loading = false);
        _snack('刷新失败：${e.display}', error: true);
      }
    } on Object catch (e) {
      // 解析 / 类型错误也必须收敛，否则 _loading 永远是 true，
      // 页面只能看到转圈，连「刷新」都救不回来（见 ScanStatus.job 的历史坑）。
      if (!mounted) return;
      final error = ApiException('parse_error', '数据解析失败：$e');
      if (_status == null) {
        setState(() {
          _error = error;
          _loading = false;
        });
      } else {
        setState(() => _loading = false);
        _snack('刷新失败：${error.message}', error: true);
      }
    }
  }

  Future<void> _refreshRoots() async {
    try {
      final roots = await _api.scanRoots();
      if (!mounted) return;
      setState(() => _roots = roots);
    } on Object {
      // 根目录刷新失败静默处理（含解析错误）。
    }
  }

  // ---------------- 操作 ----------------

  Future<void> _trigger({int? rootId}) async {
    if (_actionBusy) return;
    setState(() {
      _actionBusy = true;
      // 新任务开始，上一次的「取消中」不再适用。
      _cancelRequested = false;
      _cancelRequestedAt = null;
    });
    try {
      await _api.triggerScan(rootId: rootId);
      if (!mounted) return;
      _snack(rootId != null ? '已触发该目录扫描' : '已触发扫描');
      await _refreshLive();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('触发失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _cancelScan() async {
    final ok = await _confirm(
      title: '取消当前扫描？',
      message: '已索引内容会保留，再次触发即断点续跑。'
          '当前批次正在处理的图片会先跑完，其余批次不再开始。',
      confirmText: '取消扫描',
      danger: true,
    );
    if (ok != true || !mounted) return;
    // 乐观切换 + 请求放到后台：`/api/scan/cancel` 只置取消标志，
    // 后端要等当前批次处理完才真正退出——接口本身可能迟迟不返回。
    // 原来 await 这个请求会把整页按钮（触发 / 刷新 / 根目录操作）一起锁住，
    // 用户只能盯着「取消中…」等后端跑完，正是「取消要等处理完」的由来。
    setState(() {
      _cancelRequested = true;
      _cancelRequestedAt = clock.now();
    });
    _snack('已提交取消请求，当前批次跑完即停');
    unawaited(_sendCancel());
  }

  /// 真正把取消请求发出去；不阻塞界面，结果只影响提示文案。
  Future<void> _sendCancel() async {
    try {
      // 单独给 6 秒上限：取消是「尽力而为」的写操作，比默认 12 秒更短，
      // 超时也要继续看轮询——请求可能已经到达，只是后端还没停止。
      await _api.cancelScan().timeout(const Duration(seconds: 6));
    } on Object {
      if (!mounted) return;
      _snack('取消请求未收到确认（超时或网络异常），仍在等后端停止', error: true);
    }
    if (!mounted) return;
    await _refreshLive();
  }

  Future<void> _toggleRoot(ScanRoot root, bool value) async {
    setState(() => _actionBusy = true);
    try {
      await _api.updateScanRoot(root.id, enabled: value);
      if (!mounted) return;
      await _refreshRoots();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('${value ? '启用' : '停用'}失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _addRoot() async {
    final result = await showDialog<_NewRoot>(
      context: context,
      builder: (_) => const _AddRootDialog(),
    );
    if (result == null || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await _api.addScanRoot(
        result.path,
        displayName: result.displayName.isEmpty ? null : result.displayName,
        recursive: result.recursive,
        includeHidden: result.includeHidden,
        enabled: result.enabled,
        excludePatterns: result.excludePatterns,
      );
      if (!mounted) return;
      _snack('已添加根目录');
      await _refreshRoots();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('添加失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _deleteRoot(ScanRoot root) async {
    final ok = await _confirm(
      title: '删除根目录？',
      message: '将从扫描范围移除「${root.label}」，已索引内容不会被删除。',
      confirmText: '删除',
      danger: true,
    );
    if (ok != true || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await _api.deleteScanRoot(root.id);
      if (!mounted) return;
      _snack('已删除根目录');
      await _refreshRoots();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('删除失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _cancelJob(ScanJob job) async {
    setState(() => _actionBusy = true);
    try {
      await _api.cancelScanJob(job.id);
      if (!mounted) return;
      _snack('已请求取消任务 #${job.id}');
      await _refreshLive();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('取消失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _deleteJob(ScanJob job) async {
    final ok = await _confirm(
      title: '删除任务记录？',
      message: '仅删除任务 #${job.id} 的记录，不影响已索引内容。',
      confirmText: '删除',
      danger: true,
    );
    if (ok != true || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await _api.deleteScanJob(job.id);
      if (!mounted) return;
      _snack('已删除任务记录');
      await _refreshLive();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('删除失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  /// 一键清空扫描任务记录。
  ///
  /// 接口只有单条删除（没有批量端点），这里串行删完：并发删既没必要，也容易
  /// 把后端的清理任务打堆。还在跑 / 排队的任务先请求取消——直接删记录会让
  /// 「扫描中」凭空消失，但扫描线程还在跑；取消失败不阻断删除。
  Future<void> _deleteAllJobs() async {
    final jobs = List<ScanJob>.of(_jobs);
    if (jobs.isEmpty) return;
    final active = jobs.where((j) => j.running).length;
    final ok = await _confirm(
      title: '清空扫描任务记录？',
      message: active > 0
          ? '共 ${jobs.length} 条记录，其中 $active 条正在运行（会先取消）。只删记录，不影响已索引内容。'
          : '共 ${jobs.length} 条记录。只删记录，不影响已索引内容。',
      confirmText: '清空',
      danger: true,
    );
    if (ok != true || !mounted) return;

    setState(() => _actionBusy = true);
    var deleted = 0;
    var failed = 0;
    try {
      for (final job in jobs) {
        if (job.running) {
          try {
            await _api.cancelScanJob(job.id);
          } on ApiException {
            // 取消失败（已经结束 / 已取消）就照常删。
          }
        }
        try {
          await _api.deleteScanJob(job.id);
          deleted++;
        } on ApiException {
          failed++;
        }
      }
      if (!mounted) return;
      _snack(
        failed == 0 ? '已清空 $deleted 条任务记录' : '已删除 $deleted 条，$failed 条失败',
        error: failed > 0,
      );
      await _refreshLive();
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<bool?> _confirm({
    required String title,
    required String message,
    required String confirmText,
    bool danger = false,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('返回'),
          ),
          FilledButton(
            style: danger
                ? FilledButton.styleFrom(backgroundColor: AppColors.danger)
                : null,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmText),
          ),
        ],
      ),
    );
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: TextStyle(
              color: error ? AppColors.danger : AppColors.textPrimary,
            ),
          ),
        ),
      );
  }

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('索引与进度'),
        actions: [
          IconButton(
            onPressed: _refreshAll,
            icon: const Icon(LucideIcons.refreshCw),
            tooltip: '刷新',
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading && _status == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null && _status == null) {
      return _StatusView(
        icon: error.isNetworkIssue
            ? LucideIcons.cloudOff
            : LucideIcons.alertCircle,
        title: error.isNetworkIssue ? '服务未连接' : '加载失败（${error.code}）',
        message: error.message,
        onRetry: _loadAll,
      );
    }
    final status = _status;
    if (status == null) {
      return _StatusView(
        icon: LucideIcons.refreshCw,
        title: '暂无进度数据',
        message: '稍后重试，或检查后端服务是否可用。',
        onRetry: _loadAll,
      );
    }

    return RefreshIndicator(
      onRefresh: _refreshAll,
      color: AppColors.accent,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
        children: [
          _overviewCard(status, _jobs),
          const SizedBox(height: 18),
          _phaseCard(status, _jobs),
          const SizedBox(height: 18),
          _processJobsCard(),
          const SizedBox(height: 18),
          _failuresCard(),
          const SizedBox(height: 18),
          _skippedFilesCard(),
          const SizedBox(height: 18),
          _rootsCard(),
          const SizedBox(height: 18),
          _jobsCard(),
        ],
      ),
    );
  }

  Widget _overviewCard(ScanStatus status, List<ScanJob> jobs) {
    final busy = status.busy;
    final cancelling = busy && _cancelling;
    final job = status.job;
    // 任务结束后 status 的 job 就变 null 了，副标题退回任务历史里的最近一条，
    // 免得「当前任务」卡片在刚跑完时什么任务都指不出来。
    final latest = jobs.isEmpty ? null : jobs.first;
    return _Card(
      title: '当前任务',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                busy ? LucideIcons.refreshCw : LucideIcons.checkCircle2,
                size: 22,
                color: cancelling
                    ? AppColors.textSecondary
                    : busy
                    ? AppColors.accent
                    : AppColors.ok,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _statusHeadline(status, cancelling: cancelling),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (job != null)
                          '任务 #${job.id} · ${job.stageLabel}'
                        else if (latest != null)
                          '最近任务 #${latest.id} · ${latest.stageLabel}',
                        if (status.elapsedSeconds != null)
                          '已用 ${_formatDuration(status.elapsedSeconds!)}',
                        // 处理阶段自己的耗时（后端 processing.elapsed_seconds）：
                        // 扫描 + 处理是两段，混成「已用」看不出卡在哪一段。
                        if (status.processingElapsedSeconds != null)
                          '其中处理 ${_formatDuration(status.processingElapsedSeconds!)}',
                        if (status.etaSeconds != null)
                          '预计剩余 ${_formatDuration(status.etaSeconds!)}',
                        '更新于 ${_formatRelative(status.updatedAt)}',
                      ].join(' · '),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              FilledButton.icon(
                onPressed: (_actionBusy || cancelling)
                    ? null
                    : () => _trigger(),
                icon: const Icon(LucideIcons.play),
                label: const Text('触发扫描'),
              ),
              OutlinedButton.icon(
                onPressed: (busy && !_actionBusy && !cancelling)
                    ? _cancelScan
                    : null,
                icon: cancelling
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(LucideIcons.stopCircle),
                label: Text(cancelling ? '取消中…' : '取消扫描'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            '每次触发都先全量遍历目录、再按 文件大小 + 修改时间 判定是否需要重新索引，'
            '已完成的图片不会重复处理，中断后再次触发即断点续跑。',
            style: TextStyle(
              fontSize: 12,
              color: AppColors.textTertiary,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _phaseCard(ScanStatus status, List<ScanJob> jobs) {
    final scanRow = _scanRow(status, jobs);
    final finalizePending = status.finalizeTotal > status.finalizeDone
        ? status.finalizeTotal - status.finalizeDone
        : 0;
    final finalize = StageCounter(
      pending: finalizePending,
      done: status.finalizeDone,
    );
    return _Card(
      title: '分阶段进度',
      // 后端 `processing.total`（本次处理总数）：四段进度都以它为分母，
      // 摆在标题旁比塞进每行 detail 更省高度。
      trailing: status.processingTotalCount > 0
          ? Text(
              '处理总数 ${status.processingTotalCount} 张',
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textTertiary,
              ),
            )
          : null,
      child: Column(
        children: [
          _PhaseRow(
            icon: LucideIcons.compass,
            title: '扫描',
            active: status.scanning,
            trailing: scanRow.trailing,
            trailingColor: scanRow.color,
            detail: scanRow.detail,
          ),
          const Divider(height: 1),
          _counterRow(LucideIcons.palette, '色彩', status.color),
          const Divider(height: 1),
          // v1.71.0 起处理阶段多了「感知哈希」。原来只画 色彩 / 向量 / 打标，
          // 四段里少一段 → 进度百分比与阶段行都对不上后端。
          _counterRow(LucideIcons.fingerprint, '感知哈希', status.phash),
          const Divider(height: 1),
          _counterRow(LucideIcons.network, '向量', status.embedding),
          const Divider(height: 1),
          _counterRow(LucideIcons.tag, '打标', status.tag),
          const Divider(height: 1),
          _PhaseRow(
            icon: LucideIcons.layoutGrid,
            title: '图集重算',
            progress: finalize.progress,
            trailing: finalize.isIdle
                ? '已完成'
                : '${(finalize.progress * 100).round()}%',
            trailingColor: finalize.isIdle ? AppColors.ok : AppColors.accent,
            detail: finalize.total == 0
                ? '暂无任务'
                : '已完成 ${finalize.done}/${finalize.total}',
          ),
        ],
      ),
    );
  }

  Widget _counterRow(IconData icon, String title, StageCounter counter) {
    return _PhaseRow(
      icon: icon,
      title: title,
      progress: counter.progress,
      trailing: counter.isIdle ? '已完成' : '${(counter.progress * 100).round()}%',
      trailingColor: counter.isIdle ? AppColors.ok : AppColors.accent,
      detail: _counterDetail(counter),
      failed: counter.failed,
    );
  }

  // ---------------- 处理任务 ----------------

  Future<void> _createProcessJob() async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final job = await _api.createProcessJob(type: _jobType, scope: _jobScope);
      if (!mounted) return;
      _snack(
        '任务 #${job.id} 已创建'
        '${job.status == 'pending' ? '（排队中，等前一个任务结束）' : '并开始处理'}',
      );
      await _refreshLive();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('创建任务失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _jobAction(ProcessJob job, String action) async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      await _api.processJobAction(job.id, action);
      if (!mounted) return;
      _snack('任务 #${job.id} 已${_actionLabel(action)}');
      await _refreshLive();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('操作失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  static String _actionLabel(String action) => switch (action) {
    'start' => '启动',
    'pause' => '暂停',
    'resume' => '继续',
    'cancel' => '取消',
    _ => action,
  };

  Future<void> _deleteProcessJob(ProcessJob job) async {
    final ok = await _confirm(
      title: '删除任务记录？',
      message: '仅删除任务 #${job.id} 的记录，已处理的图片结果保留。',
      confirmText: '删除',
      danger: true,
    );
    if (ok != true || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await _api.deleteProcessJob(job.id);
      if (!mounted) return;
      _snack('任务记录已删除');
      await _refreshLive();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('删除失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  // ---------------- 失败明细 ----------------

  /// 回到第一页（换类型 / 刷新 / 重试后调用），随后由调用方取第 0 页。
  void _resetFailures() {
    _failureCursors
      ..clear()
      ..add(null);
    _failurePage = 0;
    // 换了类型 / 重置分页：在途响应作废，否则旧类型的结果会写进新视图
    // （下拉显示「元数据」，列表却是「色彩」的失败项）。
    _failureGen++;
  }

  /// 加载第 [page] 页（从 0 开始）。分页靠按钮驱动，不做滚动自动加载。
  Future<void> _loadFailurePage(int page, {bool quiet = false}) async {
    final gen = _failureGen;
    // 同一代内防重入；跨代（刚切了类型）必须放行——否则新的这次会被
    // 旧请求的 busy 挡回去，新视图永远停在空列表。
    if (_failureLoading && _failureInFlightGen == gen) return;
    _failureInFlightGen = gen;
    final cursor = page < _failureCursors.length ? _failureCursors[page] : null;
    setState(() {
      _failureLoading = true;
      if (!quiet) _failureError = null;
    });
    try {
      final result = await _api.taskFailures(
        type: _failureType,
        limit: _failurePageSize,
        cursor: cursor,
      );
      if (!mounted || gen != _failureGen) return;
      setState(() {
        _failures = result.items;
        _failureTotal = result.total;
        _failureSummary = result.summary;
        _failurePage = page;
        // 记下下一页入口；没有下一页了就把后面的历史游标截掉。
        if (result.cursor != null && result.cursor!.isNotEmpty) {
          if (page + 1 < _failureCursors.length) {
            _failureCursors[page + 1] = result.cursor;
            _failureCursors.removeRange(page + 2, _failureCursors.length);
          } else {
            _failureCursors.add(result.cursor);
          }
        } else if (page + 1 < _failureCursors.length) {
          _failureCursors.removeRange(page + 1, _failureCursors.length);
        }
        _failureLoading = false;
        _failureError = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _failureLoading = false;
        if (!quiet) _failureError = e;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _failureLoading = false;
        if (!quiet) _failureError = ApiException('parse_error', '数据解析失败：$e');
      });
    }
  }

  Future<void> _retryFailures() async {
    final type = _failureType;
    if (type == null || _failureBusy) return;
    setState(() => _failureBusy = true);
    try {
      // v1.72.12 起重试一律连同跳过项复位，响应带回连带复位的跳过数。
      final result = await _api.retryFailures(type);
      if (!mounted) return;
      final skippedPart = result.skipped > 0 ? '，另复位跳过 ${result.skipped} 张' : '';
      _snack(
        result.jobId > 0
            ? '已重置 ${result.reset} 张$skippedPart，任务 #${result.jobId} 已开始重跑'
            : '已重置 ${result.reset} 张$skippedPart'
                  '${result.note.isEmpty ? '' : '：${result.note}'}',
      );
      await _refreshLive();
      // 重跑后失败列表整体变了，回到第一页重取。
      _resetFailures();
      await _loadFailurePage(0);
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('重试失败：${e.display}', error: true);
    } finally {
      if (mounted) setState(() => _failureBusy = false);
    }
  }

  // ---------------- 未入库文件 ----------------

  /// 重新对齐到后端挑的「最近一次已结束扫描」：任务换了就重置分页。
  ///
  /// 静默刷新（[quiet]）下先探一次任务是否变化不划算——接口本身只读一次
  /// 就能同时拿到任务 id 与明细，直接重取第一页即可。
  Future<void> _syncSkippedFiles({bool quiet = false}) async {
    if (quiet && _skippedLoading) return;
    await _loadSkippedPage(0, quiet: quiet);
  }

  void _resetSkippedFiles() {
    _skippedCursors
      ..clear()
      ..add(null);
    _skippedPage = 0;
    _skippedGen++;
  }

  Future<void> _loadSkippedPage(int page, {bool quiet = false}) async {
    final gen = _skippedGen;
    if (_skippedLoading && _skippedInFlightGen == gen) return;
    _skippedInFlightGen = gen;
    final cursor = page < _skippedCursors.length ? _skippedCursors[page] : null;
    setState(() {
      _skippedLoading = true;
      if (!quiet) _skippedError = null;
    });
    try {
      final result = await _api.latestSkippedFiles(
        limit: _skippedPageSize,
        cursor: cursor,
      );
      if (!mounted || gen != _skippedGen) return;
      setState(() {
        _skippedJobId = result.scanJobId;
        _skippedJobStatus = result.scanJobStatusLabel;
        _skippedDetailIncomplete = result.detailIncomplete;
        _skippedFiles = result.items;
        _skippedTotal = result.total;
        _skippedCount = result.skippedCount;
        _skippedTruncated = result.truncated;
        _skippedPage = page;
        if (result.cursor != null && result.cursor!.isNotEmpty) {
          if (page + 1 < _skippedCursors.length) {
            _skippedCursors[page + 1] = result.cursor;
            _skippedCursors.removeRange(page + 2, _skippedCursors.length);
          } else {
            _skippedCursors.add(result.cursor);
          }
        } else if (page + 1 < _skippedCursors.length) {
          _skippedCursors.removeRange(page + 1, _skippedCursors.length);
        }
        _skippedLoading = false;
        _skippedError = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _skippedLoading = false;
        if (!quiet) _skippedError = e;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _skippedLoading = false;
        if (!quiet) _skippedError = ApiException('parse_error', '数据解析失败：$e');
      });
    }
  }

  /// 「未入库文件」卡片：最近一次**已结束**扫描任务中扫到但未能入库的文件明细。
  Widget _skippedFilesCard() {
    final hasHistory = _skippedJobId > 0;
    return _Card(
      title: '未入库文件',
      trailing: hasHistory
          ? TextButton.icon(
              onPressed: _skippedLoading
                  ? null
                  : () {
                      _resetSkippedFiles();
                      unawaited(_loadSkippedPage(0));
                    },
              icon: const Icon(LucideIcons.refreshCw, size: 16),
              label: const Text('刷新'),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '最近一次扫描中扫到（计入扫描数）但未能入库的文件：损坏或出错。'
            '运行中的扫描不统计，明细随任务删除一并清理。',
            style: const TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
          ),
          const SizedBox(height: 6),
          if (_skippedError != null)
            _ErrorRow(
              message: _skippedError!.message,
              onRetry: () {
                _resetSkippedFiles();
                unawaited(_loadSkippedPage(0));
              },
            )
          else if (!hasHistory)
            _EmptyHint(
              icon: _skippedLoading ? LucideIcons.loader : LucideIcons.folderX,
              text: _skippedLoading
                  ? '正在加载未入库明细…'
                  : '还没有扫描记录，触发一次扫描后这里会显示结果。',
            )
          else ...[
            Text(
              '任务 #$_skippedJobId'
              '${_skippedJobStatus.isEmpty ? '' : '（$_skippedJobStatus）'}'
              ' · 未入库 $_skippedCount',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            // 老任务（明细功能上线前）只留了计数，没有文件路径——别说成「一切正常」。
            if (_skippedDetailIncomplete)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(
                      LucideIcons.info,
                      size: 14,
                      color: AppColors.textTertiary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '这个任务跑在明细功能上线前的版本上，只记录了 $_skippedCount 条'
                      '未入库计数，没有保留文件路径。重新扫描一次即可看到明细。',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ),
                ],
              )
            else if (_skippedFiles.isEmpty)
              _EmptyHint(
                icon: _skippedLoading
                    ? LucideIcons.loader
                    : LucideIcons.checkCircle2,
                text: _skippedLoading
                    ? '正在加载未入库明细…'
                    : _skippedCount > 0
                    ? '共 $_skippedCount 条未入库，但明细已随任务清理。'
                    : '这个任务没有未入库的文件，一切正常。',
              )
            else ...[
              Column(
                children: [
                  for (var i = 0; i < _skippedFiles.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    _skippedRow(_skippedFiles[i]),
                  ],
                ],
              ),
              if (_skippedHasPrev || _skippedHasNext)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _skippedPager(),
                ),
              if (_skippedCount > _skippedTotal)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _skippedTruncated
                        ? '共 $_skippedCount 条，明细最多保留 500 条'
                              '（当前 $_skippedTotal 条）。'
                        : '共 $_skippedCount 条，明细仅保留最近 $_skippedTotal 条'
                              '（随任务删除清理）。',
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _skippedRow(ScanSkippedFile item) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.filePath,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textPrimary,
                  ),
                ),
                if (item.detail.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    item.detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
                if (item.createdAt.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    '记录于 ${_formatDateTime(DateTime.tryParse(item.createdAt))}',
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          _MiniChip(
            text: item.reasonLabel,
            icon: item.corrupt ? LucideIcons.fileWarning : LucideIcons.alertCircle,
          ),
        ],
      ),
    );
  }

  Widget _skippedPager() {
    final start = _skippedPage * _skippedPageSize + 1;
    final end = _skippedPage * _skippedPageSize + _skippedFiles.length;
    final pages = _skippedTotal > 0
        ? (_skippedTotal / _skippedPageSize).ceil()
        : null;
    return Column(
      children: [
        PagerBar(
          page: _skippedPage + 1,
          pageCount: pages,
          total: _skippedTotal > 0 ? _skippedTotal : null,
          pageSize: _skippedPageSize,
          loading: _skippedLoading,
          onPrev: _skippedHasPrev
              ? () => unawaited(_loadSkippedPage(_skippedPage - 1))
              : null,
          onNext: _skippedHasNext
              ? () => unawaited(_loadSkippedPage(_skippedPage + 1))
              : null,
        ),
        if (_skippedTotal > 0) ...[
          const SizedBox(height: 6),
          Text(
            '第 $start–$end 条 / 共 $_skippedTotal',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ],
    );
  }

  Widget _processJobsCard() {
    return _Card(
      title: '处理任务',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<TaskType>(
                value: _jobType,
                underline: const SizedBox.shrink(),
                borderRadius: BorderRadius.circular(12),
                items: [
                  for (final type in TaskType.values)
                    DropdownMenuItem(value: type, child: Text(type.label)),
                ],
                onChanged: _actionBusy
                    ? null
                    : (value) => setState(() => _jobType = value ?? _jobType),
              ),
              DropdownButton<TaskScope>(
                value: _jobScope,
                underline: const SizedBox.shrink(),
                borderRadius: BorderRadius.circular(12),
                items: [
                  for (final scope in TaskScope.values)
                    DropdownMenuItem(value: scope, child: Text(scope.label)),
                ],
                onChanged: _actionBusy
                    ? null
                    : (value) => setState(() => _jobScope = value ?? _jobScope),
              ),
              FilledButton.icon(
                onPressed: _actionBusy ? null : _createProcessJob,
                icon: const Icon(LucideIcons.plus, size: 18),
                label: const Text('创建任务'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '每个任务只对应一种类型，创建后自动开始（同一时刻只跑一个，其余排队）；'
            '「${_jobScope.label}」：${_jobScope.description}。',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textTertiary,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          if (_processJobs.isEmpty)
            const _EmptyHint(
              icon: LucideIcons.listChecks,
              text: '还没有处理任务。选类型与范围后点「创建任务」。',
            )
          else
            // 每条任务单独一张圆角小卡（自带上边距），边界清晰：整个列表
            // 才看得出是「多个独立任务」，而不是一张大卡里的几行字。
            Column(
              children: [for (final job in _processJobs) _processJobRow(job)],
            ),
        ],
      ),
    );
  }

  Widget _processJobRow(ProcessJob job) {
    final live = job.live;
    final actions = <(String, String, IconData)>[
      if (job.status == 'pending') ('start', '启动', LucideIcons.play),
      if (job.status == 'running') ('pause', '暂停', LucideIcons.pause),
      if (job.status == 'paused') ('resume', '继续', LucideIcons.play),
      if (live) ('cancel', '取消', LucideIcons.x),
    ];
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: live
              ? AppColors.accent.withValues(alpha: 0.45)
              : AppColors.outline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '#${job.id} · ${job.typeLabel}',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: live ? AppColors.accentSoft : AppColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  job.statusLabel,
                  style: TextStyle(
                    fontSize: 11,
                    color: live ? AppColors.accent : AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${job.scopeLabel} · 共 ${job.total} 张 · 成功 ${job.doneCount} · '
            '失败 ${job.failedCount}'
            '${job.error.isEmpty ? '' : ' · ${job.error}'}',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: job.progress,
              minHeight: 6,
              backgroundColor: AppColors.surfaceHigh,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                '${(job.progress * 100).round()}%',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textTertiary,
                ),
              ),
              const Spacer(),
              for (final (action, label, icon) in actions) ...[
                TextButton.icon(
                  onPressed: _actionBusy ? null : () => _jobAction(job, action),
                  icon: Icon(icon, size: 16),
                  label: Text(label),
                ),
                const SizedBox(width: 4),
              ],
              if (job.finished)
                TextButton.icon(
                  onPressed: _actionBusy ? null : () => _deleteProcessJob(job),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.danger,
                  ),
                  icon: const Icon(LucideIcons.trash2, size: 16),
                  label: const Text('删除'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _failuresCard() {
    return _Card(
      title: '任务失败明细',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<TaskType?>(
                value: _failureType,
                underline: const SizedBox.shrink(),
                borderRadius: BorderRadius.circular(12),
                items: [
                  const DropdownMenuItem<TaskType?>(child: Text('全部类型')),
                  for (final type in TaskType.values)
                    DropdownMenuItem<TaskType?>(
                      value: type,
                      child: Text(type.label),
                    ),
                ],
                onChanged: (value) {
                  setState(() => _failureType = value);
                  _resetFailures();
                  unawaited(_loadFailurePage(0));
                },
              ),
              OutlinedButton.icon(
                onPressed: _failureLoading
                    ? null
                    : () {
                        _resetFailures();
                        unawaited(_loadFailurePage(0));
                      },
                icon: const Icon(LucideIcons.refreshCw, size: 16),
                label: const Text('刷新'),
              ),
              FilledButton.tonalIcon(
                onPressed:
                    _failureBusy || _failureType == null || _failureTotal == 0
                    ? null
                    : _retryFailures,
                icon: const Icon(LucideIcons.rotateCcw, size: 16),
                label: const Text('重试该类失败'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '失败 ${_failureSummary.total} · 元数据 ${_failureSummary.metadata} · '
            '色彩 ${_failureSummary.color} · 感知哈希 ${_failureSummary.phash} · '
            '向量 ${_failureSummary.embedding} · 打标 ${_failureSummary.tag}',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '重试需要先选一个类型：会把该类失败图片重置为待处理，并自动创建任务重跑。',
            style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
          ),
          const SizedBox(height: 10),
          if (_failureError != null)
            _ErrorRow(
              message: _failureError!.message,
              onRetry: () {
                _resetFailures();
                unawaited(_loadFailurePage(0));
              },
            )
          else if (_failures.isEmpty)
            _EmptyHint(
              icon: _failureLoading
                  ? LucideIcons.loader
                  : LucideIcons.checkCircle2,
              text: _failureLoading ? '正在加载失败明细…' : '没有失败的图片，一切正常。',
            )
          else
            Column(
              children: [
                for (var i = 0; i < _failures.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _failureRow(_failures[i]),
                ],
              ],
            ),
          if (_failures.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _failurePager(),
            ),
        ],
      ),
    );
  }

  /// 分页条：上一页 / 页码（可点跳转）/ 下一页，每页 10 条（不滚动自动加载）。
  Widget _failurePager() {
    final start = _failurePage * _failurePageSize + 1;
    final end = _failurePage * _failurePageSize + _failures.length;
    final pages = _failureTotal > 0
        ? (_failureTotal / _failurePageSize).ceil()
        : null;
    return Column(
      children: [
        PagerBar(
          page: _failurePage + 1,
          pageCount: pages,
          total: _failureTotal > 0 ? _failureTotal : null,
          pageSize: _failurePageSize,
          loading: _failureLoading,
          onPrev: _failureHasPrev
              ? () => unawaited(_loadFailurePage(_failurePage - 1))
              : null,
          // 两个条件都要满足：总数说还有下一页，且后端确实给了下一页游标。
          onNext:
              (_failureHasNext && _failurePage + 1 < _failureCursors.length)
              ? () => unawaited(_loadFailurePage(_failurePage + 1))
              : null,
        ),
        if (_failureTotal > 0) ...[
          const SizedBox(height: 6),
          Text(
            '第 $start–$end 条 / 共 $_failureTotal',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textTertiary,
            ),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          _failureHasNext ? '每页 $_failurePageSize 条，按「下一页」继续' : '已经是最后一页',
          style: const TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
        ),
      ],
    );
  }

  Widget _failureRow(TaskFailure item) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '#${item.imageId} · ${item.filePath}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _failureDetailText(item),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textTertiary,
                  ),
                ),
                if (_failureMetaText(item).isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    _failureMetaText(item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _MiniChip(
                text: TaskType.labelOf(item.taskType),
                icon: LucideIcons.tag,
              ),
              const SizedBox(height: 4),
              Text(
                item.retryable
                    ? '尝试 ${item.attempts} 次 · 将自动重试'
                    : '尝试 ${item.attempts} 次 · 已停止重试',
                style: TextStyle(
                  fontSize: 10.5,
                  color: item.retryable
                      ? AppColors.textSecondary
                      : AppColors.danger,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _rootsCard() {
    return _Card(
      title: '扫描根目录',
      trailing: TextButton.icon(
        onPressed: _actionBusy ? null : _addRoot,
        icon: const Icon(LucideIcons.plus, size: 18),
        label: const Text('新增根目录'),
      ),
      child: _roots.isEmpty
          ? const _EmptyHint(
              icon: LucideIcons.folderX,
              text: '还没有配置扫描根目录，点「新增根目录」开始。',
            )
          : Column(
              children: [
                for (var i = 0; i < _roots.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _rootTile(_roots[i]),
                ],
              ],
            ),
    );
  }

  Widget _rootTile(ScanRoot root) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  root.label,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Switch(
                value: root.enabled,
                onChanged: _actionBusy
                    ? null
                    : (value) => _toggleRoot(root, value),
              ),
              PopupMenuButton<String>(
                tooltip: '更多',
                enabled: !_actionBusy,
                onSelected: (value) {
                  if (value == 'delete') unawaited(_deleteRoot(root));
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'delete', child: Text('删除根目录')),
                ],
              ),
            ],
          ),
          Text(
            root.path,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          if (root.excludePatterns.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '排除：${root.excludePatterns.join(' · ')}',
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 11.5,
                color: AppColors.textTertiary,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _MiniChip(
                text: root.recursive ? '递归子目录' : '仅当前目录',
                icon: LucideIcons.network,
              ),
              _MiniChip(
                text: root.includeHidden ? '含隐藏文件' : '忽略隐藏文件',
                icon: LucideIcons.eye,
              ),
              _MiniChip(
                text: '上次扫描 ${_formatRelative(root.lastScannedAt)}',
                icon: LucideIcons.history,
              ),
            ],
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _actionBusy ? null : () => _trigger(rootId: root.id),
            icon: const Icon(LucideIcons.play, size: 18),
            label: const Text('单独扫描'),
          ),
        ],
      ),
    );
  }

  Widget _jobsCard() {
    return _Card(
      title: '扫描任务',
      // 一键清空：接口没有批量删除，客户端串行删完（并发删容易把后端清理
      // 任务打堆，也没必要）。有空列表就不显示，避免一个点不动的按钮。
      trailing: _jobs.isEmpty
          ? null
          : TextButton.icon(
              onPressed: _actionBusy ? null : () => unawaited(_deleteAllJobs()),
              style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              icon: const Icon(LucideIcons.trash2, size: 16),
              label: const Text('清空全部'),
            ),
      child: _jobs.isEmpty
          ? const _EmptyHint(icon: LucideIcons.history, text: '还没有扫描任务记录。')
          : Column(
              children: [
                for (var i = 0; i < _jobs.length; i++) ...[
                  if (i > 0) const SizedBox(height: 12),
                  _JobTile(
                    job: _jobs[i],
                    onCancel: () => unawaited(_cancelJob(_jobs[i])),
                    onDelete: () => unawaited(_deleteJob(_jobs[i])),
                  ),
                ],
              ],
            ),
    );
  }
}

/// 顶部 / 分区的描边卡片容器。
class _Card extends StatelessWidget {
  const _Card({required this.title, required this.child, this.trailing});

  final String title;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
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
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

/// 单个阶段的进度行：标题 + 进度条 + 明细。
class _PhaseRow extends StatelessWidget {
  const _PhaseRow({
    required this.icon,
    required this.title,
    required this.trailing,
    required this.detail,
    this.progress = 1,
    this.trailingColor = AppColors.textSecondary,
    this.failed = 0,
    this.active = false,
  });

  final IconData icon;
  final String title;
  final String trailing;
  final String detail;
  final double progress;
  final Color trailingColor;
  final int failed;

  /// 扫描阶段无法预估总量：用不确定进度条表示「还在跑」。
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon,
            size: 20,
            color: active ? AppColors.accent : AppColors.textTertiary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (failed > 0) ...[
                      const SizedBox(width: 8),
                      Text(
                        '失败 $failed',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.danger,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    const Spacer(),
                    Text(
                      trailing,
                      style: TextStyle(fontSize: 12.5, color: trailingColor),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: active ? null : progress,
                    minHeight: 6,
                    color: AppColors.accent,
                    backgroundColor: AppColors.surfaceHigh,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  detail,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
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

/// 单条扫描任务。
class _JobTile extends StatelessWidget {
  const _JobTile({
    required this.job,
    required this.onCancel,
    required this.onDelete,
  });

  final ScanJob job;
  final VoidCallback onCancel;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(job);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '#${job.id}',
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 10),
              _MiniChip(text: job.triggerLabel),
              const SizedBox(width: 6),
              _MiniChip(
                text: job.statusLabel,
                color: color,
                background: color.withValues(alpha: 0.12),
              ),
              const Spacer(),
              Text(
                '阶段：${job.stageLabel}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              _CountText(label: '扫描', value: job.scannedCount),
              _CountText(label: '新增', value: job.addedCount),
              _CountText(label: '更新', value: job.updatedCount),
              _CountText(label: '缺失', value: job.missingCount),
              _CountText(
                label: '失败',
                value: job.failedCount,
                danger: job.failedCount > 0,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '开始 ${_formatDateTime(job.startedAt)}'
            '${job.finishedAt != null ? ' · 结束 ${_formatDateTime(job.finishedAt)}' : ''}',
            style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
          ),
          if (job.errorMessage != null && job.errorMessage!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  LucideIcons.alertCircle,
                  size: 15,
                  color: AppColors.danger,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    job.errorMessage!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.danger,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: job.running
                ? OutlinedButton.icon(
                    onPressed: onCancel,
                    icon: const Icon(LucideIcons.stopCircle, size: 18),
                    label: const Text('取消'),
                  )
                : TextButton.icon(
                    onPressed: onDelete,
                    icon: const Icon(LucideIcons.trash2, size: 18),
                    label: const Text('删除记录'),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 小圆角标签（触发器 / 状态 / 根目录属性）。
class _MiniChip extends StatelessWidget {
  const _MiniChip({
    required this.text,
    this.icon,
    this.color = AppColors.textSecondary,
    this.background = AppColors.surfaceHigh,
  });

  final String text;
  final IconData? icon;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 5),
          ],
          Text(text, style: TextStyle(fontSize: 11.5, color: color)),
        ],
      ),
    );
  }
}

/// 「标签 数值」一行计数。
class _CountText extends StatelessWidget {
  const _CountText({
    required this.label,
    required this.value,
    this.danger = false,
  });

  final String label;
  final int value;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label ',
            style: const TextStyle(color: AppColors.textSecondary),
          ),
          TextSpan(
            text: '$value',
            style: TextStyle(
              color: danger ? AppColors.danger : AppColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
      style: const TextStyle(fontSize: 12.5),
    );
  }
}

/// 空态提示（分区内联）。
class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Row(
        children: [
          Icon(icon, size: 20, color: AppColors.textTertiary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 行内的错误提示 + 重试，用于卡片内部的局部失败（不占满整页）。
class _ErrorRow extends StatelessWidget {
  const _ErrorRow({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: AppColors.pinkSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            LucideIcons.alertTriangle,
            size: 18,
            color: AppColors.textPrimary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: AppColors.textPrimary,
              ),
            ),
          ),
          if (onRetry != null)
            TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

/// 加载 / 错误 / 空态占位。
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

/// 新增根目录对话框的返回值。
class _NewRoot {
  const _NewRoot({
    required this.path,
    required this.displayName,
    required this.recursive,
    required this.includeHidden,
    required this.enabled,
    required this.excludePatterns,
  });

  final String path;
  final String displayName;
  final bool recursive;
  final bool includeHidden;
  final bool enabled;

  /// 排除 glob（相对根目录）。空 = 不排除。
  final List<String> excludePatterns;
}

/// 新增根目录对话框：路径 + 显示名 + 递归 / 隐藏文件 / 启用 + 排除模式。
///
/// v1.72 后端 `createScanRootRequest` 新增了 `enabled` 与 `exclude_patterns`，
/// 界面上一直没有对应输入项，等于这两个字段永远只能取默认值
/// （启用、不排除任何目录）——需要排除 `.thumbnails/` 之类的目录时只能改库。
class _AddRootDialog extends StatefulWidget {
  const _AddRootDialog();

  @override
  State<_AddRootDialog> createState() => _AddRootDialogState();
}

class _AddRootDialogState extends State<_AddRootDialog> {
  final TextEditingController _path = TextEditingController();
  final TextEditingController _name = TextEditingController();
  final TextEditingController _exclude = TextEditingController();
  bool _recursive = true;
  bool _includeHidden = false;
  bool _enabled = true;
  String? _pathError;

  @override
  void dispose() {
    _path.dispose();
    _name.dispose();
    _exclude.dispose();
    super.dispose();
  }

  /// 排除模式：换行或半角逗号分隔，去掉空白项；
  /// glob 里允许出现空格（如 `"my photos/*"`），所以空格不作为分隔符。
  static List<String> parsePatterns(String raw) => [
    for (final segment in raw.split(RegExp(r'[\n,]')))
      if (segment.trim().isNotEmpty) segment.trim(),
  ];

  void _submit() {
    final path = _path.text.trim();
    if (path.isEmpty) {
      setState(() => _pathError = '请输入要扫描的目录路径');
      return;
    }
    Navigator.of(context).pop(
      _NewRoot(
        path: path,
        displayName: _name.text.trim(),
        recursive: _recursive,
        includeHidden: _includeHidden,
        enabled: _enabled,
        excludePatterns: parsePatterns(_exclude.text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新增扫描根目录'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _path,
              autofocus: true,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: '目录路径',
                hintText: '/volume1/photos',
                prefixIcon: const Icon(LucideIcons.folder),
                errorText: _pathError,
              ),
              onChanged: (_) {
                if (_pathError != null) setState(() => _pathError = null);
              },
            ),
            const SizedBox(height: 14),
            TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _name,
              decoration: const InputDecoration(
                labelText: '显示名（可选）',
                prefixIcon: Icon(LucideIcons.tag),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _exclude,
              autocorrect: false,
              minLines: 1,
              maxLines: 4,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                labelText: '排除模式（可选）',
                hintText: '.thumbnails/*\n@eaDir/*',
                helperText: '相对根目录的 glob，每行一条；命中的目录 / 文件不扫描',
                prefixIcon: Icon(LucideIcons.filterX),
                alignLabelWithHint: true,
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _recursive,
              onChanged: (value) => setState(() => _recursive = value),
              title: const Text('递归子目录', style: TextStyle(fontSize: 14)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _includeHidden,
              onChanged: (value) => setState(() => _includeHidden = value),
              title: const Text('包含隐藏文件', style: TextStyle(fontSize: 14)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _enabled,
              onChanged: (value) => setState(() => _enabled = value),
              title: const Text('立即启用', style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                '启用后会自动为该目录创建扫描任务；停用的根目录不参与扫描与出图',
                style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('添加')),
      ],
    );
  }
}

// ---------------- 文案与格式化 ----------------

String _statusHeadline(ScanStatus status, {bool cancelling = false}) {
  // 取消请求已发出但还没停：别继续显示「正在扫描文件」，让人以为没点中。
  if (cancelling) return '已提交取消 · 当前批次跑完即停';
  if (status.scanning) return '正在扫描文件';
  if (status.processing) return '正在处理色彩 / 感知哈希 / 向量 / 打标';
  if (status.finalizeDone < status.finalizeTotal) return '正在重算图集';
  return '空闲 · 没有正在进行的任务';
}

Color _statusColor(ScanJob job) => _jobStatusColor(job.status);

Color _jobStatusColor(String status) => switch (status) {
  'pending' || 'running' => AppColors.accent,
  'success' || 'completed' => AppColors.ok,
  'failed' => AppColors.danger,
  'cancelled' => AppColors.textTertiary,
  _ => AppColors.textSecondary,
};

String _scanDetail(ScanStageCounters scan) {
  final parts = <String>[
    '已扫描 ${scan.scanned}',
    '新增 ${scan.added}',
    '更新 ${scan.updated}',
    // v1.72.1：扫到但未入库的差额。为 0 时不必占一格，省得每行都以「跳过 0」结尾。
    if (scan.skipped > 0) '跳过 ${scan.skipped}',
    '缺失 ${scan.missing}',
    '移动 ${scan.moved}',
    '删除 ${scan.deleted}',
  ];
  return parts.join(' · ');
}

/// 扫描行的展示数据：运行中优先用 `/api/scan/status` 的实时计数，
/// 空闲时回退到任务历史。
///
/// 背景：任务结束后后端会把 `status.job` 置 null、`scan` 计数归零
/// （同一时刻 `/api/health` 的 `checks.scan` 仍保留 job_id 与扫过的文件数），
/// 只读 status 就会把「已完成」渲染成「已扫描 0 · 新增 0 …」。
/// 页面本来每轮都拉 `GET /api/scan/jobs`，直接拿最近一条补齐即可。
({String trailing, Color color, String detail}) _scanRow(
  ScanStatus status,
  List<ScanJob> jobs,
) {
  // 运行中：实时计数是权威的（刚起步时 scanned 也可能还是 0）。
  if (status.scanning) {
    return (
      trailing: '进行中',
      color: AppColors.accent,
      detail: _scanDetail(status.scan),
    );
  }

  final brief = status.job;
  ScanJob? history;
  if (brief != null) {
    // 后端若已带上「最近一次」摘要，优先找同一条任务的历史计数。
    for (final job in jobs) {
      if (job.id == brief.id) {
        history = job;
        break;
      }
    }
  } else if (jobs.isNotEmpty) {
    history = jobs.first;
  }

  if (status.scan.scanned == 0 && history != null) {
    return (
      trailing: _scanPhaseLabel(history.status, history.stage),
      color: _jobStatusColor(history.status),
      detail: _scanDetail(_scanCountersOf(history)),
    );
  }

  if (brief == null) {
    return (
      trailing: '从未扫描',
      color: AppColors.textTertiary,
      detail: '暂无扫描记录',
    );
  }
  return (
    trailing: _scanPhaseLabel(brief.status, brief.stage),
    color: _jobStatusColor(brief.status),
    detail: _scanDetail(status.scan),
  );
}

/// 扫描阶段自己的状态：任务在跑但已进入 processing / finalizing 时，
/// 「扫描」这一行应显示已完成，而不是笼统的「进行中」。
String _scanPhaseLabel(String status, String stage) {
  if (status == 'running' || status == 'pending') {
    return stage == 'scanning' ? '进行中' : '已完成';
  }
  return switch (status) {
    'success' || 'completed' => '已完成',
    'failed' => '失败',
    'cancelled' => '已取消',
    _ => status,
  };
}

/// 任务记录里的计数 → 扫描阶段计数（字段一一对应）。
ScanStageCounters _scanCountersOf(ScanJob job) => ScanStageCounters(
  scanned: job.scannedCount,
  added: job.addedCount,
  updated: job.updatedCount,
  missing: job.missingCount,
  moved: job.movedCount,
  deleted: job.deletedCount,
);

String _counterDetail(StageCounter counter) {
  if (counter.total == 0) return '暂无任务';
  final parts = <String>['已完成 ${counter.done}/${counter.total}'];
  if (counter.pending > 0) parts.add('待处理 ${counter.pending}');
  return parts.join(' · ');
}

/// 失败明细的详情行：优先展示后端的 `last_error`；跳过项往往没有错误记录
/// （跳过≠出错，是依赖的上游环节没成功），此时给出解释性文案而不是「无错误信息」，
/// 避免看起来像详情缺失。
String _failureDetailText(TaskFailure item) {
  if (item.lastError.isNotEmpty) return item.lastError;
  return '（无错误信息）';
}

/// 失败明细的时间行：最近更新时间；仍会自动重试时附下次重试排期。
String _failureMetaText(TaskFailure item) {
  final updated = DateTime.tryParse(item.updatedAt);
  final parts = <String>[
    if (updated != null) '最近更新 ${_formatDateTime(updated)}',
    if (item.retryable && item.nextRetryAt.isNotEmpty)
      '下次重试 ${_formatRelative(DateTime.tryParse(item.nextRetryAt))}',
  ];
  return parts.join(' · ');
}

String _formatDateTime(DateTime? time) {
  if (time == null) return '—';
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// 相对时间：刚刚 / N 秒前 / N 分钟前 / N 小时前 / N 天前。
String _formatRelative(DateTime? time) {
  if (time == null) return '—';
  final diff = DateTime.now().difference(time.toLocal());
  if (diff.isNegative || diff.inSeconds < 5) return '刚刚';
  if (diff.inSeconds < 60) return '${diff.inSeconds} 秒前';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  return '${diff.inDays} 天前';
}

/// 时长：< 1 分钟按秒，< 1 小时按分秒，再长按小时分钟。
String _formatDuration(int seconds) {
  if (seconds < 60) return '$seconds 秒';
  if (seconds < 3600) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return s == 0 ? '$m 分钟' : '$m 分 $s 秒';
  }
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  return m == 0 ? '$h 小时' : '$h 小时 $m 分';
}
