import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/token_renewal.dart';

http.Response jsonResponse(Object body, [int status = 200]) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

AppSettings settingsWith({
  required DateTime? expiresAt,
  String token = 'ipt_test',
  String baseUrl = 'http://nas:8082/',
}) => AppSettings(
  baseUrl: baseUrl,
  token: token,
  tokenExpiresAt: expiresAt,
);

void main() {
  final now = DateTime.utc(2026, 11, 24, 12);

  group('shouldRenew 的 7 天阈值', () {
    test('剩余 8 天不续期', () {
      expect(
        TokenRenewal.shouldRenew(
          settingsWith(expiresAt: now.add(const Duration(days: 8))),
          now: now,
        ),
        isFalse,
      );
    });

    test('剩余正好 7 天续期（边界含等于）', () {
      expect(
        TokenRenewal.shouldRenew(
          settingsWith(expiresAt: now.add(const Duration(days: 7))),
          now: now,
        ),
        isTrue,
      );
    });

    test('剩余 1 天续期', () {
      expect(
        TokenRenewal.shouldRenew(
          settingsWith(expiresAt: now.add(const Duration(days: 1))),
          now: now,
        ),
        isTrue,
      );
    });

    test('已经过期也尝试续期：本地时钟可能不准，服务端才是权威', () {
      expect(
        TokenRenewal.shouldRenew(
          settingsWith(expiresAt: now.subtract(const Duration(hours: 3))),
          now: now,
        ),
        isTrue,
      );
    });

    test('本地不知道到期时间（旧设置）时问一次服务端', () {
      expect(TokenRenewal.shouldRenew(settingsWith(expiresAt: null), now: now),
          isTrue);
    });

    test('未配置（没有令牌）不续期', () {
      expect(
        TokenRenewal.shouldRenew(
          settingsWith(expiresAt: now.add(const Duration(days: 1)), token: ''),
          now: now,
        ),
        isFalse,
      );
    });
  });

  group('check', () {
    test('未到阈值时不发任何请求', () async {
      var requests = 0;
      final client = ApiClient(
        baseUrl: 'http://nas:8082/',
        token: 'ipt_test',
        httpClient: MockClient((_) async {
          requests++;
          return jsonResponse({'data': <String, Object?>{}});
        }),
      );
      final saved = <AppSettings>[];
      final renewal = TokenRenewal(
        client: () => client,
        settings: () => settingsWith(
          expiresAt: now.add(const Duration(days: 20)),
        ),
        save: (next) async => saved.add(next),
      );

      expect(await renewal.check(now: now), RenewOutcome.notDue);
      expect(requests, 0);
      expect(saved, isEmpty);
    });

    test('成功续期只写回到期时间，Token 与 hint 都不动', () async {
      final expires = now.add(const Duration(days: 30));
      late http.Request seen;
      final client = ApiClient(
        baseUrl: 'http://nas:8082/',
        token: 'ipt_test',
        httpClient: MockClient((request) async {
          seen = request;
          return jsonResponse({
            'data': {
              'device_id': 'flutter-abc',
              'token_hint': '…1234',
              'expires_at': expires.toIso8601String(),
            },
          });
        }),
      );
      final saved = <AppSettings>[];
      final settings = settingsWith(
        expiresAt: now.add(const Duration(days: 3)),
      ).copyWith(tokenHint: '5678');
      final renewal = TokenRenewal(
        client: () => client,
        settings: () => settings,
        save: (next) async => saved.add(next),
      );

      expect(await renewal.check(now: now), RenewOutcome.renewed);

      expect(seen.method, 'POST');
      expect(seen.url.toString(), 'http://nas:8082/api/auth/renew');
      expect(seen.headers['Authorization'], 'Bearer ipt_test');

      expect(saved, hasLength(1));
      final next = saved.single;
      expect(next.token, 'ipt_test');
      // renew 回的是「…1234」，与 login 的 hint 规范不同，不能覆盖本地值。
      expect(next.tokenHint, '5678');
      expect(next.tokenExpiresAt!.toUtc(), expires.toUtc());
    });

    test('401 token_expired：回配对页（onAuthFailure），不保存设置', () async {
      ApiException? reported;
      final client = ApiClient(
        baseUrl: 'http://nas:8082/',
        token: 'ipt_test',
        onAuthFailure: (e) => reported = e,
        httpClient: MockClient(
          (_) async => jsonResponse({
            'error': {'code': 'token_expired', 'message': '登录已过期'},
          }, 401),
        ),
      );
      final saved = <AppSettings>[];
      final renewal = TokenRenewal(
        client: () => client,
        settings: () => settingsWith(
          expiresAt: now.add(const Duration(hours: 1)),
        ),
        save: (next) async => saved.add(next),
      );

      expect(await renewal.check(now: now), RenewOutcome.reauth);
      expect(reported?.code, 'token_expired');
      expect(saved, isEmpty);
    });

    test('服务端 404（旧版本无此接口）：只撞一次，之后不再发请求', () async {
      var requests = 0;
      final client = ApiClient(
        baseUrl: 'http://nas:8082/',
        token: 'ipt_test',
        httpClient: MockClient((_) async {
          requests++;
          return http.Response('not found', 404);
        }),
      );
      final renewal = TokenRenewal(
        client: () => client,
        settings: () => settingsWith(
          expiresAt: now.add(const Duration(days: 1)),
        ),
        save: (_) async {},
      );

      expect(await renewal.check(now: now), RenewOutcome.unsupported);
      expect(await renewal.check(now: now), RenewOutcome.unsupported);
      expect(requests, 1);
    });

    test('网络不通：静默失败，不写设置也不抛异常', () async {
      var requests = 0;
      final client = ApiClient(
        baseUrl: 'http://nas:8082/',
        token: 'ipt_test',
        httpClient: MockClient((_) async {
          requests++;
          throw http.ClientException('connection refused');
        }),
      );
      final saved = <AppSettings>[];
      final renewal = TokenRenewal(
        client: () => client,
        settings: () => settingsWith(
          expiresAt: now.add(const Duration(days: 1)),
        ),
        save: (next) async => saved.add(next),
      );

      expect(await renewal.check(now: now), RenewOutcome.failed);
      expect(requests, 1);
      expect(saved, isEmpty);
    });
  });
}
