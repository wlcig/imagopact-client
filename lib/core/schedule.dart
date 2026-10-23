import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import '../models/holiday.dart';
import 'api_client.dart';

/// 休眠调度（前端需求 8 的端侧部分）：规则在设备上评估，靠 root 命令执行。
/// 后端不存储、不下发配置。
///
/// 与文档的差异：文档写的是「规则固定内置，用户只能整体开关」，
/// 实际使用中固定规则不趁手，改为**逐条可增删改**并把规则存本机（hive）。
enum ScheduleAction {
  /// 关屏 / 休眠（`input keyevent 223`）。
  sleep('休眠'),

  /// 亮屏 / 唤醒（`input keyevent 224`）。关屏后靠它自动亮回来。
  wake('亮屏'),

  /// 保持亮屏（`svc power stayon`）。
  keepAwake('保持亮屏'),

  /// 调整亮度（`settings put system screen_brightness`）。
  brightness('调整亮度');

  const ScheduleAction(this.label);

  final String label;

  /// 一次性动作：进入时间窗执行一次即可，离开窗口不需要回滚。
  bool get isOneShot => this == sleep || this == wake;

  /// 会让屏幕亮起来的动作。熄屏期间 Flutter 的每分钟 Timer 会被 Doze 冻结，
  /// 只能靠原生精确闹钟把面板点亮，所以这些动作都要参与「下一次定点亮屏」。
  /// 「保持亮屏」现在会先发 WAKEUP 再置 stayon（见 [RootScheduleExecutor.keepAwake]），
  /// 也算点亮。
  bool get wakesScreen => this == wake || this == keepAwake;
}

/// 规则适用的日期类型。
enum ScheduleDayKind { any, workday, free }

/// 一条调度规则：日期类型 + 时间段 + 动作。
class ScheduleRule {
  const ScheduleRule({
    required this.id,
    required this.label,
    required this.dayKind,
    required this.startMinute,
    required this.endMinute,
    required this.action,
    this.priority = 50,
    this.brightnessPercent,
    this.description = '',
    this.enabled = true,
  });

  final String id;
  final String label;
  final ScheduleDayKind dayKind;

  /// 起始分钟（含）；`startMinute > endMinute` 表示跨零点。
  final int startMinute;
  final int endMinute;
  final ScheduleAction action;

  /// 条件重叠时取优先级高的动作。
  final int priority;

  /// [ScheduleAction.brightness] 的目标亮度百分比。
  final int? brightnessPercent;
  final String description;

  /// 停用的规则留在列表里，但不参与评估。
  final bool enabled;

  /// 时间段描述（`23:30–07:00`）。
  String get windowLabel => '${timeLabel(startMinute)}–${timeLabel(endMinute)}';

  /// 条件描述（`工作日 08:00–19:00`）。
  String get conditionLabel => '$dayLabel $windowLabel';

  /// 动作描述（`亮度 20%`）。
  String get actionLabel => switch (action) {
    ScheduleAction.brightness => '亮度 ${brightnessPercent ?? 50}%',
    _ => action.label,
  };

  String get dayLabel => switch (dayKind) {
    ScheduleDayKind.any => '每天',
    ScheduleDayKind.workday => '工作日',
    ScheduleDayKind.free => '周末 / 节假日',
  };

  /// 窗口长度（分钟）；0 = 空窗口，永远不会命中。
  int get windowLength => (endMinute - startMinute + 1440) % 1440;

  /// 与另一条规则的时间窗是否有交集（用于编辑器里提示重叠）。
  bool overlaps(ScheduleRule other) {
    final sameDayKind =
        dayKind == ScheduleDayKind.any ||
        other.dayKind == ScheduleDayKind.any ||
        dayKind == other.dayKind;
    if (!sameDayKind) return false;
    final length = windowLength;
    final otherLength = other.windowLength;
    if (length == 0 || otherLength == 0) return false;
    for (var minute = 0; minute < 1440; minute++) {
      if (_within(minute, startMinute, length) &&
          _within(minute, other.startMinute, otherLength)) {
        return true;
      }
    }
    return false;
  }

  static bool _within(int minute, int start, int length) =>
      (minute - start + 1440) % 1440 < length;

  /// 分钟数 → `HH:mm`（时间选择器与列表共用）。
  static String timeLabel(int minute) => _hhmm(minute);

  ScheduleRule copyWith({
    String? label,
    ScheduleDayKind? dayKind,
    int? startMinute,
    int? endMinute,
    ScheduleAction? action,
    int? priority,
    int? brightnessPercent,
    bool clearBrightness = false,
    String? description,
    bool? enabled,
  }) => ScheduleRule(
    id: id,
    label: label ?? this.label,
    dayKind: dayKind ?? this.dayKind,
    startMinute: startMinute ?? this.startMinute,
    endMinute: endMinute ?? this.endMinute,
    action: action ?? this.action,
    priority: priority ?? this.priority,
    brightnessPercent: clearBrightness
        ? null
        : (brightnessPercent ?? this.brightnessPercent),
    description: description ?? this.description,
    enabled: enabled ?? this.enabled,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'day_kind': dayKind.name,
    'start': startMinute,
    'end': endMinute,
    'action': action.name,
    'priority': priority,
    'brightness': brightnessPercent,
    'description': description,
    'enabled': enabled,
  };

  factory ScheduleRule.fromJson(Map<String, dynamic> json) => ScheduleRule(
    id: '${json['id'] ?? ''}',
    label: '${json['label'] ?? ''}',
    dayKind: ScheduleDayKind.values.firstWhere(
      (value) => value.name == json['day_kind'],
      orElse: () => ScheduleDayKind.any,
    ),
    startMinute: (json['start'] as num?)?.toInt() ?? 0,
    endMinute: (json['end'] as num?)?.toInt() ?? 0,
    action: ScheduleAction.values.firstWhere(
      (value) => value.name == json['action'],
      orElse: () => ScheduleAction.keepAwake,
    ),
    priority: (json['priority'] as num?)?.toInt() ?? 50,
    brightnessPercent: (json['brightness'] as num?)?.toInt(),
    description: '${json['description'] ?? ''}',
    enabled: json['enabled'] as bool? ?? true,
  );

  bool matches(DateTime now, {required bool isFreeDay}) {
    if (!enabled) return false;
    final dayOk = switch (dayKind) {
      ScheduleDayKind.any => true,
      ScheduleDayKind.workday => !isFreeDay,
      ScheduleDayKind.free => isFreeDay,
    };
    if (!dayOk) return false;
    final length = windowLength;
    if (length == 0) return false;
    final minute = now.hour * 60 + now.minute;
    // 用「距起点走了多远」判断，天然同时支持跨零点（23:30–07:00）与非跨零点。
    return (minute - startMinute + 1440) % 1440 < length;
  }
}

String _hhmm(int minute) {
  final h = (minute ~/ 60) % 24;
  final m = minute % 60;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
}

/// 默认规则集：首次使用时的初始值，用户可随意修改，也可一键恢复。
///
/// 时间窗的含义：进入窗口执行一次动作。`休眠 / 亮屏` 是一次性动作，给几分钟
/// 窗口即可；`保持亮屏 / 亮度` 在整个窗口内视为「正在生效」，离开窗口会回滚。
///
/// 内置的是一张**排班表**：两块日期类型各自把 24 小时切满、首尾相接不留空洞，
/// 亮屏时段用「保持亮屏」（同时会点亮屏幕），熄屏时段用「休眠」。
///
/// - 工作日：08:00–08:20 亮、08:20–22:00 灭、22:00–01:30 亮、01:30–08:00 灭
/// - 休息日：08:00–01:30 亮、01:30–08:00 灭
///
/// 亮屏段不用 `wake` 一次性动作，是因为 `svc power stayon` 只阻止自动息屏、
/// 不点亮屏幕：保持整段亮着必须是「保持亮屏」动作（见
/// [RootScheduleExecutor.keepAwake] 里先发 WAKEUP 再置 stayon）。
const defaultScheduleRules = <ScheduleRule>[
  // ---------------- 工作日 ----------------
  ScheduleRule(
    id: 'workday_awake_morning',
    label: '工作日早晨亮屏',
    dayKind: ScheduleDayKind.workday,
    startMinute: 8 * 60,
    endMinute: 8 * 60 + 20,
    action: ScheduleAction.keepAwake,
    priority: 90,
    description: '08:00 点亮并保持到 08:20，起床就能看到今天要翻的图。',
  ),
  ScheduleRule(
    id: 'workday_sleep_day',
    label: '工作日白天熄屏',
    dayKind: ScheduleDayKind.workday,
    startMinute: 8 * 60 + 20,
    endMinute: 22 * 60,
    action: ScheduleAction.sleep,
    priority: 80,
    description: '08:20 关屏，白天上班不在家时不让面板空亮。',
  ),
  ScheduleRule(
    id: 'workday_awake_night',
    label: '工作日晚间亮屏',
    dayKind: ScheduleDayKind.workday,
    startMinute: 22 * 60,
    endMinute: 1 * 60 + 30,
    action: ScheduleAction.keepAwake,
    priority: 90,
    description: '22:00 点亮并保持到凌晨 01:30（跨零点）。',
  ),
  ScheduleRule(
    id: 'workday_sleep_night',
    label: '工作日夜间熄屏',
    dayKind: ScheduleDayKind.workday,
    startMinute: 1 * 60 + 30,
    endMinute: 8 * 60,
    action: ScheduleAction.sleep,
    priority: 80,
    description: '01:30 关屏，一觉到早上 08:00。',
  ),
  // ---------------- 休息日 ----------------
  ScheduleRule(
    id: 'free_awake',
    label: '休息日亮屏',
    dayKind: ScheduleDayKind.free,
    startMinute: 8 * 60,
    endMinute: 1 * 60 + 30,
    action: ScheduleAction.keepAwake,
    priority: 90,
    description: '周末 / 节假日 08:00 点亮并保持到凌晨 01:30（跨零点）。',
  ),
  ScheduleRule(
    id: 'free_sleep',
    label: '休息日熄屏',
    dayKind: ScheduleDayKind.free,
    startMinute: 1 * 60 + 30,
    endMinute: 8 * 60,
    action: ScheduleAction.sleep,
    priority: 80,
    description: '01:30 关屏，到早上 08:00 再亮。',
  ),
];

/// 按当前时间挑出应执行的规则：条件重叠取优先级最高的一条。
ScheduleRule? pickScheduleRule(
  DateTime now, {
  required bool isFreeDay,
  List<ScheduleRule> rules = defaultScheduleRules,
}) {
  ScheduleRule? best;
  for (final rule in rules) {
    if (!rule.matches(now, isFreeDay: isFreeDay)) continue;
    if (best == null || rule.priority > best.priority) best = rule;
  }
  return best;
}

/// 一次执行记录（存在 hive `schedule_state`）。
class ScheduleRunRecord {
  const ScheduleRunRecord({
    required this.at,
    required this.ruleId,
    required this.ruleLabel,
    required this.actionLabel,
    required this.ok,
    this.detail = '',
  });

  final DateTime at;
  final String ruleId;
  final String ruleLabel;
  final String actionLabel;
  final bool ok;
  final String detail;

  Map<String, Object?> toJson() => {
    'at': at.toIso8601String(),
    'rule_id': ruleId,
    'rule_label': ruleLabel,
    'action_label': actionLabel,
    'ok': ok,
    'detail': detail,
  };

  factory ScheduleRunRecord.fromJson(Map<String, dynamic> json) =>
      ScheduleRunRecord(
        at: DateTime.tryParse('${json['at']}') ?? DateTime.now(),
        ruleId: '${json['rule_id'] ?? ''}',
        ruleLabel: '${json['rule_label'] ?? ''}',
        actionLabel: '${json['action_label'] ?? ''}',
        ok: json['ok'] as bool? ?? false,
        detail: '${json['detail'] ?? ''}',
      );
}

/// 一次 root 授权检测的结论（存在 hive `schedule_state`）。
///
/// 为什么要落盘：`su` 每次被调用，Magisk / SuperSU 都会弹一次授权提示，
/// 所以只在「应用重启后自动验证一次」（[ScheduleController.autoVerifyOnLaunch]）
/// 或用户手动点「检测并授权」时才真正探测并刷新这里；其余时候只读缓存。
class RootProbeRecord {
  const RootProbeRecord({required this.ok, required this.at, this.detail});

  final bool ok;
  final DateTime at;
  final String? detail;

  Map<String, Object?> toJson() => {
    'ok': ok,
    'at': at.toIso8601String(),
    'detail': detail,
  };

  factory RootProbeRecord.fromJson(Map<String, dynamic> json) =>
      RootProbeRecord(
        ok: json['ok'] as bool? ?? false,
        at: DateTime.tryParse('${json['at']}') ?? DateTime.now(),
        detail: json['detail'] as String?,
      );
}

/// 执行结果：命令是否成功 + 可读说明。
class ScheduleExecResult {
  const ScheduleExecResult(this.ok, this.detail);

  final bool ok;
  final String detail;
}

/// root 命令执行器。抽成接口，测试里换成假实现。
abstract class ScheduleExecutor {
  /// 探测 root：ok = 可用，detail 里带原因（失败时用于提示）。
  Future<ScheduleExecResult> probeRoot();

  Future<ScheduleExecResult> sleep();
  Future<ScheduleExecResult> wake();
  Future<ScheduleExecResult> keepAwake(bool on);
  Future<ScheduleExecResult> setBrightness(int percent);

  /// 读当前亮度（detail 里带 `自动亮度开关` 与 `0-255 原始值`），
  /// 降亮度前备份用。
  Future<ScheduleExecResult> getBrightness();

  /// 恢复亮度：写回备份的原始值，并还原自动亮度开关。
  Future<ScheduleExecResult> restoreBrightness(int rawValue, bool autoMode);
}

/// 用 `su -c` 执行系统命令的实现。
///
/// `su` 不在应用进程的 PATH 里（部分设备直接空 PATH），所以按绝对路径逐个尝试，
/// 全部找不到才判定为「没有 root」。首次调用会触发 Magisk 的授权弹窗，
/// 所以只在应用启动后自动验证一次、或用户手动检测时才调用
/// （见 [ScheduleController.autoVerifyOnLaunch] / [ScheduleController.probeRoot]）。
class RootScheduleExecutor implements ScheduleExecutor {
  const RootScheduleExecutor({this.timeout = const Duration(seconds: 20)});

  final Duration timeout;

  /// 常见位置 + 兜底 PATH 查找。
  static const suCandidates = <String>[
    '/product/bin/su',
    '/system/bin/su',
    '/system/xbin/su',
    '/sbin/su',
    '/debug_ramdisk/su',
    'su',
  ];

  /// 上次执行成功的 su 路径（进程级）。设备上通常只有一个能用，
  /// 记住它可以少跑几次失败的 [Process.run]，也少几次授权请求。
  static String? _resolvedSu;

  /// 真正执行一条命令。只有「路径不存在」才抛 [ProcessException]，
  /// 让调用方继续试下一个候选；其余情况都返回结果。
  Future<ScheduleExecResult> _exec(String su, String command) async {
    final result = await Process.run(su, ['-c', command]).timeout(timeout);
    final output = '${result.stdout}${result.stderr}'.trim();
    if (result.exitCode == 0) return ScheduleExecResult(true, output);
    return ScheduleExecResult(
      false,
      output.isEmpty ? 'su 退出码 ${result.exitCode}' : output,
    );
  }

  Future<ScheduleExecResult> _run(String command) async {
    ScheduleExecResult? lastFailure;
    final cached = _resolvedSu;
    if (cached != null) {
      try {
        final result = await _exec(cached, command);
        return result;
      } on ProcessException {
        _resolvedSu = null; // 缓存失效，退回全量探测。
      } on TimeoutException {
        return const ScheduleExecResult(false, '执行超时：可能没有授予 root 权限');
      }
    }
    for (final su in suCandidates) {
      if (su == cached) continue;
      try {
        final result = await _exec(su, command);
        _resolvedSu = su;
        return result;
      } on ProcessException catch (e) {
        lastFailure = ScheduleExecResult(false, '无法执行 $su：${e.message}');
      } on TimeoutException {
        return const ScheduleExecResult(false, '执行超时：可能没有授予 root 权限');
      }
    }
    return lastFailure ?? const ScheduleExecResult(false, '找不到 su：设备可能没有 root');
  }

  @override
  Future<ScheduleExecResult> probeRoot() async {
    final result = await _run('id');
    if (!result.ok) return result;
    final rooted = result.detail.contains('uid=0');
    return ScheduleExecResult(
      rooted,
      rooted ? result.detail : 'su 可用但不是 root：${result.detail}',
    );
  }

  @override
  Future<ScheduleExecResult> sleep() => _run('input keyevent 223');

  @override
  Future<ScheduleExecResult> wake() => _run('input keyevent 224');

  @override
  Future<ScheduleExecResult> keepAwake(bool on) => _run(
    on
        // `svc power stayon` 只阻止自动息屏，屏幕关着的时候不会点亮它：
        // 亮屏时段的规则若只发 stayon，屏还黑着就被「保持」了。
        // WAKEUP 在屏幕已亮时是空操作，合在一条命令里省一次 su。
        ? 'input keyevent 224; svc power stayon true'
        : 'svc power stayon false',
  );

  @override
  Future<ScheduleExecResult> setBrightness(int percent) {
    final value = (percent.clamp(0, 100) * 255 / 100).round();
    // 先关自动亮度，否则写入的值会被系统立刻覆盖。
    return _run(
      'settings put system screen_brightness_mode 0; '
      'settings put system screen_brightness $value',
    );
  }

  @override
  Future<ScheduleExecResult> getBrightness() => _run(
    'settings get system screen_brightness_mode; '
    'settings get system screen_brightness',
  );

  @override
  Future<ScheduleExecResult> restoreBrightness(int rawValue, bool autoMode) =>
      _run(
        'settings put system screen_brightness_mode ${autoMode ? 1 : 0}; '
        'settings put system screen_brightness $rawValue',
      );
}

/// 从 `getBrightness` 的输出解析亮度快照；解析不出返回 null（无法备份）。
BrightnessSnapshot? parseBrightnessSnapshot(String detail) {
  final values = <int>[];
  for (final line in detail.split(RegExp(r'[\s;]+'))) {
    final value = int.tryParse(line.trim());
    if (value != null) values.add(value);
  }
  if (values.isEmpty) return null;
  final raw = values.last.clamp(0, 255);
  // 第一行是 screen_brightness_mode（0/1）；缺省或异常时按「自动」处理，
  // 恢复成自动最接近用户原本的观感。
  final mode = values.length >= 2 ? values.first : 1;
  return BrightnessSnapshot(autoMode: mode != 0, rawValue: raw);
}

/// 降亮度前记录的设备亮度状态（存在 hive，重启后也能恢复）。
class BrightnessSnapshot {
  const BrightnessSnapshot({required this.autoMode, required this.rawValue});

  /// 备份时自动亮度（screen_brightness_mode）是否开启。
  final bool autoMode;

  /// 备份的亮度原始值（0-255）。
  final int rawValue;

  Map<String, Object?> toJson() => {'auto': autoMode, 'raw': rawValue};

  factory BrightnessSnapshot.fromJson(Map<String, dynamic> json) =>
      BrightnessSnapshot(
        autoMode: json['auto'] as bool? ?? true,
        rawValue: (json['raw'] as num?)?.toInt() ?? 128,
      );
}

/// 本地状态存储（hive `schedule_state`：开关、规则、上次执行记录）。
abstract class ScheduleStore {
  bool get enabled;
  Future<void> setEnabled(bool value);

  /// 用户调整过的规则；null = 还没改过，用 [defaultScheduleRules]。
  List<ScheduleRule>? get rules;
  Future<void> setRules(List<ScheduleRule> rules);

  ScheduleRunRecord? get lastRun;
  Future<void> setLastRun(ScheduleRunRecord record);

  /// 上次 root 授权检测的结论（没有就返回 null）。
  RootProbeRecord? get rootProbe;
  Future<void> setRootProbe(RootProbeRecord record);

  /// 降亮度前备份的设备亮度；null = 当前没有未恢复的降亮度。
  BrightnessSnapshot? get brightnessBackup;
  Future<void> setBrightnessBackup(BrightnessSnapshot? snapshot);

  static const boxName = 'schedule_state';
  static const _kEnabled = 'enabled';
  static const _kRules = 'rules';
  static const _kLastRun = 'last_run';
  static const _kRootProbe = 'root_probe';
  static const _kBrightnessBackup = 'brightness_backup';

  static Future<ScheduleStore> open() async {
    final box = await Hive.openBox(boxName);
    return HiveScheduleStore(box);
  }
}

/// 存储不可用（例如 Hive 打不开）时的降级实现：只在内存里记，重启即丢。
class MemoryScheduleStore implements ScheduleStore {
  MemoryScheduleStore({List<ScheduleRule>? rules}) {
    _rules = rules;
  }
  bool _enabled = false;
  List<ScheduleRule>? _rules;
  ScheduleRunRecord? _lastRun;
  RootProbeRecord? _rootProbe;
  BrightnessSnapshot? _brightnessBackup;

  @override
  bool get enabled => _enabled;

  @override
  Future<void> setEnabled(bool value) async => _enabled = value;

  @override
  List<ScheduleRule>? get rules => _rules;

  @override
  Future<void> setRules(List<ScheduleRule> rules) async => _rules = rules;

  @override
  ScheduleRunRecord? get lastRun => _lastRun;

  @override
  Future<void> setLastRun(ScheduleRunRecord record) async => _lastRun = record;

  @override
  RootProbeRecord? get rootProbe => _rootProbe;

  @override
  Future<void> setRootProbe(RootProbeRecord record) async =>
      _rootProbe = record;

  @override
  BrightnessSnapshot? get brightnessBackup => _brightnessBackup;

  @override
  Future<void> setBrightnessBackup(BrightnessSnapshot? snapshot) async =>
      _brightnessBackup = snapshot;
}

class HiveScheduleStore implements ScheduleStore {
  HiveScheduleStore(this._box);

  final Box<dynamic> _box;

  @override
  bool get enabled => _box.get(ScheduleStore._kEnabled) as bool? ?? false;

  @override
  Future<void> setEnabled(bool value) =>
      _box.put(ScheduleStore._kEnabled, value);

  @override
  List<ScheduleRule>? get rules {
    final raw = _box.get(ScheduleStore._kRules);
    // 从未写过 → null，由上层回落到默认排班表。
    if (raw is! List) return null;
    final rules = <ScheduleRule>[];
    for (final entry in raw) {
      if (entry is Map) {
        rules.add(ScheduleRule.fromJson(entry.cast<String, dynamic>()));
      }
    }
    // 写过就是答案：空数组表示「用户把规则全删了」，不能当成「没配过」——
    // 否则删掉最后一条会立刻复活默认 6 条，并顺手用默认集评估当前时刻执行。
    return rules;
  }

  @override
  Future<void> setRules(List<ScheduleRule> rules) => _box.put(
    ScheduleStore._kRules,
    [for (final rule in rules) rule.toJson()],
  );

  @override
  ScheduleRunRecord? get lastRun {
    final raw = _box.get(ScheduleStore._kLastRun);
    if (raw is Map) {
      return ScheduleRunRecord.fromJson(raw.cast<String, dynamic>());
    }
    return null;
  }

  @override
  Future<void> setLastRun(ScheduleRunRecord record) =>
      _box.put(ScheduleStore._kLastRun, record.toJson());

  @override
  RootProbeRecord? get rootProbe {
    final raw = _box.get(ScheduleStore._kRootProbe);
    if (raw is Map) {
      return RootProbeRecord.fromJson(raw.cast<String, dynamic>());
    }
    return null;
  }

  @override
  Future<void> setRootProbe(RootProbeRecord record) =>
      _box.put(ScheduleStore._kRootProbe, record.toJson());

  @override
  BrightnessSnapshot? get brightnessBackup {
    final raw = _box.get(ScheduleStore._kBrightnessBackup);
    if (raw is Map) {
      try {
        return BrightnessSnapshot.fromJson(raw.cast<String, dynamic>());
      } on Object {
        return null;
      }
    }
    return null;
  }

  @override
  Future<void> setBrightnessBackup(BrightnessSnapshot? snapshot) =>
      _box.put(ScheduleStore._kBrightnessBackup, snapshot?.toJson());
}

/// 节假日来源（`/api/holidays`）：按年缓存在内存里并落到 hive `holiday_cache`，
/// 取不到时先用本地缓存，连缓存都没有才降级为「周末即休息」。
class HolidayService {
  HolidayService(this.client, {this.persist = true});

  final ApiClient client;

  /// 是否写本地缓存（测试里关掉，避免初始化 Hive）。
  final bool persist;

  static const boxName = 'holiday_cache';

  final Map<int, HolidayCalendar> _cache = {};
  final Map<int, DateTime> _fetchedAt = {};
  Box<dynamic>? _box;
  bool _boxTried = false;

  Future<Box<dynamic>?> _openBox() async {
    if (!persist) return null;
    if (_boxTried) return _box;
    _boxTried = true;
    try {
      _box = await Hive.openBox(boxName);
    } on Object {
      _box = null;
    }
    return _box;
  }

  /// 某年日历上次成功拉取的时间；没拉过（或只有磁盘缓存）返回 null。
  ///
  /// 「每天 0 点更新」的判定依据：App 启动 / 跨天时看这个时间，
  /// 不是今天的就重新拉一次——**不阻塞启动**，调度页在后台刷新即可。
  Future<DateTime?> fetchedAt(int year) async {
    final memory = _fetchedAt[year];
    if (memory != null) return memory;
    final box = await _openBox();
    final raw = box?.get('at_$year');
    return raw is String ? DateTime.tryParse(raw) : null;
  }

  Future<HolidayCalendar> forDay(DateTime day) async {
    final key = day.year;
    final cached = _cache[key];
    if (cached != null) return cached;

    HolidayCalendar calendar;
    try {
      final data = await client.getData('/api/holidays', query: {'year': key});
      final json = (data as Map).cast<String, dynamic>();
      calendar = HolidayCalendar.fromJson(json);
      _fetchedAt[key] = DateTime.now();
      unawaited(_save(key, json));
    } on ApiException {
      calendar = (await _loadFromDisk(key)) ?? HolidayCalendar.empty(key);
    }
    _cache[key] = calendar;
    return calendar;
  }

  DateTime get clock => DateTime.now();

  Future<void> _save(int year, Map<String, dynamic> json) async {
    final box = await _openBox();
    if (box == null) return;
    try {
      await box.put('$year', json);
      await box.put('at_$year', _fetchedAt[year]!.toIso8601String());
    } on Object {
      // 写缓存失败不影响调度。
    }
  }

  Future<HolidayCalendar?> _loadFromDisk(int year) async {
    final box = await _openBox();
    final raw = box?.get('$year');
    if (raw is Map) {
      try {
        return HolidayCalendar.fromJson(raw.cast<String, dynamic>());
      } on Object {
        return null;
      }
    }
    return null;
  }
}

/// 调度控制器：定时（默认每分钟）评估规则并执行。
/// 只在「匹配到的规则与上次不同」时执行，避免每分钟重复发命令。
class ScheduleController extends ChangeNotifier {
  ScheduleController({
    required this.store,
    this.executor = const RootScheduleExecutor(),
    HolidayService? holidays,
    this.tickInterval = const Duration(minutes: 1),
    this.clock = DateTime.now,
  }) {
    _holidays = holidays;
  }

  final ScheduleStore store;
  final ScheduleExecutor executor;
  HolidayService? _holidays;
  final Duration tickInterval;

  /// 取当前时间；测试里换成固定时钟。
  final DateTime Function() clock;

  Timer? _timer;
  bool _disposed = false;
  bool _busy = false;
  bool _loaded = false;
  bool _rootProbed = false;

  /// 本次应用启动是否已经自动验证过 root（每个进程只做一次）。
  bool _launchVerified = false;

  /// 上一次已执行的规则 id（null = 无规则匹配）。
  /// 上一次已执行的「效果签名」：规则 id + 动作 + 亮度。
  /// 用签名而不是单纯 id，是为了「动作被改了要重新执行，只改名字则不必」，
  /// 也避免用户每改一次规则就多发一次 su（会重复弹 Magisk 授权提示）。
  String? _appliedSignature;
  ScheduleAction? _appliedAction;

  /// 上一次**执行失败**的效果签名与时刻。
  ///
  /// 失败时不推进 [_appliedSignature]，下一分钟 tick 就会重试；但如果每条
  /// 规则都每分钟去敲一次 su（会反复弹 Magisk 授权提示），所以这里记下失败
  /// 签名做 5 分钟退避，窗口期内不再重试。
  String? _failedSignature;
  DateTime? _failedAt;

  static const Duration _failureBackoff = Duration(minutes: 5);

  static String? _signatureOf(ScheduleRule? rule) => rule == null
      ? null
      : '${rule.id}|${rule.action.name}|${rule.brightnessPercent ?? ''}';

  bool? _rootAvailable;
  bool _checkingRoot = false;
  String? _rootDetail;

  /// 本次会话里是否真的跑过 su（手动检测）。
  /// 自动路径只吃缓存，所以「有结论」和「这次验证过」要分开看。
  bool _rootVerified = false;
  DateTime? _rootCheckedAt;
  HolidayCalendar? _calendar;
  String? _lastError;

  /// 下一次放假（含今天）与距今天数；日历没数据时为 null。
  DateTime? _nextFreeDay;
  int _nextFreeDaysAway = 0;

  /// 跨天刷新用的 0 点定时器。
  Timer? _midnightTimer;

  /// 原生精确闹钟通道（仅 Android 注册；其他平台调用会抛 MissingPluginException）。
  static const MethodChannel _wakeChannel = MethodChannel('imagopact/schedule');

  /// 已下发给系统闹钟的「下一次亮屏」；与计算结果相同就不重复下发。
  DateTime? _scheduledWake;

  bool get enabled => store.enabled;
  ScheduleRunRecord? get lastRun => store.lastRun;

  /// 当前生效的规则集：用户改过就用改过的，否则用默认集。
  List<ScheduleRule> get rules => store.rules ?? defaultScheduleRules;
  bool get usingDefaultRules => store.rules == null;

  bool? get rootAvailable => _rootAvailable;

  /// 还没有任何结论（缓存和本次检测都没有，页面据此显示「尚未检测」）。
  bool get rootProbed => _rootProbed;

  /// 本次会话验证过（启动后自动验证或用户手动检测），而不是读的缓存。
  bool get rootVerified => _rootVerified;

  /// 结论的时间：本次检测用检测时刻，缓存态用上次检测的时刻。
  DateTime? get rootCheckedAt => _rootCheckedAt;

  /// root 探测结果的说明（失败原因 / 成功时的 uid 行）。
  String? get rootDetail => _rootDetail;
  bool get checkingRoot => _checkingRoot;
  HolidayCalendar? get calendar => _calendar;
  String? get lastError => _lastError;

  /// 规则里的「保持亮屏」是否正在生效（UI 用）。
  bool get keepAwakeActive => _appliedAction == ScheduleAction.keepAwake;

  /// 节假日接口没给出数据（调用方用于提示已降级为周末判定）。
  bool get holidaysDegraded => _calendar != null && _calendar!.isEmpty;

  /// 下一次放假的展示文案；日历没数据时返回 null。
  String? get nextHolidayLabel {
    final day = _nextFreeDay;
    if (day == null) return null;
    final weekday = const ['一', '二', '三', '四', '五', '六', '日'][day.weekday - 1];
    final date = '${day.month}月${day.day}日 周$weekday';
    return _nextFreeDaysAway == 0
        ? '今天在放假（$date）'
        : '下一次放假：$date · 还有 $_nextFreeDaysAway 天';
  }

  /// 读取本地开关与规则并（在已开启时）启动定时器。
  /// 幂等：页面每次进来都会调，但只真正读一次；**不碰 root**。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    // 自动路径绝不跑 su —— 每次调用都会让 Magisk / SuperSU 弹授权提示。
    // 这里只把上次「手动检测」的结论读回来展示。
    _restoreRootState();
    _notify();
    if (enabled) start();
    // 节假日：App 启动时只看上次拉取时间，不是今天取的就后台刷新一次
    //（await 会拖慢启动，这里 fire-and-forget；每天 0 点也会再刷）。
    if (await _calendarStale()) {
      unawaited(refreshCalendar());
    } else {
      unawaited(_computeNextFreeDay());
    }
    _scheduleMidnightRefresh();
    unawaited(refreshWakeAlarm());
  }

  /// 当年日历今天拉取过吗？没拉过（或拉的是昨天以前）就算过期。
  Future<bool> _calendarStale() async {
    final holidays = _holidays;
    if (holidays == null) return false;
    final now = clock();
    final fetched = await holidays.fetchedAt(now.year);
    final todayStart = DateTime(now.year, now.month, now.day);
    return fetched == null || fetched.isBefore(todayStart);
  }

  /// 每天 0 点刷新节假日（跨年前后各一次，保证两年数据都在）。
  void _scheduleMidnightRefresh() {
    _midnightTimer?.cancel();
    final now = clock();
    final nextMidnight = DateTime(
      now.year,
      now.month,
      now.day,
    ).add(const Duration(days: 1));
    _midnightTimer = Timer(nextMidnight.difference(now), () {
      if (_disposed) return;
      unawaited(refreshCalendar());
      _scheduleMidnightRefresh();
    });
  }

  /// 从今天起找下一个休息日（跨年时取下一年的年历接着找）。
  Future<void> _computeNextFreeDay() async {
    final today = clock();
    var day = DateTime(today.year, today.month, today.day);
    for (var i = 0; i < 400; i++) {
      final calendar = await _resolveCalendar(day);
      if (_disposed) return;
      if (calendar.isFreeDay(day)) {
        _nextFreeDay = day;
        _nextFreeDaysAway = i;
        _notify();
        return;
      }
      day = day.add(const Duration(days: 1));
    }
    _nextFreeDay = null;
    _notify();
  }

  // ---------------- 定点亮屏（原生精确闹钟兜底） ----------------

  /// 找下一条会亮屏（[ScheduleAction.wakesScreen]）的时间：往后看 8 天，
  /// 每天的日期类型按节假日年历判定（拿不到就按周末）。
  Future<DateTime?> nextWakeOccurrence() async {
    if (!enabled) return null;
    var day = DateTime(clock().year, clock().month, clock().day);
    for (var i = 0; i < 8; i++) {
      final calendar = await _resolveCalendar(day);
      if (_disposed) return null;
      DateTime? best;
      for (final rule in rules) {
        if (!rule.enabled || !rule.action.wakesScreen) continue;
        final dayOk = switch (rule.dayKind) {
          ScheduleDayKind.any => true,
          ScheduleDayKind.workday => !calendar.isFreeDay(day),
          ScheduleDayKind.free => calendar.isFreeDay(day),
        };
        if (!dayOk) continue;
        final candidate = day.add(Duration(minutes: rule.startMinute));
        // 跨零点的亮屏窗（start > end）在「进入窗口那一刻」亮屏：
        // 今天这一场已经过了就不再补（下一次在后续某天的 start）。
        if (rule.endMinute <= rule.startMinute &&
            i == 0 &&
            !candidate.isAfter(clock())) {
          continue;
        }
        if (candidate.isAfter(clock()) &&
            (best == null || candidate.isBefore(best))) {
          best = candidate;
        }
      }
      if (best != null) return best;
      day = day.add(const Duration(days: 1));
    }
    return null;
  }

  /// 把「下一次定点亮屏」对齐到系统精确闹钟。
  ///
  /// Flutter 的每分钟 Timer 在 Doze / 应用冻结时会被推迟，熄屏过夜后
  /// 「7:00 亮屏」会迟到甚至不触发；交给 AlarmManager（setExactAndAllowWhileIdle
  /// + 屏幕级 WakeLock）后，到点由系统唤醒面板，不依赖应用进程活着。
  /// 失败静默：闹钟只是兜底，规则本身的评估照常进行。
  Future<void> refreshWakeAlarm() async {
    if (!Platform.isAndroid || _disposed) return;
    try {
      if (!enabled) {
        if (_scheduledWake == null) return;
        _scheduledWake = null;
        await _wakeChannel.invokeMethod<Object?>('cancelWake');
        return;
      }
      final next = await nextWakeOccurrence();
      if (_disposed) return;
      if (next == _scheduledWake) return;
      _scheduledWake = next;
      if (next == null) {
        await _wakeChannel.invokeMethod<Object?>('cancelWake');
      } else {
        await _wakeChannel.invokeMethod<Object?>('scheduleWake', {
          'epochMs': next.millisecondsSinceEpoch,
        });
      }
    } on Exception {
      // 原生侧不可用（旧平台 / 通道没注册）不影响规则本身的执行。
    }
  }

  /// 从本地缓存恢复上次的授权结论（同步、不发命令）。
  void _restoreRootState() {
    if (_rootProbed) return; // 本次会话已有结论，别被旧缓存覆盖。
    final cached = store.rootProbe;
    if (cached == null) return;
    _rootAvailable = cached.ok;
    _rootDetail = cached.detail;
    _rootCheckedAt = cached.at;
    _rootProbed = true;
  }

  /// 应用重启后自动验证一次 root 授权。
  ///
  /// 时机固定在「启动后」（用户自己重启，能预期），而不是进入页面或自动 tick
  /// 的那一刻 —— 后者会让 Magisk 的授权提示在滚动看图时突然冒出来，App 无法控制。
  /// 每个应用生命周期只验证一次，之后页面进来只读本次结论或缓存，
  /// 用户点「重新检测」才会再次执行 su。
  Future<void> autoVerifyOnLaunch() async {
    if (_launchVerified) return;
    _launchVerified = true;
    await load();
    if (_rootVerified) return; // 本次会话已经验证过，不必再跑 su。
    await probeRoot(force: true);
  }

  /// 检测 root。
  ///
  /// `force: false`（自动路径）**不会**执行 su：su 一旦被调用，Magisk /
  /// SuperSU 就会弹一次授权提示，出现在滚动看图这种无关时刻非常干扰，
  /// 而且出现时间取决于系统，App 控制不了。所以自动路径只读缓存结论。
  ///
  /// 只有应用启动后的自动验证（[autoVerifyOnLaunch]）和用户手动点「检测并授权」
  /// （`force: true`）才真正探测；其余自动路径只读缓存，避免 Magisk 在
  /// 滚动看图这种无关时刻弹授权提示。
  Future<void> probeRoot({bool force = false}) async {
    if (_checkingRoot) return;
    if (!force) {
      _restoreRootState();
      _notify();
      return;
    }
    _checkingRoot = true;
    _rootDetail = null;
    _notify();
    try {
      final probe = await executor.probeRoot();
      _rootAvailable = probe.ok;
      _rootDetail = probe.detail.isEmpty ? null : probe.detail;
      _rootProbed = true;
      // 本次会话确实验证过了：即使后面落盘失败，也不该在启动时再跑一次 su。
      _rootVerified = true;
    } on Exception catch (e) {
      _rootAvailable = false;
      _rootDetail = '$e';
      _rootProbed = true;
    }
    try {
      final record = RootProbeRecord(
        ok: _rootAvailable ?? false,
        at: clock(),
        detail: _rootDetail,
      );
      _rootCheckedAt = record.at;
      await store.setRootProbe(record);
    } on Object catch (e) {
      // 落盘失败不影响本次结论（HiveError 是 Error，`on Exception` 接不住；
      // 之前它会让下面的 _checkingRoot = false 执行不到，按钮永久禁用）。
      _lastError = '$e';
    } finally {
      _checkingRoot = false;
      _notify();
    }
    // 刚确认能用了：把「上次执行过的签名」清掉，让下一次 tick 重跑当前规则。
    if (_rootAvailable == true && enabled) {
      _appliedSignature = null;
      _failedSignature = null;
      unawaited(tick());
    }
  }

  Future<void> refreshCalendar([DateTime? now]) async {
    final holidays = _holidays;
    if (holidays == null) return;
    try {
      final calendar = await holidays.forDay(now ?? clock());
      if (_disposed) return;
      _calendar = calendar;
      _notify();
      unawaited(_computeNextFreeDay());
    } on Exception {
      // 节假日取不到不影响调度（按周末判定）。
    }
  }

  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(tickInterval, (_) => tick());
  }

  /// 停掉定时器（不改开关状态）。
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> setEnabled(bool value) async {
    await store.setEnabled(value);
    if (value) {
      _appliedSignature = null;
      _appliedAction = null;
      // 开启调度时不自动探测 root：跑 su 会立刻弹系统授权提示，
      // 用户只是开个开关不该被打断；没验证过就一直显示上次的结论。
      _restoreRootState();
      start();
      await tick();
    } else {
      stop();
      // 关掉调度时把「保持亮屏」「被压低的亮度」都还原，否则系统会被钉住。
      if (_appliedAction == ScheduleAction.keepAwake) {
        await executor.keepAwake(false);
      }
      if (store.brightnessBackup != null) {
        try {
          final backup = store.brightnessBackup!;
          await executor.restoreBrightness(backup.rawValue, backup.autoMode);
        } on Exception {
          // 关开关时的恢复失败不阻塞流程。
        }
        await store.setBrightnessBackup(null);
      }
      _appliedSignature = null;
      _appliedAction = null;
    }
    _notify();
  }

  // ---------------- 规则编辑 ----------------

  /// 覆盖整份规则集（增删改都走这里）。
  /// 不重置执行记录：tick() 用「效果签名」比对，动作真的变了才会重新执行。
  Future<void> setRules(List<ScheduleRule> next) async {
    await store.setRules(next);
    _notify();
    if (enabled) await tick();
    unawaited(refreshWakeAlarm());
  }

  /// 新增或按 id 覆盖一条规则。
  Future<void> upsertRule(ScheduleRule rule) async {
    final next = [...rules];
    final index = next.indexWhere((item) => item.id == rule.id);
    if (index == -1) {
      next.add(rule);
    } else {
      next[index] = rule;
    }
    await setRules(next);
  }

  Future<void> removeRule(String id) async {
    await setRules([
      for (final rule in rules)
        if (rule.id != id) rule,
    ]);
  }

  /// 恢复默认规则集（覆盖本地自定义规则）。
  Future<void> resetRules() => setRules([...defaultScheduleRules]);

  /// 当前时间命中的规则（用已缓存的节假日做同步判定，供列表标注「生效中」）。
  ScheduleRule? get effectiveRule {
    final moment = clock();
    final calendar = _calendar ?? HolidayCalendar.empty(moment.year);
    return pickScheduleRule(
      moment,
      isFreeDay: calendar.isFreeDay(moment),
      rules: rules,
    );
  }

  /// 当前时间应执行的规则（UI 展示用，不执行；会按需取节假日）。
  Future<ScheduleRule?> ruleForNow([DateTime? now]) async {
    final moment = now ?? clock();
    final calendar = await _resolveCalendar(moment);
    return pickScheduleRule(
      moment,
      isFreeDay: calendar.isFreeDay(moment),
      rules: rules,
    );
  }

  Future<HolidayCalendar> _resolveCalendar(DateTime day) async {
    final cached = _calendar;
    if (cached != null && cached.year == day.year) return cached;
    final holidays = _holidays;
    if (holidays == null) return HolidayCalendar.empty(day.year);
    final calendar = await holidays.forDay(day);
    if (!_disposed) {
      _calendar = calendar;
      _notify();
    }
    return calendar;
  }

  /// 立即按当前时间执行一次（用户手动触发，不看开关状态）。
  Future<ScheduleRunRecord> runNow({DateTime? now}) async {
    final moment = now ?? clock();
    final rule = await ruleForNow(moment);
    return _execute(rule, moment, force: true);
  }

  /// 定时评估：命中规则的效果与上次不同才执行。
  Future<void> tick() async {
    if (!enabled || _busy || _disposed) return;
    final moment = clock();
    // 每分钟对齐一次定点亮屏闹钟：一次性闹钟触发后要排下一次，
    // 规则改动 / 跨天（日期类型变了）也要跟着变；已对齐时是空操作。
    unawaited(refreshWakeAlarm());
    final rule = await ruleForNow(moment);
    final signature = _signatureOf(rule);
    if (signature == _appliedSignature) return;
    // 刚失败过的同一效果：等退避窗口过去再重试，别每分钟都敲一次 su。
    final failedAt = _failedAt;
    if (signature != null &&
        signature == _failedSignature &&
        failedAt != null &&
        moment.difference(failedAt) < _failureBackoff) {
      return;
    }
    await _execute(rule, moment);
  }

  /// 进入亮度窗口前备份设备亮度。已有备份就不覆盖：
  /// 那是用户「真正的原亮度」，重复备份会把压低后的值当成原值。
  Future<void> _backupBrightnessBeforeDim() async {
    if (store.brightnessBackup != null) return;
    try {
      final probe = await executor.getBrightness();
      if (!probe.ok) return;
      final snapshot = parseBrightnessSnapshot(probe.detail);
      if (snapshot != null) await store.setBrightnessBackup(snapshot);
    } on Exception {
      // 备份失败就不恢复（保持现状），不影响降亮度本身。
    }
  }

  /// 离开亮度窗口 / 切到其它规则 / 关闭调度：把备份的亮度写回去。
  /// 返回执行记录；没有需要恢复的内容时返回 null。
  Future<ScheduleRunRecord?> _restoreBrightnessIfNeed(DateTime moment) async {
    final backup = store.brightnessBackup;
    if (backup == null) return null;
    _appliedAction = null;
    _appliedSignature = null;
    final result = await executor.restoreBrightness(
      backup.rawValue,
      backup.autoMode,
    );
    // 只有真的写回去才丢掉备份。之前是「先删后恢复」：su 超时 / 被 Magisk
    // 拒绝时这次恢复失败，备份又已经没了，用户的原亮度就永久丢失 ——
    // 下次再进亮度窗口，还会把已经压低的亮度当成「原亮度」备份，越用越偏。
    if (result.ok) {
      await store.setBrightnessBackup(null);
    }
    final record = ScheduleRunRecord(
      at: moment,
      ruleId: 'restore_brightness',
      ruleLabel: '恢复亮度',
      actionLabel: '亮度恢复（自动亮度${backup.autoMode ? '开' : '关'}）',
      ok: result.ok,
      detail: result.detail,
    );
    await store.setLastRun(record);
    _lastError = result.ok ? null : result.detail;
    return record;
  }

  Future<ScheduleRunRecord> _execute(
    ScheduleRule? rule,
    DateTime moment, {
    bool force = false,
  }) async {
    _busy = true;
    try {
      // 规则消失时，把之前生效的效果收回来（保持亮屏 / 被压低的亮度）。
      if (rule == null) {
        final restored = await _restoreBrightnessIfNeed(moment);
        if (restored != null) return restored;
        if (_appliedAction == ScheduleAction.keepAwake) {
          final result = await executor.keepAwake(false);
          _appliedSignature = null;
          _appliedAction = null;
          final record = ScheduleRunRecord(
            at: moment,
            ruleId: 'off_window',
            ruleLabel: '离开亮屏时段',
            actionLabel: '取消保持亮屏',
            ok: result.ok,
            detail: result.detail,
          );
          await store.setLastRun(record);
          _lastError = result.ok ? null : result.detail;
          return record;
        }
        _appliedSignature = null;
        _appliedAction = null;
        return ScheduleRunRecord(
          at: moment,
          ruleId: 'none',
          ruleLabel: '无匹配规则',
          actionLabel: '未执行',
          ok: true,
          detail: '当前时间不触发任何规则',
        );
      }

      // 已知没有 root 就别再发命令：su 每次都会触发系统授权提示，
      // 自动 tick 每分钟重试一次就变成「不停冒 tip」。手动执行仍然放行。
      if (_rootAvailable == false && !force) {
        _appliedSignature = _signatureOf(rule);
        _appliedAction = null;
        final skipped = ScheduleRunRecord(
          at: moment,
          ruleId: rule.id,
          ruleLabel: rule.label,
          actionLabel: rule.actionLabel,
          ok: false,
          detail: 'root 不可用，已跳过（点「检测并授权」后自动重试）',
        );
        await store.setLastRun(skipped);
        _lastError = skipped.detail;
        return skipped;
      }

      // 上一条生效的是「保持亮屏」而现在不是它：先把 stayon 摘掉。
      // 否则熄屏时段执行完休眠后，系统仍认为「不自动息屏」，屏幕会被
      // 立刻重新点亮 —— 排班表里 08:20 熄灭 / 01:30 熄灭都走这条路径。
      if (_appliedAction == ScheduleAction.keepAwake &&
          rule.action != ScheduleAction.keepAwake) {
        await executor.keepAwake(false);
        _appliedAction = null;
      }

      // 新规则不是亮度，但之前把亮度压低了：先恢复，再执行新动作
      // （典型：23:30 夜间降亮度窗口结束、切到「深夜休眠」）。
      if (rule.action != ScheduleAction.brightness) {
        final restored = await _restoreBrightnessIfNeed(moment);
        if (restored != null && !restored.ok) {
          // 恢复失败也继续执行新规则，但把失败记录下来。
          _lastError = restored.detail;
        }
      } else {
        // 进入亮度窗口：先把设备当前亮度备份下来（只在还没备份时读，
        // 避免把已经压低的亮度当成「原亮度」存进去）。
        await _backupBrightnessBeforeDim();
      }

      final result = switch (rule.action) {
        ScheduleAction.sleep => await executor.sleep(),
        ScheduleAction.wake => await executor.wake(),
        ScheduleAction.keepAwake => await executor.keepAwake(true),
        ScheduleAction.brightness => await executor.setBrightness(
          rule.brightnessPercent ?? 50,
        ),
      };

      // 一次性动作（休眠 / 亮屏）不需要回滚；保持亮屏 / 亮度在离开时恢复。
      //
      // 只有命令真的成功才记「已生效」。之前无论 ok 与否都写签名，于是一次
      // su 超时 / 授权框没点，就把这整段窗口（默认规则里最长 17.5 小时）
      // 判成「已经执行过」，之后再也不重试 —— 表现为「规则明明命中了，
      // 屏幕却没按排班表动作」。
      if (result.ok) {
        _appliedSignature = _signatureOf(rule);
        _appliedAction = switch (rule.action) {
          ScheduleAction.keepAwake => ScheduleAction.keepAwake,
          ScheduleAction.brightness => ScheduleAction.brightness,
          _ => null,
        };
        _failedSignature = null;
        _failedAt = null;
      } else {
        _appliedSignature = null;
        _appliedAction = null;
        _failedSignature = _signatureOf(rule);
        _failedAt = moment;
      }
      final record = ScheduleRunRecord(
        at: moment,
        ruleId: rule.id,
        ruleLabel: rule.label,
        actionLabel: rule.actionLabel,
        ok: result.ok,
        detail: result.ok
            ? result.detail
            : '${force ? '手动执行' : '自动执行'}：${result.detail}',
      );
      await store.setLastRun(record);
      _lastError = result.ok ? null : result.detail;
      return record;
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// 服务地址变化后换掉节假日来源。
  void updateClient(ApiClient client) {
    _holidays = HolidayService(client);
    _calendar = null;
    unawaited(refreshCalendar());
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _midnightTimer?.cancel();
    _midnightTimer = null;
    super.dispose();
  }
}
