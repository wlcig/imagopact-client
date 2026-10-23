import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/providers.dart';
import '../../../core/theme.dart';
import '../settings_common.dart';

/// 设备信息：出图滑动窗口按设备隔离，展示并复制设备标识。
class DeviceSettingsPage extends ConsumerWidget {
  const DeviceSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final deviceId = ref.watch(
      appSettingsProvider.select((settings) => settings.deviceId),
    );
    return SettingsSubPage(
      title: '设备信息',
      children: [
        SettingsSection(
          title: '设备标识',
          description: '出图滑动窗口按设备隔离，最近看过的图片不会立刻重复出现。',
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.outline),
              ),
              child: Row(
                children: [
                  const Icon(
                    LucideIcons.tablet,
                    size: 18,
                    color: AppColors.textTertiary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      deviceId.isEmpty ? '未生成' : deviceId,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '复制',
                    icon: const Icon(LucideIcons.copy, size: 18),
                    onPressed: deviceId.isEmpty
                        ? null
                        : () async {
                            await Clipboard.setData(
                              ClipboardData(text: deviceId),
                            );
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context)
                              ..hideCurrentSnackBar()
                              ..showSnackBar(
                                const SnackBar(content: Text('设备标识已复制')),
                              );
                          },
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
