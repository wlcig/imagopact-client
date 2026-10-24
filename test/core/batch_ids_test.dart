import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/gallery_api.dart';
import 'package:imagopact/core/library_api.dart';

import '../support/fake_backend.dart';

/// `/api/images/batch` 与「加入图集」都是**单次最多 200 个 id**。
/// 图集超过 200 张时以前整包提交，后端直接 400「一次最多查询 200 个 id」，
/// 表现为图集详情打不开。这里盯住客户端的自动分片。
void main() {
  ApiClient clientWith(http.Client mock) =>
      ApiClient(baseUrl: 'http://nas:8082', token: 'secret', httpClient: mock);

  group('batchBriefs 分片', () {
    test('250 个 id → 2 次请求（200 + 50），顺序与请求一致', () async {
      final backend = FakeBackend(pages: const []);
      final api = GalleryApi(clientWith(backend.client));
      final ids = [for (var i = 1; i <= 250; i++) i];

      final briefs = await api.batchBriefs(ids);

      expect(backend.batchCalls.length, 2);
      expect(backend.batchCalls[0].length, 200);
      expect(backend.batchCalls[1].length, 50);
      expect(backend.batchCalls[0].first, 1);
      expect(backend.batchCalls[1].last, 250);
      // 每次都不越界，且拼接后仍是原始顺序。
      expect(briefs.length, 250);
      expect(briefs.map((b) => b.id).toList(), ids);
    });

    test('恰好 200 个 id 只发一次（边界不多切一片）', () async {
      final backend = FakeBackend(pages: const []);
      final api = GalleryApi(clientWith(backend.client));
      final ids = [for (var i = 1; i <= 200; i++) i];

      final briefs = await api.batchBriefs(ids);

      expect(backend.batchCalls.length, 1);
      expect(backend.batchCalls.single.length, 200);
      expect(briefs.length, 200);
    });

    test('201 个 id 切 200 + 1', () async {
      final backend = FakeBackend(pages: const []);
      final api = GalleryApi(clientWith(backend.client));

      await api.batchBriefs([for (var i = 1; i <= 201; i++) i]);

      expect(backend.batchCalls.map((c) => c.length).toList(), [200, 1]);
    });

    test('某一片缺图（已删除）时按 id 顺序跳过，不影响其他片', () async {
      // 第二片里故意不回 250，模拟图片已被删除。
      final mock = MockClient((request) async {
        final ids = ((jsonDecode(request.body) as Map)['ids'] as List)
            .map((e) => (e as num).toInt())
            .where((id) => id != 250)
            .toList();
        return http.Response(
          jsonEncode({
            'data': {
              'items': [
                for (final id in ids) FakeBackend.briefJson(id),
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final api = GalleryApi(clientWith(mock));
      final ids = [for (var i = 1; i <= 250; i++) i];

      final briefs = await api.batchBriefs(ids);

      expect(briefs.length, 249);
      expect(briefs.map((b) => b.id), isNot(contains(250)));
      expect(briefs.first.id, 1);
      expect(briefs.last.id, 249);
    });

    test('分片里任一片报错仍整体抛出（不静默吞掉半份数据）', () async {
      final backend = FakeBackend(pages: const [], batchFails: true);
      final api = GalleryApi(clientWith(backend.client));

      expect(
        () => api.batchBriefs([for (var i = 1; i <= 250; i++) i]),
        throwsA(isA<ApiException>()),
      );
    });

    test('空列表不发请求', () async {
      final backend = FakeBackend(pages: const []);
      final api = GalleryApi(clientWith(backend.client));

      expect(await api.batchBriefs(const []), isEmpty);
      expect(backend.batchCalls, isEmpty);
    });
  });

  group('addCollectionImages 分片', () {
    test('450 个 id → 3 次请求（200 + 200 + 50），顺序不变', () async {
      final backend = FakeBackend(pages: const []);
      final api = LibraryApi(clientWith(backend.client));
      final ids = [for (var i = 1; i <= 450; i++) i];

      await api.addCollectionImages(7, ids);

      final bodies = [
        for (final call in backend.collectionCalls)
          (jsonDecode(call['body'] as String) as Map)['ids'] as List,
      ];
      expect(bodies.length, 3);
      expect(bodies.map((b) => b.length).toList(), [200, 200, 50]);
      expect(
        bodies.expand((b) => b.map((e) => (e as num).toInt())).toList(),
        ids,
      );
      expect(
        backend.collectionCalls.every(
          (call) => (call['path'] as String) == '/api/collections/7/images',
        ),
        isTrue,
      );
    });

    test('空列表不发请求', () async {
      final backend = FakeBackend(pages: const []);
      final api = LibraryApi(clientWith(backend.client));

      await api.addCollectionImages(7, const []);

      expect(backend.collectionCalls, isEmpty);
    });
  });
}
