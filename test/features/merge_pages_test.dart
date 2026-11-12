import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/merge/folder_groups_page.dart';
import 'package:imagopact/features/merge/merge_jobs_page.dart';
import 'package:imagopact/features/merge/merge_plan_page.dart';

/// 目录聚合与文件夹合并页（后端文档《目录对聚合与文件夹合并需求文档.md》）。
void main() {
  late List<http.Request> calls;

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Map<String, dynamic> foldersData() => {
    'items': [
      {
        'index': 1,
        'sets': [
          {
            'dir': '/photos/旅行/2024',
            'files': 300,
            'bytes': 3006477107,
            'subdirs': 1,
            'only_files': 5,
          },
          {
            'dir': '/backup/2024/旅行',
            'files': 298,
            'bytes': 3014656000,
            'subdirs': 0,
            'only_files': 3,
          },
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
      },
    ],
    'total': 1,
    'limit': 20,
    'offset': 0,
    'threshold': 2,
    'min_shared': 3,
    'min_coverage': 0.6,
    'phash_total': 70182,
    'phash_missing': 0,
    'updated_at': '2026-10-25T12:00:00Z',
  };

  Map<String, dynamic> planData() => {
    'dirs': ['/photos/旅行/2024', '/backup/2024/旅行'],
    'primary': 0,
    'threshold': 2,
    'output_name': '2024',
    'name_candidates': ['2024', '2024 - 旅行'],
    'output_dir': '/merge/2024',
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
        'index': 0,
        'winner': 1,
        'max_distance': 1,
        'exact': false,
        'keep_id': 9021,
        'keep_all': false,
        'user_keep': false,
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
            'keep': false,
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
            'keep': true,
          },
        ],
      },
    ],
    'unmatched': const <Map<String, dynamic>>[],
    'degraded': false,
    'warnings': const <String>[],
  };

  Map<String, dynamic> jobsData() => {
    'items': [
      {
        'id': 7,
        'status': 'running',
        'output_name': '2024',
        'output_dir': '/merge/2024',
        'dirs': ['/photos/旅行/2024', '/backup/2024/旅行'],
        'primary': 0,
        'threshold': 2,
        'plan_hash': '9c1f',
        'total_files': 303,
        'total_bytes': 3417308160,
        'copied_files': 100,
        'copied_bytes': 1024,
        'failed_files': 0,
        'cancel_requested': false,
        'created_at': '2026-10-25T12:00:00Z',
      },
    ],
    'total': 1,
    'limit': 20,
    'offset': 0,
  };

  ApiClient clientWith() => ApiClient(
    baseUrl: 'http://nas:8082',
    token: 'ipt_secret',
    httpClient: MockClient((request) async {
      calls.add(request);
      final path = request.url.path;
      if (path == '/api/images/duplicates/folders') {
        return json({'data': foldersData()});
      }
      if (path == '/api/images/merge/plan') {
        return json({'data': planData()});
      }
      if (path == '/api/images/merge/jobs' && request.method == 'POST') {
        return json({
          'data': {
            'id': 7,
            'status': 'running',
            'output_name': '2024',
            'total_files': 303,
          },
        }, 202);
      }
      if (path == '/api/images/merge/jobs' && request.method == 'GET') {
        return json({'data': jobsData()});
      }
      if (path.endsWith('/cancel')) {
        return json({
          'data': {'id': 7, 'status': 'running', 'cancel_requested': true},
        });
      }
      if (request.method == 'DELETE') {
        return json({'data': {'ok': true}});
      }
      return json({'error': {'code': 'not_found'}}, 404);
    }),
  );

  Future<void> pump(WidgetTester tester, Widget home) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(clientWith())],
        child: MaterialApp(theme: buildAppTheme(), home: home),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() => calls = []);

  testWidgets('目录聚合页：拉目录组、展示目录与配对关系', (tester) async {
    await pump(tester, const MergeFolderGroupsPage());

    final req = calls.firstWhere(
      (c) => c.url.path == '/api/images/duplicates/folders',
    );
    expect(req.url.queryParameters['threshold'], '2');
    expect(req.url.queryParameters['min_shared'], '3');
    expect(req.url.queryParameters['min_coverage'], '0.6');

    expect(find.text('共 1 个目录组'), findsOneWidget);
    expect(find.text('第 1 组'), findsOneWidget);
    expect(find.text('2024'), findsWidgets);
    expect(find.textContaining('配对 295 张'), findsOneWidget);
    expect(find.textContaining('源 598 张 → 产物 303 张'), findsOneWidget);
    expect(find.text('合并预览'), findsOneWidget);
  });

  testWidgets('合并预览：预览出统计与簇，再创建任务（带 plan_hash）', (tester) async {
    await pump(
      tester,
      const MergePlanPage(
        dirs: ['/photos/旅行/2024', '/backup/2024/旅行'],
        suggestedName: '2024',
      ),
    );

    // 没预览前不能执行。
    final execute = find.widgetWithText(FilledButton, '开始合并');
    expect(tester.widget<FilledButton>(execute).onPressed, isNull);

    await tester.tap(find.widgetWithText(OutlinedButton, '预览'));
    await tester.pumpAndSettle();

    final planReq = calls.firstWhere((c) => c.url.path == '/api/images/merge/plan');
    final body = jsonDecode(planReq.body) as Map<String, dynamic>;
    expect(body['dirs'], ['/photos/旅行/2024', '/backup/2024/旅行']);
    expect(body['output_name'], '2024');
    expect(body['primary'], 0);

    expect(find.text('预览结果'), findsOneWidget);
    expect(find.textContaining('598 张'), findsWidgets);
    expect(find.textContaining('/merge/2024'), findsWidgets);

    // 簇预览分页展示（不截断前 20），滚到它再断言。
    await tester.scrollUntilVisible(
      find.textContaining('簇预览'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    // mock 只带 1 个簇：单页展示（真实响应是全量簇列表，按 12 个/页分页）。
    expect(find.textContaining('簇预览（第 1 / 1 页 · 共 1 个）'), findsOneWidget);
    expect(find.text('相似 1'), findsOneWidget);
    expect(find.textContaining('2 份 · #0'), findsOneWidget);
    expect(find.text('整组保留'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '开始合并'));
    await tester.pumpAndSettle();

    final jobReq = calls.firstWhere(
      (c) => c.url.path == '/api/images/merge/jobs' && c.method == 'POST',
    );
    final jobBody = jsonDecode(jobReq.body) as Map<String, dynamic>;
    expect(jobBody['plan_hash'], '9c1f');
  });

  testWidgets('合并任务页：展示进度，可取消', (tester) async {
    await pump(tester, const MergeJobsPage());

    expect(find.text('#7 · 2024'), findsOneWidget);
    expect(find.text('执行中'), findsOneWidget);
    expect(find.textContaining('已复制 100 / 303 张'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();

    expect(
      calls.any((c) => c.url.path == '/api/images/merge/jobs/7/cancel'),
      isTrue,
    );
  });
}
