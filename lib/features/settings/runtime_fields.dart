import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme.dart';

// ---------------------------------------------------------------- 公共外框

/// 三个专用控件的统一外框：标题（改动时高亮）+ 控件 + 说明。
class _FieldShell extends StatelessWidget {
  const _FieldShell({
    required this.label,
    required this.changed,
    required this.child,
    required this.hint,
    this.trailing,
  });

  final String label;
  final bool changed;
  final Widget child;
  final String hint;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: changed ? AppColors.accent : AppColors.textPrimary,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 8),
          child,
          const SizedBox(height: 6),
          Text(
            hint,
            style: const TextStyle(
              fontSize: 11.5,
              height: 1.45,
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 扫描计划

/// 5 字段 cron（分 时 日 月 周）解析结果。只认四种常见形态，
/// 其余（区间、步进、列表组合）一律归为「自定义」，原样交给后端。
class CronSpec {
  const CronSpec({
    required this.mode,
    this.minute = 0,
    this.hour = 0,
    this.day = 1,
    this.weekdays = const {},
  });

  final CronMode mode;
  final int minute;
  final int hour;

  /// 每月第几天（1~31）。
  final int day;

  /// 周几集合，1=周一 … 6=周六，0=周日。
  final Set<int> weekdays;

  static int? _int(String s, int lo, int hi) {
    final v = int.tryParse(s);
    if (v == null || v < lo || v > hi) return null;
    return v;
  }

  /// 解析失败返回 null（调用方回退自定义输入框）。
  static CronSpec? parse(String raw) {
    final parts = raw.trim().split(RegExp(r'\s+'));
    if (parts.length != 5) return null;
    final minuteRaw = parts[0];
    final hourRaw = parts[1];
    final domRaw = parts[2];
    final monRaw = parts[3];
    final dowRaw = parts[4];
    if (monRaw != '*') return null;
    final minute = _int(minuteRaw, 0, 59);
    if (minute == null) return null;

    // 每小时：分固定，其余全 *。
    if (hourRaw == '*' && domRaw == '*' && dowRaw == '*') {
      return CronSpec(mode: CronMode.hourly, minute: minute);
    }

    final hour = _int(hourRaw, 0, 23);
    if (hour == null) return null;

    if (domRaw == '*' && dowRaw == '*') {
      return CronSpec(mode: CronMode.daily, minute: minute, hour: hour);
    }
    if (domRaw == '*' && dowRaw != '*') {
      final days = <int>{};
      for (final piece in dowRaw.split(',')) {
        final d = _int(piece, 0, 7);
        if (d == null) return null;
        days.add(d % 7);
      }
      if (days.isEmpty) return null;
      return CronSpec(
        mode: CronMode.weekly,
        minute: minute,
        hour: hour,
        weekdays: days,
      );
    }
    if (domRaw != '*' && dowRaw == '*') {
      final d = _int(domRaw, 1, 31);
      if (d == null) return null;
      return CronSpec(mode: CronMode.monthly, minute: minute, hour: hour, day: d);
    }
    return null;
  }

  /// 组合成后端要的 5 字段表达式。
  String toCron() {
    final m = '$minute';
    switch (mode) {
      case CronMode.hourly:
        return '$m * * * *';
      case CronMode.daily:
        return '$m $hour * * *';
      case CronMode.weekly:
        final days = weekdays.toList()..sort();
        if (days.isEmpty) return '$m $hour * * *';
        return '$m $hour * * ${days.join(',')}';
      case CronMode.monthly:
        return '$m $hour $day * *';
      case CronMode.custom:
        return '';
    }
  }

  String get summary {
    final hhmm =
        '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
    switch (mode) {
      case CronMode.hourly:
        return '每小时的第 $minute 分执行';
      case CronMode.daily:
        return '每天 $hhmm 执行';
      case CronMode.weekly:
        final names = weekdays.map(weekdayName).toList()..sort();
        return weekdays.isEmpty
            ? '未选星期（保存后会退化为每天）'
            : '每${names.join('、')} $hhmm 执行';
      case CronMode.monthly:
        return '每月 $day 日 $hhmm 执行';
      case CronMode.custom:
        return '按自定义表达式执行';
    }
  }
}

enum CronMode { daily, weekly, monthly, hourly, custom }

String weekdayName(int index) => switch (index) {
  1 => '周一',
  2 => '周二',
  3 => '周三',
  4 => '周四',
  5 => '周五',
  6 => '周六',
  _ => '周日',
};

/// 扫描计划：每天 / 每周 / 每月 / 每小时四种常用形态用点选，
/// 其余表达式（步进、区间等）落到「自定义」文本框。
class ScanCronField extends StatefulWidget {
  const ScanCronField({
    super.key,
    required this.label,
    required this.value,
    required this.hint,
    required this.changed,
    required this.onChanged,
  });

  final String label;
  final String value;
  final String hint;
  final bool changed;
  final ValueChanged<String> onChanged;

  @override
  State<ScanCronField> createState() => _ScanCronFieldState();
}

class _ScanCronFieldState extends State<ScanCronField> {
  late CronSpec _spec;
  late final TextEditingController _custom;

  @override
  void initState() {
    super.initState();
    _spec =
        CronSpec.parse(widget.value) ??
        const CronSpec(mode: CronMode.custom);
    _custom = TextEditingController(text: widget.value);
  }

  @override
  void didUpdateWidget(covariant ScanCronField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 外部值变了（撤销改动 / 重新加载）且与本地不一致才同步，
    // 否则会打断用户正在编辑的自定义表达式。
    if (oldWidget.value != widget.value && widget.value != _emit()) {
      _spec =
          CronSpec.parse(widget.value) ??
          const CronSpec(mode: CronMode.custom);
      _custom.text = widget.value;
    }
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  String _emit() =>
      _spec.mode == CronMode.custom ? _custom.text.trim() : _spec.toCron();

  void _apply(CronSpec next) {
    setState(() => _spec = next);
    widget.onChanged(_emit());
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _spec.hour, minute: _spec.minute),
    );
    if (picked == null || !mounted) return;
    _apply(
      CronSpec(
        mode: _spec.mode,
        minute: picked.minute,
        hour: picked.hour,
        day: _spec.day,
        weekdays: _spec.weekdays,
      ),
    );
  }

  String get _hhmm =>
      '${_spec.hour.toString().padLeft(2, '0')}:'
      '${_spec.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return _FieldShell(
      label: widget.label,
      changed: widget.changed,
      hint: '${_spec.summary} · ${widget.hint}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final mode in CronMode.values)
                ChoiceChip(
                  label: Text(switch (mode) {
                    CronMode.daily => '每天',
                    CronMode.weekly => '每周',
                    CronMode.monthly => '每月',
                    CronMode.hourly => '每小时',
                    CronMode.custom => '自定义',
                  }),
                  selected: _spec.mode == mode,
                  onSelected: (_) => _apply(
                    CronSpec(
                      mode: mode,
                      minute: _spec.minute,
                      hour: _spec.hour,
                      day: _spec.day,
                      weekdays: _spec.weekdays,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (_spec.mode == CronMode.weekly) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var d = 1; d <= 6; d++) _dayChip(d),
                _dayChip(0),
              ],
            ),
            const SizedBox(height: 10),
          ],
          if (_spec.mode == CronMode.monthly) ...[
            DropdownButtonFormField<int>(
              initialValue: _spec.day,
              isDense: true,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '每月几号',
                prefixIcon: Icon(LucideIcons.calendarDays, size: 18),
              ),
              items: [
                for (var d = 1; d <= 28; d++)
                  DropdownMenuItem(value: d, child: Text('$d 日')),
              ],
              onChanged: (value) {
                if (value == null) return;
                _apply(
                  CronSpec(
                    mode: CronMode.monthly,
                    minute: _spec.minute,
                    hour: _spec.hour,
                    day: value,
                  ),
                );
              },
            ),
            const SizedBox(height: 10),
          ],
          if (_spec.mode == CronMode.hourly)
            DropdownButtonFormField<int>(
              initialValue: _spec.minute,
              isDense: true,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '每小时的哪一分',
                prefixIcon: Icon(LucideIcons.clock, size: 18),
              ),
              items: [
                for (var m = 0; m < 60; m++)
                  DropdownMenuItem(value: m, child: Text('第 $m 分')),
              ],
              onChanged: (value) {
                if (value == null) return;
                _apply(
                  CronSpec(mode: CronMode.hourly, minute: value),
                );
              },
            ),
          if (_spec.mode == CronMode.custom)
            TextField(
              controller: _custom,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'Cron 表达式（分 时 日 月 周）',
                hintText: '0 3 * * *',
                prefixIcon: Icon(LucideIcons.terminal, size: 18),
              ),
              onChanged: (raw) {
                setState(() {});
                widget.onChanged(raw.trim());
              },
            )
          else
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _pickTime,
                  icon: const Icon(LucideIcons.clock, size: 18),
                  label: Text(_hhmm),
                ),
                const SizedBox(width: 10),
                Text(
                  _spec.toCron(),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontFamily: 'monospace',
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ),
          if (_spec.mode == CronMode.custom) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final preset in const [
                  '0 3 * * *',
                  '*/30 * * * *',
                  '0 */2 * * *',
                  '0 9 * * 1-5',
                ])
                  ActionChip(
                    label: Text(
                      preset,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                      ),
                    ),
                    onPressed: () {
                      _custom.text = preset;
                      setState(() {});
                      widget.onChanged(preset);
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _dayChip(int day) {
    final selected = _spec.weekdays.contains(day);
    return FilterChip(
      label: Text(weekdayName(day)),
      selected: selected,
      onSelected: (on) {
        final next = {..._spec.weekdays};
        if (on) {
          next.add(day);
        } else {
          next.remove(day);
        }
        _apply(
          CronSpec(
            mode: CronMode.weekly,
            minute: _spec.minute,
            hour: _spec.hour,
            weekdays: next,
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------- 扫描时区

/// 常用 IANA 时区；当前值不在表内时会补一项，避免「保存不了原值」。
const _commonZones = <String>[
  'Asia/Shanghai',
  'Asia/Hong_Kong',
  'Asia/Tokyo',
  'Asia/Seoul',
  'Asia/Singapore',
  'Asia/Bangkok',
  'Asia/Kolkata',
  'Asia/Dubai',
  'UTC',
  'Europe/London',
  'Europe/Paris',
  'Europe/Berlin',
  'Europe/Moscow',
  'America/New_York',
  'America/Chicago',
  'America/Denver',
  'America/Los_Angeles',
  'Australia/Sydney',
  'Pacific/Auckland',
];

class TimezoneField extends StatefulWidget {
  const TimezoneField({
    super.key,
    required this.label,
    required this.value,
    required this.hint,
    required this.changed,
    required this.onChanged,
  });

  final String label;
  final String value;
  final String hint;
  final bool changed;
  final ValueChanged<String> onChanged;

  @override
  State<TimezoneField> createState() => _TimezoneFieldState();
}

class _TimezoneFieldState extends State<TimezoneField> {
  late String _value = widget.value;
  bool _custom = false;
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );

  @override
  void didUpdateWidget(covariant TimezoneField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      _value = widget.value;
      _custom = !_commonZones.contains(_value);
      if (_controller.text != _value) _controller.text = _value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<String> get _options {
    final list = [..._commonZones];
    if (!list.contains(_value)) list.insert(0, _value);
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return _FieldShell(
      label: widget.label,
      changed: widget.changed,
      hint: '当前：$_value · ${widget.hint}',
      trailing: TextButton(
        onPressed: () => setState(() => _custom = !_custom),
        child: Text(_custom ? '用常用值' : '手动输入'),
      ),
      child: _custom
          ? TextField(
              controller: _controller,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'IANA 时区',
                hintText: 'Asia/Shanghai',
                prefixIcon: Icon(LucideIcons.globe, size: 18),
              ),
              onChanged: (raw) {
                _value = raw.trim();
                widget.onChanged(_value);
              },
            )
          : DropdownButtonFormField<String>(
              initialValue: _value,
              isDense: true,
              isExpanded: true,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '时区',
                prefixIcon: Icon(LucideIcons.globe, size: 18),
              ),
              items: [
                for (final zone in _options)
                  DropdownMenuItem(
                    value: zone,
                    child: Text(
                      zone,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13.5,
                      ),
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() => _value = value);
                widget.onChanged(value);
              },
            ),
    );
  }
}

// ---------------------------------------------------------------- 缩略图上限

/// 缩略图缓存上限：常用容量点选 + 自定义（GB / TB）。
class ByteSizeField extends StatelessWidget {
  const ByteSizeField({
    super.key,
    required this.label,
    required this.value,
    required this.hint,
    required this.changed,
    required this.onChanged,
    required this.describe,
  });

  final String label;
  final int? value;
  final String hint;
  final bool changed;
  final ValueChanged<int> onChanged;

  /// 字节数 → 人类可读（复用设置页的 GB/TB 格式）。
  final String Function(num) describe;

  static const _gb = 1024 * 1024 * 1024;
  static const _presets = <int>[2 * _gb, 5 * _gb, 10 * _gb, 20 * _gb, 50 * _gb];

  @override
  Widget build(BuildContext context) {
    final current = value;
    final presetHit = current != null && _presets.contains(current);
    return _FieldShell(
      label: label,
      changed: changed,
      hint: '当前 ${current == null ? '未设置' : describe(current)} · $hint',
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final bytes in _presets)
            ChoiceChip(
              label: Text(describe(bytes)),
              selected: current == bytes,
              onSelected: (_) => onChanged(bytes),
            ),
          if (current != null && !presetHit)
            ChoiceChip(
              label: Text(describe(current)),
              selected: true,
              onSelected: (_) {},
            ),
          ActionChip(
            avatar: const Icon(LucideIcons.pencil, size: 15),
            label: const Text('自定义'),
            onPressed: () => _custom(context, current),
          ),
        ],
      ),
    );
  }

  Future<void> _custom(BuildContext context, int? current) async {
    final controller = TextEditingController(
      text: current == null
          ? '5'
          : (current / _gb).toStringAsFixed(
              (current % _gb == 0) ? 0 : 1,
            ),
    );
    var unitGb = true;
    final result = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('自定义缓存上限'),
          content: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  ],
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '容量',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              DropdownButton<bool>(
                value: unitGb,
                items: const [
                  DropdownMenuItem(value: true, child: Text('GB')),
                  DropdownMenuItem(value: false, child: Text('TB')),
                ],
                onChanged: (v) => setLocal(() => unitGb = v ?? true),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final n = double.tryParse(controller.text.trim());
                if (n == null || n <= 0) return;
                final bytes = (n * (unitGb ? _gb : _gb * 1024)).round();
                Navigator.pop(context, bytes);
              },
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (result != null) onChanged(result);
  }
}
