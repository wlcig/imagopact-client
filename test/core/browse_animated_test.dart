import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/thumb_size.dart';
import 'package:imagopact/features/browse/widgets/photo_stage.dart';
import 'package:imagopact/models/image_brief.dart';

/// 浏览窗口的动图：`/thumb` 对 GIF 只回**首帧静图**，用它当大图就永远不动。
/// 动图必须走 `/file`，且不能夹解码尺寸（每帧都缩一次会明显掉帧）。
void main() {
  late BuildContext ctx;

  Future<void> pumpContext(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
  }

  ApiClient client() => ApiClient(baseUrl: 'http://nas:8082', token: 't');

  testWidgets('动图：走原图 /file，且不做 ResizeImage 夹尺寸', (tester) async {
    await pumpContext(tester);
    final api = client();

    final provider = browseDisplayImage(
      thumbUri: api.thumbUri(7, size: thumbFullSize),
      originalUri: api.fileUri(7),
      isAnimated: true,
      headers: api.imageHeaders,
      context: ctx,
    );

    expect(provider, isA<NetworkImage>());
    expect((provider as NetworkImage).url, 'http://nas:8082/api/images/7/file');
  });

  testWidgets('静图：仍走缩略图，并按屏幕宽度夹解码尺寸', (tester) async {
    await pumpContext(tester);
    final api = client();

    final provider = browseDisplayImage(
      thumbUri: api.thumbUri(7, size: thumbFullSize),
      originalUri: api.fileUri(7),
      isAnimated: false,
      headers: api.imageHeaders,
      context: ctx,
    );

    expect(provider, isA<ResizeImage>());
    final resize = provider as ResizeImage;
    final inner = resize.imageProvider as NetworkImage;
    expect(inner.url, contains('/api/images/7/thumb'));
    // 1200 逻辑像素 × dpr 1 → 夹到 1200，不会去解码 1600 档原尺寸。
    expect(resize.width, 1200);
  });

  testWidgets('PhotoStage 对动图确实请求 /file（大图层）', (tester) async {
    await pumpContext(tester);
    final api = client();
    final brief = ImageBrief(
      id: 42,
      width: 480,
      height: 480,
      orientation: 'square',
      isAnimated: true,
      ext: 'gif',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: PhotoStage(
          brief: brief,
          client: api,
          thumbSize: thumbFullSize,
          onToggleLike: () {},
          onAdvance: () {},
          onToggleChrome: () {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    final urls = [
      for (final image in tester.widgetList<Image>(find.byType(Image)))
        for (final provider in [image.image])
          if (provider is NetworkImage)
            provider.url
          else if (provider is ResizeImage &&
              provider.imageProvider is NetworkImage)
            (provider.imageProvider as NetworkImage).url,
    ];
    // 大图必须命中 /file；缩略图只能作为垫底（200 档）存在。
    expect(urls, contains('http://nas:8082/api/images/42/file'));
    expect(
      urls.where((u) => u.contains('/42/thumb') && u.contains('size=1600')),
      isEmpty,
    );
  });
}
