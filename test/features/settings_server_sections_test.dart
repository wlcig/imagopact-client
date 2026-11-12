import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/discovery.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/settings/settings_page.dart';

/// 设置页拆成「入口列表 + 若干子页」之后的行为：
/// 1. 首页零请求（以前一进页面就并发拉四五个接口，滑动卡顿）；
/// 2. 进哪个子页才拉哪一块，且显示后端真实值；
/// 3. 运行参数 / 打标参数仍然是「只提交改过的字段」与「本地校验」。
class _FakeStore extends SettingsStore {
  _FakeStore([
    this._settings = const AppSettings(
      baseUrl: 'http://nas:8082',
      token: 'secret',
    ),
  ]);

  AppSettings _settings;

  @override
  AppSettings get settings => _settings;

  @override
  Future<void> save(AppSettings next) async => _settings = next;
}

void main() {
  late List<http.Request> calls;

  /// 后端候选集里是不是多了「赛博朋克」——模拟「标签页新建了一个标签」。
  late bool withNewCandidate;
  setUp(() => withNewCandidate = false);

  ApiClient client() {
    calls = [];
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        final path = request.url.path;
        if (path == '/api/health') {
          return _json({
            'data': {
              'status': 'ok',
              'version': '1.57',
              'uptime_s': 10006,
              'started_at': '2026-10-18T16:41:48.952426619+08:00',
              'checks': {
                'database': {'ok': true},
                'embedding': {
                  'loaded': false,
                  'backend': 'onnx',
                  'dim': 768,
                  'concurrency': 2,
                },
                'images': {'active': 57923},
                'processing': {'busy': false},
                'scan': {'running': false},
                'pipeline': {
                  'color': {'failed': 1},
                  'embedding': {'failed': 9},
                  'tag': {'failed': 0},
                },
              },
            },
          });
        }
        if (path == '/api/settings/app/schema') {
          return _json({
            'data': {
              'fields': [
                {
                  'key': 'model_concurrency',
                  'type': 'integer',
                  'default': 2,
                  'min': 1,
                  'max': 64,
                  'description': '推理并发度',
                },
                {
                  'key': 'thumb_cache_limit_bytes',
                  'type': 'integer',
                  'default': 5368709120,
                  'min': 0,
                  'max': 1099511627776,
                  'unit': 'bytes',
                  'description': '缩略图缓存上限',
                },
              ],
            },
          });
        }
        if (path == '/api/settings/app') {
          if (request.method == 'PUT') {
            return _json({
              'data': {'ok': true},
            });
          }
          return _json({
            'data': {
              'model_concurrency': 2,
              'thumb_cache_limit_bytes': 5368709120,
            },
          });
        }
        if (path == '/api/settings/tagging') {
          return _json({
            'data': {
              'prompt_template': '一张含有{label}的图片',
              'top_k': 5,
              'min_score': 0.1,
              'auto_tag_enabled': true,
              'updated_at': '2026-10-05T16:37:18.610163+08:00',
            },
          });
        }
        if (path == '/api/settings/tag-vocabulary/reembed') {
          return _json({
            'data': {'ok': true},
          });
        }
        if (path.startsWith('/api/settings/tag-vocabulary/') &&
            request.method == 'PATCH') {
          return _json({
            'data': {'ok': true},
          });
        }
        if (path == '/api/settings/tag-vocabulary') {
          return _json({
            'data': {
              'items': [
                {
                  'id': 1,
                  'tag': '兔女郎',
                  'enabled': true,
                  'prompt_template': '',
                  'embedding_text': '',
                  'embedding_prompt': '一张含有兔女郎的图片',
                  'embedded_at': '2026-10-05T16:56:16.360613+08:00',
                  'sort_order': 0,
                },
                {
                  'id': 2,
                  'tag': '黑丝',
                  'enabled': true,
                  'prompt_template': '',
                  'embedding_text': '黑色的丝袜',
                  'embedding_prompt': '一张含有黑色的丝袜的图片',
                  'embedded_at': '2026-10-05T16:56:16.360613+08:00',
                  'sort_order': 1,
                },
                if (withNewCandidate)
                  {
                    'id': 3,
                    'tag': '赛博朋克',
                    'enabled': true,
                    'prompt_template': '',
                    'embedding_text': '',
                    'embedding_prompt': '一张含有赛博朋克的图片',
                    'embedded_at': '2026-10-20T22:10:00.000000+08:00',
                    'sort_order': 2,
                  },
              ],
              'total': withNewCandidate ? 3 : 2,
            },
          });
        }
        if (path == '/api/settings/thumb-cache') {
          return _json({
            'data': {
              'used_bytes': 38655230,
              'limit_bytes': 5368709120,
              'entries': 1915,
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

  Future<void> pump(
    WidgetTester tester,
    ApiClient api, {
    AppSettings settings = const AppSettings(
      baseUrl: 'http://nas:8082',
      token: 'secret',
    ),
    bool firstRun = false,
  }) async {
    // 平板竖屏放得下整页，免得断言要滚动。
    tester.view.physicalSize = const Size(1200, 4200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 首启落点是发现页，它启动即自动探测：两条广播通道换成空结果，
    // 免得在桌面环境里真发多播包（mDNS 的 reusePort 在 Windows 上直接抛错）。
    DiscoveryService.debugMdnsOverride = (_) => const [];
    DiscoveryService.debugUdpOverride = (_) => const [];
    addTearDown(() {
      DiscoveryService.debugMdnsOverride = null;
      DiscoveryService.debugUdpOverride = null;
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(_FakeStore(settings)),
          apiClientProvider.overrideWithValue(api),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: SettingsPage(firstRun: firstRun),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 从设置首页进某个子页。
  Future<void> open(WidgetTester tester, String title) async {
    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
  }

  testWidgets('首启（还没填地址 / Token）不请求服务端设置', (tester) async {
    await pump(tester, client(), settings: const AppSettings(), firstRun: true);

    // 首启落点是「局域网发现 / 配对页」，不是设置首页：
    // 它只发免凭据的探测请求，不会去拉运行参数 / 服务状态。
    expect(calls, isEmpty);
    expect(find.text('运行参数'), findsNothing);
    expect(find.text('服务状态'), findsNothing);
    expect(find.text('发现服务'), findsOneWidget);
  });

  testWidgets('设置首页只有入口，零网络请求', (tester) async {
    await pump(tester, client());

    for (final title in const [
      '后端服务',
      '服务状态',
      '运行参数',
      '浏览与播放',
      '全局排除',
      '推荐因子',
      '打标与候选集',
      '离线缓存',
      '缩略图缓存',
      '设备信息',
    ]) {
      expect(find.text(title), findsOneWidget, reason: '入口缺少：$title');
    }
    expect(calls, isEmpty, reason: '首页不应该发任何请求');
  });

  testWidgets('服务状态子页：显示后端真实值', (tester) async {
    await pump(tester, client());
    await open(tester, '服务状态');

    expect(find.text('服务正常'), findsOneWidget);
    expect(find.textContaining('版本 1.57'), findsOneWidget);
    expect(find.text('57923 张'), findsOneWidget);
    expect(find.text('未加载（按需加载） · onnx · 768 维 · 并发 2'), findsOneWidget);
  });

  testWidgets('缩略图上限改成容量点选，只把改动过的运行参数 PUT 回去', (tester) async {
    await pump(tester, client());
    await open(tester, '运行参数');

    // 不再手打字节数：常用容量是 chip，点一下即 10 GB。
    expect(find.widgetWithText(TextField, '缩略图缓存上限'), findsNothing);
    final chip = find.widgetWithText(ChoiceChip, '10 GB');
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();

    final button = find.textContaining('保存运行参数');
    expect(button, findsOneWidget);
    expect(find.text('保存运行参数（1 项）'), findsOneWidget);

    await tester.tap(button);
    await tester.pumpAndSettle();

    final put = calls.singleWhere(
      (request) =>
          request.method == 'PUT' && request.url.path == '/api/settings/app',
    );
    expect(jsonDecode(put.body), {'thumb_cache_limit_bytes': 10737418240});
    expect(find.textContaining('运行参数已保存'), findsOneWidget);
  });

  testWidgets('运行参数标题显示中文，bytes 单位按 GB/TB 展示', (tester) async {
    await pump(tester, client());
    await open(tester, '运行参数');

    // 常用项标题是中文名，不再是英文 key。
    expect(find.text('推理并发度'), findsOneWidget);
    expect(find.text('model_concurrency'), findsNothing);

    // bytes 项（常用）：默认值与范围转成 GB/TB，单位中文。
    expect(find.text('缩略图缓存上限'), findsOneWidget);
    expect(find.textContaining('默认 5 GB · 范围 0 B~1 TB · 字节'), findsOneWidget);
  });

  testWidgets('打标与候选集：模板缺少占位符时拒绝保存（不请求后端）', (tester) async {
    await pump(tester, client());
    await open(tester, '打标与候选集');

    expect(find.widgetWithText(TextField, '一张含有{label}的图片'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, '一张含有{label}的图片'),
      '一张图片',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存打标参数'));
    await tester.pumpAndSettle();

    expect(find.text('提示模板必须包含 {label} 占位符'), findsOneWidget);
    expect(
      calls.where(
        (request) =>
            request.method == 'PUT' &&
            request.url.path == '/api/settings/tagging',
      ),
      isEmpty,
    );
  });

  testWidgets('打标与候选集同页：参数和词表各自加载，不牵动别的子页', (tester) async {
    await pump(tester, client());

    await open(tester, '打标与候选集');
    // 合并后同一页里既有参数也有词表。
    expect(find.widgetWithText(TextField, '一张含有{label}的图片'), findsOneWidget);
    expect(find.text('兔女郎'), findsOneWidget);
    // 两个候选都已生成向量。
    expect(find.textContaining('已生成向量'), findsNWidgets(2));
    expect(
      calls.any((r) => r.url.path == '/api/settings/tag-vocabulary'),
      isTrue,
    );
    expect(calls.any((r) => r.url.path == '/api/settings/tagging'), isTrue);
    // 只拉了打标这一块，没顺带把别的子页也拉一遍。
    expect(
      calls.any((r) => r.url.path == '/api/settings/thumb-cache'),
      isFalse,
    );

    await tester.pageBack();
    await tester.pumpAndSettle();

    await open(tester, '缩略图缓存');
    expect(find.text('1915 个'), findsOneWidget);
    expect(find.text('36.9 MB'), findsOneWidget);
    expect(find.text('5.0 GB'), findsOneWidget);
  });

  testWidgets('候选标签区分「展示名」与「编码文本」', (tester) async {
    await pump(tester, client());
    await open(tester, '打标与候选集');

    // 展示名照旧是图片上的标签名。
    expect(find.text('兔女郎'), findsOneWidget);
    expect(find.text('黑丝'), findsOneWidget);

    // 设了别名的：标题旁带徽章，副标题也写明实际编码文本。
    expect(find.text('编码：黑色的丝袜'), findsOneWidget);
    expect(find.text('编码文本：黑色的丝袜'), findsOneWidget);

    // 没设别名的：明确写出「与展示名相同」，避免用户以为没生效。
    expect(find.text('编码文本：与展示名相同'), findsOneWidget);
  });

  testWidgets('标签页新建标签后，候选集跟着出现（信号刷新）', (tester) async {
    await pump(tester, client());
    await open(tester, '打标与候选集');
    expect(find.text('兔女郎'), findsOneWidget);
    expect(find.text('赛博朋克'), findsNothing);

    // 标签页新建成功后 bump 一次，设置页应该静默追更。
    withNewCandidate = true;
    ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage, skipOffstage: false)),
    ).read(tagRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();

    expect(find.text('赛博朋克'), findsOneWidget);
    // 静默刷新：整块不该被打回 loading。
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('新建候选：弹窗里能直接填编码文本，POST 带上 embedding_text', (tester) async {
    await pump(tester, client());
    await open(tester, '打标与候选集');

    await tester.tap(find.text('新建候选标签'));
    await tester.pumpAndSettle();
    expect(find.text('新建标签候选'), findsOneWidget);
    // 提示模板预填当前全局模板（mock 里是「一张含有{label}的图片」），
    // 不改就等于「跟随全局」，不会写成一条自定义模板。
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '提示模板（可选）'))
          .controller!
          .text,
      '一张含有{label}的图片',
    );

    await tester.enterText(find.widgetWithText(TextField, '展示名'), '黑丝');
    await tester.enterText(find.widgetWithText(TextField, '编码文本（可选）'), '黑色的丝袜');
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();

    final post = calls.singleWhere(
      (request) =>
          request.method == 'POST' &&
          request.url.path == '/api/settings/tag-vocabulary',
    );
    expect(jsonDecode(post.body), {
      'tag': '黑丝',
      'prompt_template': '',
      'embedding_text': '黑色的丝袜',
    });
    expect(find.textContaining('编码按「黑色的丝袜」计算'), findsOneWidget);
  });

  testWidgets('编辑候选：只改编码文本时按 PATCH 提交 embedding_text', (tester) async {
    await pump(tester, client());
    await open(tester, '打标与候选集');

    await tester.tap(find.text('兔女郎'));
    await tester.pumpAndSettle();
    expect(find.text('编辑标签候选'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, '编码文本（可选）'),
      '毛茸茸的兔耳朵',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final patch = calls.singleWhere(
      (request) =>
          request.method == 'PATCH' &&
          request.url.path == '/api/settings/tag-vocabulary/1',
    );
    expect(jsonDecode(patch.body), {
      'tag': '兔女郎',
      'embedding_text': '毛茸茸的兔耳朵',
      'prompt_template': '',
    });
    // 向量重建与绑定重算由后端在 PATCH 里负责，客户端不再补调 reembed。
    expect(
      calls.where(
        (request) =>
            request.method == 'POST' &&
            request.url.path == '/api/settings/tag-vocabulary/reembed',
      ),
      isEmpty,
      reason: '客户端只保存，重算交给后端',
    );
    expect(find.textContaining('已保存「兔女郎」'), findsOneWidget);
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
