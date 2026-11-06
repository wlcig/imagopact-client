// mDNS 查询包编码的回归测试。
//
// 背景：`multicast_dns` 0.3.3+1 的 `LookupResolver` 只对**收到的**记录名去
// 结尾点，请求名原样比较；`encodeMDnsQuery` 还会把尾点拆出的空标签编进报文，
// 让 QTYPE 整体错位成 0。两者叠加 = 查询永远发不出去、应答永远不匹配。
// 端上表现是「电脑能发现服务、App 空列表且无报错」，而单测因为走
// `debugMdnsOverride` 完全覆盖不到这条路径，所以在这里钉住线上报文格式。

import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/discovery.dart';
import 'package:multicast_dns/multicast_dns.dart';

/// 读 FQDN 的有效长度（含结尾 0），用于定位 QTYPE 的偏移。
int _nameLength(List<int> data, int offset) {
  var i = offset;
  while (data[i] != 0) {
    i += 1 + data[i];
  }
  return i + 1 - offset;
}

void main() {
  test('服务类型不带结尾点（带点会让请求名匹配失败）', () {
    expect(DiscoveryService.serviceType, '_imagopact._tcp.local');
    expect(DiscoveryService.serviceType.endsWith('.'), isFalse);
  });

  test('PTR 查询包结构合法：QTYPE 落在正确偏移且无多余字节', () {
    final packet =
        ResourceRecordQuery.serverPointer(DiscoveryService.serviceType)
            .encode();
    final nameEnd = 12 + _nameLength(packet, 12);
    // 末尾必须正好是 QTYPE(2) + QCLASS(2)。
    expect(packet.length, nameEnd + 4);

    final qtype = (packet[nameEnd] << 8) | packet[nameEnd + 1];
    expect(qtype, ResourceRecordType.serverPointer);
    final qclass = (packet[nameEnd + 2] << 8) | packet[nameEnd + 3];
    // DNS class IN(1)；高位是缓存刷新/单播位，单独屏蔽。
    expect(qclass & 0x7fff, 1);
  });

  test('TXT 七字段白名单解析', () {
    final txt = DiscoveryService.parseTxtStrings(
      'v=2\nid=0123456789abcdef0123456789abcdef\nname=客厅 NAS\n'
      'api=1.72.2\nauth=password\ntls=1\ntls_port=8443\nsecret=leak\n',
    );
    expect(txt['id'], '0123456789abcdef0123456789abcdef');
    expect(txt['name'], '客厅 NAS');
    expect(txt['tls_port'], '8443');
    // 白名单外的键必须丢弃。
    expect(txt.containsKey('secret'), isFalse);
  });
}
