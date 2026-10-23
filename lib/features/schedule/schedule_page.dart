import 'package:flutter/material.dart';

import '../../core/keyboard.dart';
import '../../core/layout.dart';
import '../../core/schedule.dart';
import '../../core/theme.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 休眠调度（前端需求 8 的端侧部分）：页面负责总开关、规则增删改与状态展示。
/// 规则在设备上评估、靠 root 命令执行；后端不参与，规则只存在本机。
///
/// 与文档的差异：文档写的是「规则固定内置，只能整体开关」，实际固定规则不趁手，
/// 按用户要求改成逐条可自定义（存 hive `schedule_state.rules`），并可一键恢复默认。
class SchedulePage extends StatefulWidget {
  const SchedulePage({super.key, required this.controller});

  final ScheduleController controller;

  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage> {
  bool _busy = false;

  ScheduleController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 只读本地开关、规则与授权结论，**不发 su**：
      // root 验证已挪到应用启动时做一次（见 AppShell），进页面再探会让
      // Magisk 在滚动看图时突然弹「已授予超级用户权限」，时机不可控。
      await _controller.load();
    });
  }

  Future<void> _toggle(bool value) async {
    setState(() => _busy = true);
    await _controller.setEnabled(value);
    if (!mounted) return;
    setState(() => _busy = false);
    _snack(value ? '调度已开启：每分钟按下面的规则评估一次' : '调度已关闭');
  }

  Future<void> _probeRoot() async {
    await _controller.probeRoot(force: true);
    if (!mounted) return;
    final root = _controller.rootAvailable;
    _snack(
      root == true ? 'root 可用' : '仍然不可用：${_controller.rootDetail ?? '未知原因'}',
      error: root != true,
    );
  }

  Future<void> _runNow() async {
    final rule = await _controller.ruleForNow();
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('立即执行一次'),
        content: Text(
          rule == null
              ? '当前时间不匹配任何规则，会执行「取消保持亮屏」。'
              : '将执行「${rule.label}」：${rule.actionLabel}。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('执行'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final record = await _controller.runNow();
    if (!mounted) return;
    setState(() => _busy = false);
    _snack(
      record.ok ? '已执行：${record.actionLabel}' : '执行失败：${record.detail}',
      error: !record.ok,
    );
  }

  Future<void> _editRule(ScheduleRule? rule) async {
    final draft =
        rule ??
        ScheduleRule(
          id: 'custom_${DateTime.now().microsecondsSinceEpoch}',
          label: '新规则',
          dayKind: ScheduleDayKind.any,
          startMinute: 8 * 60,
          endMinute: 9 * 60,
          action: ScheduleAction.keepAwake,
        );
    final result = await showModalBottomSheet<_RuleSheetResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (context) =>
          _RuleEditorSheet(rule: draft, existing: _controller.rules),
    );
    if (result == null || !mounted) return;
    setState(() => _busy = true);
    if (result.deleted) {
      await _controller.removeRule(draft.id);
    } else {
      await _controller.upsertRule(result.rule!);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    _snack(
      result.deleted
          ? '已删除「${draft.label}」'
          : rule == null
          ? '已新增「${result.rule!.label}」'
          : '已保存「${result.rule!.label}」',
    );
  }

  Future<void> _resetRules() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('恢复默认规则'),
        content: const Text('会用内置的默认规则覆盖当前列表，自定义的规则会丢失。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _controller.resetRules();
    if (!mounted) return;
    _snack('已恢复默认规则');
  }

  void _snack(String text, {bool error = false}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? AppColors.danger : null,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('休眠调度'),
        actions: [
          IconButton(
            tooltip: '重新检测 root',
            onPressed: _controller.checkingRoot ? null : _probeRoot,
            icon: const Icon(LucideIcons.shieldCheck),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _controller,
        // 限宽折进 padding：滚动视图铺满整宽，两侧空白也能划动。
        builder: (context, _) => LayoutBuilder(
          builder: (context, constraints) {
            final inset = centeredInset(constraints.maxWidth, 760);
            return ListView(
              padding: EdgeInsets.fromLTRB(20 + inset, 16, 20 + inset, 36),
              children: [
                _masterCard(),
                const SizedBox(height: 18),
                _permissionCard(),
                const SizedBox(height: 18),
                _rulesCard(),
                const SizedBox(height: 18),
                _lastRunCard(),
                const SizedBox(height: 18),
                const _NoteCard(),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _masterCard() {
    final enabled = _controller.enabled;
    return _Card(
      title: '总开关',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                enabled ? LucideIcons.moon : LucideIcons.moon,
                size: 22,
                color: enabled ? AppColors.accent : AppColors.textTertiary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      enabled ? '调度运行中' : '调度已关闭',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      enabled ? '每分钟评估一次下面的规则，命中就执行。' : '开启后才会执行规则，规则本身随时可以改。',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(value: enabled, onChanged: _busy ? null : _toggle),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            '同一条规则不会重复执行：只有「当前命中的规则换了」才会再发命令；'
            '「保持亮屏」在时段结束后会自动还原。',
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _permissionCard() {
    final root = _controller.rootAvailable;
    final checking = _controller.checkingRoot;
    final verified = _controller.rootVerified;
    final checkedAt = _controller.rootCheckedAt;
    // 只有「这次真的跑过 su」才用肯定/否定的语气；读缓存就明确标成上次结论，
    // 免得用户以为刚检测过。
    final (color, title) = switch ((checking, root)) {
      (true, _) => (AppColors.textTertiary, '正在检测 root…'),
      (_, true) => (
        AppColors.ok,
        verified ? 'root 可用，可以执行系统命令' : '上次检测可用（本次未重新验证）',
      ),
      (_, false) => (
        AppColors.danger,
        verified ? 'root 不可用，调度开启也不会生效' : '上次检测不可用（本次未重新验证）',
      ),
      _ => (AppColors.textTertiary, '尚未检测'),
    };
    final hint = checking
        ? '正在执行 su，系统可能弹出授权提示。'
        : verified
        ? null
        : '应用重启后会自动验证一次；进入本页不重复检测，免得看图时突然弹授权提示。';
    return _Card(
      title: '执行权限',
      child: Row(
        children: [
          if (checking)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(
              root == true ? LucideIcons.checkCircle : LucideIcons.alertCircle,
              size: 18,
              color: color,
            ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
                if (checkedAt != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    '检测时间：${_formatDateTime(checkedAt)}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
                const SizedBox(height: 3),
                Text(
                  _controller.rootDetail ?? '命令：input keyevent 223/224 / svc power stayon / settings put system screen_brightness',
                  style: const TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    color: AppColors.textTertiary,
                  ),
                ),
                if (root == false && verified) ...[
                  const SizedBox(height: 4),
                  const Text(
                    '在 Magisk / SuperSU 里给本应用授权 root 后点「重新检测」。',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
                if (hint != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    hint,
                    style: const TextStyle(
                      fontSize: 11.5,
                      height: 1.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          TextButton(
            onPressed: checking ? null : _probeRoot,
            child: Text(root == null ? '检测并授权' : '重新检测'),
          ),
        ],
      ),
    );
  }

  Widget _rulesCard() {
    final calendar = _controller.calendar;
    final rules = _controller.rules;
    final effective = _controller.effectiveRule;
    return _Card(
      title: '调度规则（${rules.length} 条）',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final rule in rules) ...[
            _RuleRow(
              rule: rule,
              active: effective?.id == rule.id,
              busy: _busy,
              onToggle: (value) =>
                  _controller.upsertRule(rule.copyWith(enabled: value)),
              onEdit: () => _editRule(rule),
              onDelete: () => _deleteRule(rule),
            ),
            const SizedBox(height: 10),
          ],
          if (rules.isEmpty)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: Text(
                '规则列表是空的，调度不会做任何事。',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
            ),
          const Divider(height: 22),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _editRule(null),
                icon: const Icon(LucideIcons.plus, size: 18),
                label: const Text('新增规则'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _runNow,
                icon: const Icon(LucideIcons.play, size: 18),
                label: const Text('立即执行一次'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _resetRules,
                icon: const Icon(LucideIcons.rotateCcw, size: 18),
                label: const Text('恢复默认'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '进入时间窗执行一次动作：休眠 / 亮屏是「一次性」的，给几分钟窗口即可；'
            '保持亮屏 / 亮度在整个窗口内视为生效，离开窗口会还原。',
            style: const TextStyle(
              fontSize: 11.5,
              height: 1.5,
              color: AppColors.textTertiary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            calendar == null
                ? '节假日数据未加载，判定按「周末休息」。'
                : calendar.isEmpty
                ? '节假日接口不可用，已降级为「周末休息」。'
                : '节假日数据 v${calendar.versionCode}：'
                      '${calendar.year} 年 ${calendar.freeDates.length} 天放假、'
                      '${calendar.workDates.length} 天调休上班。',
            style: const TextStyle(
              fontSize: 11.5,
              height: 1.5,
              color: AppColors.textTertiary,
            ),
          ),
          if (_controller.nextHolidayLabel != null) ...[
            const SizedBox(height: 4),
            Text(
              _controller.nextHolidayLabel!,
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _deleteRule(ScheduleRule rule) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除「${rule.label}」'),
        content: const Text('删除后这条规则不再参与评估，可以用「恢复默认」找回内置规则。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _controller.removeRule(rule.id);
    if (!mounted) return;
    _snack('已删除「${rule.label}」');
  }

  Widget _lastRunCard() {
    final record = _controller.lastRun;
    return _Card(
      title: '上次执行',
      child: record == null
          ? const Text(
              '还没有执行记录。',
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      record.ok
                          ? LucideIcons.checkCircle
                          : LucideIcons.alertCircle,
                      size: 18,
                      color: record.ok ? AppColors.ok : AppColors.danger,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '${record.ruleLabel} · ${record.actionLabel}',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '${_formatDateTime(record.at)}'
                  '${record.detail.isEmpty ? '' : ' · ${record.detail}'}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textTertiary,
                  ),
                ),
                if (_controller.lastError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '最近一次失败：${_controller.lastError}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.danger,
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}

/// 规则编辑结果：保存或删除（取消时整个 sheet 返回 null）。
class _RuleSheetResult {
  const _RuleSheetResult.saved(ScheduleRule this.rule) : deleted = false;
  const _RuleSheetResult.deleted() : rule = null, deleted = true;

  final ScheduleRule? rule;
  final bool deleted;
}

/// 规则编辑器（底部弹层）。新增与编辑共用；新建时传入带好 id 的草稿。
class _RuleEditorSheet extends StatefulWidget {
  const _RuleEditorSheet({required this.rule, required this.existing});

  final ScheduleRule rule;

  /// 现有规则，用于提示时间重叠。
  final List<ScheduleRule> existing;

  @override
  State<_RuleEditorSheet> createState() => _RuleEditorSheetState();
}

class _RuleEditorSheetState extends State<_RuleEditorSheet> {
  late ScheduleRule _draft = widget.rule;
  late final TextEditingController _label = TextEditingController(
    text: widget.rule.label,
  );
  late int _brightness = widget.rule.brightnessPercent ?? 50;
  String? _error;

  bool get _isNew => !widget.existing.any((rule) => rule.id == widget.rule.id);

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _pickTime({required bool start}) async {
    final initial = start ? _draft.startMinute : _draft.endMinute;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: (initial ~/ 60) % 24, minute: initial % 60),
      helpText: start ? '选择开始时间' : '选择结束时间',
    );
    if (picked == null) return;
    setState(() {
      final minute = picked.hour * 60 + picked.minute;
      _draft = start
          ? _draft.copyWith(startMinute: minute)
          : _draft.copyWith(endMinute: minute);
      _error = null;
    });
  }

  List<ScheduleRule> get _conflicts => [
    for (final rule in widget.existing)
      if (rule.id != _draft.id && rule.enabled && rule.overlaps(_draft)) rule,
  ];

  void _save() {
    final label = _label.text.trim();
    if (label.isEmpty) {
      setState(() => _error = '名称不能为空');
      return;
    }
    if (_draft.windowLength == 0) {
      setState(() => _error = '开始与结束时间不能相同');
      return;
    }
    final rule = _draft.action == ScheduleAction.brightness
        ? _draft.copyWith(label: label, brightnessPercent: _brightness)
        : _draft.copyWith(label: label, clearBrightness: true);
    Navigator.of(context).pop(_RuleSheetResult.saved(rule));
  }

  @override
  Widget build(BuildContext context) {
    final conflicts = _conflicts;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _isNew ? '新增调度规则' : '编辑调度规则',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(LucideIcons.x),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              TextField(
                onTapOutside: dismissKeyboardOnTapOutside,
                controller: _label,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(labelText: '名称'),
              ),
              const SizedBox(height: 18),
              const _FieldLabel('适用日期'),
              Wrap(
                spacing: 8,
                children: [
                  for (final kind in ScheduleDayKind.values)
                    ChoiceChip(
                      label: Text(_dayKindLabel(kind)),
                      selected: _draft.dayKind == kind,
                      onSelected: (_) => setState(
                        () => _draft = _draft.copyWith(dayKind: kind),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const _FieldLabel('时间段'),
              Row(
                children: [
                  OutlinedButton(
                    onPressed: () => _pickTime(start: true),
                    child: Text(ScheduleRule.timeLabel(_draft.startMinute)),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '至',
                      style: TextStyle(color: AppColors.textTertiary),
                    ),
                  ),
                  OutlinedButton(
                    onPressed: () => _pickTime(start: false),
                    child: Text(ScheduleRule.timeLabel(_draft.endMinute)),
                  ),
                  const SizedBox(width: 12),
                  if (_draft.startMinute > _draft.endMinute)
                    const Flexible(
                      child: Text(
                        '跨零点',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const _FieldLabel('动作'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final action in ScheduleAction.values)
                    ChoiceChip(
                      label: Text(action.label),
                      selected: _draft.action == action,
                      onSelected: (_) => setState(
                        () => _draft = _draft.copyWith(action: action),
                      ),
                    ),
                ],
              ),
              if (_draft.action == ScheduleAction.brightness) ...[
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Slider(
                        value: _brightness.toDouble(),
                        min: 5,
                        max: 100,
                        divisions: 19,
                        label: '$_brightness%',
                        onChanged: (value) =>
                            setState(() => _brightness = value.round()),
                      ),
                    ),
                    SizedBox(
                      width: 56,
                      child: Text(
                        '$_brightness%',
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              _FieldLabel('优先级 ${_draft.priority}'),
              Slider(
                value: _draft.priority.toDouble(),
                max: 100,
                divisions: 20,
                label: '${_draft.priority}',
                onChanged: (value) => setState(
                  () => _draft = _draft.copyWith(priority: value.round()),
                ),
              ),
              const Text(
                '多条规则时间重叠时，只执行优先级最高的那条。',
                style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _draft.enabled,
                onChanged: (value) =>
                    setState(() => _draft = _draft.copyWith(enabled: value)),
                title: const Text(
                  '启用这条规则',
                  style: TextStyle(
                    fontSize: 13.5,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              if (conflicts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 4),
                  child: Text(
                    '与 ${conflicts.map((rule) => '「${rule.label}」').join('、')} 时间重叠，'
                    '重叠时按优先级高的执行。',
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: AppColors.pink,
                    ),
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.danger,
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              Row(
                children: [
                  if (!_isNew)
                    TextButton(
                      onPressed: () =>
                          Navigator.of(context)
                              .pop(const _RuleSheetResult.deleted()),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.danger,
                      ),
                      child: const Text('删除这条规则'),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _save, child: const Text('保存')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _dayKindLabel(ScheduleDayKind kind) => switch (kind) {
  ScheduleDayKind.any => '每天',
  ScheduleDayKind.workday => '工作日',
  ScheduleDayKind.free => '周末 / 节假日',
};

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
      ),
    ),
  );
}

class _NoteCard extends StatelessWidget {
  const _NoteCard();

  @override
  Widget build(BuildContext context) {
    return _Card(
      title: '说明',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: const [
          Text(
            '· 调度是端侧能力：后端不存储、不下发配置，规则与开关只存在本机（hive schedule_state）。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.6,
              color: AppColors.textSecondary,
            ),
          ),
          SizedBox(height: 6),
          Text(
            '· 所有动作都靠 root 命令：休眠 input keyevent 223、亮屏 224、'
            '保持亮屏 input keyevent 224 + svc power stayon（先点亮，再禁止自动息屏）、亮度 settings put。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.6,
              color: AppColors.textSecondary,
            ),
          ),
          SizedBox(height: 6),
          Text(
            '· 节假日优先取 /api/holidays，取不到时按「周末休息」判定，「工作日 / 周末节假日」两类规则都以此为准。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.6,
              color: AppColors.textSecondary,
            ),
          ),
          SizedBox(height: 6),
          Text(
            '· 本版本没有前台服务：App 退到后台或关屏后被系统挂起时，定时器不会触发（定点亮屏可能失效）。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.6,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _RuleRow extends StatelessWidget {
  const _RuleRow({
    required this.rule,
    required this.active,
    required this.busy,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  final ScheduleRule rule;

  /// 当前时间命中的就是这条。
  final bool active;
  final bool busy;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (rule.action) {
      ScheduleAction.sleep => (LucideIcons.power, AppColors.textSecondary),
      ScheduleAction.wake => (LucideIcons.sun, AppColors.accent),
      ScheduleAction.keepAwake => (LucideIcons.lightbulb, AppColors.accent),
      ScheduleAction.brightness => (LucideIcons.sunDim, AppColors.pink),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: active ? AppColors.accentSoft : AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        rule.label,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: rule.enabled
                              ? AppColors.textPrimary
                              : AppColors.textTertiary,
                        ),
                      ),
                    ),
                    if (active && rule.enabled) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: AppColors.accent),
                        ),
                        child: const Text(
                          '生效中',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: AppColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${rule.conditionLabel} · ${rule.actionLabel} · 优先级 ${rule.priority}',
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: AppColors.textSecondary,
                  ),
                ),
                if (rule.description.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    rule.description,
                    style: const TextStyle(
                      fontSize: 11.5,
                      height: 1.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Switch(value: rule.enabled, onChanged: busy ? null : onToggle),
          PopupMenuButton<String>(
            tooltip: '更多',
            enabled: !busy,
            onSelected: (value) => value == 'edit' ? onEdit() : onDelete(),
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'edit', child: Text('编辑')),
              PopupMenuItem(value: 'delete', child: Text('删除')),
            ],
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

String _formatDateTime(DateTime time) {
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
