import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/search/folder_images_page.dart';
import 'package:imagopact/features/search/search_page.dart';
import 'package:imagopact/widgets/grid_thumb.dart';
import 'package:imagopact/widgets/signed_media_image.dart';

/// 搜索页：**同一个输入框** + 四张方式卡（语义 / 混合 / 路径 / 图搜图）。
/// 路径搜索按页码分页（v1.74.3），其余方式按游标栈翻页。
/// 卡片只负责选中（默认语义），点「搜索」才发请求；
/// 结果按页加载（游标栈，上一页 / 下一页），不是滚动自动加载。
void main() {
  late List<http.Request> calls;

  /// 挂起开关：非空时 `/api/search/semantic` 会卡在这里，用来模拟「搜索中」。
  ApiClient client({
    bool degraded = false,
    Completer<void>? semanticGate,
    Completer<void>? pageGate,
    bool pathEmpty = false,
  }) {
    calls = [];
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        final path = request.url.path;
        switch (path) {
          case '/api/search/path':
            // v1.74.3：路径搜索按页码翻页（page 参数），不再依赖 cursor。
            final page =
                int.tryParse(request.url.queryParameters['page'] ?? '1') ?? 1;
            if (page > 1 && pageGate != null) await pageGate.future;
            final mode = request.url.queryParameters['mode'] ?? 'images';
            // v1.68：mode=folders 回目录层级 + 张数 + 封面 id；mode=images 仍是 ids。
            if (mode == 'folders') {
              if (pathEmpty) {
                return _json({
                  'data': {
                    'folders': const <Object?>[],
                    'cursor': null,
                    'total': 0,
                    'page': page,
                    'page_size': 50,
                    'total_pages': 1,
                  },
                });
              }
              return _json({
                'data': {
                  'folders': page == 1
                      ? [
                          {
                            'path': '/photos/夏夏子/大山',
                            'image_count': 12,
                            'cover_image_id': 501,
                          },
                          {
                            'path': '/photos/夏夏子/大山/花絮',
                            'image_count': 3,
                            'cover_image_id': 0,
                          },
                        ]
                      : [
                          {
                            'path': '/photos/夏夏子/大山2',
                            'image_count': 7,
                            'cover_image_id': 502,
                          },
                        ],
                  'cursor': page == 1 ? 'f1' : null,
                  'total': 3,
                  'page': page,
                  'page_size': 50,
                  'total_pages': 2,
                },
              });
            }
            return _json({
              'data': {
                'ids': pathEmpty
                    ? const <int>[]
                    : (page == 1 ? [11, 12] : [13]),
                'cursor': pathEmpty ? null : (page == 1 ? 'p1' : null),
                'total': pathEmpty ? 0 : 3,
                'page': page,
                'page_size': 48,
                'total_pages': pathEmpty ? 1 : 2,
              },
            });
          case '/api/search/folder':
            // v1.74.18：目录下钻，回该目录下的图片 id（默认含子目录）。
            return _json({
              'data': {
                'ids': [501, 502],
                'cursor': null,
                'total': 2,
                'path': request.url.queryParameters['path'] ?? '',
                'recursive':
                    request.url.queryParameters['recursive'] != 'false',
                'page': 1,
                'page_size': 60,
                'total_pages': 1,
              },
            });
          case '/api/search/semantic':
            if (semanticGate != null) await semanticGate.future;
            return _json({
              'data': {
                'ids': [21],
                'cursor': null,
                'total': 1,
              },
            });
          case '/api/search/hybrid':
            return _json({
              'data': {
                'ids': [31, 32],
                'cursor': null,
                'total': 2,
                'degraded': degraded,
              },
            });
          case '/api/search/image':
            if (request.method == 'POST') {
              // 图搜图：库内 id 走 JSON，上传文件走 multipart，都打这个接口。
              return _json({
                'data': {
                  'ids': request.body.contains('"image_id"') ? [41] : [42],
                  'cursor': null,
                  'total': 1,
                },
              });
            }
            return _json({
              'data': {
                'ids': [41],
                'cursor': null,
                'total': 1,
              },
            });
          case '/api/images/batch':
            final ids = ((jsonDecode(request.body) as Map)['ids'] as List)
                .map((e) => (e as num).toInt())
                .toList();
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
                      'file_size': 1024,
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

  Future<void> pump(WidgetTester tester, ApiClient api) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(theme: buildAppTheme(), home: const SearchPage()),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 输入关键词 → 选方式 → 点「搜索」。
  Future<void> search(WidgetTester tester, String query, String mode) async {
    await tester.enterText(find.byType(TextField).first, query);
    await tester.pump();
    await tester.tap(find.text(mode));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();
  }

  /// 搜完页面会自动滚到结果区，要再点顶部的搜索卡片就得先回顶。
  Future<void> scrollToTop(WidgetTester tester) async {
    final scrollable = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
  }

  testWidgets('点击输入框外部收起键盘（失焦），点方式卡片同样生效', (tester) async {
    await pump(tester, client());

    EditableText field() =>
        tester.widget<EditableText>(find.byType(EditableText).first);

    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();
    expect(field().focusNode.hasFocus, isTrue, reason: '点输入框后应获得焦点');

    // 点「搜索方式」标题（普通文本，不可点击的空白区）→ 失焦。
    await tester.tap(find.text('搜索方式'));
    await tester.pumpAndSettle();
    expect(field().focusNode.hasFocus, isFalse, reason: '点外部后应收起键盘');

    // 再点输入框获得焦点，然后点方式卡片 → 同样失焦。
    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();
    expect(field().focusNode.hasFocus, isTrue);
    await tester.tap(find.text('路径'));
    await tester.pumpAndSettle();
    expect(field().focusNode.hasFocus, isFalse, reason: '点卡片也应收起键盘');
  });

  testWidgets('默认选中语义：不点卡片直接搜索就按语义查', (tester) async {
    await pump(tester, client());

    await tester.enterText(find.byType(TextField).first, '雪地里的狗');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();

    expect(
      calls.where((request) => request.url.path == '/api/search/semantic'),
      hasLength(1),
    );
    expect(find.text('语义搜索'), findsOneWidget);
  });

  testWidgets('点空态建议词：跟着已选方式走，不能绕回语义搜索', (tester) async {
    // 竖着放得下建议词，免得还要滚动。
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await pump(tester, client());

    await tester.tap(find.text('路径'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ActionChip, '海边'));
    await tester.pumpAndSettle();

    expect(
      calls.any((request) => request.url.path == '/api/search/semantic'),
      isFalse,
      reason: '建议词只是填了关键词，方式要听用户的',
    );
    final call = calls.singleWhere(
      (request) => request.url.path == '/api/search/path',
    );
    expect(call.url.queryParameters['q'], '海边');
    expect(call.url.queryParameters['mode'], 'images');
    expect(find.text('路径搜索'), findsOneWidget);
  });

  testWidgets('图搜图模式不显示文本建议词（那个要的是基准图）', (tester) async {
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await pump(tester, client());
    expect(find.widgetWithText(ActionChip, '海边'), findsOneWidget);

    await tester.tap(find.text('图搜图'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ActionChip, '海边'), findsNothing);
  });

  testWidgets('点卡片只切换高亮，不立刻发请求；点搜索才执行', (tester) async {
    await pump(tester, client());

    await tester.enterText(find.byType(TextField).first, 'IMG_2043');
    await tester.pump();

    await tester.tap(find.text('路径'));
    await tester.pumpAndSettle();

    // 只选中，没有请求。
    expect(calls, isEmpty);
    expect(find.textContaining('用来判断图集下过没有'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();

    expect(
      calls.singleWhere((request) => request.url.path == '/api/search/path'),
      isNotNull,
    );
  });

  testWidgets('搜索后切方式再搜：卡片显示旧结果的方式，且提示已切换', (tester) async {
    await pump(tester, client());

    await search(tester, 'IMG_2043', '路径');
    expect(find.text('路径搜索'), findsOneWidget);

    await scrollToTop(tester);
    await tester.tap(find.text('混合'));
    await tester.pumpAndSettle();
    expect(find.textContaining('点搜索重新查'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();
    expect(find.text('混合搜索'), findsOneWidget);
    expect(find.textContaining('点搜索重新查'), findsNothing);
  });

  testWidgets('路径搜索默认按图片：请求 mode=images，结果铺图片网格', (tester) async {
    await pump(tester, client());

    expect(find.text('选好方式后开始搜索'), findsOneWidget);

    await search(tester, 'IMG_2043', '路径');

    final call = calls.singleWhere(
      (request) => request.url.path == '/api/search/path',
    );
    expect(call.method, 'GET');
    expect(call.url.queryParameters['q'], 'IMG_2043');
    // 默认视图是「按图片」= 后端 mode=images，不能带 folders。
    expect(call.url.queryParameters['mode'], 'images');
    expect(
      calls.any((request) => request.url.path == '/api/images/batch'),
      isTrue,
    );
    // 后端 total 已修复，文案带总数；本页 2 / 共 3。
    expect(find.text('共 3 张 · 本页 2 张'), findsOneWidget);
    expect(find.textContaining('#11'), findsOneWidget);
  });

  testWidgets('切到「按文件夹」按 mode=folders 重新查，目录带封面与张数', (tester) async {
    await pump(tester, client());
    await search(tester, '夏夏子 大山', '路径');
    expect(find.textContaining('#11'), findsOneWidget);

    await tester.tap(find.text('按文件夹'));
    await tester.pumpAndSettle();

    final last = calls.lastWhere(
      (request) => request.url.path == '/api/search/path',
    );
    expect(last.url.queryParameters['mode'], 'folders');
    expect(last.url.queryParameters['q'], '夏夏子 大山');

    expect(find.text('共 3 个文件夹 · 本页 2 个'), findsOneWidget);
    // 文件夹模式同样要有分页条：原来判据只看 _items（文件夹模式下恒空），
    // 命中超过 50 个目录时用户永远翻不到第 2 页。
    expect(find.text('本页 2 个文件夹 · 共 3 个'), findsOneWidget);
    expect(find.text('大山'), findsOneWidget);
    expect(find.text('/photos/夏夏子/大山'), findsOneWidget);
    expect(find.text('12 张'), findsOneWidget);

    // v1.68 的 cover_image_id：有封面就取缩略图，没有（老后端 / 0）就退图标。
    // v1.72 起封面走 IdThumb → SignedMediaImage（缓存键与签名无关），
    // URL 在 ref.uri；解析链是 ResizeImage(SignedMediaImage)。
    final covers = tester
        .widgetList<Image>(find.byType(Image))
        .map((image) => image.image)
        .whereType<ResizeImage>()
        .map((image) => image.imageProvider)
        .whereType<SignedMediaImage>()
        .map((image) => image.ref.uri.toString())
        .toList();
    expect(
      covers.any((url) => url.contains('/api/images/501/thumb')),
      isTrue,
      reason: '目录 501 有封面，应请求它的缩略图',
    );
    expect(
      covers.any((url) => url.contains('/api/images/0/thumb')),
      isFalse,
      reason: 'cover_image_id=0 不能去请求 /api/images/0/thumb',
    );

    // 文件夹视图现在也有分页条（占掉底部一条高度），第二张卡片落到
    // 懒加载列表的可视区外，滚一下再断言。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
    await tester.pumpAndSettle();
    expect(find.text('3 张'), findsOneWidget);
    expect(find.textContaining('#11'), findsNothing);
  });

  testWidgets('路径搜索零命中时视图切换仍在（不再随结果卡消失）', (tester) async {
    await pump(tester, client(pathEmpty: true));
    await search(tester, '不存在的目录', '路径');

    expect(find.text('没有找到匹配的图片'), findsOneWidget);
    // 方式区里的切换按钮必须还在：原来它只随结果卡渲染，零命中就整块没了。
    expect(find.text('按文件夹'), findsOneWidget);
    expect(find.text('按图片'), findsOneWidget);

    await scrollToTop(tester);
    await tester.tap(find.text('按文件夹'));
    await tester.pumpAndSettle();

    final last = calls.lastWhere(
      (request) => request.url.path == '/api/search/path',
    );
    expect(last.url.queryParameters['mode'], 'folders');
    expect(find.text('没有找到对应的文件夹'), findsOneWidget);
    // 空态里也留了「改看图片」的出路。
    expect(find.widgetWithText(FilledButton, '改看图片'), findsOneWidget);
  });

  testWidgets('文件夹卡片三段命中区：封面进目录 / 中间复制目录名 / 右侧复制完整路径', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pump(tester, client());
    await search(tester, '夏夏子 大山', '路径');
    await tester.tap(find.text('按文件夹'));
    await tester.pumpAndSettle();

    // 中：整块文字区 → 复制目录名（不是路径，也不是整卡复制）。
    await tester.tap(find.text('/photos/夏夏子/大山'));
    await tester.pump();
    expect(copied, ['大山']);
    expect(find.text('已复制目录名：大山'), findsOneWidget);

    // 右：复制按钮 → 完整路径。
    await tester.tap(find.byTooltip('复制完整路径').first);
    await tester.pump();
    expect(copied.last, '/photos/夏夏子/大山');

    // 左：封面 → 打开该目录的图片网格（v1.74.18 `/api/search/folder`），
    // 不碰剪贴板。以前这里进的是封面单图详情，无法浏览整个目录。
    await tester.tap(find.byType(GridThumb).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byType(FolderImagesPage), findsOneWidget);
    final folderCall = calls.singleWhere(
      (request) => request.url.path == '/api/search/folder',
    );
    expect(folderCall.url.queryParameters['path'], '/photos/夏夏子/大山');
    expect(copied.length, 2, reason: '点封面不该顺手复制任何东西');
  });

  testWidgets('语义按钮：POST 查询体的字段名是 query', (tester) async {
    await pump(tester, client());

    await search(tester, '雪地里的狗', '语义');

    final call = calls.singleWhere(
      (request) => request.url.path == '/api/search/semantic',
    );
    expect(call.method, 'POST');
    expect(jsonDecode(call.body), {'query': '雪地里的狗', 'limit': 48});
    expect(find.textContaining('#21'), findsOneWidget);
  });

  testWidgets('混合按钮：degraded 时给出降级提示', (tester) async {
    await pump(tester, client(degraded: true));

    await search(tester, '海滩 日落', '混合');

    expect(find.text('向量覆盖率不足，本次已退化为路径搜索'), findsOneWidget);
    expect(find.textContaining('#31'), findsOneWidget);
  });

  testWidgets('图搜图按钮：输入库内 id 直接以该图为基准', (tester) async {
    await pump(tester, client());

    await tester.enterText(find.byType(TextField).first, '57923');
    await tester.tap(find.text('图搜图'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();

    final call = calls.singleWhere(
      (request) => request.url.path == '/api/search/image',
    );
    expect(call.method, 'POST');
    expect(jsonDecode(call.body)['image_id'], 57923);
    expect(find.textContaining('#41'), findsOneWidget);
  });

  testWidgets('换方式再搜索：新方式的结果覆盖旧结果', (tester) async {
    await pump(tester, client());

    await search(tester, 'IMG_2043', '路径');
    expect(find.textContaining('#11'), findsOneWidget);

    await scrollToTop(tester);
    await tester.tap(find.text('语义'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();

    // 同一个输入框里的关键词照用，只是换了搜索方式。
    final semantic = calls.lastWhere(
      (request) => request.url.path == '/api/search/semantic',
    );
    expect(jsonDecode(semantic.body)['query'], 'IMG_2043');
    expect(find.textContaining('#21'), findsOneWidget);
    expect(find.textContaining('#11'), findsNothing);
  });

  testWidgets('分页：下一页按页码翻，上一页回到第一页', (tester) async {
    await pump(tester, client());

    await search(tester, 'IMG_2043', '路径');
    // 默认就是「按图片」视图，直接能看到 id 卡片与页内张数。
    expect(find.textContaining('第 1 页'), findsOneWidget);
    expect(find.textContaining('#11'), findsOneWidget);

    // 下一页：page=2，不带 cursor。
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();

    final second = calls.lastWhere(
      (request) => request.url.path == '/api/search/path',
    );
    expect(second.url.queryParameters['page'], '2');
    expect(second.url.queryParameters.containsKey('cursor'), isFalse);
    expect(find.textContaining('#13'), findsOneWidget);
    expect(find.textContaining('#11'), findsNothing);
    expect(find.textContaining('第 2 页'), findsOneWidget);

    // 已经是最后一页：再点「下一页」不会再发请求。
    final before = calls
        .where((request) => request.url.path == '/api/search/path')
        .length;
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(
      calls.where((request) => request.url.path == '/api/search/path').length,
      before,
    );

    // 上一页：页码回 1。
    await tester.tap(find.text('上一页'));
    await tester.pumpAndSettle();

    expect(find.textContaining('#11'), findsOneWidget);
    expect(find.textContaining('第 1 页'), findsOneWidget);
  });

  testWidgets('页码胶囊跳页：page 参数直达目标页', (tester) async {
    await pump(tester, client());

    await search(tester, 'IMG_2043', '路径');
    expect(find.textContaining('第 1 页 / 共 2 页'), findsOneWidget);

    await tester.tap(find.textContaining('第 1 页 / 共 2 页'));
    await tester.pumpAndSettle();
    expect(find.text('跳转到指定页'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '2');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();

    final jumped = calls.lastWhere(
      (request) => request.url.path == '/api/search/path',
    );
    expect(jumped.url.queryParameters['page'], '2');
    expect(find.textContaining('#13'), findsOneWidget);
    expect(find.textContaining('第 2 页'), findsOneWidget);
  });

  testWidgets('搜索出结果后自动滚到结果区（手机首屏放不下时）', (tester) async {
    // 手机竖屏：搜索卡片 + 四张方式卡 + 说明就把首屏占满了，结果区在屏幕外。
    tester.view.physicalSize = const Size(420, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await pump(tester, client());

    final scrollable = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    expect(tester.state<ScrollableState>(scrollable).position.pixels, 0);

    await search(tester, 'IMG_2043', '路径');

    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      greaterThan(0),
      reason: '结果区在首屏外，搜完要自动滚过去，否则用户以为没搜到',
    );
    expect(find.text('路径搜索'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('路径搜索')).dy,
      lessThan(760),
      reason: '结果头要落在视口里',
    );
  });

  testWidgets('结果区本来露出一半也照样滚到顶（不再看「露没露出来」）', (tester) async {
    // 800×600：结果头其实已经在首屏底部露出一点了。以前按
    // 「distance > viewport - 120」判断，这种半露状态不会滚，
    // 于是用户完全猜不到下一次搜索会不会跳一下。现在每次搜完都归位。
    await pump(tester, client());

    final scrollable = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    expect(tester.state<ScrollableState>(scrollable).position.pixels, 0);

    await search(tester, 'IMG_2043', '路径');

    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.pixels, greaterThan(0), reason: '搜索完成就自动把结果区滚到眼前，不做半露判断');
    // 这屏的内容不够把结果头顶到顶上，那就一路滚到底：
    // 能滚多少滚多少，而不是「看着差不多就不动」。
    expect(position.pixels, position.maxScrollExtent);
  });

  testWidgets('内容比一屏还短时不动：没有可滚的地方', (tester) async {
    tester.view.physicalSize = const Size(1100, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await pump(tester, client());

    final scrollable = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;

    await search(tester, 'IMG_2043', '路径');

    expect(find.text('路径搜索'), findsOneWidget);
    // 整页都装得下 → maxScrollExtent 为 0，滚是滚不动的。
    expect(
      tester.state<ScrollableState>(scrollable).position.maxScrollExtent,
      0,
    );
    expect(tester.state<ScrollableState>(scrollable).position.pixels, 0);
  });

  testWidgets('搜索中按钮变取消：取消后迟到的响应不落地', (tester) async {
    // 竖着放得下状态卡 + 结果网格，免得断言结果时还要滚动。
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final gate = Completer<void>();
    await pump(tester, client(semanticGate: gate));

    await tester.enterText(find.byType(TextField).first, '雪地里的狗');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pump();

    // 搜索中：主按钮换成「取消」，状态卡里也有一个。
    expect(find.widgetWithText(FilledButton, '搜索'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '取消'), findsNWidgets(2));
    expect(find.textContaining('正在搜索'), findsOneWidget);
    expect(find.textContaining('可点右侧取消'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '取消').first);
    await tester.pump();

    expect(find.text('已取消搜索'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '搜索'), findsOneWidget);

    // 响应迟到：结果丢弃，仍然是「已取消」，不能变成空结果的错误态。
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('已取消搜索'), findsOneWidget);
    expect(find.textContaining('#21'), findsNothing);
    expect(find.text('没有找到匹配的图片'), findsNothing);

    // 取消后可以重搜，结果正常落地（代际已更新）。
    await tester.tap(find.text('重新搜索'));
    await tester.pumpAndSettle();
    expect(find.textContaining('#21'), findsOneWidget);
  });

  testWidgets('翻页途中取消：保留上一页结果与页码', (tester) async {
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final gate = Completer<void>();
    await pump(tester, client(pageGate: gate));

    await search(tester, 'IMG_2043', '路径');
    expect(find.textContaining('#11'), findsOneWidget);
    expect(find.textContaining('第 1 页'), findsOneWidget);

    await tester.tap(find.text('下一页'));
    await tester.pump();

    // 有结果时不出加载卡，只能靠主按钮取消。
    expect(find.widgetWithText(OutlinedButton, '取消'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, '取消'));
    await tester.pump();

    expect(find.textContaining('仍显示上一次的结果'), findsOneWidget);
    expect(find.textContaining('#11'), findsOneWidget);
    expect(find.textContaining('第 1 页'), findsOneWidget);

    // 迟到的第 2 页响应不落地，页码不会跳。
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('#13'), findsNothing);
    expect(find.textContaining('第 1 页'), findsOneWidget);

    // 再点下一页：页码没有被提前蚕食，仍然能正常翻。
    // 先等取消提示的 SnackBar 退场，否则它盖住底部分页条点不到。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(find.textContaining('#13'), findsOneWidget);
    expect(find.textContaining('第 2 页'), findsOneWidget);
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
