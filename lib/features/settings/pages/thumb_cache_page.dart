import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../server_settings.dart';
import '../settings_common.dart';

/// 缩略图缓存：后端磁盘占用与清理。
class ThumbCachePage extends ConsumerWidget {
  const ThumbCachePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsSubPage(
      title: '缩略图缓存',
      description: '后端生成的缩略图占用；清空后按需重新生成，可修复「缩略图与图片不一致」。',
      children: [ThumbCacheSection(client: ref.watch(apiClientProvider))],
    );
  }
}
