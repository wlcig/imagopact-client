import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../server_settings.dart';
import '../settings_common.dart';

/// 服务状态：`GET /api/health` 的自检结果（进入才请求）。
class ServerStatusPage extends ConsumerWidget {
  const ServerStatusPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsSubPage(
      title: '服务状态',
      children: [ServerStatusSection(client: ref.watch(apiClientProvider))],
    );
  }
}
