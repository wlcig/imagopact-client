import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../server_settings.dart';
import '../settings_common.dart';

/// 打标：标签候选集 + 全局参数，合成一页。
///
/// 两者本来就是一条链路（候选词表决定打什么、参数决定怎么打分），
/// 分开两页只会让人来回跳，所以并到同一页。
///
/// 顺序：候选集（添加标签）在上、参数在下 —— 日常动作是加标签，
/// 调 top_k / 阈值属于低频微调，不该挡在入口第一屏。
class TaggingSettingsPage extends ConsumerWidget {
  const TaggingSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(apiClientProvider);
    return SettingsSubPage(
      title: '打标与候选集',
      description: '先维护参与比对的标签词表，再按需微调打标参数；改完保存即对下一次打标生效。',
      children: [
        VocabularySection(client: client),
        const SizedBox(height: 18),
        TaggingSettingsSection(client: client),
      ],
    );
  }
}
