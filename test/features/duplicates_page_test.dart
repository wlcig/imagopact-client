import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/duplicates/duplicates_page.dart';

/// 重复图片页（前端需求 §2.4）：汇总 / keep 建议 / 不是重复 / 已忽略撤销。
void main() {
  late List<http.Request> calls;

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Map<String, dynamic> groupJson({
    int index = 1,
    bool exact = false,
    int maxDistance = 6,
    int skippedPairs = 0,
  }) => {
    'index': index,
    'count': 3,
    'exact': exact,
    'max_distance': maxDistance,
    'reclaimable_bytes': 5 * 1024 * 1024,
    'skipped_pairs': skippedPairs,
    'images': [
      {
        'id': 11,
        'file_path': '/photos/a.jpg',
        'file_size': 4 * 1024 * 1024,
        'width': 4032,
        'height': 3024,
        'content_hash': 'abc123',
        'phash': '9f2a1b3c4d5e6f70',
        'distance': 0,
        'keep': true,
        'is_missing': false,
      },
      {
        'id': 12,
        'file_path': '/photos/b.jpg',
        'file_size': 3 * 1024 * 1024,
        'width': 4032,
        'height': 3024,
        'content_hash': '',
        'phash': '9f2a1b3c4d5e6f71',
        'distance': 2,
        'keep': false,
        'is_missing': false,
      },
      {
        'id': 13,
        'file_path': '/photos/c.jpg',
        'file_size': 2 * 1024 * 1024,
        'width': 3024,
        'height': 3024,
        'content_hash': '',
        'phash': '9f2a1b3c4d5e6f7a',
        'distance': 8,
        'keep': false,
        'is_missing': true,
      },
    ],
  };

  Map<String, dynamic> duplicatesData({
    int phashMissing = 0,
    int groupTotal = 1,
  }) => {
    'items': [groupJson()],
    'group_total': groupTotal,
    'image_total': 3,
    'reclaimable_bytes': 5 * 1024 * 1024,
    'phash_total': 100,
    'phash_missing': phashMissing,
    'excluded_pairs': 0,
    'threshold': 1,
    'updated_at': '2026-10-24T10:00:00+08:00',
    'limit': 20,
    'offset': 0,
  };

  Map<String, dynamic> exclusionsData() => {
    'items': [
      {
        'image_id_a': 21,
        'image_id_b': 22,
        'file_path_a': '/photos/x.jpg',
        'file_path_b': '/photos/y.jpg',
        'created_at': '2026-10-24T09:00:00+08:00',
      },
    ],
    'total': 1,
    'limit': 50,
    'offset': 0,
  };

  ApiClient clientWith({
    int phashMissing = 0,
    Map<String, dynamic>? exclusions,
  }) {
    return ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'ipt_secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        final path = request.url.path;
        if (path == '/api/images/duplicates' && request.method == 'GET') {
          return json({
            'data': duplicatesData(phashMissing: phashMissing),
          });
        }
        if (path == '/api/images/duplicates/exclusions') {
          if (request.method == 'GET') {
            return json({'data': exclusions ?? exclusionsData()});
          }
          if (request.method == 'POST') {
            return json({'data': {'requested': 2, 'added': 2, 'ignored': 0}});
          }
          return json({'data': {'deleted': 1}});
        }
        // IdThumb 的详情解析：给个没有签名 URL 的 detail，走回退占位。
        if (path.startsWith('/api/images/') && request.method == 'GET') {
          return json({'data': {'id': 11, 'file_path': '/photos/a.jpg'}});
        }
        return json({'error': {'code': 'not_found'}}, 404);
      }),
    );
  }

  Future<void> pump(WidgetTester tester, ApiClient api) async {
    // 缩略图字节流不真连：占位图走 errorBuilder。
    ApiClient.debugOpenMedia =
        (url, headers) async => _FakeResponse(404, const []);
    addTearDown(() => ApiClient.debugOpenMedia = null);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const DuplicatesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() => calls = []);

  testWidgets('汇总 / 分组卡 / keep 建议 / 距离 / 路径', (tester) async {
    await pump(tester, clientWith());

    // 默认阈值 1（有意低于服务端契约的 10）：首次加载就按 1 请求。
    final first = calls.firstWhere(
      (c) => c.url.path == '/api/images/duplicates',
    );
    expect(first.url.queryParameters['threshold'], '1');

    expect(find.text('共 1 组 · 3 张 · 可回收 5.0 MB'), findsOneWidget);
    expect(find.text('第 1 组'), findsOneWidget);
    expect(find.text('相似 6'), findsOneWidget);
    expect(find.text('建议保留'), findsOneWidget);
    // 两张可清理项 + 一张 keep。
    expect(find.text('可清理'), findsNWidgets(2));
    expect(find.text('距离 2'), findsOneWidget);
    expect(find.text('距离 8'), findsOneWidget);
    expect(find.textContaining('#11 · 4032 × 3024'), findsOneWidget);
    expect(find.text('/photos/a.jpg'), findsOneWidget);
    expect(find.text('文件缺失'), findsOneWidget);
    // phash_missing=0 → 不出提示条。
    expect(find.textContaining('未计算感知哈希'), findsNothing);
  });

  testWidgets('phash_missing > 0 → 常驻补齐提示', (tester) async {
    await pump(tester, clientWith(phashMissing: 7));

    expect(find.textContaining('还有 7 张图未计算感知哈希'), findsOneWidget);
    expect(find.textContaining('phash'), findsWidgets);
  });

  testWidgets('「不是重复」→ 对 keep 与其余项建对 POST，成功后刷新', (tester) async {
    await pump(tester, clientWith());
    final getsBefore = calls.length;

    final button = find.widgetWithText(TextButton, '不是重复');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    final posts = calls
        .where((c) => c.method == 'POST')
        .toList();
    expect(posts.length, 1);
    expect(posts.single.url.path, '/api/images/duplicates/exclusions');
    final body = jsonDecode(posts.single.body) as Map<String, dynamic>;
    expect(body['pairs'], [
      [11, 12],
      [11, 13],
    ]);
    // 提示 added 条数，并重新拉取（POST 后服务端缓存即失效）。
    expect(find.textContaining('已标记 2 对'), findsOneWidget);
    expect(calls.length, greaterThan(getsBefore));
  });

  testWidgets('「已忽略」列表：单条撤销走 DELETE', (tester) async {
    await pump(tester, clientWith());

    // 「已忽略」区在折叠线以下：ListView 懒构建，先滚出来再断言。
    await tester.drag(find.byType(ListView).first, const Offset(0, -800));
    await tester.pumpAndSettle();

    expect(find.text('已忽略（人工判定不是重复）'), findsOneWidget);
    expect(find.text('#21 ↔ #22'), findsOneWidget);
    expect(find.textContaining('/photos/x.jpg'), findsOneWidget);

    final revoke = find.widgetWithText(TextButton, '撤销');
    await tester.ensureVisible(revoke);
    await tester.pumpAndSettle();
    await tester.tap(revoke);
    await tester.pumpAndSettle();

    final deletes = calls.where((c) => c.method == 'DELETE').toList();
    expect(deletes.length, 1);
    final body = jsonDecode(deletes.single.body) as Map<String, dynamic>;
    expect(body['pairs'], [
      [21, 22],
    ]);
    // SnackBar 精确文案（「已忽略」区的说明文字也含「重新参与检测」，不能模糊匹配）。
    expect(find.text('已撤销，这些图片重新参与检测'), findsOneWidget);
  });

  testWidgets('「撤销本页全部」一次撤销本页所有对', (tester) async {
    await pump(tester, clientWith());

    await tester.drag(find.byType(ListView).first, const Offset(0, -800));
    await tester.pumpAndSettle();

    final revokeAll = find.widgetWithText(TextButton, '撤销本页全部');
    await tester.ensureVisible(revokeAll);
    await tester.pumpAndSettle();
    await tester.tap(revokeAll);
    await tester.pumpAndSettle();

    final deletes = calls.where((c) => c.method == 'DELETE').toList();
    expect(deletes.length, 1);
    final body = jsonDecode(deletes.single.body) as Map<String, dynamic>;
    expect(body['pairs'], [
      [21, 22],
    ]);
  });

  testWidgets('换排序：按可回收重新查询 sort=size', (tester) async {
    await pump(tester, clientWith());

    await tester.tap(find.text('按可回收'));
    await tester.pumpAndSettle();

    final sorts = calls
        .where((c) => c.url.path == '/api/images/duplicates')
        .map((c) => c.url.queryParameters['sort'])
        .toList();
    expect(sorts.last, 'size');
  });

  testWidgets('没有重复时展示空态', (tester) async {
    final api = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'ipt_secret',
      httpClient: MockClient((request) async {
        calls.add(request);
        if (request.url.path == '/api/images/duplicates' &&
            request.method == 'GET') {
          return json({
            'data': {'items': const [], 'group_total': 0},
          });
        }
        if (request.url.path == '/api/images/duplicates/exclusions') {
          return json({'data': {'items': const [], 'total': 0}});
        }
        return json({'error': {'code': 'not_found'}}, 404);
      }),
    );
    await pump(tester, api);

    expect(find.text('没有发现重复图片'), findsOneWidget);
    // 空态时不出「已忽略」区。
    expect(find.text('已忽略（人工判定不是重复）'), findsNothing);
  });
}

/// 最小 HttpClientResponse fake（与 signed_media_image_test 同款）。
class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this.statusCode, List<int> body) {
    if (body.isNotEmpty) _controller.add(body);
    _controller.close();
  }

  @override
  final int statusCode;
  final StreamController<List<int>> _controller =
      StreamController<List<int>>();

  @override
  int get contentLength => 0;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _controller.stream.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  String get reasonPhrase => '';
  @override
  bool get persistentConnection => false;
  @override
  bool get isRedirect => false;
  @override
  List<RedirectInfo> get redirects => const [];
  @override
  HttpHeaders get headers => throw UnimplementedError();
  @override
  X509Certificate? get certificate => null;
  @override
  HttpConnectionInfo? get connectionInfo => null;
  @override
  List<Cookie> get cookies => const [];
  @override
  Future<HttpClientResponse> redirect([
    String? method,
    Uri? url,
    bool? followLoops,
  ]) async =>
      throw UnimplementedError();
  @override
  Future<Socket> detachSocket() async => throw UnimplementedError();
}
