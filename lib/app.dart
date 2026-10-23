import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/providers.dart';
import 'core/theme.dart';
import 'features/home/app_shell.dart';
import 'features/settings/settings_page.dart';

/// 应用根：设置、后端客户端都由 provider 提供，
/// 所以任何一处改了设置（含切换动画、轮播间隔）都会立刻反映到所有页面。
class ImagopactApp extends ConsumerWidget {
  const ImagopactApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);

    return MaterialApp(
      title: 'imagopact',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: settings.isConfigured
          ? const AppShell()
          : const SettingsPage(firstRun: true),
    );
  }
}
