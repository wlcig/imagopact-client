import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/tls_pin.dart';

/// 线上实例（192.168.2.11:8443）真实自签证书的 DER 抓取件（2026-10-24）。
/// 基准值用 openssl 独立算出，与解析器互为交叉验证：
///   openssl x509 -pubkey -noout | openssl pkey -pubin -outform der \
///     | openssl dgst -sha256 -binary | base64
///   → Of93c9UWWVIvJ4oJ7N8xBjgcu+7U1H27C6izX8BXi4k=
/// 同一串字节的十六进制（服务端 `spki=` 日志与库里的 spki_sha256 格式）：
const _expectedBase64 = 'Of93c9UWWVIvJ4oJ7N8xBjgcu+7U1H27C6izX8BXi4k=';
const _expectedHex =
    '39ff7773d51659522f278a09ecdf3106381cbbeed4d47dbb0ba8b35fc0578b89';
const _expectedGrouped =
    '39FF 7773 D516 5952 2F27 8A09 ECDF 3106 381C BBEE D4D4 7DBB 0BA8 B35F C057 8B89';

Uint8List _fixtureCert() =>
    Uint8List.fromList(File('test/fixtures/imagopact_selfsigned.der').readAsBytesSync());

void main() {
  group('SpkiFingerprint', () {
    test('真实证书解析结果与 openssl 基准一致（十六进制 / base64 / 展示格式）', () {
      final fp = SpkiFingerprint.fromCertificate(_fixtureCert());
      // 落盘与日志用同一格式：64 字小写十六进制，无分隔符。
      expect(fp.hex, _expectedHex);
      expect(fp.hex.length, 64);
      // base64 保留：与 openssl 输出对照用。
      expect(fp.base64, _expectedBase64);
      // 界面展示：大写、每 4 字一组；去掉空格就是 hex 的大写形式。
      expect(fp.groupedHex, _expectedGrouped);
      expect(fp.groupedHex.replaceAll(' ', ''), _expectedHex.toUpperCase());
      expect(fp.colonHex.startsWith('39:FF:77:73'), isTrue);
      // toString 给日志 / 调试用，不能是 base64。
      expect(fp.toString(), _expectedHex);
    });

    test('SPKI DER 与 openssl x509 -pubkey 输出逐字节一致', () {
      // 基准文件由 openssl 独立生成：
      //   openssl x509 -in cert.der -pubkey -noout | openssl pkey -pubin -outform der
      // 该实例证书是 EC P-256，SPKI 共 91 字节。
      final expected =
          Uint8List.fromList(File('test/fixtures/imagopact_spki.der').readAsBytesSync());
      expect(expected.length, 91);
      final spki = extractSubjectPublicKeyInfo(_fixtureCert());
      expect(spki, expected);
      expect(spki[0], 0x30, reason: 'SPKI 外层必须是 SEQUENCE');
    });

    test('指纹相等性按十六进制比较', () {
      final a = SpkiFingerprint.fromCertificate(_fixtureCert());
      final b = SpkiFingerprint.fromCertificate(_fixtureCert());
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('matchesPin 认十六进制（含分隔符 / 大小写）与旧版 base64', () {
      final fp = SpkiFingerprint.fromCertificate(_fixtureCert());
      expect(fp.matchesPin(_expectedHex), isTrue);
      expect(fp.matchesPin(_expectedHex.toUpperCase()), isTrue);
      expect(fp.matchesPin(_expectedGrouped), isTrue, reason: '分组空格应被忽略');
      expect(fp.matchesPin(fp.colonHex), isTrue, reason: '冒号分隔应被忽略');
      // 旧安装：pin 落的是 base64，升级后不能因此判定「指纹不符」。
      expect(fp.matchesPin(_expectedBase64), isTrue);
      expect(fp.matchesPin(_expectedBase64.replaceAll('=', '')), isTrue);
      expect(fp.matchesPin(''), isFalse);
      expect(fp.matchesPin(null), isFalse);
      expect(fp.matchesPin('${_expectedHex.substring(0, 63)}0'), isFalse);
    });

    test('tryParse 能把旧 base64 pin 还原成十六进制展示', () {
      final fromHex = SpkiFingerprint.tryParse(_expectedHex);
      final fromBase64 = SpkiFingerprint.tryParse(_expectedBase64);
      expect(fromHex!.hex, _expectedHex);
      expect(fromBase64!.hex, _expectedHex);
      expect(fromBase64.groupedHex, _expectedGrouped);
      expect(SpkiFingerprint.tryParse('not-a-fingerprint'), isNull);
      expect(SpkiFingerprint.tryParse(''), isNull);
    });

    test('畸形输入抛 FormatException 而不是崩溃', () {
      expect(
        () => SpkiFingerprint.fromCertificate(Uint8List.fromList([0x01, 0x02])),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => SpkiFingerprint.fromCertificate(Uint8List(0)),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('TlsPinPolicy', () {
    test('无 pin：接受自签并上报 firstSeen 指纹', () {
      SpkiFingerprint? reported;
      final policy = TlsPinPolicy(
        pinnedHost: '192.168.2.11',
        onFirstSeen: (fp) => reported = fp,
      );
      final ok = policy.evaluate(
        X509CertificateLite(_fixtureCert()),
        '192.168.2.11',
        8443,
      );
      expect(ok, isTrue);
      expect(policy.lastVerdict!.level, TrustLevel.firstSeen);
      expect(reported, isNotNull);
      expect(reported!.hex, _expectedHex);
    });

    test('有 pin 且一致（十六进制）：放行，verdict 为 pinned', () {
      final policy = TlsPinPolicy(
        pinnedHost: '192.168.2.11',
        pin: _expectedHex,
      );
      final ok = policy.evaluate(
        X509CertificateLite(_fixtureCert()),
        '192.168.2.11',
        8443,
      );
      expect(ok, isTrue);
      expect(policy.lastVerdict!.level, TrustLevel.pinned);
    });

    test('旧版 base64 pin 仍能通过（升级不清配对）', () {
      final policy = TlsPinPolicy(
        pinnedHost: '192.168.2.11',
        pin: _expectedBase64,
      );
      final ok = policy.evaluate(
        X509CertificateLite(_fixtureCert()),
        '192.168.2.11',
        8443,
      );
      expect(ok, isTrue);
      expect(policy.lastVerdict!.level, TrustLevel.pinned);
    });

    test('有 pin 但指纹不同：拒绝并记 mismatch（疑似中间人）', () {
      final policy = TlsPinPolicy(
        pinnedHost: '192.168.2.11',
        pin: 'AAAA${_expectedHex.substring(4)}',
      );
      final ok = policy.evaluate(
        X509CertificateLite(_fixtureCert()),
        '192.168.2.11',
        8443,
      );
      expect(ok, isFalse);
      expect(policy.lastVerdict!.level, TrustLevel.mismatch);
    });

    test('非配对 host 一律拒绝（禁止全局放行自签）', () {
      final policy = TlsPinPolicy(
        pinnedHost: '192.168.2.11',
        pin: _expectedHex,
      );
      final ok = policy.evaluate(
        X509CertificateLite(_fixtureCert()),
        'evil.example.com',
        443,
      );
      expect(ok, isFalse);
      // 非配对 host 不产生 firstSeen 上报，避免把别处指纹混进配对流程。
      expect(policy.lastVerdict, isNull);
    });
  });
}
