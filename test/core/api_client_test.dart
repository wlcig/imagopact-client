import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';

http.Response jsonResponse(Object body, [int status = 200]) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  ApiClient clientWith(MockClient mock) =>
      ApiClient(baseUrl: 'http://nas:8082/', token: 'secret', httpClient: mock);

  test('成功响应只取 data，并把 token 放进 Bearer 头', () async {
    late http.Request seen;
    final client = clientWith(
      MockClient((request) async {
        seen = request;
        return jsonResponse({
          'data': {
            'ids': [1, 2],
            'cursor': 'abc',
            'total': 9,
          },
        });
      }),
    );

    final data = await client.getData('/api/images', query: {'limit': 2});

    expect(data['ids'], [1, 2]);
    expect(seen.headers['Authorization'], 'Bearer secret');
    expect(seen.url.toString(), 'http://nas:8082/api/images?limit=2');
  });

  test('失败响应解析 error 信封', () async {
    final client = clientWith(
      MockClient(
        (_) async => jsonResponse({
          'error': {'code': 'invalid_token', 'message': 'Token 无效或已过期'},
        }, 401),
      ),
    );

    await expectLater(
      client.getData('/api/images/suggestion'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.code, 'code', 'invalid_token')
            .having((e) => e.statusCode, 'status', 401)
            .having((e) => e.isNetworkIssue, 'isNetworkIssue', false)
            .having((e) => e.message, 'message', contains('Token')),
      ),
    );
  });

  test('v1.59 的 error.detail / trace_id 一起解析，并在 display 里带出来', () async {
    final client = clientWith(
      MockClient(
        (_) async => jsonResponse({
          'error': {
            'code': 'internal',
            'message': '生成缩略图失败',
            'detail': 'cwebp: not found',
            'trace_id': 'abc123',
          },
        }, 500),
      ),
    );

    await expectLater(
      client.getData('/api/images/1/thumb'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.message, 'message', '生成缩略图失败')
            .having((e) => e.detail, 'detail', 'cwebp: not found')
            .having((e) => e.traceId, 'traceId', 'abc123')
            // 提示文案要能直接截图反馈，把真因带上。
            .having((e) => e.display, 'display', contains('cwebp')),
      ),
    );
  });

  test('detail 缺失时回退到响应头 X-Trace-Id，display 不多出分隔符', () async {
    final client = clientWith(
      MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'error': {'code': 'not_found', 'message': '图片不存在'},
            }),
          ),
          404,
          headers: {
            'content-type': 'application/json; charset=utf-8',
            'x-trace-id': 'hdr-1',
          },
        ),
      ),
    );

    await expectLater(
      client.getData('/api/images/999'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.traceId, 'traceId', 'hdr-1')
            .having((e) => e.detail, 'detail', isNull)
            .having((e) => e.display, 'display', '图片不存在'),
      ),
    );
  });

  test('非 JSON 响应给出可读错误而不是崩溃', () async {
    final client = clientWith(
      MockClient((_) async => http.Response('<html>502</html>', 502)),
    );

    await expectLater(
      client.getData('/api/images'),
      throwsA(
        isA<ApiException>().having((e) => e.code, 'code', 'invalid_response'),
      ),
    );
    // 健康检查吞掉异常，只回报 null。
    await expectLater(client.health(), completion(isNull));
  });

  test('未配置服务地址时直接报网络错误', () async {
    final client = ApiClient(
      baseUrl: '  ',
      token: '',
      httpClient: MockClient((_) async {
        fail('不应发出请求');
      }),
    );

    await expectLater(
      client.getData('/api/health'),
      throwsA(isA<ApiException>().having((e) => e.isNetworkIssue, '网络类', true)),
    );
  });

  test('缩略图 URL 带上 size，并在 baseUrl 末尾多余斜杠时正确拼接', () {
    final client = clientWith(MockClient((_) async => http.Response('', 200)));
    expect(
      client.thumbUri(1024, size: 1600).toString(),
      'http://nas:8082/api/images/1024/thumb?size=1600',
    );
    expect(
      client.fileUri(1024).toString(),
      'http://nas:8082/api/images/1024/file',
    );
  });

  test('默认超时会掐断慢请求', () async {
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      timeout: const Duration(milliseconds: 60),
      httpClient: MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return jsonResponse({'data': {}});
      }),
    );

    await expectLater(
      client.getData('/api/search/semantic'),
      throwsA(isA<ApiException>().having((e) => e.isNetworkIssue, '网络类', true)),
    );
  });

  test('单请求可以覆盖超时：模型类接口不会被全局 12 秒掐断', () async {
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      timeout: const Duration(milliseconds: 60),
      httpClient: MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return jsonResponse({
          'data': {'ids': []},
        });
      }),
    );

    final data = await client.getData(
      '/api/search/semantic',
      overrideTimeout: const Duration(seconds: 5),
    );
    expect(data['ids'], isEmpty);
  });

  test('地址漏了 scheme 时补 https 而不是抛 FormatException', () async {
    // v1.72 起服务端只有 TLS 8443、无明文端口：平板上手输「192.168.2.11:8443」
    // 很常见，要按 https 补全。原样交给 Uri.parse 会抛
    //   FormatException: Scheme not starting with alphabetic character
    // 而 _send 不接这个异常 → 首启页「探测」按钮永久禁用、列表永久 loading。
    late Uri seen;
    final client = ApiClient(
      baseUrl: ' 192.168.2.11:8443/ ',
      token: 'secret',
      httpClient: MockClient((request) async {
        seen = request.url;
        return jsonResponse({
          'data': {'ok': true},
        });
      }),
    );

    await client.getData('/api/health');

    expect(seen.scheme, 'https');
    expect(seen.host, '192.168.2.11');
    expect(seen.port, 8443);
    expect(seen.path, '/api/health');
  });

  test('地址仍然不合法时给出可读的网络错误', () async {
    // 端口不是数字：Uri.parse 直接抛 FormatException，必须收敛成 ApiException，
    // 否则异常穿透到 zone，页面永久 loading。
    final client = ApiClient(
      baseUrl: 'http://nas:abc',
      token: 'secret',
      httpClient: MockClient((_) async => jsonResponse({'data': {}})),
    );

    await expectLater(
      client.getData('/api/health'),
      throwsA(
        isA<ApiException>().having(
          (e) => e.message,
          'message',
          contains('服务地址格式不正确'),
        ),
      ),
    );
  });

  // ---------------- v1.72 认证 / 设备 ----------------

  test('login 不带 Authorization 头（公开接口，空 Bearer 会被当成畸形凭据）', () async {
    late http.Request seen;
    final client = clientWith(
      MockClient((request) async {
        seen = request;
        return jsonResponse({
          'data': {
            'token': 'ipt_abc',
            'token_hint': 'cabc',
            'expires_at': '2026-11-23T21:00:00+08:00',
            'replaced': true,
            'password_change_required': false,
            'device_id': 'flutter-1234',
          },
        });
      }),
    );

    final result = await client.login('pw', deviceId: 'flutter-1234', deviceName: '平板', appVersion: 'flutter-1.0.0');

    expect(seen.url.path, '/api/auth/login');
    expect(seen.headers.containsKey('Authorization'), isFalse);
    final body = jsonDecode(seen.body) as Map<String, dynamic>;
    expect(body['device_id'], 'flutter-1234');
    expect(body['device_name'], '平板');
    expect(body['app_version'], 'flutter-1.0.0');
    expect(body['password'], 'pw');
    expect(result.token, 'ipt_abc');
    expect(result.tokenHint, 'cabc');
    expect(result.replaced, isTrue);
    expect(result.expiresAt, isNotNull);
  });

  test('discover 解析实例身份', () async {
    final client = clientWith(
      MockClient(
        (_) async => jsonResponse({
          'data': {
            'instance_id': '756f17e570fb48b1dacf7707070ccbc3',
            'instance_name': 'imagopact',
            'api_version': '1.72.2',
            'auth_scheme': 'password',
            'password_set': true,
            'tls_port': 8443,
          },
        }),
      ),
    );

    final info = await client.discover();

    expect(info.instanceId, '756f17e570fb48b1dacf7707070ccbc3');
    expect(info.instanceName, 'imagopact');
    expect(info.apiVersion, '1.72.2');
    expect(info.authScheme, 'password');
    expect(info.passwordSet, isTrue);
    expect(info.tlsPort, 8443);
    expect(info.isSupported, isTrue);
  });

  test('devices 列表解析（devices 包装 + current 标记）', () async {
    final client = clientWith(
      MockClient(
        (_) async => jsonResponse({
          'data': {
            'devices': [
              {
                'device_id': 'flutter-1234',
                'device_name': '小米平板',
                'token_hint': 'cabc',
                'app_version': 'flutter-1.0.0',
                'created_at': '2026-10-24T21:00:00+08:00',
                'expires_at': '2026-11-23T21:00:00+08:00',
                'last_seen_at': '2026-10-24T21:30:00+08:00',
                'last_seen_ip': '192.168.2.33',
                'revoked_at': null,
                'current': true,
              },
            ],
          },
        }),
      ),
    );

    final devices = await client.devices();

    expect(devices, hasLength(1));
    expect(devices.first.deviceId, 'flutter-1234');
    expect(devices.first.current, isTrue);
    expect(devices.first.isRevoked, isFalse);
    expect(devices.first.lastSeenIp, '192.168.2.33');
  });

  test('revokeDevice 走 DELETE /api/devices/{id}', () async {
    late Uri seen;
    final client = clientWith(
      MockClient((request) async {
        seen = request.url;
        return jsonResponse({'data': {'revoked': true}});
      }),
    );

    await client.revokeDevice('flutter-1234');

    expect(seen.path, '/api/devices/flutter-1234');
    expect(seen.queryParameters.isEmpty, isTrue);
  });

  test('401 token_expired / device_revoked 触发 onAuthFailure', () async {
    for (final code in ['token_expired', 'device_revoked', 'invalid_token']) {
      ApiException? failure;
      final client = ApiClient(
        baseUrl: 'https://nas:8443',
        token: 'ipt_stale',
        onAuthFailure: (e) => failure = e,
        httpClient: MockClient(
          (_) async => jsonResponse({
            'error': {'code': code, 'message': '凭据失效'},
          }, 401),
        ),
      );

      await expectLater(
        client.getData('/api/images'),
        throwsA(isA<ApiException>()),
      );
      expect(failure, isNotNull, reason: code);
      expect(failure!.code, code);
      expect(failure!.requiresReauth, isTrue);
    }
  });

  test('403 password_change_required 也触发 onAuthFailure（分流到改密页）', () async {
    ApiException? failure;
    final client = ApiClient(
      baseUrl: 'https://nas:8443',
      token: 'ipt_temp',
      onAuthFailure: (e) => failure = e,
      httpClient: MockClient(
        (_) async => jsonResponse({
          'error': {'code': 'password_change_required', 'message': '需要先修改密码'},
        }, 403),
      ),
    );

    await expectLater(
      client.getData('/api/images'),
      throwsA(isA<ApiException>()),
    );
    expect(failure, isNotNull);
    expect(failure!.needsPasswordChange, isTrue);
    expect(failure!.requiresReauth, isTrue);
  });

  test('auth_locked 429 带上 Retry-After 倒计时', () async {
    final client = clientWith(
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': {'code': 'auth_locked', 'message': '登录失败过多，已锁定'},
          }),
          429,
          headers: {'retry-after': '600', 'content-type': 'application/json'},
        ),
      ),
    );

    await expectLater(
      client.login('pw', deviceId: 'd'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.isAuthLocked, 'isAuthLocked', true)
            .having((e) => e.retryAfterSeconds, 'retryAfterSeconds', 600),
      ),
    );
  });

  test('signature_expired / invalid_signature 错误码可识别', () async {
    for (final (code, probe) in [
      ('signature_expired', (ApiException e) => e.isSignatureExpired),
      ('invalid_signature', (ApiException e) => e.isInvalidSignature),
    ]) {
      final client = clientWith(
        MockClient(
          (_) async => jsonResponse({
            'error': {'code': code, 'message': '签名失效'},
          }, 401),
        ),
      );
      await expectLater(
        client.getData('/api/images/1/file'),
        throwsA(
          isA<ApiException>().having(probe, 'probe', true),
        ),
      );
    }
  });

  group('网络失败回调（统一接自动重发现）', () {
    ApiClient clientThrowing(
      Object error,
      void Function() onNetworkFailure,
    ) => ApiClient(
      baseUrl: 'https://nas:8443',
      token: 't',
      httpClient: MockClient((_) async => throw error),
      onNetworkFailure: onNetworkFailure,
    );

    test('连接层失败触发一次', () async {
      var failures = 0;
      final client = clientThrowing(
        http.ClientException('Connection refused'),
        () => failures++,
      );
      await expectLater(client.getData('/x'), throwsA(isA<ApiException>()));
      expect(failures, 1);
    });

    test('服务可达但返回业务错误时不触发（500 / 401）', () async {
      var failures = 0;
      for (final status in [500, 401]) {
        final client = ApiClient(
          baseUrl: 'https://nas:8443',
          token: 't',
          httpClient: MockClient(
            (_) async => jsonResponse({
              'error': {'code': 'internal', 'message': 'boom'},
            }, status),
          ),
          onNetworkFailure: () => failures++,
        );
        await expectLater(client.getData('/x'), throwsA(isA<ApiException>()));
      }
      expect(failures, 0);
    });

    test('地址格式错误不触发（配置问题，不是网络不通）', () async {
      var failures = 0;
      final client = ApiClient(
        baseUrl: 'https://nas:8443',
        token: 't',
        httpClient: MockClient((_) async => throw const FormatException()),
        onNetworkFailure: () => failures++,
      );
      await expectLater(client.getData('/x'), throwsA(isA<ApiException>()));
      expect(failures, 0);
    });

    test('回调自己抛异常不会盖掉原始网络错误', () async {
      final client = clientThrowing(
        http.ClientException('down'),
        () => throw StateError('callback boom'),
      );
      await expectLater(
        client.getData('/x'),
        throwsA(
          isA<ApiException>().having((e) => e.isNetworkIssue, 'network', true),
        ),
      );
    });
  });
}
