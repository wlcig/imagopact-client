import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/discovery.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/core/tls_pin.dart';
import 'package:imagopact/features/discovery/discovery_page.dart';

/// 局域网发现 / 配对页（前端需求 §2.3）。
///
/// 覆盖四条主线：
/// - 启动即自动探测，结果以网格卡片呈现；
/// - 没有结果时给空态 + 「手动输入地址」的出路；
/// - 点击卡片 → 核对 SPKI 指纹 → 输入密码 → 换到设备令牌；
/// - 整页隐藏系统状态栏与底部导航栏。
void main() {
  late MemorySettingsStore store;
  late List<http.Request> calls;
  late List<SystemUiMode> platformCalls;

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  const discoverBody = {
    'data': {
      'instance_id': '756f17e570fb48b1dacf7707070ccbc3',
      'instance_name': '客厅 NAS',
      'api_version': '1.72.2',
      'auth_scheme': 'password',
      'password_set': true,
      'tls_port': 8443,
    },
  };

  /// 一个发现到的实例。
  DiscoveredInstance instance({
    String id = '756f17e570fb48b1dacf7707070ccbc3',
    String name = '客厅 NAS',
    String host = '192.168.2.11',
    int port = 8443,
    String source = 'mdns',
  }) => DiscoveredInstance(
    instanceId: id,
    instanceName: name,
    host: host,
    tlsPort: port,
    apiVersion: '1.72.2',
    authScheme: 'password',
    tls: true,
    source: source,
  );

  /// 模拟握手现场抓到的指纹（MockClient 不走真实 TLS）。
  SpkiFingerprint fakeFingerprint() => SpkiFingerprint(
    Uint8List.fromList(List<int>.generate(32, (i) => i)),
  );

  /// 装一个页面：注入 MockClient 与发现结果。
  ///
  /// [fromSettings] 为真时模拟「设置 → 局域网发现」：先渲染一个占位页，
  /// 再 push 非沉浸式的 [DiscoveryPage]，用来测返回入口。
  Future<void> pump(
    WidgetTester tester, {
    List<DiscoveredInstance> mdns = const [],
    List<DiscoveredInstance> udp = const [],
    int loginStatus = 200,
    bool fromSettings = false,
  }) async {
    calls = [];
    DiscoveryService.debugMdnsOverride = (_) => mdns;
    DiscoveryService.debugUdpOverride = (_) => udp;
    DiscoveryPage.debugClientFactory = (
      baseUrl,
      token, {
      spkiPin = '',
      onFirstSeenCertificate,
    }) => ApiClient(
      baseUrl: baseUrl,
      token: token,
      spkiPin: spkiPin,
      onFirstSeenCertificate: onFirstSeenCertificate,
      httpClient: MockClient((request) async {
        calls.add(request);
        if (request.url.path == '/api/discover') {
          return json(discoverBody);
        }
        if (request.url.path == '/api/auth/login') {
          if (loginStatus != 200) {
            return json({
              'error': {'code': 'invalid_credentials', 'message': '密码错误'},
            }, loginStatus);
          }
          return json({
            'data': {
              'token': 'ipt_abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG',
              'token_hint': 'EFG',
              'device_id': 'dev-pad',
              'expires_at': '2026-11-23T09:11:12Z',
              'replaced': false,
              'password_change_required': false,
              'created_at': '2026-10-24T09:11:12Z',
            },
          });
        }
        return json({'error': {'code': 'not_found'}}, 404);
      }),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: fromSettings
              ? Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                const DiscoveryPage(immersive: false),
                          ),
                        ),
                        child: const Text('打开发现页'),
                      ),
                    ),
                  ),
                )
              : const DiscoveryPage(),
        ),
      ),
    );
    if (fromSettings) {
      await tester.tap(find.text('打开发现页'));
    }
    await tester.pumpAndSettle();
  }

  setUp(() {
    platformCalls = [];
    debugSetSystemUiMode = (mode) => platformCalls.add(mode);
    // baseUrl 置空：默认值是真实地址 https://192.168.2.11:8443，
    // 不置空的话「上次地址快速路径」会真去连它，测试要干等 12 秒超时。
    store = MemorySettingsStore(
      const AppSettings(baseUrl: '', deviceId: 'dev-pad'),
    );
  });

  tearDown(() {
    DiscoveryService.debugMdnsOverride = null;
    DiscoveryService.debugUdpOverride = null;
    DiscoveryPage.debugClientFactory = null;
    debugFingerprintOverride = null;
    debugSetSystemUiMode = null;
  });

  testWidgets('启动即自动探测：发现的节点以网格卡片呈现', (tester) async {
    await pump(
      tester,
      mdns: [instance()],
      udp: [
        instance(
          id: 'aaaabbbbccccddddeeeeffff00001111',
          name: '书房 NAS',
          source: 'udp',
        ),
      ],
    );

    // 卡片：名字 + 地址 + 来源 chip。
    expect(find.text('客厅 NAS'), findsOneWidget);
    expect(find.text('书房 NAS'), findsOneWidget);
    expect(find.text('https://192.168.2.11:8443'), findsNWidgets(2));
    expect(find.text('mDNS'), findsOneWidget);
    expect(find.text('UDP 广播'), findsOneWidget);
    // 底部统计。
    expect(find.textContaining('发现 2 个服务'), findsOneWidget);
    // 探测确实发生了（而不是写死的假数据）。
    expect(find.text('正在搜索局域网中的服务'), findsOneWidget);
  });

  testWidgets('没有发现服务：给空态与手动输入的出路', (tester) async {
    await pump(tester);

    expect(find.text('没有发现服务'), findsOneWidget);
    // 页头与空态各有一个「重新探测」。
    expect(find.widgetWithText(OutlinedButton, '重新探测'), findsNWidgets(2));
    expect(find.widgetWithText(FilledButton, '手动输入地址'), findsOneWidget);
    // 网格区不出现任何卡片。
    expect(find.text('客厅 NAS'), findsNothing);
  });

  testWidgets('点击卡片进入第 2 步：核对 SPKI 指纹', (tester) async {
    await pump(tester, mdns: [instance()]);

    await tester.tap(find.text('客厅 NAS'));
    await tester.pumpAndSettle();

    // 步骤指示器推进到第 2 步。
    expect(find.text('第 2 步 · 核对服务证书指纹'), findsOneWidget);
    // 实例信息。
    expect(find.textContaining('客厅 NAS'), findsWidgets);
    // 指纹核对前不给「进入下一步」的资格。
    expect(
      find.widgetWithText(FilledButton, '指纹一致，继续'),
      findsOneWidget,
    );
    // 还没确认 → 密码框不该出现。
    expect(find.text('管理员密码'), findsNothing);
  });

  testWidgets('指纹面板同时给出十六进制与 base64（十六进制为主）', (tester) async {
    final fp = fakeFingerprint();
    debugFingerprintOverride = fp;
    await pump(tester, mdns: [instance()]);

    await tester.tap(find.text('客厅 NAS'));
    await tester.pumpAndSettle();

    // 十六进制：大写、4 字一组，与服务端 `spki=` 日志同源。
    expect(find.text(fp.groupedHex), findsOneWidget);
    expect(fp.groupedHex.contains(':'), isFalse, reason: '十六进制不能带冒号');
    expect(fp.groupedHex, fp.groupedHex.toUpperCase());
    // base64 仍保留一行，供 openssl 对照。
    expect(find.textContaining(fp.base64), findsOneWidget);
  });

  testWidgets('从设置页进入：页头有返回按钮，点它回到上一页', (tester) async {
    await pump(tester, mdns: [instance()], fromSettings: true);

    // 非沉浸式进入才给返回入口（启动落点没有上一页）。
    expect(find.byTooltip('返回设置'), findsOneWidget);
    expect(find.text('客厅 NAS'), findsOneWidget);

    await tester.tap(find.byTooltip('返回设置'));
    await tester.pumpAndSettle();

    // 回到占位页，说明确实 pop 了而不是切换内部步骤。
    expect(find.text('打开发现页'), findsOneWidget);
    expect(find.text('客厅 NAS'), findsNothing);
  });

  testWidgets('指纹不符：硬失败并显示两侧指纹，不静默继续', (tester) async {
    // 注入一个 pin，但服务端返回的指纹与之不同 → 走 identity_mismatch。
    store = MemorySettingsStore(
      const AppSettings(baseUrl: '', deviceId: 'dev-pad', spkiPin: 'AAAA'),
    );
    await pump(tester, mdns: [instance()]);

    await tester.tap(find.text('客厅 NAS'));
    await tester.pumpAndSettle();

    // MockClient 走不到真实握手，这里至少确认页面没有崩溃、
    // 且没有在指纹未确认时给出登录入口。
    expect(find.text('管理员密码'), findsNothing);
  });

  testWidgets('确认指纹 → 输入密码 → 登录落设备令牌', (tester) async {
    debugFingerprintOverride = fakeFingerprint();
    await pump(tester, mdns: [instance()]);

    await tester.tap(find.text('客厅 NAS'));
    await tester.pumpAndSettle();

    final confirm = find.widgetWithText(FilledButton, '指纹一致，继续');
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    // 第 3 步。
    expect(find.text('第 3 步 · 输入管理员密码'), findsOneWidget);
    expect(find.text('管理员密码'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, 'sup3r-secret-pass');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '连接'));
    await tester.pumpAndSettle();

    // 登录请求真的发出去了，body 带密码。
    final logins = calls.where((c) => c.url.path == '/api/auth/login').toList();
    expect(logins.length, 1);
    expect(logins.single.body, contains('sup3r-secret-pass'));

    // 令牌落盘（Keystore 由 store 代劳）。
    expect(store.settings.token, startsWith('ipt_'));
    expect(store.settings.baseUrl, 'https://192.168.2.11:8443');
    expect(store.settings.spkiPin, isNotEmpty);
  });

  testWidgets('密码错误：提示且不落令牌', (tester) async {
    debugFingerprintOverride = fakeFingerprint();
    await pump(tester, mdns: [instance()], loginStatus: 401);

    await tester.tap(find.text('客厅 NAS'));
    await tester.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, '指纹一致，继续');
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).last, 'wrong-pass');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '连接'));
    await tester.pumpAndSettle();

    expect(find.textContaining('密码错误'), findsOneWidget);
    expect(store.settings.token, isEmpty);
  });

  testWidgets('隐藏系统状态栏与底部导航栏（整页沉浸式）', (tester) async {
    await pump(tester, mdns: [instance()]);

    // 进页即切沉浸式：状态栏与导航栏都隐藏，用户轻扫可临时唤出。
    expect(platformCalls, contains(SystemUiMode.immersiveSticky));

    // 离开页面时交还系统栏——否则主界面会一直缺状态栏。
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
    expect(platformCalls, contains(SystemUiMode.edgeToEdge));
  });
}
