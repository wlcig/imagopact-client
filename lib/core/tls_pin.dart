import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '_diag.dart';

/// 一个 DER TLV（tag-length-value）字段。[start] 是 tag 字节的绝对偏移，
/// [valueStart] / [valueEnd] 框出内容（不含头部）。
class _Tlv {
  _Tlv(this.tag, this.start, this.valueStart, this.valueEnd);

  final int tag;
  final int start;
  final int valueStart;
  final int valueEnd;
}

/// 读一个 DER TLV。支持长长度形式（>127 字节的字段）。
_Tlv _readTlv(Uint8List der, int offset) {
  if (offset + 2 > der.length) {
    throw const FormatException('DER 数据不完整（tag/length 越界）');
  }
  final tag = der[offset];
  var i = offset + 1;
  final firstLength = der[i++];
  int length;
  if (firstLength & 0x80 == 0) {
    length = firstLength;
  } else {
    final byteCount = firstLength & 0x7f;
    // 0x80（不定长，BER 专属）与 127 字节以上的超长长度在 X.509 里不出现。
    if (byteCount == 0 || byteCount > 4) {
      throw const FormatException('DER 长度形式不受支持');
    }
    length = 0;
    for (var k = 0; k < byteCount; k++) {
      if (i >= der.length) throw const FormatException('DER 长度越界');
      length = (length << 8) | der[i++];
    }
  }
  if (i + length > der.length) {
    throw const FormatException('DER 内容长度越界');
  }
  return _Tlv(tag, offset, i, i + length);
}

/// 从 X.509 证书 DER 中取出 **SubjectPublicKeyInfo 的完整 DER**（含 tag 与
/// length 头部），即 `openssl x509 -pubkey -noout | openssl pkey -pubin
/// -outform der` 的输出。
///
/// 只走最小 ASN.1 遍历，不引第三方 X.509 库：
///   Certificate ::= SEQUENCE { tbsCertificate, signatureAlgorithm, signature }
///   tbsCertificate 的子字段顺序固定（RFC 5280 §4.1）：
///     [0] version(可选) → serialNumber → signature → issuer → validity
///     → subject → **subjectPublicKeyInfo** → …
/// version 是 context tag 0xA0（可能缺省），其余按序跳过即可定位 SPKI。
Uint8List extractSubjectPublicKeyInfo(Uint8List certDer) {
  final certificate = _readTlv(certDer, 0);
  if (certificate.tag != 0x30) {
    throw const FormatException('不是 X.509 证书 DER（外层不是 SEQUENCE）');
  }
  final tbs = _readTlv(certDer, certificate.valueStart);
  if (tbs.tag != 0x30) {
    throw const FormatException('证书结构异常（tbsCertificate 不是 SEQUENCE）');
  }
  var cursor = tbs.valueStart;
  var field = _readTlv(certDer, cursor);
  // [0] EXPLICIT version 可选；存在时先跳过。
  if (field.tag == 0xA0) cursor = field.valueEnd;
  // 接下来：serialNumber(INTEGER)、signature、issuer、validity、subject
  // 共 5 个字段，第 6 个才是 subjectPublicKeyInfo。
  cursor = _readTlv(certDer, cursor).valueEnd; // serialNumber
  for (var k = 0; k < 4; k++) {
    final seq = _readTlv(certDer, cursor);
    if (seq.tag != 0x30) {
      throw const FormatException('证书结构异常（ Algorithm/Issuer/Validity/Subject 不是 SEQUENCE）');
    }
    cursor = seq.valueEnd;
  }
  final spki = _readTlv(certDer, cursor);
  if (spki.tag != 0x30) {
    throw const FormatException('证书结构异常（subjectPublicKeyInfo 不是 SEQUENCE）');
  }
  return Uint8List.sublistView(certDer, spki.start, spki.valueEnd);
}

/// 证书 SPKI 指纹（SHA-256，32 字节）。
///
/// **对外一律用十六进制**：服务端启动日志打印的 `spki=` 行、库里的
/// `spki_sha256`（`^[0-9a-f]{64}$`）都是不带分隔的十六进制，
/// 用户核对时只可能对着这两处看——展示 base64 等于让用户自己换一次编码，
/// 对不上就只能怀疑自己。因此：
/// - [hex]：64 字小写十六进制，**落盘 pin 用这个格式**；
/// - [groupedHex]：大写、每 4 字符一组，界面上展示；
/// - [colonHex]：冒号分隔大写，与 openssl `-fingerprint` 习惯一致；
/// - [base64]：**仅用于兼容旧版本落盘的 pin**（早期客户端存的是 base64），
///   不再出现在任何界面上。
class SpkiFingerprint {
  SpkiFingerprint(this.bytes);

  SpkiFingerprint.fromCertificate(Uint8List certDer)
    : this(sha256.convert(extractSubjectPublicKeyInfo(certDer)).bytes);

  final List<int> bytes;

  /// 64 字小写十六进制，无分隔符（= 服务端 `spki=` 日志与 `spki_sha256` 列）。
  String get hex =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// 界面展示：大写，每 4 个字符一组（`A1B2 C3D4 …`）。分组只是方便眼睛，
  /// 去掉空格就是 [hex] 的大写形式。
  String get groupedHex {
    final upper = hex.toUpperCase();
    final buffer = StringBuffer();
    for (var i = 0; i < upper.length; i += 4) {
      if (i > 0) buffer.write(' ');
      buffer.write(upper.substring(i, (i + 4).clamp(0, upper.length)));
    }
    return buffer.toString();
  }

  /// 冒号分隔大写（`A1:B2:C3:D4:…`），便于与 openssl `-fingerprint` 对照。
  String get colonHex => bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join(':')
      .toUpperCase();

  /// 旧版 pin 格式（base64）。只为兼容历史数据保留，勿用于新落盘。
  String get base64 => base64Encode(bytes);

  /// 与已存 pin 比对：**十六进制为准**，同时兼容旧版 base64。
  ///
  /// 允许用户带分隔符（空格 / 冒号 / 短横）粘贴，大小写不敏感；
  /// base64 区分大小写，只能原样比较（含去掉补位 `=` 的形态）。
  bool matchesPin(String? pin) {
    final raw = (pin ?? '').trim();
    if (raw.isEmpty) return false;
    if (raw == base64) return true;
    if (raw.replaceAll('=', '') == base64.replaceAll('=', '')) return true;
    final compact = raw.toLowerCase().replaceAll(RegExp(r'[\s:\-]'), '');
    return compact == hex;
  }

  /// 把已存 pin（十六进制或旧版 base64）还原成指纹对象；解析不了返回 null。
  ///
  /// 用于「指纹不符」页面把两侧都按同一种十六进制格式摆出来——
  /// 旧安装里的 base64 pin 也不该继续以 base64 形式示人。
  static SpkiFingerprint? tryParse(String? pin) {
    final raw = (pin ?? '').trim();
    if (raw.isEmpty) return null;
    final compact = raw.replaceAll(RegExp(r'[\s:\-]'), '');
    if (compact.length == 64 && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(compact)) {
      return SpkiFingerprint(_hexToBytes(compact));
    }
    try {
      final decoded = base64Decode(raw);
      if (decoded.length == 32) return SpkiFingerprint(decoded);
    } on FormatException {
      // 不是 base64：交给调用方按原文展示。
    }
    return null;
  }

  static List<int> _hexToBytes(String hex) => [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];

  @override
  String toString() => hex;

  @override
  bool operator ==(Object other) =>
      other is SpkiFingerprint && hex == other.hex;

  @override
  int get hashCode => hex.hashCode;
}

/// 配对结果的信任等级，配对页按它决定文案与动作。
enum TrustLevel {
  /// 有 pin 且与握手现场一致：正常直连。
  pinned,

  /// 本地无 pin：握手时接受了自签证书，拿到了现场指纹，**尚未经用户确认**。
  /// 此时只能做免凭据探测（`/api/discover`），不得发送密码。
  firstSeen,

  /// 有 pin 但握手现场的指纹不同：疑似中间人 / 服务端换钥。硬失败。
  mismatch,
}

/// 一次 TLS 握手的结论。握手发生在 [ApiClient] 的 `badCertificateCallback`
/// 里，那里无法把结论直接抛给调用方，只能先记录下来；请求失败时
/// [ApiClient] 再把它转成对应的 [ApiException]。
class TlsVerdict {
  TlsVerdict(this.level, this.fingerprint);

  final TrustLevel level;

  /// 握手现场证书的 SPKI 指纹。
  final SpkiFingerprint fingerprint;
}

/// 证书校验回调（`HttpClient.badCertificateCallback` 的同步谓词）。
///
/// 语义（见前端需求文档 §2.3）：
/// - **只对已配对实例的地址放宽**：`pinnedHost` 之外的 host 一律拒绝，
///   不做全局 `badCertificateCallback => true` 那种「谁都能连」的放行；
/// - 有 pin 且一致 → 放行；不一致 → 拒绝并记 [TlsVerdict.mismatch]；
/// - 无 pin → 接受自签并记 [TlsVerdict.firstSeen]，由 UI 展示指纹给用户核对，
///   用户确认前不得发送任何凭据。
class TlsPinPolicy {
  TlsPinPolicy({
    required this.pinnedHost,
    this.pin,
    this.onFirstSeen,
  });

  /// 已配对实例的 host（来自设置里的服务地址），不含端口。
  final String pinnedHost;

  /// 已确认的 SPKI 指纹（**64 字十六进制**；旧安装里可能是 base64，
  /// [SpkiFingerprint.matchesPin] 两种都认）。为空表示尚未配对。
  final String? pin;

  /// 首连指纹上报：探测到未配对实例时把现场指纹交给 UI 展示。
  final void Function(SpkiFingerprint fingerprint)? onFirstSeen;

  /// 最近一次握手的结论，[ApiClient] 在请求失败时读取。
  TlsVerdict? lastVerdict;

  bool evaluate(X509CertificateLite cert, String host, int port) {
    // dart:io 的 X509Certificate 不直接暴露公钥，这里传轻量结构避免
    // ApiClient 直接依赖 dart:io 类型（便于测试注入）。
    final fingerprint = SpkiFingerprint.fromCertificate(cert.der);
    diag('tls.evaluate', 'host=$host port=$port pinnedHost=$pinnedHost '
        'pinSet=${(pin ?? '').isNotEmpty} spkiMatch=${fingerprint.matchesPin(pin)}');
    if (host != pinnedHost) {
      // 非配对目标：自签证书一律拒绝（等同系统默认对自签的处理），
      // 公共 CA 站点也不该走这条路——本应用只访问用户自己的 NAS。
      return false;
    }
    final stored = pin;
    if (stored == null || stored.isEmpty) {
      lastVerdict = TlsVerdict(TrustLevel.firstSeen, fingerprint);
      onFirstSeen?.call(fingerprint);
      return true;
    }
    if (fingerprint.matchesPin(stored)) {
      lastVerdict = TlsVerdict(TrustLevel.pinned, fingerprint);
      return true;
    }
    lastVerdict = TlsVerdict(TrustLevel.mismatch, fingerprint);
    return false;
  }
}

/// 规避在核心逻辑里直接依赖 `dart:io` 的 X509Certificate：
/// dart:io 在单元测试（非 VM 平台）不可用，包一层便于注入假证书。
class X509CertificateLite {
  X509CertificateLite(this.der);

  factory X509CertificateLite.fromIo(dynamic cert) =>
      X509CertificateLite((cert.der as Uint8List));

  final Uint8List der;
}
