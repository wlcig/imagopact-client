import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/keyboard.dart';
import '../../core/theme.dart';
import '../../models/collection.dart';
import '../../models/filter_condition.dart';

/// 全局排除 / 条件编辑用的共享控件（原「筛选」页拆成设置里的两个子页后共用）。
/// 全局排除条件编辑器：把 UI 上的多次勾选/输入汇总成一个 [FilterCondition]。
class FilterConditionEditor extends StatefulWidget {
  const FilterConditionEditor({
    super.key,
    required this.condition,
    required this.onChanged,
  });

  final FilterCondition condition;
  final ValueChanged<FilterCondition> onChanged;

  @override
  State<FilterConditionEditor> createState() => FilterConditionEditorState();
}

class FilterConditionEditorState extends State<FilterConditionEditor> {
  late final TextEditingController _tags;
  late final TextEditingController _path;

  static const _orientations = <String, String>{
    'landscape': '横图',
    'portrait': '竖图',
    'square': '方图',
    'wide': '宽幅',
    'panorama': '全景',
  };

  @override
  void initState() {
    super.initState();
    _tags = TextEditingController(text: widget.condition.tags.join(', '));
    _path = TextEditingController(text: widget.condition.pathContains ?? '');
  }

  @override
  void didUpdateWidget(covariant FilterConditionEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 仅当外部（加载 / 清空）改了值时同步，避免打字过程中被回写覆盖。
    if (widget.condition.tags.join(',') != _parseTags(_tags.text).join(',')) {
      _tags.text = widget.condition.tags.join(', ');
    }
    if ((widget.condition.pathContains ?? '') != _path.text) {
      _path.text = widget.condition.pathContains ?? '';
    }
  }

  @override
  void dispose() {
    _tags.dispose();
    _path.dispose();
    super.dispose();
  }

  FilterCondition get _cond => widget.condition;

  void _emit(FilterCondition next) => widget.onChanged(next);

  static List<String> _parseTags(String text) => [
    for (final part in text.split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  ColorCondition get _colors => _cond.colors ?? const ColorCondition();

  void _setColors({List<String>? categories, List<String>? temperature}) {
    final current = _colors;
    final next = ColorCondition(
      categories: categories ?? current.categories,
      hueRanges: current.hueRanges,
      temperature: temperature ?? current.temperature,
      vibrancyMin: current.vibrancyMin,
      vibrancyMax: current.vibrancyMax,
      lightnessMin: current.lightnessMin,
      lightnessMax: current.lightnessMax,
    );
    _emit(
      next.isEmpty
          ? _cond.copyWith(clearColors: true)
          : _cond.copyWith(colors: next),
    );
  }

  Future<void> _pickDates() async {
    final from = _cond.dateFrom;
    final to = _cond.dateTo;
    final now = DateTime.now();
    DateTimeRange? initial;
    if (from != null && to != null && !to.isBefore(from)) {
      initial = DateTimeRange(start: from, end: to);
    } else if (from != null) {
      initial = DateTimeRange(start: from, end: from.isAfter(now) ? from : now);
    }
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1990, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: initial,
      helpText: '选择排除的日期区间',
      saveText: '确定',
      cancelText: '取消',
    );
    if (picked == null) return;
    _emit(_cond.copyWith(dateFrom: picked.start, dateTo: picked.end));
  }

  @override
  Widget build(BuildContext context) {
    final hasDates = _cond.dateFrom != null || _cond.dateTo != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const FilterGroupLabel('方向'),
        _chipGroup<String>(
          options: _orientations,
          selected: _cond.orientation,
          onChanged: (values) => _emit(_cond.copyWith(orientation: values)),
        ),
        const SizedBox(height: 18),
        const FilterGroupLabel('色彩分类'),
        _chipGroup<String>(
          options: colorCategoryLabels,
          selected: _colors.categories,
          onChanged: (values) => _setColors(categories: values),
        ),
        const SizedBox(height: 18),
        const FilterGroupLabel('色调'),
        _chipGroup<String>(
          options: temperatureLabels,
          selected: _colors.temperature,
          onChanged: (values) => _setColors(temperature: values),
        ),
        const SizedBox(height: 18),
        const FilterGroupLabel('图类型'),
        const SizedBox(height: 2),
        const Text(
          '未选择 = 该字段不下发（不参与排除）。',
          style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
        ),
        const SizedBox(height: 10),
        _boolRow(
          '仅动图',
          _cond.isAnimated,
          (value) => _emit(
            value == null
                ? _cond.copyWith(clearIsAnimated: true)
                : _cond.copyWith(isAnimated: value),
          ),
        ),
        const SizedBox(height: 14),
        _boolRow(
          '仅宽幅',
          _cond.isWide,
          (value) => _emit(
            value == null
                ? _cond.copyWith(clearIsWide: true)
                : _cond.copyWith(isWide: value),
          ),
        ),
        const SizedBox(height: 14),
        _boolRow(
          '仅全景',
          _cond.isPanorama,
          (value) => _emit(
            value == null
                ? _cond.copyWith(clearIsPanorama: true)
                : _cond.copyWith(isPanorama: value),
          ),
        ),
        const SizedBox(height: 18),
        const FilterGroupLabel('日期区间'),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                hasDates
                    ? '${_fmtDate(_cond.dateFrom)} ~ ${_fmtDate(_cond.dateTo)}'
                    : '未设置',
                style: TextStyle(
                  fontSize: 13.5,
                  color: hasDates
                      ? AppColors.textPrimary
                      : AppColors.textTertiary,
                ),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _pickDates,
              icon: const Icon(LucideIcons.calendarDays, size: 18),
              label: Text(hasDates ? '修改' : '选择'),
            ),
            if (hasDates) ...[
              const SizedBox(width: 10),
              IconButton(
                tooltip: '清除日期',
                icon: const Icon(LucideIcons.x, size: 18),
                onPressed: () => _emit(_cond.copyWith(clearDates: true)),
              ),
            ],
          ],
        ),
        const SizedBox(height: 18),
        const FilterGroupLabel('标签'),
        const SizedBox(height: 8),
        TextField(
          onTapOutside: dismissKeyboardOnTapOutside,
          controller: _tags,
          autocorrect: false,
          decoration: const InputDecoration(
            hintText: '多个标签用逗号分隔，例如：风景, 夜景',
            prefixIcon: Icon(LucideIcons.tag),
          ),
          onChanged: (text) => _emit(_cond.copyWith(tags: _parseTags(text))),
        ),
        const SizedBox(height: 18),
        const FilterGroupLabel('路径片段'),
        const SizedBox(height: 8),
        TextField(
          onTapOutside: dismissKeyboardOnTapOutside,
          controller: _path,
          autocorrect: false,
          decoration: const InputDecoration(
            hintText: '例如：/Screenshots/ 或 相机备份',
            prefixIcon: Icon(LucideIcons.folder),
          ),
          onChanged: (text) => _emit(_cond.copyWith(pathContains: text)),
        ),
        const SizedBox(height: 18),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: AppColors.surfaceHigh,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.outline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _cond.summary,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textPrimary,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '已设置 ${_cond.activeCount} 个字段',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: () => _emit(FilterCondition.empty),
              icon: const Icon(LucideIcons.trash2, size: 18),
              label: const Text('清空条件'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _boolRow(String label, bool? value, ValueChanged<bool?> onChanged) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 13.5,
              color: AppColors.textPrimary,
            ),
          ),
        ),
        SegmentedButton<bool>(
          emptySelectionAllowed: true,
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: true, label: Text('是')),
            ButtonSegment(value: false, label: Text('否')),
          ],
          selected: {?value},
          onSelectionChanged: (values) =>
              onChanged(values.isEmpty ? null : values.first),
        ),
      ],
    );
  }

  Widget _chipGroup<T>({
    required Map<T, String> options,
    required List<T> selected,
    required ValueChanged<List<T>> onChanged,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final entry in options.entries)
          FilterChip(
            label: Text(entry.value),
            selected: selected.contains(entry.key),
            onSelected: (isOn) {
              final next = [...selected];
              if (isOn) {
                if (!next.contains(entry.key)) next.add(entry.key);
              } else {
                next.remove(entry.key);
              }
              onChanged(next);
            },
          ),
      ],
    );
  }
}

/// 因子权重的显示文本。
///
/// 滑块是 0–3 分 60 档，步进 0.05，只留一位小数会把相邻两档
/// （0.05 / 0.10）都显示成「0.1」，默认值 ε = 0.65 更会直接显示成「0.7」——
/// 用户看到的数和自己存的数不是一回事。这里保留两位，末尾多余的 0 去掉：
/// 0.05 → 「0.05」、0.10 → 「0.1」、3.00 → 「3.0」。
String formatFactorWeight(double value) {
  final text = value.toStringAsFixed(2);
  return text.endsWith('0') ? text.substring(0, text.length - 1) : text;
}

/// 单个推荐因子：希腊字母 + 中文说明 + 数值 + 滑块。
class FactorSlider extends StatelessWidget {
  const FactorSlider({
    super.key,
    required this.factorKey,
    required this.value,
    required this.onChanged,
  });

  final String factorKey;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final (greek, label) = BrowseFactors.labels[factorKey] ?? (factorKey, '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 30,
              child: Text(
                greek,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppColors.accent,
                ),
              ),
            ),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 13.5,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            Text(
              formatFactorWeight(value),
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                fontFamily: 'monospace',
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
        Slider(
          value: value,
          min: 0,
          max: 3,
          divisions: 60,
          label: formatFactorWeight(value),
          onChanged: onChanged,
        ),
      ],
    );
  }
}

/// 可展开的「各因子作用」说明。
class FactorHelp extends StatefulWidget {
  const FactorHelp({super.key});

  @override
  State<FactorHelp> createState() => FactorHelpState();
}

class FactorHelpState extends State<FactorHelp> {
  bool _open = false;

  /// 该因子的后端默认值（「恢复默认」恢复到的就是这些）。
  double _defaultOf(String key) {
    final f = BrowseFactors.defaults;
    return switch (key) {
      'alpha' => f.alpha,
      'beta' => f.beta,
      'gamma' => f.gamma,
      'delta' => f.delta,
      'epsilon' => f.epsilon,
      'zeta' => f.zeta,
      _ => f.eta,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  const Icon(
                    LucideIcons.helpCircle,
                    size: 18,
                    color: AppColors.textTertiary,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      '各因子作用',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  Icon(
                    _open ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                    size: 20,
                    color: AppColors.textTertiary,
                  ),
                ],
              ),
            ),
          ),
          if (_open) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 每项：字母 + 名称 + 默认值 + 一句调参建议。
                  // 文案取自接口文档 Factors 字段的 description，和后端公式同源，
                  // 避免「照说明拧旋钮，结果动了另一个因子」。
                  for (final entry in BrowseFactors.labels.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${entry.value.$1}  ${entry.value.$2}'
                            '（默认 ${formatFactorWeight(_defaultOf(entry.key))}）',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textSecondary,
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            BrowseFactors.hints[entry.key] ?? '',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textTertiary,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  const Text(
                    '没有反馈数据时只有新鲜度（ε）生效；窗口大小超过保留期总展示量一半时，'
                    '重复惩罚（ζ）会自动失效。',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textTertiary,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 分组小标题。
class FilterGroupLabel extends StatelessWidget {
  const FilterGroupLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: AppColors.textSecondary,
      ),
    ),
  );
}

// ---------------- 时间格式化（不引入 intl） ----------------

String _two(int n) => n.toString().padLeft(2, '0');

String _fmtDate(DateTime? d) =>
    d == null ? '—' : '${d.year}-${_two(d.month)}-${_two(d.day)}';
