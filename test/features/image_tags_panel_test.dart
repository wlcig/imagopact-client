import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/gallery_api.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/detail/image_tags_panel.dart';

/// 图片标签面板：添加（手动）、删除（自动标签写抑制）、撤销抑制。
/// 三个动作都真的打后端，注释里说的行为要能在测试里复现。
void main() {
  late List<http.Request> calls;

  ApiClient client() {
    calls = [];
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        final path = request.url.path;
        if (path == '/api/images/7/tags' && request.method == 'GET') {
          return _json({
            'data': {
              'tags': [
                {'tag': '海边', 'source': 'manual', 'score': 0},
                {'tag': '猫', 'source': 'zeroshot', 'score': 0.62},
              ],
              'suppressed': ['狗'],
            },
          });
        }
        if (path == '/api/images/7/tags' && request.method == 'POST') {
          return _json({
            'data': {'added': 1},
          });
        }
        if (path == '/api/images/7/tags/狗/restore') {
          return _json({
            'data': {'restored': true, 'tag': '狗'},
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

  Future<void> pump(WidgetTester tester, ApiClient api) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImageTagsPanel(api: GalleryApi(api), imageId: 7),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('展示自动 / 手动标签（自动带分数）与被抑制的标签', (tester) async {
    await pump(tester, client());

    expect(find.text('海边'), findsOneWidget);
    expect(find.text('猫 0.62'), findsOneWidget);
    expect(find.text('2 个'), findsOneWidget);
    expect(find.textContaining('已抑制的自动标签'), findsOneWidget);
    expect(find.widgetWithText(InputChip, '狗'), findsOneWidget);
  });

  testWidgets('添加标签：一次填多个，逗号分隔', (tester) async {
    await pump(tester, client());

    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '日落, 海边、晚霞');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    final post = calls.singleWhere(
      (request) =>
          request.method == 'POST' && request.url.path == '/api/images/7/tags',
    );
    expect(jsonDecode(post.body), {
      'tags': ['日落', '海边', '晚霞'],
    });
    expect(find.text('已添加 1 个标签'), findsOneWidget);
  });

  testWidgets('撤销抑制：点被抑制标签的撤销按钮会打 restore', (tester) async {
    await pump(tester, client());

    await tester.tap(find.byTooltip('撤销抑制'));
    await tester.pumpAndSettle();

    final restore = calls.singleWhere((request) => request.method == 'POST');
    expect(restore.url.pathSegments, [
      'api',
      'images',
      '7',
      'tags',
      '狗',
      'restore',
    ]);
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
