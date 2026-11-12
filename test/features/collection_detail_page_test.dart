import 'dart:convert';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/collections/collection_detail_page.dart';

/// 图集详情改成**按页取 brief + 显式分页按钮**之后的行为：
/// 首屏只拉一页、翻页只拉目标页、不做滚动自动加载。
void main() {
  late List<List<int>> batchCalls;
  late List<String?> imageCursorCalls;

  ApiClient clientWith({required int total}) {
    batchCalls = [];
    imageCursorCalls = [];
    final ids = [for (var i = 1; i <= total; i++) i];
    return ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/collections/1') {
          return _json({
            'data': {
              'id': 1,
              'name': '测试图集',
              'collection_type': 'manual',
              'image_count': total,
              'manifest_version': 3,
              'play_interval': 5,
              'play_mode': 'sequence',
            },
          });
        }
        if (path == '/api/collections/1/images') {
          final cursor = request.url.queryParameters['cursor'];
          imageCursorCalls.add(cursor);
          final limit =
              int.tryParse(request.url.queryParameters['limit'] ?? '') ?? 50;
          final start = cursor == null ? 0 : int.parse(cursor.substring(1));
          final end = min(start + limit, ids.length);
          return _json({
            'data': {
              'ids': ids.sublist(start, end),
              'cursor': end < ids.length ? 'o$end' : null,
              'total': ids.length,
              'manifest_version': 3,
            },
          });
        }
        if (path == '/api/images/batch') {
          final sent = ((jsonDecode(request.body) as Map)['ids'] as List)
              .map((e) => (e as num).toInt())
              .toList();
          batchCalls.add(sent);
          return _json({
            'data': {
              'items': [
                for (final id in sent)
                  <String, dynamic>{
                    'id': id,
                    'width': 4032,
                    'height': 3024,
                    'orientation': 'landscape',
                    'is_animated': false,
                    'dominant_hex': '#C0B8B8',
                    'file_size': 3 * 1024 * 1024,
                    'ext': 'jpg',
                  },
              ],
            },
          });
        }
        return _json(
          {
            'error': {'code': 'not_found', 'message': path},
          },
          404,
        );
      }),
    );
  }

  /// 每页 4 张，10 张共 3 页；视口给高一点，省得每次断言前都要滚。
  Future<void> pumpPage(WidgetTester tester, ApiClient api) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const CollectionDetailPage(collectionId: 1, pageSize: 4),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool pagerButtonEnabled(WidgetTester tester, Key key) =>
      tester.widget<ButtonStyleButton>(find.byKey(key)).onPressed != null;

  testWidgets('首屏只拉第一页 brief：不全量取，页脚显示页码，上一页禁用', (tester) async {
    await pumpPage(tester, clientWith(total: 10));

    // 全量 id 分 3 次取（limit 由客户端给 200，这里 10 张一次就完）。
    expect(imageCursorCalls.length, 1);
    // 关键：brief 只请求当前页的 4 个 id。
    expect(batchCalls.length, 1);
    expect(batchCalls.single, [1, 2, 3, 4]);

    expect(find.text('#1'), findsOneWidget);
    expect(find.text('#4'), findsOneWidget);
    expect(find.text('#5'), findsNothing);

    expect(find.text('共 10 张 · 第 1 / 3 页'), findsOneWidget);
    expect(find.text('第 1 页 / 共 3 页 · 还剩 2 页'), findsOneWidget);
    expect(pagerButtonEnabled(tester, collectionPrevPageKey), isFalse);
    expect(pagerButtonEnabled(tester, collectionNextPageKey), isTrue);
  });

  testWidgets('点「下一页」只取目标页：第 2 页拿 5–8，第一页的图消失', (tester) async {
    await pumpPage(tester, clientWith(total: 10));

    await tester.tap(find.byKey(collectionNextPageKey));
    await tester.pumpAndSettle();

    expect(batchCalls.length, 2);
    expect(batchCalls.last, [5, 6, 7, 8]);
    // 翻页不应重新拉全量 id 列表。
    expect(imageCursorCalls.length, 1);

    expect(find.text('#5'), findsOneWidget);
    expect(find.text('#8'), findsOneWidget);
    expect(find.text('#1'), findsNothing);
    expect(find.text('第 2 页 / 共 3 页 · 还剩 1 页'), findsOneWidget);
    expect(pagerButtonEnabled(tester, collectionPrevPageKey), isTrue);
  });

  testWidgets('末页只有余数，下一页禁用；回退能正确取回上一页', (tester) async {
    await pumpPage(tester, clientWith(total: 10));

    await tester.tap(find.byKey(collectionNextPageKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(collectionNextPageKey));
    await tester.pumpAndSettle();

    expect(batchCalls.last, [9, 10]);
    expect(find.text('#9'), findsOneWidget);
    expect(find.text('#12'), findsNothing);
    expect(pagerButtonEnabled(tester, collectionNextPageKey), isFalse);
    expect(find.text('第 3 页 / 共 3 页 · 最后一页'), findsOneWidget);

    await tester.tap(find.byKey(collectionPrevPageKey));
    await tester.pumpAndSettle();
    expect(batchCalls.last, [5, 6, 7, 8]);
    expect(find.text('第 2 页 / 共 3 页 · 还剩 1 页'), findsOneWidget);
  });

  testWidgets('滚动到底不会自动加载下一页（必须点按钮）', (tester) async {
    await pumpPage(tester, clientWith(total: 10));
    final beforeBatch = batchCalls.length;
    final beforeImageCalls = imageCursorCalls.length;

    // 往下猛拖几次，模拟用户滑到列表底部。
    for (var i = 0; i < 3; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
    }

    expect(batchCalls.length, beforeBatch);
    expect(imageCursorCalls.length, beforeImageCalls);
  });

  testWidgets('单页图集不显示分页条，但成员数照常显示', (tester) async {
    await pumpPage(tester, clientWith(total: 3));

    expect(find.text('共 3 张'), findsOneWidget);
    expect(find.byKey(collectionPagerKey), findsNothing);
    expect(find.text('#3'), findsOneWidget);
  });

  testWidgets('空图集：显示空态，不请求 brief，也没有分页条', (tester) async {
    await pumpPage(tester, clientWith(total: 0));

    expect(find.text('还没有成员'), findsOneWidget);
    expect(batchCalls, isEmpty);
    expect(find.byKey(collectionPagerKey), findsNothing);
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
