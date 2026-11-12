import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/library/all_images_page.dart';

/// 「全部图片」用 `/api/images` 顺序浏览（与推荐流出图解耦）：
/// 这里盯住首屏取图、条件下推与翻页拼接。
void main() {
  late List<Uri> imageCalls;
  late List<List<int>> batchCalls;

  ApiClient clientWith({
    required List<List<int>> pages,
    int total = 120,
  }) {
    imageCalls = [];
    batchCalls = [];
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/images') {
          imageCalls.add(request.url);
          // cursor 为空 = 第一页；否则按 cN 取对应页，保证重载与翻页都确定。
          final cursor = request.url.queryParameters['cursor'];
          final index = cursor == null ? 0 : int.parse(cursor.substring(1));
          final ids = index < pages.length ? pages[index] : <int>[];
          return _json({
            'data': {
              'ids': ids,
              'cursor': index + 1 < pages.length ? 'c${index + 1}' : null,
              'total': total,
            },
          });
        }
        if (path == '/api/images/batch') {
          final ids = ((jsonDecode(request.body) as Map)['ids'] as List)
              .map((e) => (e as num).toInt())
              .toList();
          batchCalls.add(ids);
          return _json({
            'data': {
              'items': [
                for (final id in ids)
                  {
                    'id': id,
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

  Future<void> pumpPage(WidgetTester tester, ApiClient client) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(client)],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const AllImagesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('首屏用默认排序取图，按 id 批量补元数据后铺网格', (tester) async {
    await pumpPage(
      tester,
      clientWith(
        pages: [
          [3, 2, 1],
        ],
      ),
    );

    expect(imageCalls, hasLength(1));
    expect(imageCalls.single.queryParameters['sort'], 'id_desc');
    expect(imageCalls.single.queryParameters['limit'], '60');
    expect(batchCalls.single, [3, 2, 1]);
    expect(find.text('共 120 张'), findsOneWidget);
    // id 直接展示，不再加 # 前缀。
    expect(find.text('3 · 4032 × 3024'), findsOneWidget);
    expect(find.text('1 · 4032 × 3024'), findsOneWidget);
  });

  testWidgets('方向筛选下推给后端并把条件计入筛选条', (tester) async {
    await pumpPage(
      tester,
      clientWith(
        pages: [
          [3, 2, 1],
        ],
      ),
    );

    // 展开筛选栏
    await tester.tap(find.byTooltip('展开筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('横图'));
    await tester.pumpAndSettle();

    expect(imageCalls, hasLength(2));
    final include = jsonDecode(
      imageCalls.last.queryParameters['include']!,
    ) as Map<String, dynamic>;
    expect(include['orientation'], ['landscape']);
    expect(find.text('筛选中 1 项'), findsOneWidget);

    // 清除后回到无条件下拉第一页
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(imageCalls, hasLength(3));
    expect(imageCalls.last.queryParameters.containsKey('include'), isFalse);
  });

  testWidgets('翻页由按钮驱动：下一页带 cursor，上一页复用已翻过的页', (tester) async {
    await pumpPage(
      tester,
      clientWith(
        pages: [
          [6, 5, 4],
          [3, 2, 1],
        ],
      ),
    );

    // 首屏只取第一页，不再按可视区自动补页。
    expect(imageCalls, hasLength(1));
    expect(imageCalls.single.queryParameters.containsKey('cursor'), isFalse);
    expect(find.text('6 · 4032 × 3024'), findsOneWidget);
    expect(find.text('3 · 4032 × 3024'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '上一页'))
          .onPressed,
      isNull,
    );

    await tester.tap(find.widgetWithText(FilledButton, '下一页'));
    await tester.pumpAndSettle();

    expect(imageCalls, hasLength(2));
    expect(imageCalls.last.queryParameters['cursor'], 'c1');
    expect(find.text('3 · 4032 × 3024'), findsOneWidget);
    expect(find.text('6 · 4032 × 3024'), findsNothing);

    // 最后一页：下一页不可点。
    expect(find.text('已经是最后一页'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '下一页'))
          .onPressed,
      isNull,
    );

    await tester.tap(find.widgetWithText(OutlinedButton, '上一页'));
    await tester.pumpAndSettle();

    expect(imageCalls, hasLength(3));
    expect(imageCalls.last.queryParameters.containsKey('cursor'), isFalse);
    expect(find.text('6 · 4032 × 3024'), findsOneWidget);

    // 滚动到底不会触发额外的加载（已经改成按钮翻页）。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(imageCalls, hasLength(3));
  });

  testWidgets('服务不可达时给出错误与重试入口', (tester) async {
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient(
        (_) async => _json({
          'error': {'code': 'internal', 'message': '取图失败'},
        }, 500),
      ),
    );
    addTearDown(client.close);

    await pumpPage(tester, client);

    expect(find.text('加载失败（internal）'), findsOneWidget);
    expect(find.text('取图失败'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '重试'), findsOneWidget);
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
