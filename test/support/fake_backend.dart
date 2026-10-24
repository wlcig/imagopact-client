import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 模拟「只回 ids + 统一响应格式」的后端契约（前端需求 10. Mock 服务）。
class FakeBackend {
  FakeBackend({
    required this.pages,
    this.batchFails = false,
    this.feedbackStatus = 200,
    this.orientation = 'landscape',
    this.suggestionError,
  });

  /// 每次 suggestion 调用依次返回的 ids 分页。
  final List<List<int>> pages;
  final bool batchFails;
  final int feedbackStatus;
  final String orientation;

  /// suggestion 的失败策略：返回非 null 时用该状态码拒绝本次请求。
  /// `callIndex` 从 1 开始（含本次），`cursor` 是这次带的游标（首页为 null）。
  /// 被拒的请求**不消耗分页**，方便写「坏游标 → 换新的一轮再取」这类用例。
  final int? Function(int callIndex, String? cursor)? suggestionError;

  final List<Uri> suggestionCalls = [];
  final List<List<int>> batchCalls = [];
  final List<Map<String, dynamic>> feedbackCalls = [];

  /// 图集相关请求（列表 / 加入成员 / 新建）：`{method, path, body?}`。
  final List<Map<String, dynamic>> collectionCalls = [];

  /// 非空时 `/api/images/suggestion` 会先等它完成再返回，用来模拟「请求在飞」。
  Completer<void>? suggestionGate;

  int _page = 0;

  http.Client get client => MockClient((request) async {
    final path = request.url.path;
    if (path == '/api/images/suggestion') {
      suggestionCalls.add(request.url);
      final failStatus = suggestionError?.call(
        suggestionCalls.length,
        request.url.queryParameters['cursor'],
      );
      if (failStatus != null && failStatus < 0) {
        // 负数 = 模拟「拿不到响应」（断网 / 连接被拒）。
        throw http.ClientException('connection refused', request.url);
      }
      if (failStatus != null) {
        return _json({
          'error': {'code': 'internal', 'message': '服务内部错误'},
        }, failStatus);
      }
      // 先按调用顺序把分页号取走，再等闸门：否则放行瞬间的先后顺序不确定，
      // 两次请求可能拿到同一页。
      final ids = _page < pages.length ? pages[_page] : <int>[];
      _page++;
      final gate = suggestionGate;
      if (gate != null) await gate.future;
      return _json({
        'data': {'ids': ids, 'cursor': 'c$_page', 'total': ids.length + 1},
      });
    }
    if (path == '/api/images/batch') {
      final ids = ((jsonDecode(request.body) as Map)['ids'] as List)
          .map((e) => (e as num).toInt())
          .toList();
      batchCalls.add(ids);
      // 与真实后端一致：单次最多 200 个 id，超出直接 400。
      // 客户端不分片的话，任何 >200 张的图集都会在图集详情里炸掉。
      if (ids.length > 200) {
        return _json({
          'error': {'code': 'invalid_param', 'message': '一次最多查询 200 个 id'},
        }, 400);
      }
      if (batchFails) {
        return _json({
          'error': {'code': 'internal', 'message': '批量元数据失败'},
        }, 500);
      }
      return _json({
        'data': {
          'items': [
            for (final id in ids) briefJson(id, orientation: orientation),
          ],
        },
      });
    }
    if (path == '/api/feedback' || path.startsWith('/api/feedback/')) {
      feedbackCalls.add({
        'method': request.method,
        'path': path,
        'body': request.body,
      });
      if (feedbackStatus >= 400) {
        return _json({
          'error': {'code': 'invalid_param', 'message': '反馈写入失败'},
        }, feedbackStatus);
      }
      return _json({
        'data': {'image_id': 0, 'feedback': 'like'},
      });
    }
    if (path == '/api/health') {
      return _json({
        'data': {'status': 'ok', 'version': '1.57'},
      });
    }
    // 「加入图集」对话框：列表 → 点一条加入（或就地新建）。
    if (path == '/api/collections' && request.method == 'GET') {
      collectionCalls.add({'method': 'GET', 'path': path});
      return _json({
        'data': {
          'items': [
            {
              'id': 3,
              'name': '夏日',
              'collection_type': 'manual',
              'image_count': 5,
            },
            {
              'id': 5,
              'name': '横图精选',
              'collection_type': 'smart',
              'image_count': 12,
            },
          ],
          'total': 2,
        },
      });
    }
    if (path == '/api/collections' && request.method == 'POST') {
      collectionCalls.add({
        'method': 'POST',
        'path': path,
        'body': request.body,
      });
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'data': {
          'id': 8,
          'name': body['name'],
          'collection_type': 'manual',
          'image_count': (body['image_ids'] as List?)?.length ?? 0,
        },
      });
    }
    if (path.startsWith('/api/collections/') && path.endsWith('/images')) {
      final body = request.body;
      collectionCalls.add({
        'method': request.method,
        'path': path,
        'body': body,
      });
      if (request.method == 'POST') {
        final ids = ((jsonDecode(body) as Map)['ids'] as List?) ?? const [];
        // 同真实后端：加入成员单次最多 200 个。
        if (ids.length > 200) {
          return _json({
            'error': {
              'code': 'invalid_param',
              'message': '一次最多添加 200 个 id',
            },
          }, 400);
        }
      }
      return _json({
        'data': {'ok': true},
      });
    }
    return _json({
      'error': {'code': 'not_found', 'message': path},
    }, 404);
  });

  static Map<String, dynamic> briefJson(
    int id, {
    String orientation = 'landscape',
  }) => {
    'id': id,
    'width': orientation == 'portrait' ? 3024 : 4032,
    'height': orientation == 'portrait' ? 4032 : 3024,
    'orientation': orientation,
    'is_animated': false,
    'dominant_hex': '#C0B8B8',
    'file_size': 1024 * 1024 * 3,
    'ext': 'jpg',
  };

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}
