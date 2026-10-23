import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/system_api.dart';
import '../../../core/theme.dart';
import '../../../models/filter_condition.dart';
import '../filter_widgets.dart';
import '../settings_common.dart';

/// 全局排除（原「筛选」页的一半）：命中的图片不出现在任何出图流里。
///
/// 只读写 `browse_settings.exclude`，推荐因子拆到另一个子页，
/// 两块各自加载、各自保存，互不牵连。
class ExcludeSettingsPage extends ConsumerStatefulWidget {
  const ExcludeSettingsPage({super.key});

  @override
  ConsumerState<ExcludeSettingsPage> createState() =>
      _ExcludeSettingsPageState();
}

class _ExcludeSettingsPageState extends ConsumerState<ExcludeSettingsPage> {
  late final SystemApi _api = ref.read(systemApiProvider);

  bool _loading = true;
  bool _saving = false;
  String? _error;
  FilterCondition _exclude = FilterCondition.empty;
  DateTime? _updatedAt;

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
        _exclude = settings.exclude;
        _updatedAt = settings.updatedAt;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await _api.updateBrowseSettings(exclude: _exclude);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _updatedAt = DateTime.now();
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('全局排除已保存，出图即时生效')));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('保存失败：${e.message}')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SettingsSubPage(
        title: '全局排除',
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
        title: '全局排除',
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
      title: '全局排除',
      actions: [
        IconButton(
          tooltip: '重新加载',
          onPressed: _saving ? null : _load,
          icon: const Icon(LucideIcons.refreshCw),
        ),
      ],
      children: [
        SettingsSection(
          title: '排除条件',
          description:
              '命中的图片不会出现在任何出图流里。字段内为「或」、字段间为「与」：'
              '同时选「横图」与「红色」时，只有「横图且红色」才会被排除。'
              '${_updatedAt == null ? '' : '\n上次更新：${_formatTime(_updatedAt!)}'}',
          children: [
            FilterConditionEditor(
              condition: _exclude,
              onChanged: (next) => setState(() => _exclude = next),
            ),
          ],
        ),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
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
          label: Text(_saving ? '保存中…' : '保存排除条件'),
        ),
      ],
    );
  }
}

String _formatTime(DateTime time) =>
    '${time.year}-${_two(time.month)}-${_two(time.day)} '
    '${_two(time.hour)}:${_two(time.minute)}';

String _two(int value) => value.toString().padLeft(2, '0');
