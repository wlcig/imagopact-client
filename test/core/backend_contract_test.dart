import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/gallery_api.dart';
import 'package:imagopact/core/library_api.dart';
import 'package:imagopact/core/system_api.dart';
import 'package:imagopact/models/collection.dart';
import 'package:imagopact/models/filter_condition.dart';

/// 后端契约测试：字段名 / 路径 / 方法一旦写错，真机上就是 400 或 404，
/// 这里把每个新接口的请求形状钉住（响应解析在各自用例里顺带覆盖）。
void main() {
  late List<http.Request> seen;

  ApiClient clientWith(Map<String, Object?> Function(http.Request) handler) {
    seen = [];
    return ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        seen.add(request);
        return http.Response.bytes(
          utf8.encode(jsonEncode(handler(request))),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
  }

  http.Request only() => seen.single;

  Map<String, dynamic> body(http.Request request) =>
      jsonDecode(request.body) as Map<String, dynamic>;

  group('图库列表与搜索', () {
    test('全部图片：sort 与 include / exclude 都下推给后端', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {
              'ids': [9, 8],
              'cursor': 'c1',
              'total': 2,
            },
          },
        ),
      );

      final page = await api.images(
        limit: 60,
        sort: 'id_asc',
        include: const FilterCondition(
          orientation: ['landscape'],
          isAnimated: true,
        ),
        exclude: const FilterCondition(tags: ['猫']),
      );

      expect(page.ids, [9, 8]);
      expect(page.cursor, 'c1');
      final query = only().url.queryParameters;
      expect(only().url.path, '/api/images');
      expect(query['sort'], 'id_asc');
      expect(query['limit'], '60');
      expect(jsonDecode(query['include']!), {
        'orientation': ['landscape'],
        'is_animated': true,
      });
      expect(jsonDecode(query['exclude']!), {
        'tags': ['猫'],
      });
    });

    test('混合搜索：degraded 标记用于提示降级', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {
              'ids': [1, 2, 3],
              'cursor': null,
              'total': 3,
              'degraded': true,
            },
          },
        ),
      );

      final result = await api.searchHybrid('海滩 日落', limit: 48);

      expect(result.ids, [1, 2, 3]);
      expect(result.degraded, isTrue);
      expect(only().url.path, '/api/search/hybrid');
      expect(body(only()), {'query': '海滩 日落', 'limit': 48});
    });

    test('路径搜索走 GET + q 参数（不做 JSON body）', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {'ids': <int>[], 'cursor': null, 'total': 0},
          },
        ),
      );

      await api.searchPath('IMG_2043');

      expect(only().method, 'GET');
      expect(only().url.path, '/api/search/path');
      expect(only().url.queryParameters['q'], 'IMG_2043');
      expect(only().url.queryParameters['mode'], 'images');
    });

    test('路径搜索：page 页码下推与分页字段解析（v1.74.3）', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {
              'ids': [11, 12],
              'cursor': 'p2',
              'total': 90,
              'page': 1,
              'page_size': 48,
              'total_pages': 2,
            },
          },
        ),
      );

      final page = await api.searchPath('IMG_2043', page: 1);

      expect(only().url.queryParameters['page'], '1');
      expect(only().url.queryParameters.containsKey('cursor'), isFalse);
      expect(page.page, 1);
      expect(page.pageSize, 48);
      expect(page.totalPages, 2);
      expect(page.cursor, 'p2');
    });

    test('按文件夹：mode=folders 与 v1.68 的 cover_image_id', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {
              'folders': [
                {
                  'path': '/photos/夏夏子',
                  'image_count': 12,
                  'cover_image_id': 501,
                },
                // 老后端不返回 cover_image_id，不能因此抛错。
                {'path': '/photos/大山', 'image_count': 3},
              ],
              'cursor': null,
              'total': 2,
            },
          },
        ),
      );

      final page = await api.searchFolders('夏夏子 大山', limit: 50);

      expect(only().url.queryParameters['mode'], 'folders');
      expect(only().url.queryParameters['q'], '夏夏子 大山');
      expect(page.folders.first.coverImageId, 501);
      expect(page.folders.last.coverImageId, 0);
      expect(page.folders.last.imageCount, 3);
      expect(page.total, 2);
    });
  });

  group('图片标签', () {
    test('读取标签：解析 tags 与 suppressed', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {
              'tags': [
                {'tag': '海边', 'source': 'manual', 'score': 0},
                {'tag': '猫', 'source': 'zeroshot', 'score': 0.62},
              ],
              'suppressed': ['狗'],
            },
          },
        ),
      );

      final result = await api.imageTags(57923);

      expect(only().url.path, '/api/images/57923/tags');
      expect(result.tags.map((e) => e.tag), ['海边', '猫']);
      expect(result.tags[1].isAuto, isTrue);
      expect(result.suppressed, ['狗']);
    });

    test('添加标签：tags 数组字段名与返回值 added', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {'added': 2},
          },
        ),
      );

      final added = await api.addImageTags(7, ['海边', '日落']);

      expect(added, 2);
      expect(only().method, 'POST');
      expect(only().url.path, '/api/images/7/tags');
      expect(body(only()), {
        'tags': ['海边', '日落'],
      });
    });

    test('删除标签：中文标签要转义进路径，并回传 suppressed', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {'deleted': true, 'suppressed': true},
          },
        ),
      );

      final result = await api.removeImageTag(7, '兔女郎');

      expect(only().method, 'DELETE');
      expect(only().url.pathSegments, ['api', 'images', '7', 'tags', '兔女郎']);
      expect(result.deleted, isTrue);
      expect(result.suppressed, isTrue);
    });

    test('撤销抑制：POST 到 /restore', () async {
      final api = GalleryApi(
        clientWith(
          (_) => {
            'data': {'restored': true, 'tag': '兔女郎'},
          },
        ),
      );

      await api.restoreImageTag(7, '兔女郎');

      expect(only().method, 'POST');
      expect(only().url.pathSegments.last, 'restore');
      expect(only().url.pathSegments[4], '兔女郎');
    });
  });

  group('标签管理', () {
    test('合并标签字段名是 sources / target', () async {
      final api = LibraryApi(clientWith((_) => {'data': <String, Object?>{}}));

      await api.mergeTags(['猫', '喵'], '猫咪');

      expect(only().url.path, '/api/tags/merge');
      expect(body(only()), {
        'sources': ['猫', '喵'],
        'target': '猫咪',
      });
    });

    test('重命名标签字段名是 from / to', () async {
      final api = LibraryApi(clientWith((_) => {'data': <String, Object?>{}}));

      await api.renameTag('猫咪', '猫');

      expect(body(only()), {'from': '猫咪', 'to': '猫'});
    });

    test('标签候选集：停用只提交 enabled', () async {
      final api = LibraryApi(
        clientWith(
          (_) => {
            'data': {
              'items': [
                {
                  'id': 1,
                  'tag': '星空',
                  'enabled': false,
                  'prompt_template': '',
                  'embedding_prompt': '一张含有星空的图片',
                  'embedded_at': '2026-10-05T16:56:16.360613+08:00',
                  'sort_order': 0,
                  'min_score': 0.18,
                },
              ],
            },
          },
        ),
      );

      final items = await api.vocabulary();
      expect(items.single.enabled, isFalse);
      expect(items.single.embedded, isTrue);
      // v1.74.1 行级快照：min_score 随条目下发。
      expect(items.single.minScore, 0.18);

      await api.updateVocabulary(1, enabled: true);
      expect(seen.last.method, 'PATCH');
      expect(seen.last.url.path, '/api/settings/tag-vocabulary/1');
      expect(body(seen.last), {'enabled': true});
    });

    test('修改候选：返回 tag_job，min_score 按需提交', () async {
      final api = LibraryApi(
        clientWith(
          (_) => {'data': {'id': 7, 'updated': true, 'tag_job': 'rebind'}},
        ),
      );

      final tagJob = await api.updateVocabulary(7, minScore: 0.25);

      expect(tagJob, 'rebind');
      expect(only().method, 'PATCH');
      expect(body(only()), {'min_score': 0.25});
    });
  });

  group('图集', () {
    test('成员列表：ids 顺序与 manifest_version 都保留', () async {
      final api = LibraryApi(
        clientWith(
          (_) => {
            'data': {
              'ids': [5, 4, 3],
              'cursor': 'next',
              'total': 3,
              'manifest_version': 61,
            },
          },
        ),
      );

      final page = await api.collectionImages(2);

      expect(only().url.path, '/api/collections/2/images');
      expect(only().url.queryParameters['limit'], '200');
      expect(page.ids, [5, 4, 3]);
      expect(page.cursor, 'next');
      expect(page.manifestVersion, 61);
    });

    test('排除列表：v1.74.2 起分页，翻完整个游标', () async {
      final api = LibraryApi(
        clientWith((request) {
          final cursor = request.url.queryParameters['cursor'];
          return cursor == null
              ? {
                  'data': {
                    'ids': [1, 2],
                    'cursor': 'c1',
                    'total': 3,
                    'page': 1,
                    'page_size': 200,
                    'total_pages': 2,
                  },
                }
              : {
                  'data': {
                    'ids': [3],
                    'cursor': null,
                    'total': 3,
                    'page': 2,
                    'page_size': 200,
                    'total_pages': 2,
                  },
                };
        }),
      );

      final ids = await api.collectionExclusions(9);

      expect(seen, hasLength(2));
      expect(seen.first.url.queryParameters['limit'], '200');
      expect(seen.last.url.queryParameters['cursor'], 'c1');
      expect(ids, [1, 2, 3]);
    });

    test('成员列表：page 页码跳页与 cursor 互斥下推', () async {
      final api = LibraryApi(
        clientWith(
          (_) => {
            'data': {
              'ids': [7],
              'cursor': null,
              'total': 1,
              'manifest_version': 61,
              'page': 3,
              'page_size': 200,
              'total_pages': 4,
            },
          },
        ),
      );

      final page = await api.collectionImages(2, page: 3);

      expect(only().url.queryParameters['page'], '3');
      expect(only().url.queryParameters.containsKey('cursor'), isFalse);
      expect(page.page, 3);
      expect(page.pageSize, 200);
      expect(page.totalPages, 4);
    });

    test('取消分组要显式提交 group_name: null', () async {
      final api = LibraryApi(clientWith((_) => {'data': <String, Object?>{}}));

      await api.patchCollection(2, clearGroup: true);

      expect(only().method, 'PATCH');
      expect(body(only()).containsKey('group_name'), isTrue);
      expect(body(only())['group_name'], isNull);
    });
  });

  group('扫描与运行参数', () {
    test('服务状态：解析版本 / 规模 / 模型 / 失败数汇总', () async {
      final api = SystemApi(
        clientWith(
          (_) => {
            'data': {
              'status': 'degraded',
              'version': '1.57',
              'uptime_s': 10006,
              'checks': {
                'database': {'ok': true},
                'embedding': {
                  'loaded': true,
                  'backend': 'onnx',
                  'dim': 768,
                  'concurrency': 2,
                },
                'images': {'active': 57923},
                'processing': {'busy': true},
                'scan': {'running': false},
                'pipeline': {
                  'color': {'failed': 1},
                  'embedding': {'failed': 9},
                  'tag': {'failed': 0},
                },
              },
            },
          },
        ),
      );

      final health = await api.health();

      expect(only().url.path, '/api/health');
      expect(health.ok, isFalse);
      expect(health.version, '1.57');
      expect(health.imagesActive, 57923);
      expect(health.embeddingLoaded, isTrue);
      expect(health.embeddingDim, 768);
      expect(health.processingBusy, isTrue);
      expect(health.scanRunning, isFalse);
      expect(health.pipelineFailed, 10);
      expect(health.uptimeLabel, '2 小时 46 分');
    });

    test('服务状态：checks 缺字段时不炸（旧版后端）', () async {
      final api = SystemApi(
        clientWith(
          (_) => {
            'data': {'status': 'ok', 'version': '1.0'},
          },
        ),
      );

      final health = await api.health();

      expect(health.ok, isTrue);
      expect(health.imagesActive, isNull);
      expect(health.pipelineFailed, 0);
      expect(health.uptimeLabel, '—');
    });

    test('触发扫描：不带 root 时不下发 root_id（= 全部启用根目录）', () async {
      final api = SystemApi(clientWith((_) => {'data': <String, Object?>{}}));

      await api.triggerScan();
      expect(only().url.path, '/api/scan/trigger');
      expect(body(only()), <String, Object?>{});

      await api.triggerScan(rootId: 3);
      expect(body(seen.last), {'root_id': 3});
    });

    test('扫描状态：job 是对象（不是裸 id）+ 5 段计数 + ETA 解析', () async {
      final api = SystemApi(
        clientWith(
          (_) => {
            'data': {
              'job': {
                'id': 4,
                'stage': 'scanning',
                'status': 'running',
                'trigger_type': 'manual',
                'root_id': null,
                'started_at': '2026-10-18T10:35:00Z',
              },
              'scan': {'scanned': 100, 'added': 2, 'updated': 1, 'missing': 0},
              'processing': {
                'color': {'pending': 3, 'done': 97, 'failed': 1},
                'embedding': {'pending': 20, 'done': 80, 'failed': 0},
                'tag': {'pending': 9, 'done': 91, 'failed': 0},
                'eta_seconds': 125,
              },
              'finalizing': {'total': 2, 'recomputed': 1},
              'elapsed_seconds': 60,
              'updated_at': '2026-10-18T10:36:02.926663445Z',
            },
          },
        ),
      );

      final status = await api.scanStatus();

      // 回归：job 以前按 num 解析，后端给对象时整页卡死。
      expect(status.job?.id, 4);
      expect(status.job?.stage, 'scanning');
      expect(status.job?.statusLabel, '进行中');
      expect(status.scanning, isTrue);
      expect(status.busy, isTrue);
      expect(status.color.failed, 1);
      expect(status.processingTotal.pending, 32);
      expect(status.etaSeconds, 125);
      expect(status.elapsedSeconds, 60);
      expect(status.finalizeDone, 1);
    });

    test('运行参数：schema 驱动解析 min / max / 单位', () async {
      final api = SystemApi(
        clientWith(
          (_) => {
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
                  'key': 'model_preload_on_start',
                  'type': 'boolean',
                  'default': false,
                  'description': '启动时预加载模型',
                },
              ],
            },
          },
        ),
      );

      final fields = await api.appSettingsSchema();

      expect(fields, hasLength(2));
      expect(fields.first.isInt, isTrue);
      expect(fields.first.min, 1);
      expect(fields.first.max, 64);
      expect(fields.last.isBool, isTrue);
    });

    test('浏览设置：exclude 与七因子往返一致', () async {
      final api = SystemApi(
        clientWith(
          (_) => {
            'data': {
              'factors': {
                'alpha': 1.1,
                'beta': 1,
                'gamma': 0.5,
                'delta': 0.3,
                'epsilon': 0.65,
                'zeta': 0.8,
                'eta': 1,
              },
              'dislike_threshold': 0.85,
              'window_size': 0,
              'exclude': {
                'orientation': ['portrait'],
              },
              'updated_at': '2026-10-18T16:28:16.246011+08:00',
            },
          },
        ),
      );

      final settings = await api.browseSettings();
      expect(settings.factors.alpha, closeTo(1.1, 1e-9));
      expect(settings.exclude.orientation, ['portrait']);
      expect(settings.exclude.activeCount, 1);
      expect(settings.exclude.summary, contains('portrait'));

      await api.updateBrowseSettings(
        factors: const BrowseFactors(alpha: 2),
        dislikeThreshold: 0.9,
      );
      final sent = body(seen.last);
      expect(seen.last.method, 'PUT');
      expect(sent['dislike_threshold'], 0.9);
      expect((sent['factors'] as Map)['alpha'], 2);
      expect(sent.containsKey('exclude'), isFalse);
    });
  });

  group('筛选条件 JSON', () {
    test('字段内是或、字段间是与，空字段不下发', () {
      const condition = FilterCondition(
        tags: ['海边', '日落'],
        orientation: ['landscape', 'wide'],
        formats: ['jpg', 'heic'],
        isAnimated: false,
      );

      expect(condition.activeCount, 4);
      expect(condition.toJson(), {
        'tags': ['海边', '日落'],
        'orientation': ['landscape', 'wide'],
        'is_animated': false,
        'formats': ['jpg', 'heic'],
      });
      expect(condition.summary, contains('海边'));
    });

    test('往返：toJson → fromJson 保持条件', () {
      final condition = FilterCondition(
        colors: const ColorCondition(
          categories: ['white'],
          hueRanges: [
            [0, 20],
          ],
          temperature: ['warm'],
        ),
        dateFrom: DateTime(2024, 1, 1),
        dateTo: DateTime(2024, 12, 31),
        roots: [1, 2],
        pathContains: '海边',
      );

      final restored = FilterCondition.fromJson(condition.toJson());

      expect(restored.colors!.categories, ['white']);
      expect(restored.colors!.hueRanges, [
        [0, 20],
      ]);
      expect(restored.colors!.temperature, ['warm']);
      expect(restored.roots, [1, 2]);
      expect(restored.pathContains, '海边');
      expect(restored.dateFrom, DateTime(2024, 1, 1));
      expect(restored.activeCount, condition.activeCount);
    });
  });
}
