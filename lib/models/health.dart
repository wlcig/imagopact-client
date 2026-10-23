/// 服务健康状态（`GET /api/health`）：后端的自检汇总。
/// `checks` 在后端是弱类型对象，这里只挑出设置页真正要展示的几项，
/// 缺字段一律按「未知」处理，不做严格要求。
class HealthStatus {
  const HealthStatus({
    this.status = '',
    this.version = '',
    this.uptimeSeconds = 0,
    this.startedAt,
    this.databaseOk,
    this.imagesActive,
    this.embeddingLoaded,
    this.embeddingBackend,
    this.embeddingConcurrency,
    this.embeddingDim,
    this.processingBusy,
    this.scanRunning,
    this.pipelineFailed = 0,
  });

  /// `ok` / `degraded`。
  final String status;

  /// API 契约版本（与 /api/openapi.json 的 version 一致）。
  final String version;
  final int uptimeSeconds;
  final DateTime? startedAt;

  final bool? databaseOk;

  /// 库内可用图片数。
  final int? imagesActive;

  final bool? embeddingLoaded;
  final String? embeddingBackend;
  final int? embeddingConcurrency;
  final int? embeddingDim;

  /// 后台处理是否正在跑（色彩 / 向量 / 打标轮询）。
  final bool? processingBusy;
  final bool? scanRunning;

  /// 各处理阶段失败数之和，>0 时值得提醒。
  final int pipelineFailed;

  bool get ok => status == 'ok';

  /// 相对时间：运行了多久。
  String get uptimeLabel {
    final seconds = uptimeSeconds;
    if (seconds <= 0) return '—';
    if (seconds < 3600) return '${seconds ~/ 60} 分钟';
    if (seconds < 86400) {
      final h = seconds ~/ 3600;
      final m = (seconds % 3600) ~/ 60;
      return m == 0 ? '$h 小时' : '$h 小时 $m 分';
    }
    final d = seconds ~/ 86400;
    final h = (seconds % 86400) ~/ 3600;
    return h == 0 ? '$d 天' : '$d 天 $h 小时';
  }

  factory HealthStatus.fromJson(Map<String, dynamic> json) {
    final checks =
        (json['checks'] as Map?)?.cast<String, dynamic>() ?? const {};
    final database = (checks['database'] as Map?)?.cast<String, dynamic>();
    final embedding = (checks['embedding'] as Map?)?.cast<String, dynamic>();
    final images = (checks['images'] as Map?)?.cast<String, dynamic>();
    final processing = (checks['processing'] as Map?)?.cast<String, dynamic>();
    final scan = (checks['scan'] as Map?)?.cast<String, dynamic>();
    final pipeline = (checks['pipeline'] as Map?)?.cast<String, dynamic>();

    var failed = 0;
    if (pipeline != null) {
      for (final value in pipeline.values) {
        if (value is Map) {
          failed += ((value['failed'] as num?)?.toInt() ?? 0);
        }
      }
    }

    return HealthStatus(
      status: '${json['status'] ?? ''}',
      version: '${json['version'] ?? ''}',
      uptimeSeconds: (json['uptime_s'] as num?)?.toInt() ?? 0,
      startedAt: DateTime.tryParse('${json['started_at']}'),
      databaseOk: database?['ok'] as bool?,
      imagesActive: (images?['active'] as num?)?.toInt(),
      embeddingLoaded: embedding?['loaded'] as bool?,
      embeddingBackend: embedding?['backend'] as String?,
      embeddingConcurrency: (embedding?['concurrency'] as num?)?.toInt(),
      embeddingDim: (embedding?['dim'] as num?)?.toInt(),
      processingBusy: processing?['busy'] as bool?,
      scanRunning: scan?['running'] as bool?,
      pipelineFailed: failed,
    );
  }
}
