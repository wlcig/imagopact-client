import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/schedule.dart';
import 'package:imagopact/features/browse/browse_page.dart';

import '../support/fake_backend.dart';

/// 浏览页底部末尾的「加入图集」：以前只能去图集页手填 id，
/// 现在全屏看图时点一下就能把当前这张收进某个手动图集。
void main() {
  ApiClient clientFor(FakeBackend backend) => ApiClient(
    baseUrl: 'http://nas:8082',
    token: 'test-token',
    httpClient: backend.client,
  );

  /// 不能用 pumpAndSettle：浏览页一直在等图 / 轮播，帧不会停。
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<FakeBackend> pumpBrowse(WidgetTester tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2, 3],
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(clientFor(backend)),
          settingsStoreProvider.overrideWithValue(
            MemorySettingsStore(const AppSettings(deviceId: 'test-device')),
          ),
          scheduleStoreProvider.overrideWithValue(MemoryScheduleStore()),
        ],
        child: MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(1280, 800)),
            child: BrowsePage(
              immersive: false,
              onSetImmersive: (_) {},
              onOpenSettings: () {},
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    return backend;
  }

  testWidgets('底部操作排末尾有「加入图集」，打开后只有手动图集可选', (tester) async {
    await pumpBrowse(tester);

    expect(find.text('加入图集'), findsOneWidget);
    await tester.tap(find.text('加入图集'));
    await settle(tester);

    expect(find.text('添加到图集'), findsOneWidget);
    expect(find.text('夏日'), findsOneWidget);
    expect(find.text('5 张 · 手动'), findsOneWidget);
    // 智能图集不能手动塞图，行里写明原因。
    expect(find.text('12 张 · 智能，不能手动加入'), findsOneWidget);
  });

  testWidgets('点手动图集：把当前这张加进去并提示', (tester) async {
    final backend = await pumpBrowse(tester);

    await tester.tap(find.text('加入图集'));
    await settle(tester);
    await tester.tap(find.text('夏日'));
    await settle(tester);

    final post = backend.collectionCalls.singleWhere(
      (call) => call['method'] == 'POST',
    );
    expect(post['path'], '/api/collections/3/images');
    expect(jsonDecode(post['body'] as String), {
      'ids': [1],
    });
    expect(find.text('已加入「夏日」'), findsOneWidget);
  });

  testWidgets('就地新建图集：一次请求建好并放入当前图', (tester) async {
    final backend = await pumpBrowse(tester);

    await tester.tap(find.text('加入图集'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, '新集');
    await tester.tap(find.widgetWithText(FilledButton, '新建'));
    await settle(tester);

    final post = backend.collectionCalls.singleWhere(
      (call) => call['method'] == 'POST' && call['path'] == '/api/collections',
    );
    expect(jsonDecode(post['body'] as String), {
      'name': '新集',
      'collection_type': 'manual',
      'image_ids': [1],
    });
    expect(find.text('已加入「新集」'), findsOneWidget);
  });
}
