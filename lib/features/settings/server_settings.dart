import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../widgets/capsule_toast.dart';
import '../../core/keyboard.dart';
import '../../core/library_api.dart';
import '../../core/providers.dart';
import '../../core/system_api.dart';
import '../../core/theme.dart';
import '../../models/health.dart';
import '../../models/scan.dart';
import '../../models/tag.dart';

import 'runtime_fields.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 设置页的服务端部分（前端需求 2 · 设置）：
/// 运行参数（schema 驱动）、打标参数、标签候选集、缩略图缓存。
/// 这几块的数据都在后端，改动即时生效，所以与本地设置分开保存。
class ServerSettingsSections extends StatelessWidget {
  const ServerSettingsSections({super.key, required this.client});

  final ApiClient client;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ServerStatusSection(client: client),
        const _FactorsShortcut(),
        AppRuntimeSettingsSection(client: client),
        TaggingSettingsSection(client: client),
        VocabularySection(client: client),
        ThumbCacheSection(client: client),
        const _ClientOnlyNotice(),
      ],
    );
  }
}

// ---------------------------------------------------------------- 服务状态

/// 服务状态（`GET /api/health`）：连不连得上、版本、图库规模、模型与后台负载。
class ServerStatusSection extends StatefulWidget {
  const ServerStatusSection({super.key, required this.client});

  final ApiClient client;

  @override
  State<ServerStatusSection> createState() => _ServerStatusSectionState();
}

class _ServerStatusSectionState extends State<ServerStatusSection> {
  late final SystemApi _api = SystemApi(widget.client);

  HealthStatus? _health;
  bool _loading = true;
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ServerStatusSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.client, widget.client)) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final health = await _api.health();
      if (!mounted) return;
      setState(() {
        _health = health;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    const description = '后端自检：连接、版本、图库规模、模型与后台负载。改动连接参数后先看这里。';
    if (_loading) {
      return const SettingsSection(
        title: '服务状态',
        description: description,
        children: [_LoadingRow()],
      );
    }
    final error = _error;
    if (error != null) {
      return SettingsSection(
        title: '服务状态',
        description: description,
        children: [
          _ErrorRow(
            message: error.isNetworkIssue
                ? '连不上服务：检查地址 / Token 与网络'
                : error.message,
            onRetry: _load,
          ),
        ],
      );
    }

    final health = _health!;
    final healthy = health.ok;
    return SettingsSection(
      title: '服务状态',
      description: description,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: healthy ? AppColors.accentSoft : AppColors.pinkSoft,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(
                healthy ? LucideIcons.checkCircle : LucideIcons.alertTriangle,
                size: 22,
                color: healthy ? AppColors.ok : AppColors.danger,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      healthy ? '服务正常' : '服务降级（${health.status}）',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '版本 ${health.version.isEmpty ? '未知' : health.version}'
                      ' · 已运行 ${health.uptimeLabel}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '刷新',
                onPressed: _load,
                icon: const Icon(LucideIcons.refreshCw, size: 20),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _KeyValueRow(
          label: '图库图片',
          value: health.imagesActive == null
              ? '未知'
              : '${health.imagesActive} 张',
        ),
        _KeyValueRow(
          label: '数据库',
          value: health.databaseOk == null
              ? '未知'
              : health.databaseOk!
              ? '正常'
              : '异常',
        ),
        _KeyValueRow(
          label: '向量模型',
          value: [
            if (health.embeddingLoaded != null)
              health.embeddingLoaded! ? '已加载' : '未加载（按需加载）',
            if (health.embeddingBackend != null) health.embeddingBackend!,
            if (health.embeddingDim != null) '${health.embeddingDim} 维',
            if (health.embeddingConcurrency != null)
              '并发 ${health.embeddingConcurrency}',
          ].join(' · '),
        ),
        _KeyValueRow(
          label: '后台处理',
          value: health.processingBusy == true ? '进行中' : '空闲',
        ),
        _KeyValueRow(
          label: '扫描',
          value: health.scanRunning == true ? '进行中' : '未运行',
        ),
        if (health.pipelineFailed > 0)
          _KeyValueRow(
            label: '处理失败',
            value: '${health.pipelineFailed} 张（见「索引与进度」）',
            danger: true,
          ),
      ],
    );
  }
}

/// 全局排除与推荐因子在「筛选」页维护，这里给一个入口，免得用户找不到。
class _FactorsShortcut extends StatelessWidget {
  const _FactorsShortcut();

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: '全局排除与推荐因子',
      description: '推荐因子的权重、不喜欢硬排除线与出图窗口都放在「筛选」页，随导航栏一起维护。',
      children: const [
        _NoticeRow(
          icon: LucideIcons.filter,
          title: '筛选设置',
          message: '侧边导航的「筛选」：全局排除条件、α–η 七个推荐因子、硬排除线、出图窗口。',
          status: '在其它页面',
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 运行参数

/// 运行参数：字段来自 `GET /api/settings/app/schema`，后端加字段前端不用改代码。
class AppRuntimeSettingsSection extends StatefulWidget {
  const AppRuntimeSettingsSection({super.key, required this.client});

  final ApiClient client;

  @override
  State<AppRuntimeSettingsSection> createState() =>
      _AppRuntimeSettingsSectionState();
}

class _AppRuntimeSettingsSectionState extends State<AppRuntimeSettingsSection> {
  /// 运行参数 key → 中文标题（schema 只下发 key；新 key 未收录时回退原样显示）。
  static const _fieldLabels = <String, String>{
    'scan_cron': '扫描计划（Cron）',
    'scan_timezone': '扫描时区',
    'thumb_cache_limit_bytes': '缩略图缓存上限',
    'thumb_prefetch_level': '缩略图预热级别',
    'model_path': '模型路径',
    'model_intra_threads': '模型线程数（算子内）',
    'model_inter_threads': '模型线程数（算子间）',
    'model_idle_unload_minutes': '模型空闲卸载时间',
    'model_concurrency': '推理并发度',
    'model_max_queue': '推理排队上限',
    // 后端语义是「单类型」worker 数（4 类 × 4 = 总 16 并发），不能写成总并发。
    'pipeline_concurrency': '流水线每类并发（worker 数）',
    'task_max_attempts': '任务最大重试次数',
    // ef_search 是查询期候选队列长度，不是质量档位；且会被 search_recall_depth 对齐。
    'hnsw_ef_search': '向量检索候选窗口（ef_search）',
    'search_min_score': '检索相似度下限',
    'search_recall_depth': '向量召回窗口',
    'suggest_min_score': '推荐候选池相似度下限',
    'preference_half_life_days': '收藏偏好半衰期',
    'view_log_retention_days': '浏览日志保留天数',
    'holiday_ttl_hours': '节假日缓存时长',
  };

  /// schema 单位英文 → 中文。
  static const _unitLabels = <String, String>{
    'days': '天',
    'hours': '小时',
    'minutes': '分钟',
    'bytes': '字节',
  };

  static String _fieldLabel(String key) => _fieldLabels[key] ?? key;

  static String? _unitLabel(String? unit) =>
      unit == null ? null : _unitLabels[unit] ?? unit;

  /// bytes 参数的默认值 / 范围按 GB/TB 展示（如「5 GB」），原始字节太长难读。
  static String _formatBytes(num v) {
    final tb = v / 1099511627776;
    if (tb >= 1) return '${_trimNum(tb)} TB';
    final gb = v / 1073741824;
    if (gb >= 1) return '${_trimNum(gb)} GB';
    final mb = v / 1048576;
    if (mb >= 1) return '${_trimNum(mb)} MB';
    return '${_trimNum(v)} B';
  }

  /// 去掉多余的小数尾零（5.0 → 5，5.5 → 5.5）。
  static String _trimNum(num v) {
    final d = v.toDouble();
    return d == d.roundToDouble() ? '${d.round()}' : '$d';
  }

  /// 默认值 / deprecated：bytes 单位转 GB/TB，其余原样。
  String _formatValue(AppSettingField field, Object? value) {
    if (value == null) return '空';
    final num? n = value is num ? value : num.tryParse('$value');
    if (n != null && field.unit == 'bytes') return _formatBytes(n);
    return '$value';
  }

  /// 默认展开的常用项，其余折叠在「高级参数」里。
  static const _common = <String>{
    'scan_cron',
    'scan_timezone',
    'thumb_prefetch_level',
    'thumb_cache_limit_bytes',
    'model_concurrency',
    'search_min_score',
    'suggest_min_score',
    'preference_half_life_days',
    'view_log_retention_days',
  };

  late final SystemApi _api = SystemApi(widget.client);
  final Map<String, TextEditingController> _texts = {};

  List<AppSettingField> _fields = const [];
  Map<String, Object?> _values = const {};
  Map<String, Object?> _draft = {};
  bool _loading = true;
  bool _saving = false;
  bool _expanded = false;
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant AppRuntimeSettingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.client, widget.client)) _load();
  }

  @override
  void dispose() {
    for (final controller in _texts.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait<Object>([
        _api.appSettingsSchema(),
        _api.appSettings(),
      ]);
      if (!mounted) return;
      final fields = results[0] as List<AppSettingField>;
      final values = results[1] as Map<String, Object?>;
      setState(() {
        _fields = fields;
        _values = values;
        _draft = {...values};
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  TextEditingController _controllerFor(String key) => _texts.putIfAbsent(
    key,
    () => TextEditingController(text: '${_draft[key] ?? ''}'),
  );

  Object? _parse(AppSettingField field, String raw) {
    final text = raw.trim();
    if (field.isInt) return int.tryParse(text);
    if (field.type == 'number') return double.tryParse(text);
    return text;
  }

  Map<String, Object?> get _changes => {
    for (final entry in _draft.entries)
      if (_values[entry.key] != entry.value) entry.key: entry.value,
  };

  Future<void> _save() async {
    final changes = _changes;
    if (changes.isEmpty) {
      _snack('没有需要保存的改动');
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.updateAppSettings(changes);
      if (!mounted) return;
      setState(() {
        _values = {..._values, ...changes};
        _saving = false;
      });
      _snack('运行参数已保存（部分项需重启服务生效）');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _snack('保存失败：${e.message}', error: true);
    }
  }

  void _snack(String text, {bool error = false}) {
    showCapsuleToast(context, text, error: error);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SettingsSection(
        title: '运行参数',
        description: '索引 / 推理 / 检索的服务端参数，改完即时生效（标注需重启的除外）。',
        children: [_LoadingRow()],
      );
    }
    final error = _error;
    if (error != null) {
      return SettingsSection(
        title: '运行参数',
        description: '索引 / 推理 / 检索的服务端参数，改完即时生效（标注需重启的除外）。',
        children: [
          _ErrorRow(
            message: error.isNetworkIssue ? '服务未连接' : error.message,
            onRetry: _load,
          ),
        ],
      );
    }

    final common = [
      for (final field in _fields)
        if (_common.contains(field.key)) field,
    ];
    final advanced = [
      for (final field in _fields)
        if (!_common.contains(field.key)) field,
    ];
    final changes = _changes.length;

    return SettingsSection(
      title: '运行参数',
      description:
          '字段来自后端 schema，共 ${_fields.length} 项；'
          '标「需重启」的项要重启服务才生效。',
      children: [
        for (final field in common) _fieldTile(field),
        if (advanced.isNotEmpty) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _expanded = !_expanded),
              icon: Icon(
                _expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                size: 18,
              ),
              label: Text(
                _expanded ? '收起高级参数' : '展开高级参数（${advanced.length} 项）',
              ),
            ),
          ),
          if (_expanded) ...[
            const SizedBox(height: 6),
            for (final field in advanced) _fieldTile(field),
          ],
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            FilledButton.icon(
              onPressed: (_saving || changes == 0) ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(LucideIcons.save),
              label: Text(changes == 0 ? '无改动' : '保存运行参数（$changes 项）'),
            ),
            const SizedBox(width: 12),
            if (changes > 0)
              TextButton(
                onPressed: () => setState(() {
                  _draft = {..._values};
                  for (final entry in _texts.entries) {
                    final value = _values[entry.key];
                    entry.value.text = value == null ? '' : '$value';
                  }
                }),
                child: const Text('撤销改动'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _fieldTile(AppSettingField field) {
    final hint = [
      '默认 ${_formatValue(field, field.defaultValue)}',
      if (field.min != null || field.max != null)
        '范围 ${field.min == null ? '-' : _formatValue(field, field.min)}'
            '~${field.max == null ? '-' : _formatValue(field, field.max)}',
      if (_unitLabel(field.unit) != null) _unitLabel(field.unit)!,
    ].join(' · ');
    final changed = _draft[field.key] != _values[field.key];

    // 三个高频参数给专用控件：手打 cron / IANA 时区 / 十位数字节数都太费劲。
    switch (field.key) {
      case 'scan_cron':
        return ScanCronField(
          label: _fieldLabel(field.key),
          value: '${_draft[field.key] ?? ''}',
          hint: '${field.description} · $hint',
          changed: changed,
          onChanged: (value) => setState(() => _draft[field.key] = value),
        );
      case 'scan_timezone':
        return TimezoneField(
          label: _fieldLabel(field.key),
          value: '${_draft[field.key] ?? ''}',
          hint: '${field.description} · $hint',
          changed: changed,
          onChanged: (value) => setState(() => _draft[field.key] = value),
        );
      case 'thumb_cache_limit_bytes':
        return ByteSizeField(
          label: _fieldLabel(field.key),
          value: _draft[field.key] is num
              ? (_draft[field.key] as num).round()
              : int.tryParse('${_draft[field.key]}'),
          hint: '${field.description} · $hint',
          changed: changed,
          describe: (v) => _formatBytes(v),
          onChanged: (value) => setState(() => _draft[field.key] = value),
        );
    }

    if (field.isBool) {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: _draft[field.key] == true,
        onChanged: (value) => setState(() => _draft[field.key] = value),
        title: Text(
          _fieldLabel(field.key),
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: changed ? AppColors.accent : AppColors.textPrimary,
          ),
        ),
        subtitle: Text(
          '${field.description}\n$hint',
          style: const TextStyle(
            fontSize: 12,
            height: 1.45,
            color: AppColors.textTertiary,
          ),
        ),
      );
    }

    // 范围很小的数值（如线程数、并发度）用滑杆更好调；跨度大的用输入框。
    final span = (field.max != null && field.min != null)
        ? field.max! - field.min!
        : null;
    final useSlider = field.isNumber && span != null && span <= 100;

    if (useSlider) {
      final min = field.min!.toDouble();
      final max = field.max!.toDouble();
      final raw = _draft[field.key];
      final current = ((raw is num ? raw.toDouble() : min).clamp(
        min,
        max,
      )).toDouble();
      // 整型按 1 步进；小数按跨度选精度（<=1 用 0.01，<=10 用 0.1，否则 1），
      // 避免连续滑杆拖一下跳 0.05 难以精确停在想要的阈值上。
      final divisions = field.isInt
          ? (max - min).round()
          : (max - min) <= 1
          ? ((max - min) * 100).round()
          : (max - min) <= 10
          ? ((max - min) * 10).round()
          : (max - min).round();
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _fieldLabel(field.key),
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: changed ? AppColors.accent : AppColors.textPrimary,
                    ),
                  ),
                ),
                Text(
                  field.isInt
                      ? '${current.round()}'
                      : current.toStringAsFixed(2),
                  style: const TextStyle(
                    fontSize: 13,
                    fontFamily: 'monospace',
                    color: AppColors.textPrimary,
                  ),
                ),
              ],
            ),
            Slider(
              value: current,
              min: min,
              max: max,
              divisions: divisions <= 0 ? null : divisions,
              label: field.isInt
                  ? '${current.round()}'
                  : current.toStringAsFixed(2),
              onChanged: (value) => setState(
                () => _draft[field.key] = field.isInt
                    ? value.round()
                    : double.parse(value.toStringAsFixed(2)),
              ),
            ),
            Text(
              '$hint · ${field.description}',
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: AppColors.textTertiary,
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextField(
        onTapOutside: dismissKeyboardOnTapOutside,
        controller: _controllerFor(field.key),
        keyboardType: field.isNumber
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        inputFormatters: field.isInt
            ? [FilteringTextInputFormatter.digitsOnly]
            : null,
        onChanged: (raw) =>
            setState(() => _draft[field.key] = _parse(field, raw)),
        decoration: InputDecoration(
          isDense: true,
          labelText: _fieldLabel(field.key),
          helperText: '$hint · ${field.description}',
          helperMaxLines: 3,
          prefixIcon: changed
              ? const Icon(LucideIcons.pencil, size: 18)
              : const Icon(LucideIcons.slidersHorizontal, size: 18),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 打标参数

/// 阈值滑杆的映射曲线。
///
/// SigLIP 相似度的有效区间集中在低段（实测 0.15 以上就很少有匹配），
/// 线性 0–1 滑杆一格 0.05 就跨掉半个有效范围。用平方曲线：
/// 滑杆前半程只覆盖 0–0.25（分辨率约 0.005/格），后半程才是 0.25–1 的
/// 极端值区；拖到 0.5 之后就都是「基本不匹配」的范围了。
double minScoreSliderToValue(double t) => t * t;

double minScoreValueToSlider(double v) =>
    v <= 0 ? 0 : math.sqrt(v.clamp(0.0, 1.0).toDouble());

double _roundScore(double v) => double.parse(v.toStringAsFixed(3));

/// 阈值微调步长：滑杆负责粗调，− / + 按钮每次精确走 0.001（与提交精度一致）。
const double kMinScoreStep = 0.001;

/// 阈值微调按钮（− / +）：滑杆即使有平方曲线，手指一蹭也可能跨好几个
/// 0.01；按钮单击每次只动一步，适合在有效区间内精调。
class ScoreNudgeButton extends StatelessWidget {
  const ScoreNudgeButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      visualDensity: VisualDensity.compact,
      tooltip: tooltip,
    );
  }
}

/// 打标参数（`GET/PUT /api/settings/tagging`）：提示模板、每图上限、相似度下限、自动打标开关。
class TaggingSettingsSection extends StatefulWidget {
  const TaggingSettingsSection({super.key, required this.client});

  final ApiClient client;

  @override
  State<TaggingSettingsSection> createState() => _TaggingSettingsSectionState();
}

class _TaggingSettingsSectionState extends State<TaggingSettingsSection> {
  late final SystemApi _api = SystemApi(widget.client);
  late final TextEditingController _prompt = TextEditingController();

  int _topK = 5;
  double _minScore = 0.1;
  bool _auto = true;
  bool _loading = true;
  bool _saving = false;
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant TaggingSettingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.client, widget.client)) _load();
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final settings = await _api.taggingSettings();
      if (!mounted) return;
      setState(() {
        _topK = settings.topK;
        _minScore = settings.minScore;
        _auto = settings.autoTagEnabled;
        _prompt.text = settings.promptTemplate;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _save() async {
    final template = _prompt.text.trim();
    if (!template.contains('{label}')) {
      _snack('提示模板必须包含 {label} 占位符', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.updateTaggingSettings(
        TaggingSettings(
          promptTemplate: template,
          topK: _topK,
          minScore: _minScore,
          autoTagEnabled: _auto,
        ),
      );
      if (!mounted) return;
      setState(() => _saving = false);
      _snack('打标参数已保存；模板 / 下限作为新建候选的默认值，已有候选不受影响');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _snack('保存失败：${e.message}', error: true);
    }
  }

  void _snack(String text, {bool error = false}) {
    showCapsuleToast(context, text, error: error);
  }

  @override
  Widget build(BuildContext context) {
    const description = '自动标签用 SigLIP 文本向量打分：模板渲染后与图片向量比相似度，超过下限的取前 N 个。';
    if (_loading) {
      return const SettingsSection(
        title: '打标参数',
        description: description,
        children: [_LoadingRow()],
      );
    }
    final error = _error;
    if (error != null) {
      return SettingsSection(
        title: '打标参数',
        description: description,
        children: [
          _ErrorRow(
            message: error.isNetworkIssue ? '服务未连接' : error.message,
            onRetry: _load,
          ),
        ],
      );
    }

    return SettingsSection(
      title: '打标参数',
      description: description,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _auto,
          onChanged: (value) => setState(() => _auto = value),
          title: const Text('自动打标', style: TextStyle(fontSize: 14)),
          subtitle: const Text(
            '关闭后新图片不再自动生成候选标签（手动标签不受影响）',
            style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          onTapOutside: dismissKeyboardOnTapOutside,
          controller: _prompt,
          maxLines: 3,
          minLines: 2,
          decoration: const InputDecoration(
            labelText: '标签提示模板',
            helperText:
                '必须包含 {label} 占位符，最多 400 字；v1.74.1 起作为新建候选的默认模板，已有候选各自持有快照不受影响',
            helperMaxLines: 2,
          ),
        ),
        const SizedBox(height: 18),
        const Text(
          '每图最多标签数',
          style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 8),
        SegmentedButton<int>(
          segments: [
            for (final k in const [1, 2, 3, 5, 8, 10])
              ButtonSegment(value: k, label: Text('$k')),
          ],
          selected: {_topK},
          onSelectionChanged: (value) => setState(() => _topK = value.first),
          showSelectedIcon: false,
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            const Expanded(
              child: Text(
                '相似度下限',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
            ),
            Text(
              _minScore.toStringAsFixed(3),
              style: const TextStyle(
                fontSize: 13,
                fontFamily: 'monospace',
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
        Row(
          children: [
            ScoreNudgeButton(
              icon: LucideIcons.minus,
              tooltip: '减小 ${kMinScoreStep.toStringAsFixed(2)}',
              onPressed: _minScore > 0
                  ? () => setState(
                      () => _minScore = _roundScore(
                        (_minScore - kMinScoreStep).clamp(0.0, 1.0).toDouble(),
                      ),
                    )
                  : null,
            ),
            Expanded(
              child: Slider(
                value: minScoreValueToSlider(_minScore),
                min: 0,
                max: 1,
                label: _minScore.toStringAsFixed(3),
                onChanged: (t) => setState(
                  () => _minScore = _roundScore(minScoreSliderToValue(t)),
                ),
              ),
            ),
            ScoreNudgeButton(
              icon: LucideIcons.plus,
              tooltip: '增大 ${kMinScoreStep.toStringAsFixed(2)}',
              onPressed: _minScore < 1
                  ? () => setState(
                      () => _minScore = _roundScore(
                        (_minScore + kMinScoreStep).clamp(0.0, 1.0).toDouble(),
                      ),
                    )
                  : null,
            ),
          ],
        ),
        const Text(
          '低于该值的候选标签不写入库，默认 0.1。仅作用于新建候选（已有候选各持快照）。',
          style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
        ),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(LucideIcons.save),
          label: const Text('保存打标参数'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 标签候选集

/// 标签候选集（`/api/settings/tag-vocabulary`）：打标时可比对的标签清单。
class VocabularySection extends ConsumerStatefulWidget {
  const VocabularySection({super.key, required this.client});

  final ApiClient client;

  @override
  ConsumerState<VocabularySection> createState() => _VocabularySectionState();
}

class _VocabularySectionState extends ConsumerState<VocabularySection> {
  late final LibraryApi _api = LibraryApi(widget.client);

  List<VocabularyItem> _items = const [];
  bool _loading = true;
  bool _busy = false;
  ApiException? _error;

  /// 当前生效的全局提示模板：新建 / 编辑时预填进对话框，让「留空 = 按当前
  /// 全局值写快照」有一个看得见的具体值；拿不到就用系统默认。
  String _globalTemplate = systemTagPromptTemplate;

  /// 当前全局相似度下限：对话框里「跟随全局」时显示这个具体值。
  double _globalMinScore = 0.1;

  /// 单标签重绑状态（v1.74.14）：改编码文本 / 模板 / 阈值后端会跑单标签
  /// 重绑（集合 SQL 无百分比），这里轮询进度，结束后静默刷新绑定数。
  TagRebindStatus? _rebind;
  Timer? _rebindTimer;
  bool _rebindWasRunning = false;

  Future<void> _pollRebind() async {
    try {
      final s = await _api.tagRebindStatus();
      if (!mounted) return;
      setState(() => _rebind = s);
      if (s.hasRunning) {
        _rebindWasRunning = true;
        _rebindTimer?.cancel();
        _rebindTimer = Timer(const Duration(seconds: 2), _pollRebind);
      } else {
        _rebindTimer?.cancel();
        if (_rebindWasRunning) {
          // 有一轮刚结束：静默刷一遍绑定数。
          _rebindWasRunning = false;
          unawaited(_load(silent: true));
        }
      }
    } on ApiException {
      // 状态轮询失败不打扰主列表。
    }
  }

  @override
  void dispose() {
    _rebindTimer?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
    unawaited(_pollRebind());
  }

  @override
  void didUpdateWidget(covariant VocabularySection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.client, widget.client)) {
      _load();
      unawaited(_pollRebind());
    }
  }

  /// 拉候选集。
  ///
  /// [silent] 用于「别处改了标签」时的追更：不打回整块 loading、失败保留旧列表。
  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final items = await _api.vocabulary();
      // 全局模板 / 全局阈值只是给对话框做默认值，取不到不影响词表主体。
      try {
        final tagging = await SystemApi(widget.client).taggingSettings();
        final current = tagging.promptTemplate.trim();
        if (current.isNotEmpty) _globalTemplate = current;
        _globalMinScore = tagging.minScore;
      } on ApiException {
        // 忽略：保留系统内置默认值。
      }
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (silent && _items.isNotEmpty) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  /// 写完通知标签页刷新；自己的列表也靠同一个信号静默追更。
  void _bump() => ref.read(tagRevisionProvider.notifier).bump();

  /// 新建候选：和编辑用同一个对话框，一开始就能填编码文本 / 提示模板，
  /// 不用「先加进去、再点开改」两步走。
  Future<void> _add() async {
    final created = await showDialog<VocabularyEditResult>(
      context: context,
      builder: (context) => VocabularyEditDialog(
        client: widget.client,
        globalTemplate: _globalTemplate,
        globalMinScore: _globalMinScore,
      ),
    );
    if (created == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await _api.addVocabulary(
        created.tag,
        promptTemplate: created.promptTemplate,
        embeddingText: created.embeddingText,
        minScore: created.minScore,
      );
      if (!mounted) return;
      setState(() => _busy = false);
      _bump();
      _snack(
        created.embeddingText.isEmpty
            ? '已加入候选集，后台会为新标签算好文本向量'
            : '已加入候选集「${created.tag}」，编码按「${created.embeddingText}」计算',
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('添加失败：${e.message}', error: true);
    }
  }

  Future<void> _toggle(VocabularyItem item, bool enabled) async {
    try {
      await _api.updateVocabulary(item.id, enabled: enabled);
      if (!mounted) return;
      setState(() {
        _items = [
          for (final each in _items)
            if (each.id == item.id) _copy(item, enabled) else each,
        ];
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('更新失败：${e.message}', error: true);
    }
  }

  static VocabularyItem _copy(VocabularyItem item, bool enabled) =>
      item.copyWith(enabled: enabled);

  /// 编辑一条候选：展示名 / 编码文本 / 提示模板 / 阈值 / 继承开关。
  ///
  /// 展示名改的是「图片上显示什么」，编码文本改的是「拿什么文字去跟图片比对」。
  /// 两者分开才能做到「同一个展示名接纳多种说法」（黑丝 ← 黑色的丝袜 / 透视黑袜）。
  Future<void> _editItem(VocabularyItem item) async {
    final edited = await showDialog<VocabularyEditResult>(
      context: context,
      builder: (context) => VocabularyEditDialog(
        client: widget.client,
        item: item,
        globalTemplate: _globalTemplate,
        globalMinScore: _globalMinScore,
      ),
    );
    if (edited == null || !mounted) return;
    setState(() => _busy = true);
    try {
      // v1.74.1：编码文本 / 模板 / 阈值改动后后端只重算这一个标签
      //（tag_job=rebind），不再需要客户端排全量任务。
      // v1.74.11：inherit_* = 行级置 NULL、恢复继承全局，与对应值互斥。
      final tagJob = await _api.updateVocabulary(
        item.id,
        tag: edited.tag,
        // 传空串 = 清除别名、回退展示名（后端 v1.66 约定）。
        embeddingText: edited.embeddingText,
        promptTemplate: edited.inheritPromptTemplate
            ? null
            : edited.promptTemplate,
        minScore: edited.minScore,
        inheritMinScore: edited.inheritMinScore ? true : null,
        inheritPromptTemplate: edited.inheritPromptTemplate ? true : null,
      );
      if (!mounted) return;
      setState(() => _busy = false);
      _bump();
      if (tagJob.isNotEmpty) {
        _snack('已保存「${edited.tag}」，后台正在按新参数重算该标签');
        unawaited(_pollRebind());
      } else {
        _snack('已保存「${edited.tag}」');
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('保存失败：${e.message}', error: true);
    }
  }

  Future<void> _remove(VocabularyItem item) async {
    final ok = await _confirm('从候选集移除「${item.tag}」？', '已写入图片的标签不会被删除。');
    if (ok != true || !mounted) return;
    try {
      await _api.deleteVocabulary(item.id);
      if (!mounted) return;
      _bump();
    } on ApiException catch (e) {
      if (!mounted) return;
      _snack('删除失败：${e.message}', error: true);
    }
  }

  Future<void> _reembed() async {
    final ok = await _confirm('重算全部标签向量？', '会在后台重算候选集里所有标签的文本向量。');
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _api.reembedVocabulary();
      if (!mounted) return;
      setState(() => _busy = false);
      await _load();
      _snack('已提交重算任务');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('提交失败：${e.message}', error: true);
    }
  }

  Future<bool?> _confirm(String title, String message) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('确定'),
        ),
      ],
    ),
  );

  void _snack(String text, {bool error = false}) {
    showCapsuleToast(context, text, error: error);
  }

  @override
  Widget build(BuildContext context) {
    // 标签页里「新建 / 重命名 / 合并 / 删除」后，本区块也跟着更新
    // （设置页同样在 IndexedStack 里保活，只靠 initState 拉不到新数据）。
    ref.listen<int>(
      tagRevisionProvider,
      (previous, next) => unawaited(_load(silent: true)),
    );
    const description =
        '打标只在这些标签里挑：候选集越大越慢，建议保留真正想看的主题词。\n'
        '「展示名」是图片上显示、筛选时用的标签；「编码文本」是拿去跟图片比对的文字，'
        '留空就与展示名相同。两者分开后，同一个展示名可以接纳多种说法。';
    if (_loading) {
      return const SettingsSection(
        title: '标签候选集',
        description: description,
        children: [_LoadingRow()],
      );
    }
    final error = _error;
    if (error != null) {
      return SettingsSection(
        title: '标签候选集',
        description: description,
        children: [
          _ErrorRow(
            message: error.isNetworkIssue ? '服务未连接' : error.message,
            onRetry: _load,
          ),
        ],
      );
    }

    return SettingsSection(
      title: '标签候选集',
      description: '$description\n共 ${_items.length} 个标签。',
      children: [
        if (_rebind != null &&
            (_rebind!.hasRunning || _rebind!.last.isNotEmpty))
          _RebindBanner(status: _rebind!),
        // 新增走弹窗：展示名 / 编码文本 / 提示模板一次填完。
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _busy ? null : _add,
            icon: const Icon(LucideIcons.plus, size: 18),
            label: const Text('新建候选标签'),
          ),
        ),
        const SizedBox(height: 6),
        if (_items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Text(
              '候选集为空时不会生成自动标签。',
              style: TextStyle(fontSize: 12.5, color: AppColors.textTertiary),
            ),
          )
        else
          for (final item in _items)
            ListTile(
              contentPadding: EdgeInsets.zero,
              onTap: _busy ? null : () => _editItem(item),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      item.tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14),
                    ),
                  ),
                  if (item.hasAlias) ...[
                    const SizedBox(width: 8),
                    _VocabBadge(text: '编码：${item.embeddingText.trim()}'),
                  ],
                  if (item.minScore != null) ...[
                    const SizedBox(width: 8),
                    _VocabBadge(text: '阈值 ${item.minScore!.toStringAsFixed(3)}'),
                  ],
                  if (item.rebinding) ...[
                    const SizedBox(width: 8),
                    _VocabBadge(text: '重绑中…', color: AppColors.pink),
                  ],
                ],
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 2),
                  Text(
                    [
                      item.enabled ? '启用' : '停用',
                      if (item.memberCount > 0)
                        '绑定 ${item.memberCount} 张（自动 ${item.autoCount}）',
                      if (item.embedded) '已生成向量' else '向量待生成',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textTertiary,
                    ),
                  ),
                  Text(
                    item.hasAlias
                        ? '编码文本：${item.embeddingText.trim()}'
                        : '编码文本：与展示名相同',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: item.enabled,
                    onChanged: (value) => _toggle(item, value),
                  ),
                  IconButton(
                    tooltip: '编辑展示名 / 编码文本',
                    onPressed: _busy ? null : () => _editItem(item),
                    icon: const Icon(LucideIcons.pencil, size: 19),
                  ),
                  IconButton(
                    tooltip: '移除',
                    onPressed: () => _remove(item),
                    icon: const Icon(
                      LucideIcons.trash2,
                      size: 20,
                      color: AppColors.danger,
                    ),
                  ),
                ],
              ),
            ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _busy ? null : _reembed,
          icon: const Icon(LucideIcons.refreshCw),
          label: const Text('重算标签向量'),
        ),
      ],
    );
  }
}

/// 候选标签行里的小徽章（用来并排显示展示名与编码文本）。
class _VocabBadge extends StatelessWidget {
  const _VocabBadge({required this.text, this.color});

  final String text;

  /// 缺省 = 主题紫；重绑中等状态用 pink。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AppColors.accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11, color: c),
      ),
    );
  }
}

/// 单标签重绑进度条幅：running 显示已进行时长，空闲时显示最近一次结局。
class _RebindBanner extends StatelessWidget {
  const _RebindBanner({required this.status});

  final TagRebindStatus status;

  static String _fmtMs(int ms) =>
      ms < 1000 ? '${ms}ms' : '${(ms / 1000).toStringAsFixed(1)}s';

  @override
  Widget build(BuildContext context) {
    final running = status.running;
    final last = status.last.isEmpty ? null : status.last.first;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: running.isNotEmpty
              ? AppColors.accent.withValues(alpha: 0.5)
              : AppColors.outline,
        ),
      ),
      child: running.isNotEmpty
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final r in running)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '正在重算「${r.tag.isEmpty ? '#${r.vocabId}' : r.tag}」'
                            ' · 已进行 ${_fmtMs(r.elapsedMs)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            )
          : last == null
          ? const SizedBox.shrink()
          : Row(
              children: [
                Icon(
                  switch (last.status) {
                    'succeeded' => LucideIcons.checkCircle2,
                    'cancelled' => LucideIcons.info,
                    _ => LucideIcons.alertCircle,
                  },
                  size: 15,
                  color: switch (last.status) {
                    'succeeded' => AppColors.accent,
                    'cancelled' => AppColors.textTertiary,
                    _ => AppColors.danger,
                  },
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    switch (last.status) {
                      'succeeded' =>
                        '「${last.tag}」重绑完成：解绑 ${last.removed} → '
                            '绑定 ${last.bound}（${_fmtMs(last.elapsedMs)}）',
                      'cancelled' =>
                        '「${last.tag}」上一轮重绑被新改动取消',
                      _ =>
                        '「${last.tag}」重绑失败：${last.error ?? '未知原因'}',
                    },
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// 编辑候选标签的提交值。
class VocabularyEditResult {
  const VocabularyEditResult({
    required this.tag,
    required this.embeddingText,
    required this.promptTemplate,
    this.minScore,
    this.inheritMinScore = false,
    this.inheritPromptTemplate = false,
  });

  final String tag;

  /// 空串 = 清除别名，编码时回退展示名。
  final String embeddingText;

  /// 空串 = 取当前全局模板写快照；[inheritPromptTemplate] 为 true 时忽略本字段。
  final String promptTemplate;

  /// 该标签自己的相似度下限；null = 不改。
  final double? minScore;

  /// true = 恢复继承全局阈值（行级置 NULL，v1.74.11），与 [minScore] 互斥。
  final bool inheritMinScore;

  /// true = 恢复继承全局模板（v1.74.11），与 [promptTemplate] 互斥。
  final bool inheritPromptTemplate;
}

/// 新建 / 编辑候选标签：展示名 / 编码文本 / 提示模板 / 相似度下限。
///
/// [item] 为空就是新建 —— 两个流程字段完全一样，共用一套 UI，
/// 免得「新增只能填名字、编码文本得加完再点开改」。
///
/// 编辑模式下带阈值试算（v1.74.14，只读）：拖完滑杆约 1 秒后调
/// threshold-preview，显示预计绑定数 / 分数分布直方图 / 分位数快设。
/// [client] 只用于试算，保存仍由调用方发 PATCH。
class VocabularyEditDialog extends StatefulWidget {
  const VocabularyEditDialog({
    super.key,
    this.item,
    required this.client,
    required this.globalTemplate,
    required this.globalMinScore,
  });

  final VocabularyItem? item;
  final ApiClient client;

  /// 当前全局模板：新建 / 没自定义过时预填它，提交时与它相同的值仍送空串
  ///（v1.74.1：空串 = 后端取当前全局值写入本行快照，之后改全局不再追溯）。
  final String globalTemplate;

  /// 当前全局相似度下限：滑杆初始值与「没单独设过」的判断基准。
  final double globalMinScore;

  @override
  State<VocabularyEditDialog> createState() => _VocabularyEditDialogState();
}

class _VocabularyEditDialogState extends State<VocabularyEditDialog> {
  late final LibraryApi _api = LibraryApi(widget.client);
  late final TextEditingController _tag = TextEditingController(
    text: widget.item?.tag ?? '',
  );
  late final TextEditingController _encoding = TextEditingController(
    text: widget.item?.embeddingText ?? '',
  );
  late final TextEditingController _prompt = TextEditingController(
    // 没自定义过模板就预填当前全局模板：看得见默认值，也能就地改；
    // 提交时值没变仍送空串（= 按当前全局值写快照）。
    text: (widget.item?.promptTemplate ?? '').trim().isEmpty
        ? widget.globalTemplate
        : widget.item!.promptTemplate,
  );

  /// 该标签自己的相似度下限；初始取行级快照，没有就跟随全局当前值。
  late double _minScore = widget.item?.minScore ?? widget.globalMinScore;

  /// 恢复继承全局（编辑模式才有）：初始 = 该行当前是否本来就继承。
  late bool _inheritMinScore = widget.item?.minScore == null;
  late bool _inheritTemplate =
      (widget.item?.promptTemplate ?? '').trim().isEmpty;

  // ---------------- 阈值试算（v1.74.14） ----------------

  TagThresholdPreview? _preview;
  bool _previewing = false;
  String? _previewError;
  Timer? _previewDebounce;

  /// 滑杆停手约 1 秒后才真正发试算（全表扫描数秒级，不能边拖边调）。
  void _schedulePreview() {
    if (widget.item == null || _inheritMinScore) return;
    _previewDebounce?.cancel();
    _previewDebounce = Timer(const Duration(milliseconds: 900), _runPreview);
  }

  Future<void> _runPreview() async {
    final item = widget.item;
    if (item == null) return;
    setState(() {
      _previewing = true;
      _previewError = null;
    });
    try {
      final p = await _api.thresholdPreview(
        item.id,
        minScore: _inheritMinScore ? null : _minScore,
        inheritMinScore: _inheritMinScore ? true : null,
      );
      if (!mounted) return;
      setState(() {
        _preview = p;
        _previewing = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _previewing = false;
        _previewError = e.isNetworkIssue ? '服务未连接' : e.message;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    // 编辑模式进来就按当前值试算一次：立刻看得见绑定数与分布。
    if (widget.item != null) _runPreview();
  }

  @override
  void dispose() {
    _tag.dispose();
    _encoding.dispose();
    _prompt.dispose();
    _previewDebounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tag = _tag.text.trim();
    final creating = widget.item == null;
    return AlertDialog(
      title: Text(creating ? '新建标签候选' : '编辑标签候选'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (creating) ...[
                const Text(
                  '新标签会加入候选集，并按当前打标参数直接绑定到全库合格图片'
                  '（毫秒到秒级，不再排队全量重打）。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
              ],
              TextField(
                onTapOutside: dismissKeyboardOnTapOutside,
                controller: _tag,
                autofocus: creating,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: '展示名',
                  hintText: '例如 黑丝',
                  helperText: '图片上显示、筛选时用的名字',
                  helperMaxLines: 2,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                onTapOutside: dismissKeyboardOnTapOutside,
                controller: _encoding,
                decoration: const InputDecoration(
                  labelText: '编码文本（可选）',
                  hintText: '例如 黑色的丝袜',
                  helperText: '打标时拿去和图片比对的文字；留空 = 与展示名相同',
                  helperMaxLines: 2,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                onTapOutside: dismissKeyboardOnTapOutside,
                controller: _prompt,
                enabled: !_inheritTemplate,
                decoration: InputDecoration(
                  labelText: '提示模板（可选）',
                  hintText: systemTagPromptTemplate,
                  helperText: _inheritTemplate
                      ? '继承全局模板（用开关关闭继承后可单独设置）'
                      : '已填入当前全局模板；提交后即为本标签的快照，之后改全局模板不再影响它',
                  helperMaxLines: 2,
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _inheritTemplate,
                onChanged: (v) => setState(() => _inheritTemplate = v),
                title: const Text(
                  '继承全局模板',
                  style: TextStyle(fontSize: 13),
                ),
                subtitle: const Text(
                  '开启后删除行级模板快照，始终跟随全局模板（改全局即生效）',
                  style: TextStyle(fontSize: 11.5),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '相似度下限',
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    _inheritMinScore
                        ? '继承全局 ${widget.globalMinScore.toStringAsFixed(3)}'
                        : _minScore.toStringAsFixed(3),
                    style: const TextStyle(
                      fontSize: 13,
                      fontFamily: 'monospace',
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  ScoreNudgeButton(
                    icon: LucideIcons.minus,
                    tooltip: '减小 ${kMinScoreStep.toStringAsFixed(3)}',
                    onPressed: !_inheritMinScore && _minScore > 0
                        ? () {
                            setState(
                              () => _minScore = _roundScore(
                                (_minScore - kMinScoreStep)
                                    .clamp(0.0, 1.0)
                                    .toDouble(),
                              ),
                            );
                            _schedulePreview();
                          }
                        : null,
                  ),
                  Expanded(
                    child: Slider(
                      // 平方曲线：低区间（0–0.25，本模型的有效匹配范围）占滑杆前半程，
                      // 精度 0.001；避免线性滑杆一格 0.05 一拉就过头。
                      value: minScoreValueToSlider(_minScore),
                      min: 0,
                      max: 1,
                      label: _minScore.toStringAsFixed(3),
                      onChanged: _inheritMinScore
                          ? null
                          : (t) {
                              setState(() {
                                _minScore = _roundScore(
                                  minScoreSliderToValue(t),
                                );
                              });
                              _schedulePreview();
                            },
                    ),
                  ),
                  ScoreNudgeButton(
                    icon: LucideIcons.plus,
                    tooltip: '增大 ${kMinScoreStep.toStringAsFixed(3)}',
                    onPressed: !_inheritMinScore && _minScore < 1
                        ? () {
                            setState(
                              () => _minScore = _roundScore(
                                (_minScore + kMinScoreStep)
                                    .clamp(0.0, 1.0)
                                    .toDouble(),
                              ),
                            );
                            _schedulePreview();
                          }
                        : null,
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _inheritMinScore,
                onChanged: (v) {
                  setState(() {
                    _inheritMinScore = v;
                    if (!v && widget.item?.minScore != null) {
                      _minScore = widget.item!.minScore!;
                    }
                  });
                  _schedulePreview();
                },
                title: const Text(
                  '继承全局阈值',
                  style: TextStyle(fontSize: 13),
                ),
                subtitle: Text(
                  '开启后删除行级阈值，始终跟随全局 min_score'
                  '（当前 ${widget.globalMinScore.toStringAsFixed(3)}）',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
              Text(
                '低于该值的图片不会被打上这个标签，调高更严格、调低更宽松；'
                'SigLIP 分数分布可能很窄，改动前看下面的试算。',
                style: const TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: AppColors.textTertiary,
                ),
              ),
              // ---- 阈值试算（编辑模式） ----
              if (!creating) ...[
                const SizedBox(height: 12),
                _ThresholdPreviewBlock(
                  preview: _preview,
                  loading: _previewing,
                  error: _previewError,
                  onPickQuantile: (score) {
                    setState(() {
                      _inheritMinScore = false;
                      _minScore = _roundScore(score);
                    });
                    _schedulePreview();
                  },
                ),
              ],
              const SizedBox(height: 12),
              Text(
                creating
                    ? '编码文本决定「拿什么文字去和图片比对」；想用多种说法命中'
                          '同一个展示名时才需要单独填它。'
                    : '改展示名会同步改写图片上的该标签；改编码文本 / 模板 / 阈值后端'
                          '只重算这一个标签的全库绑定，不再排队全量重打。',
                style: const TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: tag.isEmpty
              ? null
              : () => Navigator.of(context).pop(
                  VocabularyEditResult(
                    tag: tag,
                    embeddingText: _encoding.text.trim(),
                    // 与全局模板相同 = 没改过，送空串；v1.74.1 起后端取当前
                    // 全局值写入本行快照，之后改全局默认不再影响该候选。
                    promptTemplate: _inheritTemplate
                        ? ''
                        : _prompt.text.trim() == widget.globalTemplate.trim()
                        ? ''
                        : _prompt.text.trim(),
                    inheritPromptTemplate:
                        _inheritTemplate &&
                        (widget.item?.promptTemplate ?? '').trim().isNotEmpty,
                    // 没动过滑杆就不提交（新建 = 跟随全局；编辑 = 保持原值）。
                    minScore:
                        !_inheritMinScore &&
                            _minScore !=
                                (widget.item?.minScore ??
                                    widget.globalMinScore)
                        ? _minScore
                        : null,
                    inheritMinScore:
                        _inheritMinScore && widget.item?.minScore != null,
                  ),
                ),
          child: Text(creating ? '新建' : '保存'),
        ),
      ],
    );
  }
}

/// 阈值试算结果块：预计绑定数 + 分数直方图 + 分位数快设。
class _ThresholdPreviewBlock extends StatelessWidget {
  const _ThresholdPreviewBlock({
    required this.preview,
    required this.loading,
    required this.error,
    required this.onPickQuantile,
  });

  final TagThresholdPreview? preview;
  final bool loading;
  final String? error;
  final ValueChanged<double> onPickQuantile;

  @override
  Widget build(BuildContext context) {
    if (loading && preview == null) {
      return const Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 8),
          Text(
            '试算中（全表扫描，约几秒）…',
            style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
          ),
        ],
      );
    }
    final message = error;
    if (message != null) {
      return Text(
        '试算失败：$message',
        style: const TextStyle(fontSize: 12, color: AppColors.danger),
      );
    }
    final p = preview;
    if (p == null) return const SizedBox.shrink();

    final deltaColor = p.delta > 0
        ? AppColors.accent
        : p.delta < 0
        ? AppColors.pink
        : AppColors.textTertiary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (loading)
          const Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 8),
                Text(
                  '重新试算中…',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
                ),
              ],
            ),
          ),
        Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '预计绑定 ${p.wouldBind} 张',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
            Text(
              '当前 ${p.currentBound} 张',
              style: const TextStyle(
                fontSize: 12.5,
                fontFamily: 'monospace',
                color: AppColors.textSecondary,
              ),
            ),
            Text(
              p.delta == 0 ? '（不变）' : '（${p.delta > 0 ? '+' : ''}${p.delta}）',
              style: TextStyle(
                fontSize: 12.5,
                fontFamily: 'monospace',
                color: deltaColor,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '全库分数 ${p.observedMin.toStringAsFixed(3)}–${p.observedMax.toStringAsFixed(3)}'
          ' · 参与 ${p.totalImages} 张图',
          style: const TextStyle(
            fontSize: 11.5,
            color: AppColors.textTertiary,
          ),
        ),
        const SizedBox(height: 6),
        _ScoreHistogram(buckets: p.histogram, minScore: p.minScore),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final q in p.quantiles)
              ActionChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  'P${q.percent} ${q.score.toStringAsFixed(3)}',
                  style: const TextStyle(fontSize: 11),
                ),
                tooltip: '只留前 ${100 - q.percent}%，把阈值设为 ${q.score.toStringAsFixed(3)}',
                onPressed: () => onPickQuantile(q.score),
              ),
          ],
        ),
        const Text(
          '点击分位数直接套用对应阈值；直方图竖线为当前阈值，左侧为会绑定的部分。',
          style: TextStyle(fontSize: 11, color: AppColors.textTertiary),
        ),
      ],
    );
  }
}

/// 阈值分布直方图（0–0.5，桶宽 0.01）：粉红竖线为当前阈值。
class _ScoreHistogram extends StatelessWidget {
  const _ScoreHistogram({required this.buckets, required this.minScore});

  final List<TagScoreBucket> buckets;
  final double minScore;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 64,
      width: double.infinity,
      child: CustomPaint(
        painter: _ScoreHistogramPainter(buckets: buckets, minScore: minScore),
      ),
    );
  }
}

class _ScoreHistogramPainter extends CustomPainter {
  _ScoreHistogramPainter({required this.buckets, required this.minScore});

  final List<TagScoreBucket> buckets;
  final double minScore;

  @override
  void paint(Canvas canvas, Size size) {
    if (buckets.isEmpty) return;
    var maxCount = 0;
    for (final b in buckets) {
      if (b.count > maxCount) maxCount = b.count;
    }
    if (maxCount == 0) return;
    final n = buckets.length;
    final barW = size.width / n;
    final below = Paint()
      ..color = AppColors.accent.withValues(alpha: 0.85);
    final above = Paint()..color = AppColors.accent.withValues(alpha: 0.22);
    for (var i = 0; i < n; i++) {
      final b = buckets[i];
      if (b.count == 0) continue;
      final h = (b.count / maxCount) * (size.height - 6);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(i * barW, size.height - h, barW * 0.8, h),
          const Radius.circular(1.5),
        ),
        // 桶整体低于阈值 = 会被绑定的部分，用实色；其余弱化。
        b.to <= minScore + 1e-9 ? below : above,
      );
    }
    final x = (minScore / 0.5).clamp(0.0, 1.0).toDouble() * size.width;
    final line = Paint()
      ..color = AppColors.pink
      ..strokeWidth = 1.5;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height), line);
  }

  @override
  bool shouldRepaint(_ScoreHistogramPainter oldDelegate) =>
      oldDelegate.minScore != minScore || !identical(oldDelegate.buckets, buckets);
}

// ---------------------------------------------------------------- 缩略图缓存

/// 缩略图缓存（`/api/settings/thumb-cache`）：后端侧磁盘缓存用量与清理。
class ThumbCacheSection extends StatefulWidget {
  const ThumbCacheSection({super.key, required this.client});

  final ApiClient client;

  @override
  State<ThumbCacheSection> createState() => _ThumbCacheSectionState();
}

class _ThumbCacheSectionState extends State<ThumbCacheSection> {
  late final SystemApi _api = SystemApi(widget.client);

  ThumbCacheInfo? _info;
  bool _loading = true;
  bool _busy = false;
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ThumbCacheSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.client, widget.client)) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await _api.thumbCache();
      if (!mounted) return;
      setState(() {
        _info = info;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空后端缩略图缓存？'),
        content: const Text('清空后再次浏览会按需重新生成缩略图，首次打开会稍慢。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _api.clearThumbCache();
      if (!mounted) return;
      setState(() => _busy = false);
      await _load();
      if (!mounted) return;
      showCapsuleToast(context, '缩略图缓存已清空');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showCapsuleToast(context, '清空失败：${e.message}', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    const description = '后端按需生成的 200 / 800 / 1600 缩略图磁盘缓存，超过上限按 LRU 淘汰。';
    if (_loading) {
      return const SettingsSection(
        title: '后端缩略图缓存',
        description: description,
        children: [_LoadingRow()],
      );
    }
    final error = _error;
    if (error != null) {
      return SettingsSection(
        title: '后端缩略图缓存',
        description: description,
        children: [
          _ErrorRow(
            message: error.isNetworkIssue ? '服务未连接' : error.message,
            onRetry: _load,
          ),
        ],
      );
    }
    final info = _info!;
    return SettingsSection(
      title: '后端缩略图缓存',
      description: description,
      children: [
        _KeyValueRow(label: '缓存文件数', value: '${info.entries} 个'),
        _KeyValueRow(label: '占用空间', value: _formatBytes(info.usedBytes)),
        _KeyValueRow(
          label: '容量上限',
          value: info.limitBytes == 0 ? '不限' : _formatBytes(info.limitBytes),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _busy ? null : _clear,
          icon: const Icon(LucideIcons.brush),
          label: const Text('清空缓存'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 端侧能力说明

/// 端侧能力：如实标注哪些还没接入，并说明格式白名单已由后端统一接管。
class _ClientOnlyNotice extends StatelessWidget {
  const _ClientOnlyNotice();

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: '端侧能力',
      description: '这几项只跑在平板上，不依赖后端接口。',
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.outline),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _NoticeRow(
                icon: LucideIcons.brain,
                title: '端侧 LLM',
                message: '用于把口头描述改写成检索语句，需要先落地模型文件；当前版本未接入。',
              ),
              SizedBox(height: 14),
              _NoticeRow(
                icon: LucideIcons.mic,
                title: '语音控制',
                message: '需求标注为后期版本，当前版本未接入。',
              ),
              SizedBox(height: 14),
              _NoticeRow(
                icon: LucideIcons.image,
                title: '图片格式白名单',
                message:
                    '后端 v1.43 起按魔数探测格式，内置支持 JPEG / PNG / GIF / WebP / BMP / HEIC / HEIF / AVIF，'
                    '不再需要客户端维护白名单；GIF 等动图按 `is_animated` 播放。',
                status: '已由后端接管',
                good: true,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _NoticeRow extends StatelessWidget {
  const _NoticeRow({
    required this.icon,
    required this.title,
    required this.message,
    this.status = '尚未接入',
    this.good = false,
  });

  final IconData icon;
  final String title;
  final String message;

  /// 标题后面跟的状态短语，例如「尚未接入」「已由后端接管」。
  final String status;

  /// true 表示这是正常的说明（用成功色），false 表示待办。
  final bool good;

  @override
  Widget build(BuildContext context) {
    final color = good ? AppColors.ok : AppColors.textTertiary;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$title · $status',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: good ? AppColors.ok : AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                message,
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 小部件

class _LoadingRow extends StatelessWidget {
  const _LoadingRow();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.symmetric(vertical: 12),
    child: Row(
      children: [
        SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        SizedBox(width: 12),
        Text(
          '正在读取服务端设置…',
          style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
        ),
      ],
    ),
  );
}

class _ErrorRow extends StatelessWidget {
  const _ErrorRow({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Icon(LucideIcons.alertCircle, size: 18, color: AppColors.danger),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            message,
            style: const TextStyle(fontSize: 13, color: AppColors.danger),
          ),
        ),
        TextButton.icon(
          onPressed: onRetry,
          icon: const Icon(LucideIcons.refreshCw, size: 18),
          label: const Text('重试'),
        ),
      ],
    );
  }
}

class _KeyValueRow extends StatelessWidget {
  const _KeyValueRow({
    required this.label,
    required this.value,
    this.danger = false,
  });

  final String label;
  final String value;

  /// 异常值（例如处理失败数）用警示色。
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              color: danger ? AppColors.danger : AppColors.textPrimary,
              fontFamily: 'monospace',
            ),
          ),
        ],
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
  return '${value.toStringAsFixed(value >= 100 || unit == 0 ? 0 : 1)} '
      '${units[unit]}';
}
