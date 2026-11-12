import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/media_url.dart';
import 'package:imagopact/core/thumb_size.dart';
import 'package:imagopact/features/browse/widgets/photo_stage.dart';
import 'package:imagopact/models/image_brief.dart';
import 'package:imagopact/widgets/signed_media_image.dart';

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

  ImageBrief briefOf(int id, {bool isAnimated = false}) => ImageBrief(
    id: id,
    width: 480,
    height: 480,
    orientation: 'square',
    isAnimated: isAnimated,
    ext: isAnimated ? 'gif' : 'jpg',
  );

  testWidgets('动图：走原图 /file，且不做 ResizeImage 夹尺寸', (tester) async {
    await pumpContext(tester);
    final api = client();
    final brief = briefOf(7, isAnimated: true);

    final provider = browseDisplayImage(
      thumbRef: MediaUrls.thumbOf(brief, api, size: thumbFullSize),
      originalRef: MediaUrls.fileOf(brief, api),
      isAnimated: true,
      client: api,
      context: ctx,
    );

    // v1.72：provider 是 SignedMediaImage（缓存键与签名无关），URL 在 ref.uri。
    expect(provider, isA<SignedMediaImage>());
    final signed = provider as SignedMediaImage;
    expect(signed.ref.uri.toString(), 'http://nas:8082/api/images/7/file');
    // 缓存键不带签名参数：URL 轮换不会让缓存失效。
    expect(signed.ref.cacheKey, 'file:7');
  });

  testWidgets('静图：仍走缩略图，并按屏幕宽度夹解码尺寸', (tester) async {
    await pumpContext(tester);
    final api = client();
    final brief = briefOf(7);

    final provider = browseDisplayImage(
      thumbRef: MediaUrls.thumbOf(brief, api, size: thumbFullSize),
      originalRef: MediaUrls.fileOf(brief, api),
      isAnimated: false,
      client: api,
      context: ctx,
    );

    expect(provider, isA<ResizeImage>());
    final resize = provider as ResizeImage;
    final inner = resize.imageProvider;
    expect(inner, isA<SignedMediaImage>());
    expect(
      (inner as SignedMediaImage).ref.uri.toString(),
      contains('/api/images/7/thumb'),
    );
    // 3.50：width 直接传逻辑像素，物理尺寸由框架在 obtainKey 里按
    // ImageConfiguration.devicePixelRatio 换算，预取与显示走同一口径。
    // 测试环境 dpr 1，所以逻辑宽度与解码宽度都是 1200，不会解码 1600 档原尺寸。
    expect(resize.width, 1200);
    expect(resize.useLogicalSize, isTrue);
  });

  testWidgets('PhotoStage 对动图确实请求 /file（大图层）', (tester) async {
    await pumpContext(tester);
    final api = client();
    final brief = briefOf(42, isAnimated: true);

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
          if (provider is SignedMediaImage)
            provider.ref.uri.toString()
          else if (provider is ResizeImage &&
              provider.imageProvider is SignedMediaImage)
            (provider.imageProvider as SignedMediaImage).ref.uri.toString(),
    ];
    // 大图必须命中 /file；缩略图只能作为垫底（200 档）存在。
    expect(urls, contains('http://nas:8082/api/images/42/file'));
    expect(
      urls.where((u) => u.contains('/42/thumb') && u.contains('size=1600')),
      isEmpty,
    );
  });
}
