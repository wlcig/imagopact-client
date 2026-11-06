import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';

/// v1.71 重复图片检测接口契约（前端需求 §2.4）。
void main() {
  late List<http.Request> calls;

  ApiClient clientWith(
    http.Client mock, {
    String token = 'secret',
  }) => ApiClient(
    baseUrl: 'http://nas:8082',
    token: token,
    httpClient: mock,
  );

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  List<Map<String, dynamic>> defaultImages() => [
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
  ];

  Map<String, dynamic> groupJson({
    int index = 1,
    int count = 3,
    bool exact = false,
    int maxDistance = 6,
    int reclaimable = 5 * 1024 * 1024,
    int skippedPairs = 0,
    List<Map<String, dynamic>>? images,
  }) => {
    'index': index,
    'count': count,
    'exact': exact,
    'max_distance': maxDistance,
    'reclaimable_bytes': reclaimable,
    'skipped_pairs': skippedPairs,
    'images': images ?? defaultImages(),
  };

  setUp(() => calls = []);

  group('duplicates 查询', () {
    test('默认参数全部下发，解析分组 / keep / distance', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'data': {
              'items': [groupJson()],
              'group_total': 7,
              'image_total': 19,
              'reclaimable_bytes': 40 * 1024 * 1024,
              'phash_total': 100,
              'phash_missing': 3,
              'excluded_pairs': 2,
              'threshold': 10,
              'updated_at': '2026-10-24T10:00:00+08:00',
              'limit': 50,
              'offset': 0,
            },
          });
        }),
      );

      final page = await api.duplicates();

      final q = calls.single.url.queryParameters;
      expect(q['threshold'], '1');
      expect(q['min_count'], '2');
      expect(q['limit'], '50');
      expect(q['offset'], '0');
      expect(q['sort'], 'count');
      expect(q['include_missing'], 'false');

      expect(page.groupTotal, 7);
      expect(page.imageTotal, 19);
      expect(page.reclaimableBytes, 40 * 1024 * 1024);
      expect(page.phashMissing, 3);
      expect(page.excludedPairs, 2);
      expect(page.threshold, 10);
      expect(page.updatedAt, isNotNull);

      final group = page.items.single;
      expect(group.index, 1);
      expect(group.count, 3);
      expect(group.exact, isFalse);
      expect(group.maxDistance, 6);
      expect(group.keepImage?.id, 11);
      expect(group.cleanupImages.map((e) => e.id), [12, 13]);
      expect(group.images[2].distance, 8);
      expect(group.images[2].isMissing, isTrue);
      expect(group.images[0].dimensionLabel, '4032 × 3024');
      // 分页判据：本页 1 组 / 共 7 组 → 还有下一页。
      expect(page.hasMore, isTrue);
    });

    test('筛选参数按选择下发', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({'data': {'items': const []}});
        }),
      );

      await api.duplicates(
        threshold: 4,
        minCount: 3,
        limit: 20,
        offset: 40,
        sort: 'size',
        includeMissing: true,
      );

      final q = calls.single.url.queryParameters;
      expect(q['threshold'], '4');
      expect(q['min_count'], '3');
      expect(q['limit'], '20');
      expect(q['offset'], '40');
      expect(q['sort'], 'size');
      expect(q['include_missing'], 'true');
    });

    test('exact 组：max_distance 恒 0、保留项仍解析', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'data': {
              'items': [
                groupJson(exact: true, maxDistance: 0),
              ],
            },
          });
        }),
      );

      final page = await api.duplicates();
      final group = page.items.single;
      expect(group.exact, isTrue);
      expect(group.maxDistance, 0);
      expect(group.keepImage?.id, 11);
    });

    test('400 invalid_param → ApiException 带服务端文案', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'error': {'code': 'invalid_param', 'message': 'threshold 越界'},
          }, 400);
        }),
      );

      await expectLater(
        api.duplicates(threshold: 99),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'invalid_param')
              .having((e) => e.statusCode, 'statusCode', 400),
        ),
      );
    });
  });

  group('人工排除', () {
    test('POST 带 pairs，解析 requested/added/ignored', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'data': {'requested': 2, 'added': 1, 'ignored': 1},
          });
        }),
      );

      final result = await api.addDuplicateExclusions([
        [11, 12],
        [11, 13],
      ]);

      expect(calls.single.method, 'POST');
      expect(calls.single.url.path, '/api/images/duplicates/exclusions');
      final body = jsonDecode(calls.single.body) as Map<String, dynamic>;
      expect(body['pairs'], [
        [11, 12],
        [11, 13],
      ]);
      expect(result.requested, 2);
      expect(result.added, 1);
      expect(result.ignored, 1);
    });

    test('DELETE 带 pairs，解析 deleted', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({'data': {'deleted': 2}});
        }),
      );

      final result = await api.deleteDuplicateExclusions([
        [11, 12],
        [11, 13],
      ]);

      expect(calls.single.method, 'DELETE');
      final body = jsonDecode(calls.single.body) as Map<String, dynamic>;
      expect(body['pairs'], [
        [11, 12],
        [11, 13],
      ]);
      expect(result.deleted, 2);
    });

    test('「已忽略」列表按标记时间倒序解析', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'data': {
              'items': [
                {
                  'image_id_a': 21,
                  'image_id_b': 22,
                  'file_path_a': '/photos/x.jpg',
                  'file_path_b': '',
                  'created_at': '2026-10-24T09:00:00+08:00',
                },
              ],
              'total': 1,
              'limit': 50,
              'offset': 0,
            },
          });
        }),
      );

      final page = await api.duplicateExclusions();

      final q = calls.single.url.queryParameters;
      expect(q['limit'], '50');
      expect(q['offset'], '0');
      final item = page.items.single;
      expect(item.imageIdA, 21);
      expect(item.imageIdB, 22);
      expect(item.filePathA, '/photos/x.jpg');
      // 图片已删 → 路径为空，UI 展示占位。
      expect(item.filePathB, '');
      expect(item.createdAt, isNotNull);
      expect(page.total, 1);
    });
  });
}
