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

  test('地址漏了 http:// 时自动补全，而不是抛 FormatException', () async {
    // 平板上手输「192.168.2.11:8082」很常见。原样交给 Uri.parse 会抛
    //   FormatException: Scheme not starting with alphabetic character
    // 而 _send 不接这个异常 → 首启页「测试连接」按钮永久禁用、列表永久 loading。
    late Uri seen;
    final client = ApiClient(
      baseUrl: ' 192.168.2.11:8082/ ',
      token: 'secret',
      httpClient: MockClient((request) async {
        seen = request.url;
        return jsonResponse({
          'data': {'ok': true},
        });
      }),
    );

    await client.getData('/api/health');

    expect(seen.scheme, 'http');
    expect(seen.host, '192.168.2.11');
    expect(seen.port, 8082);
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
}
