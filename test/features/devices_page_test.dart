import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/settings/pages/devices_page.dart';

/// 设备管理页（前端需求 §2.3）：列表 / current 标记 / 撤销自己 = 退出登录。
void main() {
  late List<http.Request> calls;
  late MemorySettingsStore store;

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Map<String, dynamic> deviceJson(
    String id, {
    String name = '',
    bool current = false,
    String? revokedAt,
  }) => {
    'device_id': id,
    'device_name': name,
    'token_hint': '9f3a',
    'app_version': '1.0.0',
    'created_at': '2026-10-20T20:00:00+08:00',
    'expires_at': '2026-11-19T20:00:00+08:00',
    'last_seen_at': '2026-10-24T09:30:00+08:00',
    'last_seen_ip': '192.168.2.31',
    'revoked_at': revokedAt,
    'current': current,
  };

  /// 默认两台设备：本机 + 一台平板；GET 返回活动列表，
  /// 打开 include_revoked 时多一台已撤销的。
  ApiClient clientWith() {
    return ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'ipt_secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        if (request.method == 'GET') {
          return json({
            'data': {
              'devices': [
                deviceJson('dev-phone', name: '我的手机', current: true),
                deviceJson('dev-pad', name: '客厅平板'),
              ],
              'total': 2,
            },
          });
        }
        if (request.method == 'DELETE') {
          return json({'data': {'device_id': 'x', 'revoked': true}});
        }
        return json({'error': {'code': 'not_found'}}, 404);
      }),
    );
  }

  Future<void> pump(WidgetTester tester, ApiClient api) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          settingsStoreProvider.overrideWithValue(store),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const DevicesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() {
    calls = [];
    store = MemorySettingsStore(
      const AppSettings(
        baseUrl: 'http://nas:8082',
        token: 'ipt_secret',
        tokenHint: '9f3a',
        deviceId: 'dev-phone',
      ),
    );
  });

  testWidgets('列出设备：本机徽标、令牌末四位、最近活跃', (tester) async {
    await pump(tester, clientWith());

    expect(find.text('我的手机'), findsOneWidget);
    expect(find.text('客厅平板'), findsOneWidget);
    expect(find.text('本机'), findsOneWidget);
    expect(find.text('…9f3a'), findsNWidgets(2));
    expect(find.text('dev-phone'), findsOneWidget);
    expect(find.textContaining('已登录 2 台设备'), findsOneWidget);
    // 最近活跃带 IP。
    expect(find.textContaining('192.168.2.31'), findsNWidgets(2));
  });

  testWidgets('撤销其他设备：DELETE 命中该 id 后刷新列表', (tester) async {
    await pump(tester, clientWith());
    expect(calls.where((c) => c.method == 'GET').length, 1);

    // 第二张卡在折叠线以下，先滚到可见再点。
    final revokeButton = find.widgetWithText(TextButton, '下线该设备');
    await tester.ensureVisible(revokeButton);
    await tester.pumpAndSettle();
    await tester.tap(revokeButton);
    await tester.pumpAndSettle();
    // 确认弹窗：标题与按钮都要对上。
    expect(find.text('下线该设备？'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '下线'));
    await tester.pumpAndSettle();

    final deletes = calls.where((c) => c.method == 'DELETE').toList();
    expect(deletes.length, 1);
    expect(deletes.single.url.path, '/api/devices/dev-pad');
    // 撤销后重新拉列表。
    expect(calls.where((c) => c.method == 'GET').length, 2);
    // 别人的令牌不动。
    expect(store.settings.token, 'ipt_secret');
  });

  testWidgets('撤销自己：清本地凭据并回配对态', (tester) async {
    await pump(tester, clientWith());

    await tester.tap(find.widgetWithText(TextButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('退出登录？'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
    await tester.pumpAndSettle();

    final deletes = calls.where((c) => c.method == 'DELETE').toList();
    expect(deletes.single.url.path, '/api/devices/dev-phone');
    // 服务端已让令牌失效：本地必须清掉，否则带着死凭据进主页全线 401。
    expect(store.settings.token, '');
    expect(store.settings.tokenHint, '');
    expect(store.settings.tokenExpiresAt, isNull);
    expect(store.settings.instanceId, '');
  });

  testWidgets('加载失败：显示错误与重试', (tester) async {
    final api = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'ipt_secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        return json({
          'error': {'code': 'internal', 'message': '设备列表炸了'},
        }, 500);
      }),
    );
    await pump(tester, api);

    expect(find.textContaining('设备列表炸了'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });
}
