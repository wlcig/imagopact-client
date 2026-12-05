// v1.71–v1.72 认证 / 发现 / 设备相关模型（前端需求 §2.3）。

/// `POST /api/auth/login` 响应：设备令牌 + 过期时间 + 换发/改密标记。
class LoginResult {
  const LoginResult({
    required this.token,
    this.tokenHint = '',
    this.deviceId = '',
    this.expiresAt,
    this.replaced = false,
    this.passwordChangeRequired = false,
    this.createdAt,
  });

  /// 设备令牌（`ipt_` + 43 字符，30 天 TTL）。只在此出现一次，需安全存储。
  final String token;

  /// 末 4 位提示，设备列表里展示用（服务端只存 sha256 + 末 4 位）。
  final String tokenHint;

  /// 服务端登记的 device_id（与请求一致）。
  final String deviceId;

  /// 过期时间（RFC3339）；null 表示服务端未下发。
  final DateTime? expiresAt;

  /// 同 device_id 重复登录换发了新令牌（旧令牌立即失效）。
  final bool replaced;

  /// 初始 / 临时密码登录：所有业务接口会 403，必须先改密。
  final bool passwordChangeRequired;

  final DateTime? createdAt;

  factory LoginResult.fromJson(Map<String, dynamic> json) => LoginResult(
    token: (json['token'] as String?) ?? '',
    tokenHint: (json['token_hint'] as String?) ?? '',
    deviceId: (json['device_id'] as String?) ?? '',
    expiresAt: _parseTime(json['expires_at']),
    replaced: json['replaced'] as bool? ?? false,
    passwordChangeRequired:
        json['password_change_required'] as bool? ?? false,
    createdAt: _parseTime(json['created_at']),
  );
}

/// `GET /api/discover` 响应（免凭据）：实例身份与 TLS 端口。
/// 不含 SPKI——指纹必须来自 TLS 握手现场（见 core/tls_pin.dart）。
class DiscoverInfo {
  const DiscoverInfo({
    this.instanceId = '',
    this.instanceName = '',
    this.apiVersion = '',
    this.authScheme = '',
    this.passwordSet = false,
    this.tlsPort = 0,
  });

  /// 32 位小写十六进制；仅用于匹配，不构成信任。
  final String instanceId;

  final String instanceName;
  final String apiVersion;

  /// 恒 `password`；其他值（如 `none`）客户端应拒绝连接。
  final String authScheme;

  final bool passwordSet;

  /// 实际 TLS 端口（可能与默认 8443 不同）。
  final int tlsPort;

  bool get isSupported =>
      authScheme.isEmpty || authScheme == 'password';

  factory DiscoverInfo.fromJson(Map<String, dynamic> json) => DiscoverInfo(
    instanceId: (json['instance_id'] as String?) ?? '',
    instanceName: (json['instance_name'] as String?) ?? '',
    apiVersion: (json['api_version'] as String?) ?? '',
    authScheme: (json['auth_scheme'] as String?) ?? '',
    passwordSet: json['password_set'] as bool? ?? false,
    tlsPort: (json['tls_port'] as num?)?.toInt() ?? 0,
  );
}

/// `GET /api/devices` 的一行：已登录设备。
class DeviceInfo {
  const DeviceInfo({
    required this.deviceId,
    this.deviceName = '',
    this.tokenHint = '',
    this.appVersion = '',
    this.createdAt,
    this.expiresAt,
    this.lastSeenAt,
    this.lastSeenIp = '',
    this.revokedAt,
    this.current = false,
  });

  final String deviceId;
  final String deviceName;
  final String tokenHint;
  final String appVersion;
  final DateTime? createdAt;
  final DateTime? expiresAt;
  final DateTime? lastSeenAt;
  final String lastSeenIp;
  final DateTime? revokedAt;

  /// 是否为发起本次请求的设备（不可撤销自己以外的显示逻辑见 UI）。
  final bool current;

  bool get isRevoked => revokedAt != null;

  factory DeviceInfo.fromJson(Map<String, dynamic> json) => DeviceInfo(
    deviceId: (json['device_id'] as String?) ?? '',
    deviceName: (json['device_name'] as String?) ?? '',
    tokenHint: (json['token_hint'] as String?) ?? '',
    appVersion: (json['app_version'] as String?) ?? '',
    createdAt: _parseTime(json['created_at']),
    expiresAt: _parseTime(json['expires_at']),
    lastSeenAt: _parseTime(json['last_seen_at']),
    lastSeenIp: (json['last_seen_ip'] as String?) ?? '',
    revokedAt: _parseTime(json['revoked_at']),
    current: json['current'] as bool? ?? false,
  );
}

/// `POST /api/auth/renew` 响应（v1.74.17 滑动续期）。
///
/// 与 [LoginResult] 的关键差别：**Token 字符串不变**，服务端只把
/// `expires_at` 往前推（默认 `now + 30 天`），旧凭据不撤销。所以这里
/// 没有 `token` 字段——调用方拿到后只需回写到期时间，不碰本地令牌。
class RenewResult {
  const RenewResult({
    this.deviceId = '',
    this.tokenHint = '',
    this.expiresAt,
  });

  final String deviceId;

  /// 服务端回显的提示值（`…` + 末 4 位）。**不要**用它覆盖本地
  /// `tokenHint`：登录响应与本接口的前缀规范不一致，覆盖会让设置页
  /// 显示成两个省略号；令牌本身没变，旧 hint 仍然准确。
  final String tokenHint;

  /// 新的到期时间（RFC3339）；null 表示服务端未下发（此时不写回本地）。
  final DateTime? expiresAt;

  factory RenewResult.fromJson(Map<String, dynamic> json) => RenewResult(
    deviceId: (json['device_id'] as String?) ?? '',
    tokenHint: (json['token_hint'] as String?) ?? '',
    expiresAt: _parseTime(json['expires_at']),
  );
}

/// 宽松解析 RFC3339：服务端带时区（`+08:00`），`DateTime.parse` 原生支持；
/// 解析失败返回 null 而不是把异常抛到 UI 层。
DateTime? _parseTime(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  return DateTime.tryParse(raw);
}
