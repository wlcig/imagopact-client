import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/collections/collections_page.dart';

/// 图集列表页（M3 卡片版）：概览统计 + 筛选卡 + 图集卡网格。
/// 覆盖：列表渲染、搜索过滤、空态 / 错误态、卡片「置顶」动作发 PATCH。
void main() {
  late List<http.Request> calls;
  List<Map<String, dynamic>> items;
  bool failCollections;

  ApiClient client() {
    calls = [];
    items = [
      {
        'id': 1,
        'name': '海景精选',
        'collection_type': 'smart',
        'group_name': '风景',
        'pinned': true,
        'image_count': 42,
        'cover_image_id': 101,
      },
      {
        'id': 2,
        'name': '喜欢的照片',
        'collection_type': 'feedback',
        'feedback_kind': 'like',
        'image_count': 7,
      },
      {
        'id': 3,
        'name': '临时收藏',
        'collection_type': 'manual',
        'image_count': 0,
      },
    ];
    failCollections = false;
    final c = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        final path = request.url.path;
        if (path == '/api/collections' && request.method == 'GET') {
          if (failCollections) {
            return _json(
              {
                'error': {
                  'code': 'internal',
                  'message': '数据库暂时不可用',
                },
              },
              500,
            );
          }
          // 空态测试里直接改 items。
          return _json({
            'data': {'items': items, 'total': items.length},
          });
        }
        if (path == '/api/collections/3/images') {
          return _json({
            'data': {'ids': [], 'total': 0},
          });
        }
        if (path.endsWith('/images')) {
          return _json({
            'data': {
              'ids': [11, 12],
              'total': 2,
            },
          });
        }
        if (path == '/api/collections/1' && request.method == 'PATCH') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return _json({
            'data': {
              'id': 1,
              'name': '海景精选',
              'collection_type': 'smart',
              ...body,
            },
          });
        }
        return _json(
          {'error': {'code': 'not_found', 'message': path}},
          404,
        );
      }),
    );
    addTearDown(c.close);
    return c;
  }

  Future<void> pump(WidgetTester tester, ApiClient api) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const CollectionsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('概览统计 + 图集卡片：名称 / 张数 / 类型徽标 / 置顶 / 分组', (tester) async {
    await pump(tester, client());

    // 概览统计：3 个图集、1 个智能、1 个置顶。
    // 同名文本来源：AppBar 标题「图集」、智能图集的类型徽标「智能」。
    expect(find.text('图集'), findsNWidgets(2));
    expect(find.text('3'), findsOneWidget);
    expect(find.text('智能'), findsNWidgets(2));
    expect(find.text('1'), findsNWidgets(2));
    expect(find.text('置顶'), findsOneWidget);

    // 卡片信息。
    expect(find.text('海景精选'), findsOneWidget);
    expect(find.text('42 张'), findsOneWidget);
    expect(find.text('风景'), findsOneWidget);
    expect(find.text('喜欢的照片'), findsOneWidget);
    expect(find.text('7 张'), findsOneWidget);
    expect(find.text('临时收藏'), findsOneWidget);
    expect(find.text('0 张'), findsOneWidget);
  });

  testWidgets('搜索框输入关键词后只留匹配卡片，清空恢复', (tester) async {
    await pump(tester, client());

    await tester.enterText(find.byType(TextField).first, '海景');
    await tester.pumpAndSettle();
    expect(find.text('海景精选'), findsOneWidget);
    expect(find.text('喜欢的照片'), findsNothing);
    expect(find.text('临时收藏'), findsNothing);

    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    expect(find.text('海景精选'), findsOneWidget);
    expect(find.text('喜欢的照片'), findsOneWidget);
    expect(find.text('临时收藏'), findsOneWidget);
  });

  testWidgets('空态给「新建图集 / 智能图集」两个动作', (tester) async {
    final api = client();
    items = [];
    await pump(tester, api);

    expect(find.text('还没有图集'), findsOneWidget);
    expect(find.text('新建图集'), findsNWidgets(2));
    expect(find.text('智能图集'), findsOneWidget);
  });

  testWidgets('加载失败显示错误卡片，重试成功后恢复列表', (tester) async {
    final api = client();
    failCollections = true;
    await pump(tester, api);

    expect(find.text('加载失败（internal）'), findsOneWidget);
    expect(find.text('数据库暂时不可用'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    failCollections = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('海景精选'), findsOneWidget);
  });

  testWidgets('卡片菜单「置顶」动作发 PATCH 请求', (tester) async {
    final api = client();
    // 用一条手动图集验证；反馈图集（喜欢 / 不喜欢）的置顶是禁用态。
    items = [
      {
        'id': 2,
        'name': '手动收藏',
        'collection_type': 'manual',
        'image_count': 7,
      },
    ];
    await pump(tester, api);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    // 统计卡标签「置顶」+ 菜单项「置顶」共两处。
    expect(find.text('置顶'), findsNWidgets(2));

    await tester.tap(find.text('置顶').last);
    await tester.pumpAndSettle();

    final patch = calls
        .where((r) => r.method == 'PATCH' && r.url.path == '/api/collections/2')
        .toList();
    expect(patch, hasLength(1));
  });

  testWidgets('反馈图集：无类型徽标，不支持的菜单操作为禁用态', (tester) async {
    final api = client();
    items = [
      {
        'id': 2,
        'name': '喜欢的照片',
        'collection_type': 'feedback',
        'feedback_kind': 'like',
        'image_count': 7,
      },
    ];
    await pump(tester, api);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();

    // 重命名 / 置顶 / 归档 / 删除都在，但禁用，且带原因说明。
    // （置顶：统计卡标签 + 菜单项共两处，其余各一处。）
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('归档'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('反馈图集不支持'), findsNWidgets(4));

    // 点禁用项不会发任何请求。
    final before = calls.length;
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    expect(calls.length, before);
  });
}

http.Response _json(Object body, [int code = 200]) =>
    http.Response(const JsonEncoder().convert(body), code, headers: {
      'content-type': 'application/json',
    });
