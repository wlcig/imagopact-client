import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/app_settings.dart';
import '../../../core/providers.dart';
import '../../../core/theme.dart';
import '../settings_common.dart';

/// 离线缓存：容量上限与是否缓存原图（改动即保存）。
class CacheSettingsPage extends ConsumerWidget {
  const CacheSettingsPage({super.key});

  static const _limitsGb = <int>[1, 2, 5, 10, 20];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    void save(AppSettings next) =>
        ref.read(appSettingsProvider.notifier).save(next);
    final limits = {
      ..._limitsGb.map((gb) => gb * 1024 * 1024 * 1024),
      settings.cacheLimitBytes,
    }.toList()..sort();

    return SettingsSubPage(
      title: '离线缓存',
      children: [
        SettingsSection(
          title: '容量',
          description: '缓存单位 = 图集；超出上限按 LRU 淘汰最久未看的图集（locked 图集不淘汰）。',
          children: [
            const SettingsInfoRow(
              icon: LucideIcons.info,
              text:
                  '端侧缓存引擎还没接入：这里的容量与「缓存原图」只是先存下设置，'
                  '当前版本不会真的把图片下到平板，离线播放请等后续版本。',
            ),
            const SizedBox(height: 16),
            const SettingsFieldLabel('容量上限'),
            const SizedBox(height: 8),
            SegmentedButton<int>(
              segments: [
                for (final bytes in limits)
                  ButtonSegment(
                    value: bytes,
                    label: Text('${bytes ~/ (1024 * 1024 * 1024)} GB'),
                  ),
              ],
              selected: {settings.cacheLimitBytes},
              onSelectionChanged: (value) =>
                  save(settings.copyWith(cacheLimitBytes: value.first)),
              showSelectedIcon: false,
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: settings.cacheOriginalFile,
              onChanged: (value) =>
                  save(settings.copyWith(cacheOriginalFile: value)),
              title: const Text('同时缓存原图', style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                '关闭则只缓存 200 / 800 / 1600 缩略图，省空间',
                style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
