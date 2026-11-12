import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/indexing/indexing_page.dart';

/// 索引页的回归用例：`/api/scan/status` 的 `job` 是对象，
/// 以前按数字解析会在 fromJson 抛 TypeError，页面就永远停在转圈。
void main() {
  ApiClient clientWith(
    Map<String, Object?> Function(String path) body, {
    List<String>? log,
  }) {
    final client = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        log?.add(path);
        return http.Response.bytes(
          utf8.encode(jsonEncode({'data': body(path)})),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(client.close);
    return client;
  }

  Future<void> pump(
    WidgetTester tester,
    ApiClient api, {
    bool active = false,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        // active 默认 false：避免周期定时器让 pumpAndSettle 超时；
        // 验证轮询行为时传 true，用 pump(Duration) 手动推进。
        child: MaterialApp(
          theme: buildAppTheme(),
          home: IndexingPage(active: active),
        ),
      ),
    );
    // 扫描阶段用的是不确定进度条（无限动画），不能 pumpAndSettle。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
  }

  Map<String, Object?> scanStatus() => {
    'job': {
      'id': 5,
      'stage': 'scanning',
      'status': 'running',
      'trigger_type': 'manual',
      'root_id': null,
      'started_at': '2026-10-19T00:42:13+08:00',
    },
    'scan': {'scanned': 8920, 'added': 0, 'updated': 0, 'missing': 0},
    'processing': {
      'color': {'pending': 0, 'done': 57922, 'failed': 1},
      'embedding': {'pending': 1, 'done': 57913, 'failed': 9},
      'tag': {'pending': 19, 'done': 57904, 'failed': 0},
    },
    'finalizing': {'total': 0, 'recomputed': 0},
    'elapsed_seconds': 125,
    'eta_seconds': 3600,
    'updated_at': '2026-10-19T00:44:00+08:00',
  };

  /// 任务已停下的状态：所有计数器 pending 归零、没有 running job。
  Map<String, Object?> idleStatus() => {
    'job': {
      'id': 5,
      'stage': 'scanning',
      'status': 'success',
      'trigger_type': 'manual',
      'root_id': null,
    },
    'scan': {'scanned': 8920, 'added': 0, 'updated': 0, 'missing': 0},
    'processing': {
      'color': {'pending': 0, 'done': 57922, 'failed': 1},
      'embedding': {'pending': 0, 'done': 57914, 'failed': 9},
      'tag': {'pending': 0, 'done': 57923, 'failed': 0},
    },
    'finalizing': {'total': 0, 'recomputed': 0},
    'updated_at': '2026-10-19T00:45:00+08:00',
  };

  Map<String, Object?> okBody(String path) => switch (path) {
    '/api/scan/status' => scanStatus(),
    '/api/scan/jobs' => {'jobs': <Object?>[]},
    '/api/scan/roots' => {'roots': <Object?>[]},
    '/api/process-jobs' => {'jobs': <Object?>[]},
    _ => {'items': <Object?>[], 'total': 0},
  };

  testWidgets('job 是对象时正常渲染进度，不再卡在加载圈', (tester) async {
    await pump(tester, clientWith(okBody));

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('正在扫描文件'), findsOneWidget);
    expect(find.textContaining('任务 #5'), findsOneWidget);
    expect(find.text('分阶段进度'), findsOneWidget);
    expect(find.textContaining('已扫描 8920'), findsOneWidget);
  });

  testWidgets('分阶段进度显示后端新增字段：感知哈希与跳过计数', (tester) async {
    await pump(
      tester,
      clientWith(
        (path) => path == '/api/scan/status'
            ? {
                ...scanStatus(),
                'scan': {
                  'scanned': 8920,
                  'added': 12,
                  'updated': 3,
                  'skipped': 45,
                  'missing': 0,
                },
                'processing': {
                  'color': {'pending': 0, 'done': 100, 'failed': 0},
                  'phash': {'pending': 0, 'done': 100, 'failed': 0},
                  'embedding': {'pending': 4, 'done': 96, 'failed': 0},
                  'tag': {'pending': 0, 'done': 100, 'failed': 0},
                  'total': 100,
                },
              }
            : okBody(path),
      ),
    );

    // v1.71.0 的处理阶段是四段（色彩 / 感知哈希 / 向量 / 打标）。
    expect(find.text('感知哈希'), findsOneWidget);
    // v1.72.1 的 skipped：扫到但未入库的文件数。
    expect(find.textContaining('跳过 45'), findsOneWidget);
  });

  testWidgets('状态解析失败时给出错误提示，而不是一直转圈', (tester) async {
    await pump(
      tester,
      clientWith(
        (path) => path == '/api/scan/status'
            // scan 本应是对象，这里故意给字符串触发解析异常。
            ? {...scanStatus(), 'scan': 'boom'}
            : okBody(path),
      ),
    );

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('解析失败'), findsOneWidget);
  });

  testWidgets('取消请求发出后显示「取消中…」，任务真停下才恢复', (tester) async {
    var busy = true;
    await pump(
      tester,
      clientWith(
        (path) => switch (path) {
          '/api/scan/status' => busy ? scanStatus() : idleStatus(),
          '/api/scan/jobs' => {'jobs': <Object?>[]},
          '/api/scan/roots' => {'roots': <Object?>[]},
          '/api/process-jobs' => {'jobs': <Object?>[]},
          _ => {'items': <Object?>[], 'total': 0},
        },
      ),
      active: true,
    );

    expect(find.widgetWithText(OutlinedButton, '取消扫描'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '取消扫描'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '取消扫描'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 后端还在把手里这批跑完：按钮变「取消中…」并禁点，标题也换掉。
    expect(find.text('取消扫描'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '取消中…'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '取消中…'))
          .onPressed,
      isNull,
      reason: '取消在飞时不能重复提交',
    );
    expect(find.text('已提交取消 · 当前批次跑完即停'), findsOneWidget);

    // 下一拍轮询拿到「已停下」→ 回到普通状态（取消扫描按钮禁用，因为没有任务）。
    busy = false;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('取消中…'), findsNothing);
    expect(find.text('空闲 · 没有正在进行的任务'), findsOneWidget);
  });

  testWidgets('取消请求没送达后端：确认窗口过后恢复按钮，不再永久锁死', (tester) async {
    // 模拟网络异常 / 后端挂了：后端一直 busy，任务列表永远没有
    // cancel_requested —— 修复前这里会永远停在「取消中…」。
    var statusCalls = 0;
    await pump(
      tester,
      clientWith((path) {
        if (path == '/api/scan/status') {
          statusCalls++;
          return scanStatus();
        }
        return switch (path) {
          '/api/scan/jobs' => {'jobs': <Object?>[]},
          '/api/scan/roots' => {'roots': <Object?>[]},
          '/api/process-jobs' => {'jobs': <Object?>[]},
          _ => {'items': <Object?>[], 'total': 0},
        };
      }),
      active: true,
    );

    await tester.tap(find.widgetWithText(OutlinedButton, '取消扫描'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '取消扫描'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.widgetWithText(OutlinedButton, '取消中…'), findsOneWidget);

    // 窗口内（15s）的轮询：后端仍未确认，按钮保持禁用、界面不乱动。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(statusCalls, greaterThan(2), reason: '窗口内轮询确实跑过');
    expect(find.widgetWithText(OutlinedButton, '取消中…'), findsOneWidget);

    // 超窗后的第一拍轮询：判定请求未送达 → 恢复按钮并提示。
    // 轮询 timer 从 initState 起算（3s 周期），点击在 ~0.2s，所以
    // 15s 那一拍相对点击只有 14.8s（未到窗口），下一拍 18s 才超窗。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('取消中…'), findsNothing);
    expect(
      find.widgetWithText(OutlinedButton, '取消扫描'),
      findsOneWidget,
      reason: '取消没送达时必须能重新点取消',
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '取消扫描'))
          .onPressed,
      isNotNull,
      reason: '后端未确认时取消按钮应恢复可点',
    );
    expect(find.text('取消请求未生效（后端未确认），已恢复操作，可重试取消'), findsOneWidget);
  });

  testWidgets('任务跑完的那一拍补拉根目录与失败明细', (tester) async {
    var busy = true;
    final log = <String>[];
    await pump(
      tester,
      clientWith(
        (path) => switch (path) {
          '/api/scan/status' => busy ? scanStatus() : idleStatus(),
          '/api/scan/jobs' => {'jobs': <Object?>[]},
          '/api/scan/roots' => {'roots': <Object?>[]},
          '/api/process-jobs' => {'jobs': <Object?>[]},
          _ => {'items': <Object?>[], 'total': 0},
        },
        log: log,
      ),
      active: true,
    );

    int count(String path) => log.where((p) => p == path).length;
    final rootsAtStart = count('/api/scan/roots');
    expect(rootsAtStart, 1, reason: '首屏只从 _refreshAll 取一次');

    // 还在跑：常规轮询不含 roots。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));
    expect(count('/api/scan/roots'), rootsAtStart);

    // 跑完了：补一次 roots + 失败明细。
    busy = false;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));
    expect(count('/api/scan/roots'), rootsAtStart + 1);
  });

  testWidgets('扫描任务：一键清空（运行中的先取消，再逐条删除）', (tester) async {
    final calls = <String>[];
    final jobs = <Map<String, Object?>>[
      {'id': 5, 'stage': 'scanning', 'status': 'running'},
      {'id': 6, 'stage': 'processing', 'status': 'success'},
      {'id': 7, 'stage': 'processing', 'status': 'failed'},
    ];
    final api = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        calls.add('${request.method} $path');
        final Object data = switch (path) {
          '/api/scan/status' => scanStatus(),
          '/api/scan/jobs' => {'jobs': jobs},
          '/api/scan/roots' => {'roots': <Object?>[]},
          '/api/process-jobs' => {'jobs': <Object?>[]},
          _ when request.method == 'DELETE' => {'deleted': true},
          _ => {'items': <Object?>[], 'total': 0},
        };
        return http.Response.bytes(
          utf8.encode(jsonEncode({'data': data})),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(api.close);

    await pump(tester, api);
    // 任务卡片在页面下半部分，ListView 只构建可见子项，先滚过去。
    await tester.dragUntilVisible(
      find.text('清空全部'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await tester.pump();

    await tester.tap(find.text('清空全部'));
    await tester.pump();
    expect(find.textContaining('共 3 条记录'), findsOneWidget);
    expect(find.textContaining('1 条正在运行'), findsOneWidget);

    await tester.tap(find.text('清空'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      calls,
      containsAll([
        'POST /api/scan/jobs/5/cancel', // 运行中的先取消
        'DELETE /api/scan/jobs/5',
        'DELETE /api/scan/jobs/6',
        'DELETE /api/scan/jobs/7',
      ]),
    );
    expect(
      calls.where((c) => c.startsWith('POST /api/scan/jobs/')).length,
      1,
      reason: '已结束的任务不需要取消',
    );
    expect(find.textContaining('已清空 3 条任务记录'), findsOneWidget);
  });

  /// 任务结束后的真实返回（后端 1.70 实测）：`job` 为 null、`scan` 计数全部归零，
  /// 但 `/api/scan/jobs` 里仍留着这一轮的 scanned_count。
  Map<String, Object?> finishedIdleStatus() => {
    'job': null,
    'scan': {
      'scanned': 0,
      'added': 0,
      'updated': 0,
      'missing': 0,
      'moved': 0,
      'deleted': 0,
    },
    'processing': {
      'color': {'pending': 0, 'done': 68170, 'failed': 1},
      'embedding': {'pending': 0, 'done': 68161, 'failed': 10},
      'tag': {'pending': 0, 'done': 68161, 'failed': 0},
    },
    'finalizing': {'total': 0, 'recomputed': 0},
    'updated_at': '2026-10-24T14:00:00+08:00',
  };

  Map<String, Object?> job20() => {
    'id': 20,
    'root_id': null,
    'trigger_type': 'manual',
    'status': 'success',
    'stage': 'finalizing',
    'cancel_requested': false,
    'scanned_count': 68174,
    'added_count': 0,
    'updated_count': 0,
    'missing_count': 0,
    'moved_count': 0,
    'deleted_count': 0,
    'metadata_count': 68171,
    'embedded_count': 68161,
    'tagged_count': 68161,
    'failed_count': 10,
    'error_message': '',
    'started_at': '2026-10-24T13:47:48+08:00',
    'finished_at': '2026-10-24T13:48:29+08:00',
  };

  testWidgets('任务结束后 scan 计数归零：扫描行回退到最近一次任务', (tester) async {
    await pump(
      tester,
      clientWith(
        (path) => switch (path) {
          '/api/scan/status' => finishedIdleStatus(),
          '/api/scan/jobs' => {
            'jobs': [job20()],
          },
          '/api/scan/roots' => {'roots': <Object?>[]},
          '/api/process-jobs' => {'jobs': <Object?>[]},
          _ => {'items': <Object?>[], 'total': 0},
        },
      ),
    );

    expect(find.text('空闲 · 没有正在进行的任务'), findsOneWidget);
    // 副标题指回最近一次任务，而不是空着。
    expect(find.textContaining('最近任务 #20'), findsOneWidget);
    // 关键回归：不能被 status 的 0 覆盖掉历史里的真实计数。
    expect(find.textContaining('已扫描 68174'), findsOneWidget);
    expect(find.textContaining('已扫描 0'), findsNothing);
  });

  testWidgets('从没扫描过：扫描行显示「从未扫描」，不显示「已扫描 0」', (tester) async {
    await pump(
      tester,
      clientWith(
        (path) => switch (path) {
          '/api/scan/status' => finishedIdleStatus(),
          '/api/scan/jobs' => {'jobs': <Object?>[]},
          '/api/scan/roots' => {'roots': <Object?>[]},
          '/api/process-jobs' => {'jobs': <Object?>[]},
          _ => {'items': <Object?>[], 'total': 0},
        },
      ),
    );

    expect(find.text('从未扫描'), findsOneWidget);
    expect(find.text('暂无扫描记录'), findsOneWidget);
    expect(find.textContaining('已扫描 0'), findsNothing);
  });

  // v1.72.12：任务类型新增 phash，失败明细新增 state=skipped（跳过）。
  // 跳过项不是失败，但不会自愈——必须能看到、能筛、能在重试时一并复位。
  testWidgets('失败明细：汇总分类型，明细带错误详情与重试排期', (tester) async {
    final queries = <String>[];
    final api = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/tasks/failures') {
          queries.add(request.url.query.toString());
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'data': {
                  'items': [
                    {
                      'image_id': 11,
                      'task_type': 'phash',
                      'file_path': '/photos/a.jpg',
                      'last_error': '魔数校验未通过',
                      'attempts': 3,
                      'retryable': false,
                      'updated_at': '2026-10-25T10:00:00Z',
                    },
                    {
                      'image_id': 12,
                      'task_type': 'embedding',
                      'file_path': '/photos/b.jpg',
                      'last_error': 'ONNX 推理超时',
                      'attempts': 2,
                      'retryable': true,
                      'next_retry_at': '2026-10-25T10:05:00Z',
                      'updated_at': '2026-10-25T10:00:00Z',
                    },
                  ],
                  'total': 2,
                  'summary': {
                    'total': 4,
                    'metadata': 0,
                    'color': 1,
                    'phash': 2,
                    'embedding': 1,
                    'tag': 0,
                  },
                  'cursor': null,
                },
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/status') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': idleStatus()})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/jobs' || path == '/api/process-jobs') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': {'jobs': <Object?>[]}})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/roots') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': {'roots': <Object?>[]}})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response.bytes(
          utf8.encode(jsonEncode({'data': <Object?>[]})),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(api.close);
    await pump(tester, api);

    // 失败明细卡片在页面下方（ListView 懒构建），滚到它再断言。
    await tester.scrollUntilVisible(
      find.textContaining('元数据 0'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    // 汇总行按类型分计数（含新增的 phash 类型）。
    expect(find.textContaining('感知哈希 2'), findsOneWidget);
    // 明细行展示错误详情、「最近更新」时间，可自动重试的项带下次重试排期。
    expect(find.textContaining('魔数校验未通过'), findsOneWidget);
    expect(find.textContaining('ONNX 推理超时'), findsOneWidget);
    expect(find.textContaining('最近更新 2026-10-25'), findsNWidgets(2));
    expect(find.textContaining('下次重试'), findsOneWidget);
    // 明细行仍带任务类型 chip 与「已停止重试 / 将自动重试」。
    expect(find.textContaining('已停止重试'), findsOneWidget);
    expect(find.textContaining('将自动重试'), findsOneWidget);
  });

  testWidgets('未入库文件：显示最近一次已结束任务的明细，带原因与分页', (tester) async {
    final queries = <String>[];
    final api = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/scan/skipped') {
          queries.add(request.url.query.toString());
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'data': {
                  'items': [
                    {
                      'id': 1,
                      'scan_job_id': 9,
                      'file_path': '/nas/photos/broken.jpg',
                      'reason': 'corrupt',
                      'detail': '扩展名是 jpg 但魔数不匹配',
                      'created_at': '2026-10-26T09:30:00Z',
                    },
                    {
                      'id': 2,
                      'scan_job_id': 9,
                      'file_path': '/nas/photos/locked.jpg',
                      'reason': 'error',
                      'detail': 'open: 文件被占用',
                      'created_at': '2026-10-26T09:30:01Z',
                    },
                  ],
                  'total': 2,
                  'skipped_count': 12,
                  'truncated': false,
                  'scan_job_id': 9,
                  'scan_job_status': 'success',
                  'detail_incomplete': false,
                  'cursor': null,
                },
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/status') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': idleStatus()})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/jobs' || path == '/api/process-jobs') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': {'jobs': <Object?>[]}})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/roots') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': {'roots': <Object?>[]}})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response.bytes(
          utf8.encode(jsonEncode({'data': <Object?>[]})),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(api.close);
    await pump(tester, api);

    // 未入库文件卡片在页面下方（ListView 懒构建），滚到它再断言。
    await tester.scrollUntilVisible(
      find.text('未入库文件'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    // 副标题：任务与状态来自响应（便捷入口自己挑最近一次已结束任务），
    // 计数用 skipped_count（永远准确）。
    expect(find.textContaining('任务 #9'), findsOneWidget);
    expect(find.textContaining('已完成'), findsOneWidget);
    expect(find.textContaining('未入库 12'), findsOneWidget);
    // 明细行：路径 + 具体原因 + 记录时间 + 原因类别 chip。
    expect(find.text('/nas/photos/broken.jpg'), findsOneWidget);
    expect(find.textContaining('魔数不匹配'), findsOneWidget);
    expect(find.textContaining('文件被占用'), findsOneWidget);
    expect(find.textContaining('记录于 2026-10-26'), findsNWidgets(2));
    expect(find.text('损坏'), findsOneWidget);
    expect(find.text('出错'), findsOneWidget);
    // 走便捷入口，分页请求带上了每页条数。
    expect(queries.first, contains('limit=10'));
  });

  testWidgets('未入库文件：老任务只留计数时说明明细缺失，不说「一切正常」', (tester) async {
    final api = ApiClient(
      baseUrl: 'http://nas:8082',
      token: 'secret',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/scan/skipped') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'data': {
                  'items': <Object?>[],
                  'total': 0,
                  'skipped_count': 5,
                  'truncated': false,
                  'scan_job_id': 7,
                  'scan_job_status': 'success',
                  // 任务跑在明细功能（v1.72.13）之前：只有计数没有路径。
                  'detail_incomplete': true,
                  'cursor': null,
                },
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/status') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': idleStatus()})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/jobs' || path == '/api/process-jobs') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': {'jobs': <Object?>[]}})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (path == '/api/scan/roots') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'data': {'roots': <Object?>[]}})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response.bytes(
          utf8.encode(jsonEncode({'data': <Object?>[]})),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(api.close);
    await pump(tester, api);

    await tester.scrollUntilVisible(
      find.text('未入库文件'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    expect(find.textContaining('任务 #7'), findsOneWidget);
    expect(find.textContaining('只记录了 5 条'), findsOneWidget);
    // 不能显示成「这个任务没有未入库的文件」——计数明明有 5 条。
    expect(find.textContaining('没有未入库的文件'), findsNothing);
  });

  testWidgets('未入库文件：没有任何扫描历史时给出空态提示', (tester) async {
    await pump(
      tester,
      clientWith(
        (path) => path == '/api/scan/status'
            ? idleStatus()
            : path == '/api/scan/skipped'
            ? {
                'items': <Object?>[],
                'total': 0,
                'skipped_count': 0,
                'truncated': false,
                'scan_job_id': 0,
                'scan_job_status': '',
                'detail_incomplete': false,
                'cursor': null,
              }
            : okBody(path),
      ),
    );

    await tester.scrollUntilVisible(
      find.text('未入库文件'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    expect(find.textContaining('还没有扫描记录'), findsOneWidget);
  });
}
