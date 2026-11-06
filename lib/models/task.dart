/// 处理任务与失败明细（`/api/process-jobs`、`/api/tasks/failures`）。
///
/// 任务类型：metadata（元数据）/ color（主色调）/ phash（感知哈希）/
/// embedding（向量）/ tag（自动打标）；
/// 范围：all（完整重算）/ failed（失败 + 未处理）/ pending（仅未处理）。
library;

/// 任务类型（后端 `job_type` / `task_type`）。
enum TaskType {
  metadata('metadata', '元数据'),
  color('color', '色彩'),
  phash('phash', '感知哈希'),
  embedding('embedding', '向量'),
  tag('tag', '打标');

  const TaskType(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static TaskType? tryParse(String? raw) {
    for (final type in TaskType.values) {
      if (type.wireValue == raw) return type;
    }
    return null;
  }

  static String labelOf(String? raw) => tryParse(raw)?.label ?? (raw ?? '未知');
}

/// 处理范围（创建任务时选）。
enum TaskScope {
  all('all', '完整重算', '含已成功的图片全部重跑'),
  failed('failed', '失败 + 未处理', '先把失败重置为待处理，再连同未处理一起跑'),
  pending('pending', '仅未处理', '补齐任务中断 / 取消遗留的未处理图片');

  const TaskScope(this.wireValue, this.label, this.description);

  final String wireValue;
  final String label;
  final String description;

  static String labelOf(String? raw) {
    for (final scope in TaskScope.values) {
      if (scope.wireValue == raw) return scope.label;
    }
    return raw ?? '未知';
  }
}

/// 处理任务（`internal_model.ProcessJob`）。
class ProcessJob {
  const ProcessJob({
    required this.id,
    required this.jobType,
    required this.scope,
    required this.status,
    this.total = 0,
    this.doneCount = 0,
    this.failedCount = 0,
    this.error = '',
    this.createdAt = '',
    this.updatedAt = '',
  });

  final int id;
  final String jobType;
  final String scope;
  final String status;
  final int total;
  final int doneCount;
  final int failedCount;
  final String error;
  final String createdAt;
  final String updatedAt;

  bool get running => status == 'running';
  bool get live =>
      status == 'pending' || status == 'running' || status == 'paused';
  bool get finished => !live;

  int get finishedCount => doneCount + failedCount;
  double get progress => total <= 0 ? 0 : finishedCount / total;

  String get typeLabel => TaskType.labelOf(jobType);
  String get scopeLabel => TaskScope.labelOf(scope);

  String get statusLabel => switch (status) {
    'pending' => '排队中',
    'running' => '运行中',
    'paused' => '已暂停',
    'completed' => '已完成',
    'cancelled' => '已取消',
    'failed' => '失败',
    _ => status,
  };

  factory ProcessJob.fromJson(Map<String, dynamic> json) => ProcessJob(
    id: (json['id'] as num?)?.toInt() ?? 0,
    jobType: (json['job_type'] as String?) ?? '',
    scope: (json['scope'] as String?) ?? '',
    status: (json['status'] as String?) ?? '',
    total: (json['total'] as num?)?.toInt() ?? 0,
    doneCount: (json['done_count'] as num?)?.toInt() ?? 0,
    failedCount: (json['failed_count'] as num?)?.toInt() ?? 0,
    error: (json['error'] as String?) ?? '',
    createdAt: (json['created_at'] as String?) ?? '',
    updatedAt: (json['updated_at'] as String?) ?? '',
  );
}

/// 一条失败明细（`store.TaskFailure`）。
class TaskFailure {
  const TaskFailure({
    required this.imageId,
    required this.taskType,
    this.filePath = '',
    this.lastError = '',
    this.lastTaskType = '',
    this.attempts = 0,
    this.retryable = false,
    this.nextRetryAt = '',
    this.updatedAt = '',
  });

  final int imageId;
  final String taskType;
  final String filePath;
  final String lastError;
  final String lastTaskType;
  final int attempts;
  final bool retryable;
  final String nextRetryAt;
  final String updatedAt;

  factory TaskFailure.fromJson(Map<String, dynamic> json) => TaskFailure(
    imageId: (json['image_id'] as num?)?.toInt() ?? 0,
    taskType: (json['task_type'] as String?) ?? '',
    filePath: (json['file_path'] as String?) ?? '',
    lastError: (json['last_error'] as String?) ?? '',
    lastTaskType: (json['last_task_type'] as String?) ?? '',
    attempts: (json['attempts'] as num?)?.toInt() ?? 0,
    retryable: (json['retryable'] as bool?) ?? false,
    nextRetryAt: (json['next_retry_at'] as String?) ?? '',
    updatedAt: (json['updated_at'] as String?) ?? '',
  );
}

/// 各类型失败数量汇总。
class TaskFailureSummary {
  const TaskFailureSummary({
    this.total = 0,
    this.metadata = 0,
    this.color = 0,
    this.phash = 0,
    this.embedding = 0,
    this.tag = 0,
  });

  final int total;
  final int metadata;
  final int color;
  final int phash;
  final int embedding;
  final int tag;

  factory TaskFailureSummary.fromJson(Map<String, dynamic> json) =>
      TaskFailureSummary(
        total: (json['total'] as num?)?.toInt() ?? 0,
        metadata: (json['metadata'] as num?)?.toInt() ?? 0,
        color: (json['color'] as num?)?.toInt() ?? 0,
        phash: (json['phash'] as num?)?.toInt() ?? 0,
        embedding: (json['embedding'] as num?)?.toInt() ?? 0,
        tag: (json['tag'] as num?)?.toInt() ?? 0,
      );
}

/// 一页失败明细。
class TaskFailurePage {
  const TaskFailurePage({
    required this.items,
    required this.total,
    required this.summary,
    this.cursor,
  });

  final List<TaskFailure> items;
  final int total;
  final TaskFailureSummary summary;
  final String? cursor;

  factory TaskFailurePage.fromJson(Map<String, dynamic> json) =>
      TaskFailurePage(
        items: [
          for (final raw in (json['items'] as List?) ?? const [])
            TaskFailure.fromJson((raw as Map).cast<String, dynamic>()),
        ],
        total: (json['total'] as num?)?.toInt() ?? 0,
        summary: TaskFailureSummary.fromJson(
          ((json['summary'] as Map?) ?? const {}).cast<String, dynamic>(),
        ),
        cursor: json['cursor'] as String?,
      );
}

/// 重试失败图片的结果。
class TaskRetryResult {
  const TaskRetryResult({
    this.reset = 0,
    this.skipped = 0,
    this.jobId = 0,
    this.note = '',
    this.taskType = '',
  });

  /// 被重置为待处理的**失败项**数（status=2）。
  final int reset;

  /// 被重置为待处理的**跳过项**数（status=3）。v1.72.12 起重试一律
  /// 连同跳过项复位，不再有 `include_skipped` 开关。
  final int skipped;

  final int jobId;
  final String note;
  final String taskType;

  factory TaskRetryResult.fromJson(Map<String, dynamic> json) =>
      TaskRetryResult(
        reset: (json['reset'] as num?)?.toInt() ?? 0,
        skipped: (json['skipped'] as num?)?.toInt() ?? 0,
        jobId: (json['job_id'] as num?)?.toInt() ?? 0,
        note: (json['note'] as String?) ?? '',
        taskType: (json['task_type'] as String?) ?? '',
      );
}
