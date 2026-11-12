import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/providers.dart';
import 'core/theme.dart';
import 'features/discovery/discovery_page.dart';
import 'features/home/app_shell.dart';
import 'features/settings/pages/change_password_page.dart';

/// 应用根：设置、后端客户端都由 provider 提供，
/// 所以任何一处改了设置（含切换动画、轮播间隔）都会立刻反映到所有页面。
///
/// v1.72 起多了会话门控（需求 §2.3 客户端状态机）：
/// - 未配置 / 凭据失效（401 / 指纹不符）→ [DiscoveryPage]（启动即自动探测，
///   网格选节点 → 核对指纹 → 输密码）；
/// - 临时密码登录后被要求改密（403 password_change_required）→ 改密页；
/// - 正常 → 主界面。
class ImagopactApp extends ConsumerWidget {
  const ImagopactApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final session = ref.watch(sessionStateProvider);

    return MaterialApp(
      title: 'imagopact',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: _home(session, settings.isConfigured),
    );
  }

  Widget _home(SessionState session, bool configured) {
    if (!configured || session == SessionState.reauth) {
      return const DiscoveryPage();
    }
    if (session == SessionState.passwordChangeRequired) {
      return const ChangePasswordPage(embedded: true, forced: true);
    }
    return const AppShell();
  }
}
