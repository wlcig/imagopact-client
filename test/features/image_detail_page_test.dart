import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/detail/image_detail_page.dart';
import 'package:imagopact/widgets/signed_media_image.dart';

/// 详情页的两个后续动作：
/// - 「放大查看」→ 复用浏览页的缩放窗口（双指 / 双击）；
/// - 「以图搜图」→ 以当前这张为基准再搜一次，从搜索结果进来看详情也不会断链。
void main() {
  late List<http.Request> calls;

  ApiClient clientWith() {
    calls = [];
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        final path = request.url.path;
        if (path == '/api/images/7') {
          return _json({
            'data': {
              'id': 7,
              'file_path': '/photos/2024/beach.jpg',
              'ext': 'jpg',
              'width': 4032,
              'height': 3024,
              'orientation': 'landscape',
              'is_animated': false,
              'file_size': 1024 * 1024 * 3,
              'dominant_hex': '#C0B8B8',
              'color_temperature': 'warm',
              'color_category': 'earth',
              'color_status': 1,
              'embedding_status': 1,
              'tag_status': 1,
              'metadata_status': 1,
              'palette_json': {
                'colors': [
                  {'hex': '#C0B8B8', 'ratio': 0.62},
                ],
              },
              'tags': [
                {'tag': '海边', 'source': 'manual'},
              ],
            },
          });
        }
        if (path == '/api/images/7/tags') {
          return _json({
            'data': {
              'tags': [
                {'tag': '海边', 'source': 'manual'},
              ],
              'suppressed': [],
            },
          });
        }
        // 图搜图：以库内图片 7 为基准。
        if (path == '/api/search/image') {
          return _json({
            'data': {
              'ids': [9],
              'cursor': null,
              'total': 1,
            },
          });
        }
        if (path == '/api/images/batch') {
          return _json({
            'data': {
              'items': [
                {
                  'id': 9,
                  'width': 4032,
                  'height': 3024,
                  'orientation': 'landscape',
                  'is_animated': false,
                  'dominant_hex': '#C0B8B8',
                  'file_size': 1024 * 1024 * 3,
                  'ext': 'jpg',
                },
              ],
            },
          });
        }
        return _json({
          'error': {'code': 'not_found', 'message': path},
        }, 404);
      }),
    );
    addTearDown(client.close);
    return client;
  }

  Future<void> pumpDetail(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(clientWith()),
          // 详情页的垫底图按设置里的「轮播清晰度」档位取，需要设置存储。
          settingsStoreProvider.overrideWithValue(MemorySettingsStore()),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const ImageDetailPage(imageId: 7),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('详情页有放大入口，点开后弹出可缩放窗口并能关闭', (tester) async {
    await pumpDetail(tester);

    // 「点按放大」角标已删（入口太多），操作区的按钮还在；点图也能放大。
    expect(find.text('点按放大'), findsNothing);
    expect(find.text('放大查看'), findsOneWidget);

    await tester.tap(find.text('放大查看'));
    await tester.pumpAndSettle();

    expect(find.text('双指缩放 · 双击放大 / 复位'), findsOneWidget);
    expect(find.text('复位'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('双指缩放 · 双击放大 / 复位'), findsNothing);
  });

  testWidgets('从详情页能以图搜图，基准图就是当前这张', (tester) async {
    await pumpDetail(tester);

    await tester.tap(find.text('以图搜图'));
    await tester.pumpAndSettle();

    final searches = calls
        .where((request) => request.url.path == '/api/search/image')
        .toList();
    expect(searches, hasLength(1));
    expect((jsonDecode(searches.single.body) as Map)['image_id'], 7);
    // 搜索页带着基准图打开：说明链路没有断。
    expect(find.text('基准图 #7'), findsOneWidget);
  });

  /// 详情页是「看原图」的正式入口：必须直接取 `/file`，且**不能**套
  /// `ResizeImage` —— 夹到 2560 等于在客户端偷偷降采样，放大看细节会发糊。
  testWidgets('详情页按原始像素解码：/file 不再被夹到 2560', (tester) async {
    await pumpDetail(tester);

    final providers = [
      for (final image in tester.widgetList<Image>(find.byType(Image)))
        image.image,
    ];

    final direct = providers
        .whereType<SignedMediaImage>()
        .where((p) => p.ref.cacheKey == 'file:7')
        .toList();
    expect(direct, hasLength(1), reason: '详情页必须直接取 /file 原图');
    expect(
      direct.single.ref.uri.toString(),
      'http://nas:8082/api/images/7/file',
    );

    final capped = providers
        .whereType<ResizeImage>()
        .where(
          (r) =>
              r.imageProvider is SignedMediaImage &&
              (r.imageProvider as SignedMediaImage).ref.cacheKey == 'file:7',
        );
    expect(capped, isEmpty, reason: '原图不能被 ResizeImage 降采样');
  });

  testWidgets('放大窗口沿用同一份原图，同样不夹解码尺寸', (tester) async {
    await pumpDetail(tester);

    await tester.tap(find.text('放大查看'));
    await tester.pumpAndSettle();

    final providers = [
      for (final image in tester.widgetList<Image>(find.byType(Image)))
        image.image,
    ];
    final capped = providers
        .whereType<ResizeImage>()
        .where(
          (r) =>
              r.imageProvider is SignedMediaImage &&
              (r.imageProvider as SignedMediaImage).ref.cacheKey == 'file:7',
        );
    expect(capped, isEmpty);
    // 与详情页主图共用缓存键：打开放大不会重新解码一份。
    expect(
      providers
          .whereType<SignedMediaImage>()
          .where((p) => p.ref.cacheKey == 'file:7'),
      isNotEmpty,
    );
  });

  testWidgets('Android 上操作区有「设为壁纸」入口', (tester) async {
    await pumpDetail(tester);

    expect(find.text('设为壁纸'), findsOneWidget);
    // 三个动作按钮并排，仍在同一行里。
    expect(find.text('以图搜图'), findsOneWidget);
    expect(find.text('放大查看'), findsOneWidget);
  });

  testWidgets('非 Android 平台不显示壁纸入口', (tester) async {
    // 必须在测试体内复位：testWidgets 结束时会校验 foundation 调试变量，
    // addTearDown 跑在那之后，会直接判失败。
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await pumpDetail(tester);
      expect(find.text('设为壁纸'), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
