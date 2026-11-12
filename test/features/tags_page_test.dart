import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/tags/tags_page.dart';

/// 标签管理页：列表加载 + 重命名 / 合并 / 删除 + **新建标签**
/// （`POST /api/settings/tag-vocabulary`，后端顺带重打全库）。
///
/// 「标签建议」已经移到图片详情页，这里不再有那个入口。
void main() {
  late List<http.Request> calls;

  /// 后端是不是已经多了「赛博朋克」这个标签。
  /// 用来模拟「在设置页的候选集里加了一条」，本页应当跟着刷新。
  late bool withNewTag;
  setUp(() => withNewTag = false);

  ApiClient client({String? note}) {
    calls = [];
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        final path = request.url.path;
        if (path == '/api/tags') {
          return _json({
            'data': {
              'tags': [
                {
                  'tag': '兔女郎',
                  'count': 10138,
                  'sources': ['zeroshot'],
                },
                {
                  'tag': '海景',
                  'count': 42,
                  'sources': ['manual'],
                },
                if (withNewTag)
                  {
                    'tag': '赛博朋克',
                    'count': 3,
                    'sources': ['zeroshot'],
                  },
              ],
              'total': withNewTag ? 3 : 2,
            },
          });
        }
        // 中文标签会被 percent-encode，path 是编码后的形态。
        if (Uri.decodeComponent(path) == '/api/tags/海景/images') {
          // 70 张、每页 60：第一页满页、第二页只剩 10 张，用来验证页码翻页。
          final page =
              int.tryParse(request.url.queryParameters['page'] ?? '1') ?? 1;
          final all = [for (var i = 1; i <= 70; i++) i];
          return _json({
            'data': {
              'ids': all.skip((page - 1) * 60).take(60).toList(),
              'total': 70,
              'page': page,
              'page_size': 60,
              'total_pages': 2,
              'tag': '海景',
            },
          });
        }
        if (path == '/api/images/batch') {
          final ids = ((jsonDecode(request.body) as Map)['ids'] as List).map(
            (e) => (e as num).toInt(),
          );
          return _json({
            'data': {
              'items': [
                for (final id in ids)
                  {
                    'id': id,
                    'width': 1000,
                    'height': 800,
                    'orientation': 'landscape',
                  },
              ],
            },
          });
        }
        if (path == '/api/settings/tag-vocabulary' &&
            request.method == 'POST') {
          return _json({
            'data': {
              'id': 7,
              'tag': jsonDecode(request.body)['tag'],
              'tag_job': note == null ? 'applied' : 'scheduled',
              if (note == null) 'bound': 128,
              'note': note,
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

  Future<void> pump(WidgetTester tester, ApiClient api) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(theme: buildAppTheme(), home: const TagsPage()),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 弹窗里的输入框（页面背后的搜索框不算）。
  Finder dialogFields(WidgetTester tester) => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(TextField),
  );

  testWidgets('列出标签、张数与来源（自动 / 手动）', (tester) async {
    await pump(tester, client());

    expect(find.text('标签管理'), findsOneWidget);
    expect(find.text('兔女郎'), findsOneWidget);
    expect(find.text('共 10138 张'), findsOneWidget);
    expect(find.text('共 42 张'), findsOneWidget);
    expect(find.text('自动'), findsOneWidget);
    expect(find.text('手动'), findsOneWidget);
  });

  testWidgets('没有「标签建议」入口，换成「新建标签」', (tester) async {
    await pump(tester, client());

    expect(find.text('标签建议'), findsNothing);
    expect(find.text('新建标签'), findsOneWidget);
  });

  testWidgets('别处（候选集）新增标签后，本页收到信号静默刷新', (tester) async {
    await pump(tester, client());
    expect(find.text('共 2 个标签'), findsOneWidget);

    // 设置页的候选集加完标签会 bump 一次，这里模拟那一下。
    withNewTag = true;
    ProviderScope.containerOf(tester.element(find.byType(TagsPage)))
        .read(tagRevisionProvider.notifier)
        .bump();
    await tester.pumpAndSettle();

    expect(find.text('赛博朋克'), findsOneWidget);
    expect(find.text('共 3 个标签'), findsOneWidget);
    // 静默刷新：不该把列表打回整页 loading（旧标签一直在）。
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('新建标签：提交候选集，提示已按参数绑定', (tester) async {
    await pump(tester, client());

    await tester.tap(find.text('新建标签'));
    await tester.pumpAndSettle();

    await tester.enterText(dialogFields(tester).first, '赛博朋克');
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();

    final posted = calls.singleWhere(
      (request) =>
          request.method == 'POST' &&
          request.url.path == '/api/settings/tag-vocabulary',
    );
    expect(jsonDecode(posted.body), {
      'tag': '赛博朋克',
      'prompt_template': '',
      'embedding_text': '',
    });
    expect(find.textContaining('绑定到 128 张合格图片'), findsOneWidget);
  });

  testWidgets('新建标签：编码文本单独填时随请求提交', (tester) async {
    await pump(tester, client());

    await tester.tap(find.text('新建标签'));
    await tester.pumpAndSettle();

    await tester.enterText(dialogFields(tester).first, '黑丝');
    await tester.tap(find.text('编码文本 / 提示模板（可选）'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '编码文本'), '黑色的丝袜');
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();

    final posted = calls.singleWhere(
      (request) =>
          request.method == 'POST' &&
          request.url.path == '/api/settings/tag-vocabulary',
    );
    expect(jsonDecode(posted.body), {
      'tag': '黑丝',
      'prompt_template': '',
      'embedding_text': '黑色的丝袜',
    });
  });

  testWidgets('新建标签：自定义模板缺 {label} 时本地拦截，不发请求', (tester) async {
    await pump(tester, client());

    await tester.tap(find.text('新建标签'));
    await tester.pumpAndSettle();
    await tester.enterText(dialogFields(tester).first, '赛博朋克');
    await tester.tap(find.text('编码文本 / 提示模板（可选）'));
    await tester.pumpAndSettle();
    await tester.enterText(dialogFields(tester).last, '一张照片');
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();

    expect(find.text('自定义模板必须含 {label} 占位符'), findsOneWidget);
    expect(
      calls.where(
        (request) =>
            request.method == 'POST' &&
            request.url.path == '/api/settings/tag-vocabulary',
      ),
      isEmpty,
    );
  });

  testWidgets('新建标签：高级区能展开也能收起，模板预填默认值', (tester) async {
    await pump(tester, client());

    await tester.tap(find.text('新建标签'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('编码文本 / 提示模板（可选）'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '提示模板'), findsOneWidget);
    // 默认值是真填进去的，不是一个看不见的空：不点开输入框也能读出来。
    final prompt = tester.widget<TextField>(
      find.widgetWithText(TextField, '提示模板'),
    );
    expect(prompt.controller!.text, '一张含有{label}的图片');

    await tester.tap(find.text('收起编码文本 / 提示模板'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '提示模板'), findsNothing);
    expect(find.text('编码文本 / 提示模板（可选）'), findsOneWidget);
  });

  testWidgets('新建标签：模板没改就按「跟随全局」提交空串', (tester) async {
    await pump(tester, client());

    await tester.tap(find.text('新建标签'));
    await tester.pumpAndSettle();
    await tester.enterText(dialogFields(tester).first, '赛博朋克');
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();

    final posted = calls.singleWhere(
      (request) =>
          request.method == 'POST' &&
          request.url.path == '/api/settings/tag-vocabulary',
    );
    // 预填的是全局模板，没改动 → 送空串，之后改全局模板能跟着变。
    expect(jsonDecode(posted.body)['prompt_template'], '');
  });

  testWidgets('点标签进图片：页码分页，能看到全部 70 张（不是截断的 60）', (tester) async {
    await pump(tester, client());

    await tester.tap(find.text('海景'));
    await tester.pumpAndSettle();

    // 第一页：1–60 / 共 70。
    expect(find.text('1–60 / 共 70 张'), findsOneWidget);
    final first = calls.firstWhere(
      (request) =>
          Uri.decodeComponent(request.url.path) == '/api/tags/海景/images',
    );
    expect(first.url.queryParameters['limit'], '60');
    expect(first.url.queryParameters['page'], '1');
    expect(
      tester
          .widget<OutlinedButton>(
            find.ancestor(
              of: find.text('上一页'),
              matching: find.byType(OutlinedButton),
            ),
          )
          .onPressed,
      isNull,
    );

    // 下一页：page=2，只剩 10 张，下一页按钮置灰。
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();

    final second = calls.lastWhere(
      (request) =>
          Uri.decodeComponent(request.url.path) == '/api/tags/海景/images',
    );
    expect(second.url.queryParameters['page'], '2');
    expect(find.text('61–70 / 共 70 张'), findsOneWidget);
    // 第二页第一张（#61）已经在网格里，说明页码真的翻过去了。
    expect(find.textContaining('#61'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.ancestor(
              of: find.text('下一页'),
              matching: find.byType(FilledButton),
            ),
          )
          .onPressed,
      isNull,
    );

    // 回上一页：页码归 1，且不会把 70 张当成「只有 60 张」。
    await tester.tap(find.text('上一页'));
    await tester.pumpAndSettle();
    expect(find.text('1–60 / 共 70 张'), findsOneWidget);
  });

  testWidgets('点页码胶囊跳到第 2 页（page 参数直达）', (tester) async {
    await pump(tester, client());

    await tester.tap(find.text('海景'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 页 / 共 2 页 · 还剩 1 页'), findsOneWidget);

    await tester.tap(find.textContaining('第 1 页 / 共 2 页'));
    await tester.pumpAndSettle();
    expect(find.text('跳转到指定页'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '2');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();

    // 跳页 = page 2：第 61 张进网格，胶囊变成最后一页。
    expect(find.text('第 2 页 / 共 2 页 · 最后一页'), findsOneWidget);
    expect(find.textContaining('#61'), findsOneWidget);
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
