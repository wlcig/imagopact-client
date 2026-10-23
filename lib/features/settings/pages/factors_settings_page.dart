import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/system_api.dart';
import '../../../core/theme.dart';
import '../../../models/collection.dart';
import '../filter_widgets.dart';
import '../settings_common.dart';

/// 推荐因子（原「筛选」页的另一半）：α–η 权重、不喜欢硬排除线、出图窗口。
///
/// 只读写 `browse_settings` 的 `factors` / `dislike_threshold` / `window_size`，
/// 与「全局排除」子页各管一块，谁进谁加载，互不拖慢。
class FactorsSettingsPage extends ConsumerStatefulWidget {
  const FactorsSettingsPage({super.key});

  @override
  ConsumerState<FactorsSettingsPage> createState() =>
      _FactorsSettingsPageState();
}

class _FactorsSettingsPageState extends ConsumerState<FactorsSettingsPage> {
  late final SystemApi _api = ref.read(systemApiProvider);

  bool _loading = true;
  bool _saving = false;
  String? _error;

  BrowseFactors _factors = const BrowseFactors();
  double _dislikeThreshold = 0.85;
  int _windowSize = 0;
  DateTime? _updatedAt;

  static const _windowOptions = <int>[0, 200, 500, 1000, 2000];

  /// 载入时的快照，用于判断是否有未保存改动。
  BrowseFactors _savedFactors = const BrowseFactors();
  double _savedThreshold = 0.85;
  int _savedWindow = 0;

  bool get _dirty =>
      _factors.toMap().toString() != _savedFactors.toMap().toString() ||
      _dislikeThreshold != _savedThreshold ||
      _windowSize != _savedWindow;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final settings = await _api.browseSettings();
      if (!mounted) return;
      setState(() {
        _factors = settings.factors;
        _savedFactors = settings.factors;
        _dislikeThreshold = settings.dislikeThreshold;
        _savedThreshold = settings.dislikeThreshold;
        _windowSize = settings.windowSize;
        _savedWindow = settings.windowSize;
        _updatedAt = settings.updatedAt;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e).display;
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await _api.updateBrowseSettings(
        factors: _factors,
        dislikeThreshold: _dislikeThreshold,
        windowSize: _windowSize,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _savedFactors = _factors;
        _savedThreshold = _dislikeThreshold;
        _savedWindow = _windowSize;
        _updatedAt = DateTime.now();
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('推荐参数已保存，下一张出图即按新权重计算')));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('保存失败：${e.message}')));
    }
  }

  double _factorValue(String key) => switch (key) {
    'alpha' => _factors.alpha,
    'beta' => _factors.beta,
    'gamma' => _factors.gamma,
    'delta' => _factors.delta,
    'epsilon' => _factors.epsilon,
    'zeta' => _factors.zeta,
    _ => _factors.eta,
  };

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SettingsSubPage(
        title: '推荐因子',
        children: [
          Padding(
            padding: EdgeInsets.only(top: 80),
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }
    final error = _error;
    if (error != null) {
      return SettingsSubPage(
        title: '推荐因子',
        children: [
          SettingsStatusView(
            icon: LucideIcons.cloudOff,
            title: '加载失败',
            message: error,
            onRetry: _load,
          ),
        ],
      );
    }

    return SettingsSubPage(
      title: '推荐因子',
      actions: [
        IconButton(
          tooltip: '重新加载',
          onPressed: _saving ? null : _load,
          icon: const Icon(LucideIcons.refreshCw),
        ),
      ],
      children: [
        SettingsSection(
          title: '权重',
          description:
              '七因子权重（0–3），越大影响越强。'
              '${_updatedAt == null ? '' : '\n上次更新：${_formatTime(_updatedAt!)}'}',
          children: [
            for (final key in BrowseFactors.labels.keys)
              FactorSlider(
                factorKey: key,
                value: _factorValue(key),
                onChanged: (value) => setState(
                  // 步进 0.05，滑块算出来的是 0.15000000000000002 这种浮点尾巴；
                  // 收敛到两位，保证「存下去的数」和「显示的数」是同一个。
                  () => _factors = _factors.withValue(
                    key,
                    double.parse(value.toStringAsFixed(2)),
                  ),
                ),
              ),
            const SizedBox(height: 6),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: () =>
                      setState(() => _factors = const BrowseFactors()),
                  icon: const Icon(LucideIcons.rotateCcw, size: 18),
                  label: const Text('恢复默认'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const FactorHelp(),
          ],
        ),
        SettingsSection(
          title: '不喜欢硬排除线',
          description:
              '与「不喜欢」样本的相似度超过该线才硬排除；'
              '介于该线与软惩罚之间只做降权，默认 0.85。',
          children: [
            Row(
              children: [
                const SettingsFieldLabel('相似度阈值'),
                const Spacer(),
                Text(
                  _dislikeThreshold.toStringAsFixed(2),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    fontFamily: 'monospace',
                    color: AppColors.textPrimary,
                  ),
                ),
              ],
            ),
            Slider(
              value: _dislikeThreshold,
              min: 0,
              max: 1,
              divisions: 20,
              label: _dislikeThreshold.toStringAsFixed(2),
              onChanged: (value) => setState(() => _dislikeThreshold = value),
            ),
            const Text(
              '0 = 一律不硬排除，1 = 只有几乎完全相同才排除。',
              style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
            ),
          ],
        ),
        SettingsSection(
          title: '出图窗口',
          description: '滑动窗口大小决定最近看过的图片多久后才会再次出现。',
          children: [
            SegmentedButton<int>(
              segments: [
                for (final size in _windowOptions)
                  ButtonSegment(
                    value: size,
                    label: Text(size == 0 ? '自动' : '$size'),
                  ),
              ],
              selected: {_windowSize},
              onSelectionChanged: (value) =>
                  setState(() => _windowSize = value.first),
              showSelectedIcon: false,
            ),
            const SizedBox(height: 8),
            const Text(
              '0 = 自动按图库大小推算。',
              style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
            ),
          ],
        ),
        FilledButton.icon(
          onPressed: (_saving || !_dirty) ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(LucideIcons.save),
          label: Text(
            _saving
                ? '保存中…'
                : _dirty
                ? '保存推荐参数'
                : '已保存',
          ),
        ),
      ],
    );
  }
}

String _formatTime(DateTime time) =>
    '${time.year}-${_two(time.month)}-${_two(time.day)} '
    '${_two(time.hour)}:${_two(time.minute)}';

String _two(int value) => value.toString().padLeft(2, '0');
