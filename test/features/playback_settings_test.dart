import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/settings/pages/playback_settings_page.dart';

/// 「浏览与播放」页：改动即保存，且新增的轮播清晰度能落到存储里。
void main() {
  Future<MemorySettingsStore> pumpPage(WidgetTester tester) async {
    // 设置页是长列表（ListView 只构建视口内的部分），给一个高一点的视口，
    // 让四段内容一次全在树上，省得每个断言前都要 scrollUntilVisible。
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final store = MemorySettingsStore(
      const AppSettings(deviceId: 'test-device', baseUrl: 'http://nas:8082'),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: MaterialApp(theme: buildAppTheme(), home: const PlaybackSettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  testWidgets('切换动画选项都在，改选立即写入', (tester) async {
    final store = await pumpPage(tester);

    for (final effect in TransitionEffect.values) {
      expect(find.text(effect.label), findsOneWidget);
    }

    await tester.tap(find.text('立方体'));
    await tester.pumpAndSettle();

    expect(store.settings.transitionEffect, TransitionEffect.cube);
    expect(find.textContaining('当前使用「立方体」'), findsOneWidget);
  });

  testWidgets('轮播清晰度：四档可选，选标准写入 800', (tester) async {
    final store = await pumpPage(tester);

    expect(find.text('自动（按屏幕）'), findsOneWidget);
    expect(find.text('高清 1600px'), findsOneWidget);
    expect(find.text('标准 800px'), findsOneWidget);
    expect(find.text('省内存 200px'), findsOneWidget);

    await tester.tap(find.text('标准 800px'));
    await tester.pumpAndSettle();

    expect(store.settings.browseThumbLevel, BrowseThumbLevel.standard);
    expect(store.settings.browseThumbLevel.pixels, 800);
  });
}
