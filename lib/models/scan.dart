/// 分阶段计数（`GET /api/scan/status` 的每一段）。
class StageCounter {
  const StageCounter({this.pending = 0, this.done = 0, this.failed = 0});

  final int pending;
  final int done;
  final int failed;

  int get total => pending + done + failed;

  bool get isIdle => pending == 0 && failed == 0;

  double get progress => total == 0 ? 1 : done / total;

  factory StageCounter.fromJson(Map<String, dynamic> json) => StageCounter(
    pending: (json['pending'] as num?)?.toInt() ?? 0,
    done: (json['done'] as num?)?.toInt() ?? 0,
    failed: (json['failed'] as num?)?.toInt() ?? 0,
  );
}

/// `/api/scan/status` 里的 `job`：后端给的是任务摘要对象（不是裸 id）。
///
/// 历史坑：早期前端按 `num` 解析，后端改成对象后每次刷新都在 `fromJson` 抛
/// `type '_Map<String, dynamic>' is not a subtype of type 'num?'`——
/// 该异常不是 [ApiException]，页面 catch 不到，于是永远停在转圈。
class ScanJobBrief {
  const ScanJobBrief({
    required this.id,
    this.stage = '',
    this.status = '',
    this.triggerType = 'manual',
    this.rootId,
    this.startedAt,
    this.processingStartedAt,
  });

  final int id;

  /// scanning / processing / finalizing。
  final String stage;

  /// pending / running / completed / cancelled / failed。
  final String status;
  final String triggerType;
  final int? rootId;
  final DateTime? startedAt;
  final DateTime? processingStartedAt;

  /// 还在跑（含排队）：status 可能是 pending 或 running。
  bool get active => status == 'pending' || status == 'running';

  bool get scanning => active && stage == 'scanning';

  String get statusLabel => switch (status) {
    'pending' => '排队中',
    'running' => '进行中',
    'completed' => '已完成',
    'success' => '已完成',
    'failed' => '失败',
    'cancelled' => '已取消',
    _ => status,
  };

  String get stageLabel => switch (stage) {
    'scanning' => '扫描',
    'processing' => '处理',
    'finalizing' => '收尾',
    _ => stage,
  };

  /// 兼容两种形态：对象（现行后端）与裸 id（早期版本 / 第三方实现）。
  static ScanJobBrief? fromRaw(Object? raw) => switch (raw) {
    null => null,
    num value => ScanJobBrief(id: value.toInt()),
    Map<Object?, Object?> map => _fromMap(map.cast<String, dynamic>()),
    _ => null,
  };

  static ScanJobBrief _fromMap(Map<String, dynamic> json) => ScanJobBrief(
    id: (json['id'] as num?)?.toInt() ?? 0,
    stage: '${json['stage'] ?? ''}',
    status: '${json['status'] ?? ''}',
    triggerType: '${json['trigger_type'] ?? 'manual'}',
    rootId: (json['root_id'] as num?)?.toInt(),
    startedAt: DateTime.tryParse('${json['started_at']}'),
    processingStartedAt: DateTime.tryParse('${json['processing_started_at']}'),
  );
}

/// 扫描阶段计数（扫描 / 色彩 / 向量 / 打标 / 图集重算）。
class ScanStageCounters {
  const ScanStageCounters({
    this.scanned = 0,
    this.added = 0,
    this.updated = 0,
    this.missing = 0,
    this.moved = 0,
    this.deleted = 0,
    this.skipped = 0,
  });

  final int scanned;
  final int added;
  final int updated;
  final int missing;
  final int moved;
  final int deleted;

  /// 扫到但未入库的文件数（后端 v1.72.1）。
  /// 对账用：`scanned - (新增 + 更新 + 已有行) ≈ skipped`，
  /// 解释「已扫描 69972、子任务却只有 69969」的差额。
  final int skipped;

  factory ScanStageCounters.fromJson(Map<String, dynamic> json) =>
      ScanStageCounters(
        scanned: (json['scanned'] as num?)?.toInt() ?? 0,
        added: (json['added'] as num?)?.toInt() ?? 0,
        updated: (json['updated'] as num?)?.toInt() ?? 0,
        missing: (json['missing'] as num?)?.toInt() ?? 0,
        moved: (json['moved'] as num?)?.toInt() ?? 0,
        deleted: (json['deleted'] as num?)?.toInt() ?? 0,
        skipped: (json['skipped'] as num?)?.toInt() ?? 0,
      );
}

/// 当前扫描任务的进度概览（`GET /api/scan/status`）。
class ScanStatus {
  const ScanStatus({
    this.job,
    this.scan = const ScanStageCounters(),
    this.color = const StageCounter(),
    this.phash = const StageCounter(),
    this.embedding = const StageCounter(),
    this.tag = const StageCounter(),
    this.finalizeTotal = 0,
    this.finalizeDone = 0,
    this.processingTotalCount = 0,
    this.processingElapsedSeconds,
    this.etaSeconds,
    this.elapsedSeconds,
    this.updatedAt,
  });

  /// 当前（或最近一次）任务摘要（null = 没有任务）。
  final ScanJobBrief? job;
  final ScanStageCounters scan;
  final StageCounter color;

  /// 感知哈希阶段计数（后端 v1.71.0 起）。与色彩 / 向量 / 打标并行的
  /// 第四个处理阶段，漏掉它会让「处理」进度少算一段。
  final StageCounter phash;
  final StageCounter embedding;
  final StageCounter tag;
  final int finalizeTotal;
  final int finalizeDone;

  /// 本次处理阶段的总图片数（后端 `processing.total`）。
  final int processingTotalCount;

  /// 处理阶段已耗时（后端 `processing.elapsed_seconds`；未进入不输出）。
  final int? processingElapsedSeconds;
  final int? etaSeconds;

  /// 当前任务已耗时秒数。
  final int? elapsedSeconds;
  final DateTime? updatedAt;

  bool get scanning => job?.scanning ?? false;

  bool get processing =>
      color.pending + phash.pending + embedding.pending + tag.pending > 0;

  /// 是否有任务在跑（含排队、扫描、处理、收尾）。
  ///
  /// 历史坑：任务已 cancelled / failed 后，各阶段计数器可能残留非零
  /// pending——只看计数会让 `busy` 永远为真，界面一直停在「取消中…」。
  /// 终态任务一律视为不忙。
  bool get busy {
    final brief = job;
    if (brief != null && !brief.active) return false;
    return scanning || processing || finalizeDone < finalizeTotal;
  }

  /// 「处理」总进度：色彩 / 感知哈希 / 向量 / 打标四段合起来。
  StageCounter get processingTotal => StageCounter(
    pending:
        color.pending + phash.pending + embedding.pending + tag.pending,
    done: color.done + phash.done + embedding.done + tag.done,
    failed: color.failed + phash.failed + embedding.failed + tag.failed,
  );

  factory ScanStatus.fromJson(Map<String, dynamic> json) {
    final processing =
        (json['processing'] as Map?)?.cast<String, dynamic>() ?? const {};
    final finalizing =
        (json['finalizing'] as Map?)?.cast<String, dynamic>() ?? const {};
    StageCounter part(String key) => StageCounter.fromJson(
      (processing[key] as Map?)?.cast<String, dynamic>() ?? const {},
    );
    return ScanStatus(
      job: ScanJobBrief.fromRaw(json['job']),
      scan: ScanStageCounters.fromJson(
        (json['scan'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      color: part('color'),
      phash: part('phash'),
      embedding: part('embedding'),
      tag: part('tag'),
      finalizeTotal: (finalizing['total'] as num?)?.toInt() ?? 0,
      finalizeDone: (finalizing['recomputed'] as num?)?.toInt() ?? 0,
      processingTotalCount: (processing['total'] as num?)?.toInt() ?? 0,
      processingElapsedSeconds: (processing['elapsed_seconds'] as num?)?.toInt(),
      // 顶层与 processing 同值，取任一。
      etaSeconds: ((json['eta_seconds'] ?? processing['eta_seconds']) as num?)
          ?.toInt(),
      elapsedSeconds: (json['elapsed_seconds'] as num?)?.toInt(),
      updatedAt: DateTime.tryParse('${json['updated_at']}'),
    );
  }
}

/// 扫描任务记录（`GET /api/scan/jobs`）。
class ScanJob {
  const ScanJob({
    required this.id,
    this.rootId,
    this.triggerType = 'manual',
    this.status = 'running',
    this.stage = 'scanning',
    this.cancelRequested = false,
    this.scannedCount = 0,
    this.addedCount = 0,
    this.updatedCount = 0,
    this.missingCount = 0,
    this.movedCount = 0,
    this.deletedCount = 0,
    this.skippedCount = 0,
    this.metadataCount = 0,
    this.embeddedCount = 0,
    this.taggedCount = 0,
    this.failedCount = 0,
    this.errorMessage,
    this.startedAt,
    this.processingStartedAt,
    this.finishedAt,
  });

  final int id;
  final int? rootId;

  /// schedule / manual / reprocess。
  final String triggerType;

  /// running / success / failed / cancelled。
  final String status;

  /// scanning / processing / finalizing。
  final String stage;
  final bool cancelRequested;
  final int scannedCount;
  final int addedCount;
  final int updatedCount;
  final int missingCount;
  final int movedCount;
  final int deletedCount;

  /// 扫到但未入库的文件数（魔数校验失败 + 登记出错，v1.72.1 起）。
  /// 明细见 `GET /api/scan/jobs/{id}/skipped`。
  final int skippedCount;
  final int metadataCount;
  final int embeddedCount;
  final int taggedCount;
  final int failedCount;
  final String? errorMessage;
  final DateTime? startedAt;
  final DateTime? processingStartedAt;
  final DateTime? finishedAt;

  bool get running => status == 'running';

  String get triggerLabel => switch (triggerType) {
    'schedule' => '定时',
    'reprocess' => '重处理',
    'auto' => '自动',
    _ => '手动',
  };

  String get statusLabel => switch (status) {
    'running' => '进行中',
    'success' => '已完成',
    'failed' => '失败',
    'cancelled' => '已取消',
    _ => status,
  };

  String get stageLabel => switch (stage) {
    'scanning' => '扫描',
    'processing' => '处理',
    'finalizing' => '收尾',
    _ => stage,
  };

  factory ScanJob.fromJson(Map<String, dynamic> json) => ScanJob(
    id: (json['id'] as num).toInt(),
    rootId: (json['root_id'] as num?)?.toInt(),
    triggerType: '${json['trigger_type'] ?? 'manual'}',
    status: '${json['status'] ?? 'running'}',
    stage: '${json['stage'] ?? 'scanning'}',
    cancelRequested: json['cancel_requested'] as bool? ?? false,
    scannedCount: (json['scanned_count'] as num?)?.toInt() ?? 0,
    addedCount: (json['added_count'] as num?)?.toInt() ?? 0,
    updatedCount: (json['updated_count'] as num?)?.toInt() ?? 0,
    missingCount: (json['missing_count'] as num?)?.toInt() ?? 0,
    movedCount: (json['moved_count'] as num?)?.toInt() ?? 0,
    deletedCount: (json['deleted_count'] as num?)?.toInt() ?? 0,
    skippedCount: (json['skipped_count'] as num?)?.toInt() ?? 0,
    metadataCount: (json['metadata_count'] as num?)?.toInt() ?? 0,
    embeddedCount: (json['embedded_count'] as num?)?.toInt() ?? 0,
    taggedCount: (json['tagged_count'] as num?)?.toInt() ?? 0,
    failedCount: (json['failed_count'] as num?)?.toInt() ?? 0,
    errorMessage: json['error_message'] as String?,
    startedAt: DateTime.tryParse('${json['started_at']}'),
    processingStartedAt: DateTime.tryParse('${json['processing_started_at']}'),
    finishedAt: DateTime.tryParse('${json['finished_at']}'),
  );
}

/// 扫描根目录（`GET /api/scan/roots`）。
class ScanRoot {
  const ScanRoot({
    required this.id,
    required this.path,
    this.displayName = '',
    this.enabled = true,
    this.recursive = true,
    this.includeHidden = false,
    this.excludePatterns = const [],
    this.lastScannedAt,
  });

  final int id;
  final String path;
  final String displayName;
  final bool enabled;
  final bool recursive;
  final bool includeHidden;
  final List<String> excludePatterns;
  final DateTime? lastScannedAt;

  String get label => displayName.isEmpty ? path : displayName;

  factory ScanRoot.fromJson(Map<String, dynamic> json) => ScanRoot(
    id: (json['id'] as num).toInt(),
    path: '${json['path'] ?? ''}',
    displayName: '${json['display_name'] ?? ''}',
    enabled: json['enabled'] as bool? ?? true,
    recursive: json['recursive'] as bool? ?? true,
    includeHidden: json['include_hidden'] as bool? ?? false,
    excludePatterns: [
      for (final e in (json['exclude_patterns'] as List?) ?? const []) '$e',
    ],
    lastScannedAt: DateTime.tryParse('${json['last_scanned_at']}'),
  );
}

/// 运行参数的一项（`GET /api/settings/app/schema`）：类型 / 默认值 / 范围 / 说明，
/// 设置页据此生成输入控件，后端加字段前端不用改代码。
class AppSettingField {
  const AppSettingField({
    required this.key,
    required this.type,
    this.defaultValue,
    this.min,
    this.max,
    this.unit,
    this.description = '',
  });

  final String key;

  /// string / integer / number / boolean。
  final String type;
  final Object? defaultValue;
  final num? min;
  final num? max;
  final String? unit;
  final String description;

  bool get isBool => type == 'boolean';
  bool get isInt => type == 'integer';
  bool get isNumber => type == 'number' || type == 'integer';

  factory AppSettingField.fromJson(Map<String, dynamic> json) =>
      AppSettingField(
        key: '${json['key'] ?? ''}',
        type: '${json['type'] ?? 'string'}',
        defaultValue: json['default'],
        min: json['min'] as num?,
        max: json['max'] as num?,
        unit: json['unit'] as String?,
        description: '${json['description'] ?? ''}',
      );
}

/// 一条「扫到但未入库」的文件明细（`model.ScanSkippedFile`）。
class ScanSkippedFile {
  const ScanSkippedFile({
    this.id = 0,
    this.scanJobId = 0,
    this.filePath = '',
    this.reason = '',
    this.detail = '',
    this.createdAt = '',
  });

  final int id;
  final int scanJobId;
  final String filePath;

  /// 原因类别：`corrupt`（扩展名是图片但魔数校验未通过）/ `error`（登记或读取出错）。
  final String reason;

  /// 具体原因。
  final String detail;
  final String createdAt;

  bool get corrupt => reason == 'corrupt';

  /// 原因中文标签。
  String get reasonLabel => switch (reason) {
    'corrupt' => '损坏',
    'error' => '出错',
    _ => reason.isEmpty ? '未知' : reason,
  };

  factory ScanSkippedFile.fromJson(Map<String, dynamic> json) =>
      ScanSkippedFile(
        id: (json['id'] as num?)?.toInt() ?? 0,
        scanJobId: (json['scan_job_id'] as num?)?.toInt() ?? 0,
        filePath: (json['file_path'] as String?) ?? '',
        reason: (json['reason'] as String?) ?? '',
        detail: (json['detail'] as String?) ?? '',
        createdAt: (json['created_at'] as String?) ?? '',
      );
}

/// 一页未入库文件明细（`GET /api/scan/jobs/{id}/skipped`，或便捷入口
/// `GET /api/scan/skipped` 自动取最近一次已结束的扫描任务）。
class ScanSkippedFilesPage {
  const ScanSkippedFilesPage({
    this.items = const [],
    this.total = 0,
    this.skippedCount = 0,
    this.truncated = false,
    this.scanJobId = 0,
    this.scanJobStatus = '',
    this.detailIncomplete = false,
    this.cursor,
  });

  final List<ScanSkippedFile> items;

  /// 明细行数（≤500，超过部分不留痕）。
  final int total;

  /// 本任务 skipped_count（计数永远准确，与 [total] 的差值即未留痕部分）。
  final int skippedCount;

  /// 明细被 500 条保留上限截断时为 true（total 已顶到 500 且仍少于
  /// skippedCount）。
  final bool truncated;

  /// 明细所属的扫描任务 id；0 表示还没有任何扫描历史。
  final int scanJobId;

  /// 该任务的状态：success / cancelled / failed。
  final String scanJobStatus;

  /// 计数大于明细行数、但**不是**截断造成：任务跑在明细功能（v1.72.13）
  /// 之前的版本上，只留下了 skipped_count，没有任何文件路径。
  final bool detailIncomplete;
  final String? cursor;

  bool get hasHistory => scanJobId > 0;

  /// 任务状态中文标签。
  String get scanJobStatusLabel => switch (scanJobStatus) {
    'success' => '已完成',
    'cancelled' => '已取消',
    'failed' => '失败',
    'running' => '进行中',
    _ => scanJobStatus,
  };

  factory ScanSkippedFilesPage.fromJson(Map<String, dynamic> json) =>
      ScanSkippedFilesPage(
        items: [
          for (final raw in (json['items'] as List?) ?? const [])
            ScanSkippedFile.fromJson((raw as Map).cast<String, dynamic>()),
        ],
        total: (json['total'] as num?)?.toInt() ?? 0,
        skippedCount: (json['skipped_count'] as num?)?.toInt() ?? 0,
        truncated: (json['truncated'] as bool?) ?? false,
        scanJobId: (json['scan_job_id'] as num?)?.toInt() ?? 0,
        scanJobStatus: (json['scan_job_status'] as String?) ?? '',
        detailIncomplete: (json['detail_incomplete'] as bool?) ?? false,
        cursor: json['cursor'] as String?,
      );
}
