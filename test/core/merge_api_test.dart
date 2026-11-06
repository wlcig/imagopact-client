import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';

/// v1.72.10–v1.72.12 目录对聚合与文件夹合并接口契约。
///
/// 对应后端文档《目录对聚合与文件夹合并需求文档.md》§3.6 / §4.6 / §5.7。
void main() {
  late List<http.Request> calls;

  ApiClient clientWith(http.Client mock) => ApiClient(
    baseUrl: 'http://nas:8082',
    token: 'secret',
    httpClient: mock,
  );

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Map<String, dynamic> setJson(String dir, {int files = 300, int only = 5}) => {
    'dir': dir,
    'files': files,
    'bytes': 3006477107,
    'subdirs': 1,
    'only_files': only,
  };

  Map<String, dynamic> groupJson() => {
    'index': 1,
    'sets': [
      setJson('/photos/旅行/2024'),
      setJson('/backup/2024/旅行', files: 298, only: 3),
    ],
    'pairs': [
      {
        'a': '/photos/旅行/2024',
        'b': '/backup/2024/旅行',
        'shared': 295,
        'coverage_a': 0.9833,
        'coverage_b': 0.9899,
        'max_distance': 1,
      },
    ],
    'shared_pairs': 295,
    'total_files': 598,
    'total_bytes': 6021133107,
    'output_files': 303,
    'output_bytes': 3417308160,
    'reclaimable_bytes': 2603824947,
    'duplicate_files': 295,
    'merged_clusters': 295,
    'coverage': 0.9833,
    'degraded': false,
    'warnings': const <String>[],
  };

  Map<String, dynamic> planJson() => {
    'dirs': ['/photos/旅行/2024', '/backup/2024/旅行'],
    'primary': 0,
    'threshold': 2,
    'output_name': '2024 旅行',
    'name_candidates': ['2024', '2024 - 旅行'],
    'output_dir': '/merge/2024 旅行',
    'plan_hash': '9c1f',
    'stats': {
      'source_files': 598,
      'source_bytes': 6021133107,
      'output_files': 303,
      'output_bytes': 3417308160,
      'duplicate_files': 295,
      'reclaimable_bytes': 2603824947,
      'cluster_count': 300,
      'merged_clusters': 295,
    },
    'clusters': [
      {
        'winner': 1,
        'max_distance': 1,
        'exact': false,
        'items': [
          {
            'id': 12,
            'set': '/photos/旅行/2024',
            'rel_path': 'a.jpg',
            'dir_index': 0,
            'file_path': '/photos/旅行/2024/a.jpg',
            'file_size': 2488320,
            'width': 4000,
            'height': 3000,
            'distance': 1,
          },
          {
            'id': 9021,
            'set': '/backup/2024/旅行',
            'rel_path': 'Pic/12.jpg',
            'dir_index': 1,
            'file_path': '/backup/2024/旅行/Pic/12.jpg',
            'file_size': 3014656,
            'width': 4000,
            'height': 3000,
            'distance': 0,
          },
        ],
      },
    ],
    'unmatched': [
      {
        'id': 4412,
        'set': '/backup/2024/旅行',
        'rel_path': 'x.jpg',
        'dir_index': 1,
        'file_path': '/backup/2024/旅行/x.jpg',
        'file_size': 1024,
        'width': 100,
        'height': 100,
        'distance': 0,
      },
    ],
    'degraded': false,
    'warnings': const <String>[],
  };

  setUp(() => calls = []);

  group('L1 目录组', () {
    test('默认参数下发，解析目录组 / 图集 / 边', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'data': {
              'items': [groupJson()],
              'total': 7,
              'limit': 20,
              'offset': 0,
              'threshold': 2,
              'min_shared': 3,
              'min_coverage': 0.6,
              'phash_total': 70182,
              'phash_missing': 0,
              'updated_at': '2026-10-25T12:00:00Z',
            },
          });
        }),
      );

      final page = await api.duplicateFolders();

      final q = calls.single.url.queryParameters;
      expect(q['threshold'], '2');
      expect(q['min_shared'], '3');
      expect(q['min_coverage'], '0.6');
      expect(q['limit'], '20');
      expect(q['offset'], '0');

      expect(page.total, 7);
      expect(page.minShared, 3);
      expect(page.minCoverage, 0.6);
      expect(page.phashTotal, 70182);
      expect(page.updatedAt, isNotNull);
      expect(page.hasMore, isTrue);

      final group = page.items.single;
      expect(group.index, 1);
      expect(group.sets.length, 2);
      expect(group.sets.first.basename, '2024');
      expect(group.sets.first.onlyFiles, 5);
      expect(group.pairs.single.shared, 295);
      expect(group.pairs.single.coverageA, closeTo(0.9833, 1e-4));
      expect(group.coverage, closeTo(0.9833, 1e-4));
      expect(group.outputFiles, 303);
      expect(group.reclaimableBytes, 2603824947);
      expect(group.degraded, isFalse);
      // 目录组里的目录就是合并的输入。
      expect(group.dirs, ['/photos/旅行/2024', '/backup/2024/旅行']);
    });

    test('筛选参数按选择下发', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({'data': {'items': const []}});
        }),
      );

      await api.duplicateFolders(
        threshold: 4,
        minShared: 5,
        minCoverage: 0.3,
        limit: 50,
        offset: 40,
      );

      final q = calls.single.url.queryParameters;
      expect(q['threshold'], '4');
      expect(q['min_shared'], '5');
      expect(q['min_coverage'], '0.3');
      expect(q['limit'], '50');
      expect(q['offset'], '40');
    });
  });

  group('L2 合并预览', () {
    test('请求体带目录 / 产物名 / 锚定 / 阈值，解析计划', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({'data': planJson()});
        }),
      );

      final plan = await api.mergePlan(
        dirs: ['/photos/旅行/2024', '/backup/2024/旅行'],
        outputName: '2024 旅行',
        primary: 0,
        threshold: 2,
      );

      final body = jsonDecode(calls.single.body) as Map<String, dynamic>;
      expect(body['dirs'], ['/photos/旅行/2024', '/backup/2024/旅行']);
      expect(body['output_name'], '2024 旅行');
      expect(body['primary'], 0);
      expect(body['threshold'], 2);

      expect(plan.planHash, '9c1f');
      expect(plan.outputDir, '/merge/2024 旅行');
      expect(plan.nameCandidates, ['2024', '2024 - 旅行']);
      expect(plan.stats.sourceFiles, 598);
      expect(plan.stats.outputFiles, 303);
      expect(plan.stats.mergedClusters, 295);
      expect(plan.clusters.length, 1);
      expect(plan.clusters.single.winnerItem?.id, 9021);
      expect(plan.clusters.single.items.length, 2);
      expect(plan.unmatched.single.id, 4412);
      expect(plan.degraded, isFalse);
    });

    test('缺 output_name → 400 带候选名文案', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'error': {
              'code': 'invalid_param',
              'message': '产物目录名不合法: 不能为空（可选名：2024、2024 - 旅行）',
            },
          }, 400);
        }),
      );

      await expectLater(
        api.mergePlan(dirs: ['/a', '/b'], outputName: ''),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 400)
              .having((e) => e.message, 'message', contains('可选名')),
        ),
      );
    });
  });

  group('合并执行', () {
    test('创建任务带 plan_hash，解析 202 的任务体', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'data': {
              'id': 7,
              'status': 'running',
              'output_name': '2024 旅行',
              'output_dir': '/merge/2024 旅行',
              'dirs': ['/photos/旅行/2024', '/backup/2024/旅行'],
              'primary': 0,
              'threshold': 2,
              'plan_hash': '9c1f',
              'total_files': 303,
              'total_bytes': 3417308160,
              'copied_files': 0,
              'copied_bytes': 0,
              'failed_files': 0,
              'cancel_requested': false,
              'created_at': '2026-10-25T12:00:00Z',
            },
          }, 202);
        }),
      );

      final job = await api.createMergeJob(
        dirs: ['/photos/旅行/2024', '/backup/2024/旅行'],
        outputName: '2024 旅行',
        planHash: '9c1f',
        primary: 0,
        threshold: 2,
      );

      final body = jsonDecode(calls.single.body) as Map<String, dynamic>;
      expect(body['plan_hash'], '9c1f');
      expect(body['output_name'], '2024 旅行');

      expect(job.id, 7);
      expect(job.running, isTrue);
      expect(job.totalFiles, 303);
      expect(job.statusLabel, '执行中');
    });

    test('计划已变化 → 409（客户端据此提示重新预览）', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          return json({
            'error': {'code': 'plan_changed', 'message': '计划已变化'},
          }, 409);
        }),
      );

      await expectLater(
        api.createMergeJob(dirs: ['/a', '/b'], outputName: 'x', planHash: 'old'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 409),
        ),
      );
    });

    test('任务列表与详情解析', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          if (request.url.path == '/api/images/merge/jobs') {
            return json({
              'data': {
                'items': [
                  {
                    'id': 7,
                    'status': 'success',
                    'output_name': '2024 旅行',
                    'total_files': 303,
                    'copied_files': 303,
                    'failed_files': 1,
                    'failures': [
                      {
                        'source': '/a/x.jpg',
                        'output': '/merge/2024 旅行/012.jpg',
                        'error': 'permission denied',
                      },
                    ],
                  },
                ],
                'total': 1,
                'limit': 20,
                'offset': 0,
              },
            });
          }
          return json({
            'data': {
              'id': 7,
              'status': 'cancelled',
              'cancel_requested': true,
              'total_files': 303,
              'copied_files': 12,
            },
          });
        }),
      );

      final page = await api.mergeJobs();
      expect(page.total, 1);
      final job = page.items.single;
      expect(job.finished, isTrue);
      expect(job.partial, isTrue, reason: '有失败文件但整体成功 = 部分成功');
      expect(job.failures.single.error, 'permission denied');
      expect(job.statusLabel, '已完成');

      final detail = await api.mergeJob(7);
      expect(detail.status, 'cancelled');
      expect(detail.cancelRequested, isTrue);
      expect(detail.copiedFiles, 12);
      expect(detail.statusLabel, '已取消');
    });

    test('取消与删除任务', () async {
      final api = clientWith(
        MockClient((request) async {
          calls.add(request);
          if (request.method == 'DELETE') {
            return json({'data': {'ok': true}});
          }
          return json({
            'data': {'id': 7, 'status': 'running', 'cancel_requested': true},
          });
        }),
      );

      final job = await api.cancelMergeJob(7);
      expect(job.cancelRequested, isTrue);
      expect(calls.single.method, 'POST');
      expect(calls.single.url.path, '/api/images/merge/jobs/7/cancel');

      await api.deleteMergeJob(7);
      expect(calls.last.method, 'DELETE');
      expect(calls.last.url.path, '/api/images/merge/jobs/7');
    });
  });
}
