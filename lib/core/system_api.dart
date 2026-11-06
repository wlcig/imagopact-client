import '../models/collection.dart';
import '../models/filter_condition.dart';
import '../models/health.dart';
import '../models/scan.dart';
import '../models/tag.dart';
import '../models/task.dart';
import 'api_client.dart';

/// 索引 / 扫描 / 运行参数（系统类接口）。
class SystemApi {
  const SystemApi(this.client);

  final ApiClient client;

  // ---------------- 服务状态 ----------------

  /// 服务自检（设置页的「服务状态」卡片用）。
  Future<HealthStatus> health() async {
    final data = await client.getData('/api/health');
    return HealthStatus.fromJson((data as Map).cast<String, dynamic>());
  }

  // ---------------- 扫描与进度 ----------------

  Future<ScanStatus> scanStatus() async {
    final data = await client.getData('/api/scan/status');
    return ScanStatus.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 触发扫描：不传 `rootId` = 扫全部启用根目录，传 = 只扫该目录。
  /// 后端每次都是全量遍历 + 增量判定（已处理的图片不重复处理），天然断点续跑。
  Future<void> triggerScan({int? rootId}) =>
      client.postData('/api/scan/trigger', body: {'root_id': ?rootId});

  Future<void> cancelScan() => client.postData('/api/scan/cancel');

  Future<List<ScanJob>> scanJobs({int limit = 20}) async {
    final data = await client.getData(
      '/api/scan/jobs',
      query: {'limit': limit},
    );
    final list = ((data as Map)['jobs'] as List?) ?? const [];
    return [
      for (final raw in list)
        ScanJob.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  Future<void> deleteScanJob(int id) => client.deleteData('/api/scan/jobs/$id');

  Future<void> cancelScanJob(int id) =>
      client.postData('/api/scan/jobs/$id/cancel');

  Future<List<ScanRoot>> scanRoots() async {
    final data = await client.getData('/api/scan/roots');
    final list = ((data as Map)['roots'] as List?) ?? const [];
    return [
      for (final raw in list)
        ScanRoot.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  Future<void> addScanRoot(
    String path, {
    String? displayName,
    bool recursive = true,
    bool includeHidden = false,
    bool enabled = true,
    List<String> excludePatterns = const [],
  }) => client.postData(
    '/api/scan/roots',
    body: {
      'path': path,
      'display_name': ?displayName,
      'recursive': recursive,
      'include_hidden': includeHidden,
      'enabled': enabled,
      // 后端 `createScanRootRequest` 支持排除 glob（相对根目录，如 "thumbs/*"）；
      // 空列表不发送，交由后端用默认值，避免把「没填」写成「清空」。
      if (excludePatterns.isNotEmpty) 'exclude_patterns': excludePatterns,
    },
  );

  Future<void> updateScanRoot(
    int id, {
    bool? enabled,
    String? displayName,
    bool? recursive,
    bool? includeHidden,
    List<String>? excludePatterns,
  }) => client.patchData(
    '/api/scan/roots/$id',
    body: {
      'enabled': ?enabled,
      'display_name': ?displayName,
      'recursive': ?recursive,
      'include_hidden': ?includeHidden,
      'exclude_patterns': ?excludePatterns,
    },
  );

  Future<void> deleteScanRoot(int id) =>
      client.deleteData('/api/scan/roots/$id');

  // ---------------- 处理任务（v1.18 / v1.49） ----------------

  /// 处理任务列表（创建时间降序）。
  Future<List<ProcessJob>> processJobs({int limit = 20}) async {
    final data = await client.getData(
      '/api/process-jobs',
      query: {'limit': limit},
    );
    final list = ((data as Map)['jobs'] as List?) ?? const [];
    return [
      for (final raw in list)
        ProcessJob.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  /// 创建处理任务：每个任务只对应一种类型，创建后自动开始（或排队）。
  Future<ProcessJob> createProcessJob({
    required TaskType type,
    required TaskScope scope,
  }) async {
    final data = await client.postData(
      '/api/process-jobs',
      body: {'type': type.wireValue, 'scope': scope.wireValue},
    );
    return ProcessJob.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 启动 / 暂停 / 继续 / 取消。
  Future<void> processJobAction(int id, String action) =>
      client.postData('/api/process-jobs/$id/$action');

  Future<void> deleteProcessJob(int id) =>
      client.deleteData('/api/process-jobs/$id');

  /// 失败明细：可按类型过滤、游标分页。
  Future<TaskFailurePage> taskFailures({
    TaskType? type,
    int limit = 50,
    String? cursor,
  }) async {
    final data = await client.getData(
      '/api/tasks/failures',
      query: {
        'limit': limit,
        if (type != null) 'task_type': type.wireValue,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
    return TaskFailurePage.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 重试某一类的失败图片（重置为待处理并自动创建重跑任务）。
  ///
  /// v1.72.12 起重试一律连同跳过项（status=3）复位，不再有 `include_skipped`
  /// 开关；响应的 `skipped` 字段会带回本次连带复位的跳过项数。
  Future<TaskRetryResult> retryFailures(TaskType type) async {
    final data = await client.postData(
      '/api/tasks/failures/retry?task_type=${type.wireValue}',
      body: const <String, dynamic>{},
    );
    return TaskRetryResult.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 扫描任务的「扫到但未入库」文件明细（v1.72.14 起）。
  ///
  /// 每任务最多保留 500 条明细；`truncated` 为 true 表示仅计数未留痕。
  /// 明细随扫描任务删除一并清理。
  Future<ScanSkippedFilesPage> scanSkippedFiles(
    int jobId, {
    int limit = 50,
    String? cursor,
  }) async {
    final data = await client.getData(
      '/api/scan/jobs/$jobId/skipped',
      query: {
        'limit': limit,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
    return ScanSkippedFilesPage.fromJson(
      (data as Map).cast<String, dynamic>(),
    );
  }

  /// 最近一次**已结束**扫描任务的未入库文件明细（v1.72.18 起的便捷入口）。
  ///
  /// 不必先查任务列表拿 id——后端自己挑「最近一次非 running 的任务」：
  /// 运行中任务的明细还在陆续写入，拿它当答案只会得到半成品。
  /// [ScanSkippedFilesPage.scanJobId] 为 0 表示还没有任何扫描历史；
  /// [ScanSkippedFilesPage.detailIncomplete] 为 true 表示该任务跑在
  /// 明细功能（v1.72.13）之前的版本上，只留了计数没有文件路径。
  Future<ScanSkippedFilesPage> latestSkippedFiles({
    int limit = 50,
    String? cursor,
  }) async {
    final data = await client.getData(
      '/api/scan/skipped',
      query: {
        'limit': limit,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
    return ScanSkippedFilesPage.fromJson(
      (data as Map).cast<String, dynamic>(),
    );
  }

  // ---------------- 运行参数 ----------------

  /// 运行参数当前值（key → value）。
  Future<Map<String, Object?>> appSettings() async {
    final data = await client.getData('/api/settings/app');
    return (data as Map).cast<String, dynamic>();
  }

  /// 运行参数 schema：设置页据此生成控件。
  Future<List<AppSettingField>> appSettingsSchema() async {
    final data = await client.getData('/api/settings/app/schema');
    final list = ((data as Map)['fields'] as List?) ?? const [];
    return [
      for (final raw in list)
        AppSettingField.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  /// 只提交改动过的字段。
  Future<void> updateAppSettings(Map<String, Object?> patch) =>
      client.putData('/api/settings/app', body: patch);

  Future<Map<String, dynamic>?> systemMemory() async {
    final data = await client.getData('/api/system/memory');
    return (data as Map?)?.cast<String, dynamic>();
  }

  // ---------------- 浏览设置（全局排除 + 推荐因子） ----------------

  Future<BrowseSettings> browseSettings() async {
    final data = await client.getData('/api/settings/browse');
    return BrowseSettings.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<void> updateBrowseSettings({
    FilterCondition? exclude,
    BrowseFactors? factors,
    double? dislikeThreshold,
    int? windowSize,
  }) => client.putData(
    '/api/settings/browse',
    body: {
      if (exclude != null) 'exclude': exclude.toJson(),
      if (factors != null) 'factors': factors.toMap(),
      'dislike_threshold': ?dislikeThreshold,
      'window_size': ?windowSize,
    },
  );

  // ---------------- 打标参数 / 缩略图缓存 ----------------

  Future<TaggingSettings> taggingSettings() async {
    final data = await client.getData('/api/settings/tagging');
    return TaggingSettings.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<void> updateTaggingSettings(TaggingSettings next) =>
      client.putData('/api/settings/tagging', body: next.toJson());

  Future<ThumbCacheInfo> thumbCache() async {
    final data = await client.getData('/api/settings/thumb-cache');
    return ThumbCacheInfo.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<void> clearThumbCache() =>
      client.deleteData('/api/settings/thumb-cache');
}
