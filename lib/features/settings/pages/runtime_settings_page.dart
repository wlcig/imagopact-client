import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../server_settings.dart';
import '../settings_common.dart';

/// 运行参数：字段由 `GET /api/settings/app/schema` 驱动（进入才请求）。
class RuntimeSettingsPage extends ConsumerWidget {
  const RuntimeSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsSubPage(
      title: '运行参数',
      description: '改完即生效的调度 / 检索 / 缓存参数，以及需重启的模型类参数；每块单独保存。',
      children: [
        AppRuntimeSettingsSection(client: ref.watch(apiClientProvider)),
      ],
    );
  }
}
