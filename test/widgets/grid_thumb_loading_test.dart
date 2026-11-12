import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/media_url.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/widgets/grid_thumb.dart';
import 'package:imagopact/widgets/loader_cat.dart';

/// 网格缩略图的「加载中」表现：
/// 换图 / 首载时旧帧不能顶在格子里（否则分不清有没有加载完），
/// 而是灰底 + 猫咪动效占位。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('加载中显示猫咪占位，且不保留上一张的旧帧', (tester) async {
    // 请求永不返回：稳定停在「加载中」这一态。
    final pending = Completer<void>();
    ApiClient.debugOpenMedia = (url, headers) async {
      await pending.future;
      throw StateError('测试里不该走到这里');
    };
    addTearDown(() {
      ApiClient.debugOpenMedia = null;
      if (!pending.isCompleted) pending.complete();
    });

    final client = ApiClient(baseUrl: 'https://nas:8443', token: 't');
    addTearDown(client.close);
    final ref = MediaRef(
      'thumb:200:7',
      Uri.parse('https://nas:8443/api/images/7/thumb?exp=1&sig=x'),
      const {},
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 160,
              height: 160,
              child: GridThumb(ref: ref, client: client),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(LoaderCat), findsOneWidget);
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      image.gaplessPlayback,
      isFalse,
      reason: '保留旧帧会让换图后看不出到底加载完没有',
    );
    expect(image.frameBuilder, isNotNull);
  });
}
