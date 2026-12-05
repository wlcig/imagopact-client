import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' show IOClient;

import '../models/auth.dart';
import '../models/duplicate.dart';
import '../models/merge.dart';
import '_diag.dart';
import 'tls_pin.dart';

/// 后端错误信封（`{"error":{"code","message"}}`）对应的异常。
class ApiException implements Exception {
  ApiException(
    this.code,
    this.message, {
    this.statusCode,
    this.detail,
    this.traceId,
    this.retryAfterHeader,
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

  // ---------------- v1.71–v1.72 认证 / 签名错误码（需求 §2.3） ----------------

  /// 设备令牌无效（格式错 / 被换发顶掉）。
  bool get isInvalidToken => code == 'invalid_token';

  /// 设备令牌过期（30 天 TTL 到了，无 refresh token，只能重新登录）。
  bool get isTokenExpired => code == 'token_expired';

  /// 设备已被解绑（改密 / 管理页撤销 / 重复登录顶掉）。
  bool get isDeviceRevoked => code == 'device_revoked';

  /// 登录被限流（429，按 `Retry-After` 倒计时，不做无脑重试）。
  bool get isAuthLocked => code == 'auth_locked';

  /// 初始 / 临时密码登录后被要求改密：所有业务接口都会 403。
  bool get needsPasswordChange => code == 'password_change_required';

  /// 签名 URL 失效（5 分钟到期或绑了别的设备）：刷新后重试。
  bool get isSignatureExpired => code == 'signature_expired';

  bool get isInvalidSignature => code == 'invalid_signature';

  /// 活动设备数超限（409，提示先撤销其他设备）。
  bool get isTooManyDevices => code == 'too_many_devices';

  /// 握手现场的证书指纹与本地 pin 不一致（疑似中间人 / 服务端换钥）。
  bool get isIdentityMismatch => code == 'identity_mismatch';

  /// 是否需要把用户送去重新配对 / 登录（401 三种语义 + 403 改密 + 指纹不符）。
  bool get requiresReauth =>
      statusCode == 401 ||
      code == 'token_expired' ||
      code == 'device_revoked' ||
      code == 'invalid_token' ||
      code == 'password_change_required' ||
      code == 'identity_mismatch';

  /// `429 auth_locked` 的 `Retry-After` 秒数；解析失败返回 null。
  int? get retryAfterSeconds {
    final raw = retryAfterHeader;
    if (raw == null) return null;
    return int.tryParse(raw.trim());
  }

  /// 响应头 `Retry-After` 原值（秒）。构造时从响应头带入。
  final String? retryAfterHeader;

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
///
/// 列表类分页响应（`pagedListResponse`）附带 `page` / `page_size` /
/// `total_pages`；搜索类接口（`pageResultResponse`）没有这三个字段，
/// 解析成 0。
class SuggestionPage {
  const SuggestionPage({
    required this.ids,
    required this.cursor,
    required this.total,
    this.page = 0,
    this.pageSize = 0,
    this.totalPages = 0,
  });

  final List<int> ids;
  final String? cursor;
  final int total;

  /// 当前页码（从 1 起）；接口未提供时为 0。
  final int page;

  /// 生效的每页条数（已按上限钳制）；接口未提供时为 0。
  final int pageSize;

  /// 总页数；`total` 未知（0）时后端也回 0。
  final int totalPages;

  factory SuggestionPage.fromJson(Map<String, dynamic> json) => SuggestionPage(
    ids: ((json['ids'] as List?) ?? const [])
        .map((e) => (e as num).toInt())
        .toList(),
    cursor: json['cursor'] as String?,
    total: (json['total'] as num?)?.toInt() ?? 0,
    page: (json['page'] as num?)?.toInt() ?? 0,
    pageSize: (json['page_size'] as num?)?.toInt() ?? 0,
    totalPages: (json['total_pages'] as num?)?.toInt() ?? 0,
  );
}

/// 后端 REST 客户端：统一响应格式（成功只有 `data`，失败只有 `error`）。
///
/// v1.71–v1.72 起（前端需求 §2.3）：
/// - 传输只有 **TLS**（自签证书 + IP 直连）：[spkiPin] 非空时按 SPKI
///   pinning 校验；为空时在握手回调里接受自签并现场上报指纹（[onFirstSeenCertificate]），
///   由配对页展示给用户核对后才落盘。**放宽只对 [baseUrl] 的 host 生效**。
/// - 鉴权从静态 Token 改为**设备令牌**（`ipt_` 前缀，30 天 TTL）：
///   [login] 用管理员密码换令牌；401 三种语义（invalid_token / token_expired /
///   device_revoked）与 403 password_change_required 经 [onAuthFailure] 上报，
///   由应用层路由回配对页。
class ApiClient {
  ApiClient({
    required String baseUrl,
    required String token,
    this.spkiPin = '',
    this.onFirstSeenCertificate,
    this.onAuthFailure,
    this.onNetworkFailure,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 12),
  }) : _root = _normalize(baseUrl),
       // ignore: prefer_initializing_formals — 字段私有，命名参数不能同名初始化
       _token = token {
    // policy 与 http client 必须共用同一个实例：badCertificateCallback
    // 在 dart:io 的握手线程里写 verdict，_send 在请求失败时读它，
    // 分成两个对象就会丢掉 mismatch 结论（静态登记是行不通的）。
    _policy = TlsPinPolicy(
      pinnedHost: _hostOf(_root),
      pin: spkiPin.isEmpty ? null : spkiPin,
      onFirstSeen: onFirstSeenCertificate,
    );
    final pair = _buildIo(_policy, _root);
    _http = httpClient ?? pair.$1;
    _mediaHttp = pair.$2;
  }

  final String _root;
  final String _token;
  final Duration timeout;

  /// JSON 接口客户端。
  late final http.Client _http;

  /// 媒体字节流客户端：**autoUncompress=false**，这样 Content-Length 可信，
  /// 下载进度（chunkEvents）才对得准；与 [_http] 共用同一个 TLS pinning 策略。
  late final HttpClient _mediaHttp;

  /// TLS 握手策略：`badCertificateCallback` 与失败判定共用一份结论。
  late final TlsPinPolicy _policy;

  String get baseUrl => _root;

  /// 最近一次 TLS 握手的结论（配对页据此展示「指纹不符」硬失败）。
  TlsVerdict? get lastTlsVerdict => _policy.lastVerdict;

  /// 已确认的 SPKI pin（64 字十六进制）；空表示尚未配对。
  final String spkiPin;

  /// 首连捕获到的证书指纹（未经用户确认，仅用于展示）。
  final void Function(SpkiFingerprint fingerprint)? onFirstSeenCertificate;

  /// 认证失败（401 / 403 改密）回调：应用层据此回配对页。
  final void Function(ApiException error)? onAuthFailure;

  /// 网络层失败回调（地址不可达 / 超时 / 握手失败；**不含**指纹不符）。
  ///
  /// 由 [apiClientProvider] 统一接到 `AutoReconnect`：任何页面、任何接口只要
  /// 连不上后端，都走同一条「重新发现 → 校验 pin → 换址」的路径，新增功能
  /// 不必各自再接一遍。配对探测、换址试探这类**临时**客户端不挂它，
  /// 否则会自己触发自己。
  final void Function()? onNetworkFailure;

  /// 上报一次网络失败。回调本身出错不能盖掉原始异常（调用方只会拿到
  /// `ApiException`，回调只是个附带动作）。
  void _reportNetworkFailure() {
    final callback = onNetworkFailure;
    if (callback == null) return;
    try {
      callback();
    } on Object catch (e, st) {
      diag('network.failure.callback', '$e\n$st');
    }
  }

  static String _hostOf(String root) {
    if (root.isEmpty) return '';
    try {
      return Uri.parse(root).host;
    } on FormatException {
      return '';
    }
  }

  /// 自签证书场景的 IO HttpClient。
  ///
  /// 放宽范围严格限定在 [root] 的 host：其余主机（含公共 CA 站点）
  /// 一律拒绝，杜绝全局 `badCertificateCallback => true`。
  /// 明文 http://（旧版手输地址的兜底）不挂回调。
  ///
  /// 返回两个客户端：JSON 走 http 包的 [IOClient]（autoUncompress 默认开），
  /// 媒体走裸 [HttpClient]（autoUncompress=false，Content-Length 才可信）。
  /// 两者挂同一个 [_policy]，指纹结论共享。
  static (http.Client, HttpClient) _buildIo(TlsPinPolicy policy, String root) {
    final jsonIo = HttpClient();
    final mediaIo = HttpClient()..autoUncompress = false;
    if (root.startsWith('https://')) {
      jsonIo.badCertificateCallback = (cert, host, port) =>
          policy.evaluate(X509CertificateLite.fromIo(cert), host, port);
      mediaIo.badCertificateCallback = (cert, host, port) =>
          policy.evaluate(X509CertificateLite.fromIo(cert), host, port);
    }
    return (IOClient(jsonIo), mediaIo);
  }

  static String _normalize(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    trimmed = trimmed.replaceFirst(RegExp(r'/+$'), '');
    // v1.72 起服务端只有 TLS 8443、无明文端口：缺 scheme 时补 https。
    // 平板上手输「192.168.2.11」或「192.168.2.11:8443」非常常见，
    // 原样交给 Uri.parse 会抛 FormatException，首启页「测试连接」会永久禁用。
    if (!trimmed.contains('://')) trimmed = 'https://$trimmed';
    // 只填了 scheme：去掉尾部斜杠后只剩它，等于没填。
    if (trimmed == 'https:' || trimmed == 'http:') return '';
    return trimmed;
  }

  /// 普通接口请求头。Token 为空时**不发** Authorization：
  /// `Bearer ` 空值会被后端当成畸形凭据拒绝，登录接口也会被弄糊涂。
  Map<String, String> _headers({bool auth = true}) => {
    if (auth && _token.isNotEmpty) 'Authorization': 'Bearer $_token',
    'Accept': 'application/json',
  };

  /// 缩略图 / 原图请求头（Authorization 头直取路径，见 core/media_url.dart）。
  Map<String, String> get imageHeaders => _headers();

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
    bool auth = true,
  }) async {
    if (_root.isEmpty) {
      throw ApiException.network('未配置服务地址');
    }
    try {
      return await request().timeout(overrideTimeout ?? timeout);
    } on TimeoutException {
      _reportNetworkFailure();
      throw ApiException.network('请求超时，请检查服务地址与内网连接');
    } on HandshakeException catch (e) {
      // 自签证书被拒：pinning 不一致是唯一有意拒绝的场景（其余 host
      // 根本不走这个应用的连接）。把现场指纹带给上层做硬失败提示。
      final verdict = _policy.lastVerdict;
      if (verdict != null && verdict.level == TrustLevel.mismatch) {
        throw ApiException(
          'identity_mismatch',
          '服务端证书与首次配对时不一致（疑似中间人或服务端更换了证书），已中断连接',
          detail: '本地 pin=${_policy.pin}｜现场 spki=${verdict.fingerprint.hex}',
        );
      }
      _reportNetworkFailure();
      throw ApiException.network('TLS 握手失败：${e.message}');
    } on SocketException catch (e) {
      _reportNetworkFailure();
      throw ApiException.network('无法连接服务：${e.message}');
    } on http.ClientException catch (e) {
      _reportNetworkFailure();
      throw ApiException.network('无法连接服务：${e.message}');
    } on FormatException {
      // 地址本身仍不合法（例如只填了 "https://"）时给一句人话，
      // 而不是把 FormatException 抛到 zone 里静默掉、页面永久 loading。
      // 这是配置错误，不是网络不通，不触发自动换址。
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
      final exception = ApiException(
        (error['code'] as String?) ?? 'error',
        (error['message'] as String?) ?? '请求失败（HTTP ${res.statusCode}）',
        statusCode: res.statusCode,
        detail: detail.isEmpty ? null : detail,
        traceId: trace.isEmpty ? null : trace,
        retryAfterHeader: res.headers['retry-after'],
      );
      // v1.72 认证语义：401 三种 / 403 改密，交给应用层路由，不当成普通错误吞掉。
      if (exception.requiresReauth) onAuthFailure?.call(exception);
      throw exception;
    }
    final exception = ApiException(
      'http_${res.statusCode}',
      '请求失败（HTTP ${res.statusCode}）',
      statusCode: res.statusCode,
    );
    if (exception.requiresReauth) onAuthFailure?.call(exception);
    throw exception;
  }

  Future<dynamic> getData(
    String path, {
    Map<String, dynamic>? query,
    Duration? overrideTimeout,
  }) async {
    final res = await _send(
      () => _http.get(_uri(path, query), headers: _headers()),
      overrideTimeout: overrideTimeout,
    );
    return _unwrap(res);
  }

  Future<dynamic> postData(
    String path, {
    Object? body,
    Duration? overrideTimeout,
    bool auth = true,
  }) async {
    final res = await _send(
      () => _http.post(
        _uri(path),
        headers: {..._headers(auth: auth), 'Content-Type': 'application/json'},
        body: body == null ? null : jsonEncode(body),
      ),
      overrideTimeout: overrideTimeout,
      auth: auth,
    );
    return _unwrap(res);
  }

  Future<dynamic> putData(String path, {Object? body}) async {
    final res = await _send(
      () => _http.put(
        _uri(path),
        headers: {..._headers(), 'Content-Type': 'application/json'},
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return _unwrap(res);
  }

  Future<dynamic> patchData(String path, {Object? body}) async {
    final res = await _send(
      () => _http.patch(
        _uri(path),
        headers: {..._headers(), 'Content-Type': 'application/json'},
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
      ..headers.addAll(_headers())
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

  Future<dynamic> deleteData(String path, {Object? body}) async {
    final res = await _send(
      () => body == null
          ? _http.delete(_uri(path), headers: _headers())
          : _http.delete(
              _uri(path),
              headers: {..._headers(), 'Content-Type': 'application/json'},
              body: jsonEncode(body),
            ),
    );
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

  // ---------------- v1.72 认证 / 设备 / 发现 ----------------

  /// 服务发现信息（免凭据）：手输地址后的降级探测入口。
  Future<DiscoverInfo> discover() async {
    final data = await getData('/api/discover');
    return DiscoverInfo.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 密码登录换设备令牌（公开接口，**不带** Authorization）。
  Future<LoginResult> login(
    String password, {
    required String deviceId,
    String deviceName = '',
    String appVersion = '',
  }) async {
    final data = await postData(
      '/api/auth/login',
      auth: false,
      body: {
        'device_id': deviceId,
        if (deviceName.isNotEmpty) 'device_name': deviceName,
        if (appVersion.isNotEmpty) 'app_version': appVersion,
        'password': password,
      },
    );
    return LoginResult.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 滑动续期当前设备令牌（v1.74.17 `POST /api/auth/renew`，免请求体）。
  ///
  /// 服务端把本次 Bearer 凭据的 `expires_at` 延到 `now + TokenTTLDays`，
  /// **Token 字符串不变、旧凭据不撤销**——所以这里没有「换令牌」的原子性
  /// 问题，响应丢失最多是白续一次。
  ///
  /// 只对**当前有效**的凭据生效，两种失败都由本类自动回流到
  /// [onAuthFailure]（见 `_unwrap`），调用方不需要自己判：
  /// - 已过期 → 401 `token_expired`，只能重新登录；
  /// - 已撤销 → 401 `device_revoked`。
  Future<RenewResult> renewToken() async {
    final data = await postData('/api/auth/renew');
    return RenewResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : const {},
    );
  }

  /// 修改密码：成功后服务端撤销**全部**设备令牌，调用方需清理本地凭据。
  Future<void> changePassword({
    required String oldPassword,
    required String newPassword,
  }) =>
      putData(
        '/api/auth/password',
        body: {'old_password': oldPassword, 'new_password': newPassword},
      );

  /// 设备列表（活动行在前，`current` 标记发起请求的设备）。
  Future<List<DeviceInfo>> devices({
    bool includeRevoked = false,
    int limit = 50,
    int offset = 0,
  }) async {
    final data = await getData(
      '/api/devices',
      query: {
        'include_revoked': includeRevoked,
        'limit': limit,
        'offset': offset,
      },
    );
    final map = (data as Map).cast<String, dynamic>();
    final items = (map['devices'] as List?) ?? const [];
    return [
      for (final raw in items)
        DeviceInfo.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  /// 下线设备（允许撤销自己 = 退出登录；已撤销幂等）。
  Future<void> revokeDevice(String deviceId) =>
      deleteData('/api/devices/${Uri.encodeComponent(deviceId)}');

  // ---------------- v1.71–v1.72 重复图片检测 ----------------

  /// 内容重复检测：pHash 汉明分组 + content_hash 精确组。
  ///
  /// [threshold] 汉明距离上限 0–12（客户端默认 1，越界由服务端钳制）；
  /// [minCount] 组内最少张数（默认 2）；[sort] `count` / `distance` / `size`。
  /// 结果带 60 秒缓存（`updated_at` 为生成时间）。
  Future<DuplicatePage> duplicates({
    int threshold = 1,
    int minCount = 2,
    int limit = 50,
    int offset = 0,
    String sort = 'count',
    bool includeMissing = false,
  }) async {
    final data = await getData(
      '/api/images/duplicates',
      query: {
        'threshold': threshold,
        'min_count': minCount,
        'limit': limit,
        'offset': offset,
        'sort': sort,
        'include_missing': includeMissing,
      },
    );
    return DuplicatePage.fromJson(
      (data as Map).cast<String, dynamic>(),
    );
  }

  /// 标记若干对图片「人工判定不是重复」。重复标记幂等。
  Future<DuplicateExclusionResult> addDuplicateExclusions(
    List<List<int>> pairs,
  ) async {
    final data = await postData(
      '/api/images/duplicates/exclusions',
      body: {'pairs': pairs},
    );
    return DuplicateExclusionResult.fromJson(
      (data as Map).cast<String, dynamic>(),
    );
  }

  /// 撤销「不是重复」标记，这些对重新参与分组。重复撤销不报错。
  Future<DuplicateExclusionResult> deleteDuplicateExclusions(
    List<List<int>> pairs,
  ) async {
    final data = await deleteData(
      '/api/images/duplicates/exclusions',
      body: {'pairs': pairs},
    );
    return DuplicateExclusionResult.fromJson(
      (data as Map).cast<String, dynamic>(),
    );
  }

  /// 「已忽略」列表（按标记时间倒序）。
  Future<DuplicateExclusionPage> duplicateExclusions({
    int limit = 50,
    int offset = 0,
  }) async {
    final data = await getData(
      '/api/images/duplicates/exclusions',
      query: {'limit': limit, 'offset': offset},
    );
    return DuplicateExclusionPage.fromJson(
      (data as Map).cast<String, dynamic>(),
    );
  }

  // ---------------- v1.72.10+ 目录对聚合与文件夹合并 ----------------

  /// L1 目录组：把「看起来是同一套图集的几份拷贝」的目录聚成组。
  ///
  /// 判定同时要求两目录的双射配对数 ≥ [minShared]，且两侧覆盖率的**最小值**
  /// ≥ [minCoverage]（取最小值是为了排除「包含关系」）。
  /// [includeContainment] 开启后，v1.74.6 起会把「一侧被另一侧包含」的目录
  /// 也作为一组返回（kind=containment）。
  Future<MergeFolderPage> duplicateFolders({
    int threshold = 2,
    int minShared = 3,
    double minCoverage = 0.6,
    bool includeContainment = false,
    int containMinShared = 1,
    double containMinCoverage = 0.98,
    int limit = 20,
    int? page,
    int offset = 0,
  }) async {
    final data = await getData(
      '/api/images/duplicates/folders',
      query: {
        'threshold': threshold,
        'min_shared': minShared,
        'min_coverage': minCoverage,
        'include_containment': includeContainment,
        'contain_min_shared': containMinShared,
        'contain_min_coverage': containMinCoverage,
        'limit': limit,
        'page': ?page,
        'offset': offset,
      },
    );
    return MergeFolderPage.fromJson((data as Map).cast<String, dynamic>());
  }

  /// L2 合并预览：**只读**——不写文件、不改库。
  ///
  /// [outputName] 必填（缺失时后端 400 并回传候选名）；[primary] 缺省自动取
  /// 图最多的目录；[threshold] 缺省 2（钳制 0–8）。
  /// [keep] 是保留项覆盖（v1.74.8）：**只传有改动的组**；保留项参与
  /// plan_hash 计算，改完必须重新预览。
  Future<MergePlan> mergePlan({
    required List<String> dirs,
    required String outputName,
    int? primary,
    int? threshold,
    List<MergeKeepDecision>? keep,
  }) async {
    final data = await postData(
      '/api/images/merge/plan',
      body: {
        'dirs': dirs,
        'output_name': outputName,
        'primary': ?primary,
        'threshold': ?threshold,
        if (keep != null && keep.isNotEmpty)
          'keep': [for (final k in keep) k.toJson()],
      },
      overrideTimeout: const Duration(seconds: 60),
    );
    return MergePlan.fromJson((data as Map).cast<String, dynamic>());
  }
  /// 创建合并任务：按（重新求解并校验过的）计划把文件复制到产物目录。
  ///
  /// 带 [planHash] 时，服务端会重算计划并比对，不一致返回 409
  /// （图库在两次请求之间被扫描过）——避免执行用户没看过的配对。
  /// [keep] 与预览时的覆盖一致（v1.74.8），保证执行的就是看过的那份计划。
  Future<MergeJob> createMergeJob({
    required List<String> dirs,
    required String outputName,
    String? planHash,
    int? primary,
    int? threshold,
    List<MergeKeepDecision>? keep,
  }) async {
    final data = await postData(
      '/api/images/merge/jobs',
      body: {
        'dirs': dirs,
        'output_name': outputName,
        if (planHash != null && planHash.isNotEmpty) 'plan_hash': planHash,
        'primary': ?primary,
        'threshold': ?threshold,
        if (keep != null && keep.isNotEmpty)
          'keep': [for (final k in keep) k.toJson()],
      },
      overrideTimeout: const Duration(seconds: 60),
    );
    return MergeJob.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 合并任务列表（创建时间倒序）。
  Future<MergeJobPage> mergeJobs({int limit = 20, int offset = 0}) async {
    final data = await getData(
      '/api/images/merge/jobs',
      query: {'limit': limit, 'offset': offset},
    );
    return MergeJobPage.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 合并任务详情（进度 + 单文件失败清单）。
  Future<MergeJob> mergeJob(int id) async {
    final data = await getData('/api/images/merge/jobs/$id');
    return MergeJob.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 取消合并任务：置取消位，执行协程在下一个文件边界收尾。
  Future<MergeJob> cancelMergeJob(int id) async {
    final data = await postData('/api/images/merge/jobs/$id/cancel');
    return MergeJob.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 删除合并任务记录（**不删产物目录**——产物是用户的文件）。
  Future<void> deleteMergeJob(int id) =>
      deleteData('/api/images/merge/jobs/$id');

  // ---------------- v1.72 媒体字节流 ----------------

  /// 媒体（缩略图 / 原图）字节流入口：走同一个带 SPKI pinning 的
  /// [_mediaHttp]。签名 URL 的凭据在 query 里（请求头为空），
  /// 回退路径（Authorization 头直取）才带 headers。
  ///
  /// 由 `widgets/signed_media_image.dart` 的 ImageProvider 调用；
  /// 响应体交给调用方 drain / 读取，这里不关流。
  Future<HttpClientResponse> openMedia(
    Uri url, {
    Map<String, String> headers = const {},
  }) async {
    final opener = debugOpenMedia;
    if (opener != null) return opener(url, headers);
    if (!url.hasScheme || !url.hasAuthority) {
      // 没有 origin 的相对地址：HttpClient 会抛「No host specified」，
      // 在这里换成一句能看懂的话（详见 core/media_url.dart 的归一逻辑）。
      throw ApiException(
        'invalid_media_url',
        '媒体地址缺少主机名，无法请求',
        detail: url.toString(),
      );
    }
    diag('media.request', 'url=${diagUrl(url)} headerKeys=${headers.keys.toList()} base=$_root');
    final request = await _mediaHttp.getUrl(url);
    headers.forEach((name, value) => request.headers.set(name, value));
    final resp = await request.close();
    diag('media.response', 'url=${diagUrl(url)} status=${resp.statusCode}');
    return resp;
  }

  /// 测试替身：替换媒体字节流入口，避免 widget 测试真去连图片地址。
  /// 置为 null 恢复真实行为。
  @visibleForTesting
  static Future<HttpClientResponse> Function(
    Uri url,
    Map<String, String> headers,
  )? debugOpenMedia;

  void close() {
    _http.close();
    _mediaHttp.close(force: true);
  }
}
