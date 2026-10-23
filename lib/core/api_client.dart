import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// 后端错误信封（`{"error":{"code","message"}}`）对应的异常。
class ApiException implements Exception {
  ApiException(
    this.code,
    this.message, {
    this.statusCode,
    this.detail,
    this.traceId,
  });

  final String code;
  final String message;
  final int? statusCode;

  /// 后端 v1.59 起的 `error.detail`：**底层原因原文**（不含堆栈），
  /// 例如「解码图片失败: unexpected EOF」「cwebp: not found」。
  /// 老后端没有这个字段，为 null。
  final String? detail;

  /// 与响应头 `X-Trace-Id` 同值，服务端日志按它一一对应（v1.59）。
  final String? traceId;

  /// 网络层不可达（连不上 / 超时），与业务错误区分开，便于 UI 提示。
  bool get isNetworkIssue => code == _networkCode;

  static const _networkCode = 'network_unreachable';

  factory ApiException.network(String message) =>
      ApiException(_networkCode, message);

  /// 面向用户的错误文案：把后端给的底层原因补在 message 后面。
  ///
  /// 4xx/5xx 的 `message` 是一句人话（「生成缩略图失败」），真因在 `detail`；
  /// 直接在提示里带出来，用户截图反馈就能定位，不必再翻服务端日志。
  String get display {
    final base = message.isEmpty ? code : message;
    final extra = detail?.trim();
    if (extra == null || extra.isEmpty || base.contains(extra)) return base;
    return '$base｜$extra';
  }

  @override
  String toString() => display;
}

/// 把任意异常收敛成可展示的 [ApiException]。
///
/// 页面里只写 `on ApiException` 是不够的：模型强转（`json['id'] as num`）
/// 抛的是 `TypeError`、时间解析抛 `FormatException`，它们不是 [ApiException]，
/// 会直接穿透到 zone（release 下静默），而页面的 `_loading` 会停在 true ——
/// 表现就是整页永久空白、连错误提示和重试按钮都出不来。
///
/// 用法：`on Object catch (e) { _failure = toApiException(e); }`
ApiException toApiException(Object error) {
  if (error is ApiException) return error;
  return ApiException('parse_error', '数据解析失败，请重试（${error.runtimeType}）');
}

/// 出图接口的一页结果（列表类接口只回 ids，见后端需求文档 10.1-2）。
class SuggestionPage {
  const SuggestionPage({
    required this.ids,
    required this.cursor,
    required this.total,
  });

  final List<int> ids;
  final String? cursor;
  final int total;

  factory SuggestionPage.fromJson(Map<String, dynamic> json) => SuggestionPage(
    ids: ((json['ids'] as List?) ?? const [])
        .map((e) => (e as num).toInt())
        .toList(),
    cursor: json['cursor'] as String?,
    total: (json['total'] as num?)?.toInt() ?? 0,
  );
}

/// 后端 REST 客户端：统一响应格式（成功只有 `data`，失败只有 `error`）。
class ApiClient {
  ApiClient({
    required String baseUrl,
    required String token,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 12),
  }) : _root = _normalize(baseUrl),
       // ignore: prefer_initializing_formals — 字段私有，命名参数不能同名初始化
       _token = token,
       _http = httpClient ?? http.Client();

  final String _root;
  final String _token;
  final http.Client _http;
  final Duration timeout;

  String get baseUrl => _root;

  static String _normalize(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    trimmed = trimmed.replaceFirst(RegExp(r'/+$'), '');
    // 少了 scheme 时要补 http://：平板上手输「192.168.2.11:8082」非常常见，
    // 原样交给 Uri.parse 会抛
    //   FormatException: Scheme not starting with alphabetic character
    // 而下面 _send 的 catch 里没有它 —— 异常直接穿透，首启页「测试连接」
    // 按钮永久禁用、各列表页永久 loading，用户完全看不出哪里错了。
    if (!trimmed.contains('://')) trimmed = 'http://$trimmed';
    // 只填了「http://」：去掉尾部斜杠后只剩 scheme，等于没填。
    if (trimmed == 'http:' || trimmed == 'https:') return '';
    return trimmed;
  }

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $_token',
    'Accept': 'application/json',
  };

  /// 缩略图 / 原图请求头。图片同样走 Bearer 鉴权：Flutter 可以自定义图片请求头，
  /// 因此不必像演示页那样把 token 塞进 URL（后端文档 10.1-6 的 query 兜底是给 `<img>` 的）。
  Map<String, String> get imageHeaders => {'Authorization': 'Bearer $_token'};

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    var uri = Uri.parse('$_root$path');
    if (query != null && query.isNotEmpty) {
      final q = <String, String>{};
      query.forEach((key, value) {
        if (value == null) return;
        q[key] = value is String ? value : jsonEncode(value);
      });
      if (q.isNotEmpty) uri = uri.replace(queryParameters: q);
    }
    return uri;
  }

  Uri thumbUri(int id, {int size = 200}) =>
      _uri('/api/images/$id/thumb', {'size': size});

  /// 原图（GIF 返回完整动图）。
  Uri fileUri(int id) => _uri('/api/images/$id/file');

  /// 单个请求可覆盖超时：语义 / 图搜图这类要现场加载模型的接口，
  /// 首次调用可能要几十秒，不能按普通接口的 12 秒掐断。
  Future<http.Response> _send(
    Future<http.Response> Function() request, {
    Duration? overrideTimeout,
  }) async {
    if (_root.isEmpty) {
      throw ApiException.network('未配置服务地址');
    }
    try {
      return await request().timeout(overrideTimeout ?? timeout);
    } on TimeoutException {
      throw ApiException.network('请求超时，请检查服务地址与内网连接');
    } on SocketException catch (e) {
      throw ApiException.network('无法连接服务：${e.message}');
    } on http.ClientException catch (e) {
      throw ApiException.network('无法连接服务：${e.message}');
    } on FormatException {
      // 地址本身仍不合法（例如只填了 "http://"）时给一句人话，
      // 而不是把 FormatException 抛到 zone 里静默掉、页面永久 loading。
      throw ApiException.network('服务地址格式不正确：$_root');
    }
  }

  /// 解析统一响应信封并返回 `data` 部分。
  dynamic _unwrap(http.Response res) {
    final Map<String, dynamic> body;
    try {
      final decoded = res.body.isEmpty ? null : jsonDecode(res.body);
      body = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } on FormatException {
      throw ApiException(
        'invalid_response',
        '响应不是合法 JSON（HTTP ${res.statusCode}）',
        statusCode: res.statusCode,
      );
    }

    if (res.statusCode >= 200 && res.statusCode < 300) {
      return body['data'];
    }
    final error = body['error'];
    if (error is Map) {
      // v1.59：`detail` 是底层原因原文，`trace_id` 与响应头 X-Trace-Id 同值。
      final detail = '${error['detail'] ?? ''}'.trim();
      final trace = '${error['trace_id'] ?? res.headers['x-trace-id'] ?? ''}'
          .trim();
      throw ApiException(
        (error['code'] as String?) ?? 'error',
        (error['message'] as String?) ?? '请求失败（HTTP ${res.statusCode}）',
        statusCode: res.statusCode,
        detail: detail.isEmpty ? null : detail,
        traceId: trace.isEmpty ? null : trace,
      );
    }
    throw ApiException(
      'http_${res.statusCode}',
      '请求失败（HTTP ${res.statusCode}）',
      statusCode: res.statusCode,
    );
  }

  Future<dynamic> getData(
    String path, {
    Map<String, dynamic>? query,
    Duration? overrideTimeout,
  }) async {
    final res = await _send(
      () => _http.get(_uri(path, query), headers: _headers),
      overrideTimeout: overrideTimeout,
    );
    return _unwrap(res);
  }

  Future<dynamic> postData(
    String path, {
    Object? body,
    Duration? overrideTimeout,
  }) async {
    final res = await _send(
      () => _http.post(
        _uri(path),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: body == null ? null : jsonEncode(body),
      ),
      overrideTimeout: overrideTimeout,
    );
    return _unwrap(res);
  }

  Future<dynamic> putData(String path, {Object? body}) async {
    final res = await _send(
      () => _http.put(
        _uri(path),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return _unwrap(res);
  }

  Future<dynamic> patchData(String path, {Object? body}) async {
    final res = await _send(
      () => _http.patch(
        _uri(path),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return _unwrap(res);
  }

  /// 上传图片（图搜图）：`multipart/form-data`，字段名 `file`。
  /// 上传比普通请求慢，超时单独放宽。
  Future<dynamic> postImage(
    String path, {
    required List<int> bytes,
    required String filename,
    Map<String, String> fields = const {},
    Duration uploadTimeout = const Duration(seconds: 90),
  }) async {
    if (_root.isEmpty) throw ApiException.network('未配置服务地址');
    final request = http.MultipartRequest('POST', _uri(path))
      ..headers.addAll(_headers)
      ..fields.addAll(fields)
      ..files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: filename),
      );
    try {
      final streamed = await _http.send(request).timeout(uploadTimeout);
      return _unwrap(await http.Response.fromStream(streamed));
    } on TimeoutException {
      throw ApiException.network('上传超时，请检查内网连接');
    } on SocketException catch (e) {
      throw ApiException.network('无法连接服务：${e.message}');
    } on http.ClientException catch (e) {
      throw ApiException.network('无法连接服务：${e.message}');
    }
  }

  Future<dynamic> deleteData(String path) async {
    final res = await _send(() => _http.delete(_uri(path), headers: _headers));
    return _unwrap(res);
  }

  /// 健康检查（免鉴权），返回 `null` 表示不可达。
  Future<Map<String, dynamic>?> health() async {
    try {
      final data = await getData('/api/health');
      return data is Map<String, dynamic> ? data : null;
    } on ApiException {
      return null;
    }
  }

  void close() => _http.close();
}
