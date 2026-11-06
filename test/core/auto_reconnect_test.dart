import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/auto_reconnect.dart';
import 'package:imagopact/core/discovery.dart';
import 'package:imagopact/models/auth.dart';

const kInstanceId = 'a1111111111111111111111111111111';
const kOtherId = 'b2222222222222222222222222222222';
const kImposterId = 'c3333333333333333333333333333333';
const kPin = 'f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0';

void main() {
  setUp(() {
    AutoReconnect.reset();
    // 广播通道默认空结果；桌面环境不支持 mDNS reusePort，真跑会白等超时。
    DiscoveryService.debugMdnsOverride = (_) => const [];
    DiscoveryService.debugUdpOverride = (_) => const [];
  });

  tearDown(() {
    DiscoveryService.debugMdnsOverride = null;
    DiscoveryService.debugUdpOverride = null;
    AutoReconnect.debugDiscoverOverride = null;
    AutoReconnect.reset();
  });

  // 已配对实例：NAS 原地址 192.168.2.11，后端 DHCP 后换到了 10.0.0.5。
  const saved = AppSettings(
    baseUrl: 'https://192.168.2.11:8443',
    token: 'ipt_token',
    instanceId: kInstanceId,
    spkiPin: kPin,
    deviceId: 'dev1',
  );

  test('未配对（无 instance_id 或无 pin）直接放弃，不跑发现', () async {
    var consulted = false;
    DiscoveryService.debugMdnsOverride = (_) {
      consulted = true;
      return const [];
    };
    final noId = await AutoReconnect.attempt(
      settings: saved.copyWith(instanceId: ''),
      onSave: (_) async {},
    );
    final noPin = await AutoReconnect.attempt(
      settings: saved.copyWith(spkiPin: ''),
      onSave: (_) async {},
    );
    expect(noId, isFalse);
    expect(noPin, isFalse);
    expect(consulted, isFalse);
  });

  test('发现到同一实例且现场校验通过 → 换址保存', () async {
    DiscoveryService.debugMdnsOverride = (_) => [
      const DiscoveredInstance(
        instanceId: kInstanceId,
        instanceName: 'nas',
        host: '10.0.0.5',
        tlsPort: 8443,
        source: 'mdns',
      ),
    ];
    final discoveredBases = <String>[];
    AutoReconnect.debugDiscoverOverride = (base) {
      discoveredBases.add(base);
      return DiscoverInfo(instanceId: kInstanceId, authScheme: 'password');
    };
    AppSettings? savedNext;
    final ok = await AutoReconnect.attempt(
      settings: saved,
      onSave: (next) async => savedNext = next,
    );
    expect(ok, isTrue);
    expect(savedNext?.baseUrl, 'https://10.0.0.5:8443');
    // 其余字段原样保留（token / 设备身份 / pin 不动）。
    expect(savedNext?.token, 'ipt_token');
    expect(savedNext?.instanceId, kInstanceId);
    expect(savedNext?.spkiPin, kPin);
    expect(discoveredBases, ['https://10.0.0.5:8443']);
  });

  test('instance_id 对不上（别家实例）→ 不换址', () async {
    DiscoveryService.debugUdpOverride = (_) => [
      const DiscoveredInstance(
        instanceId: kOtherId,
        instanceName: '邻居的 nas',
        host: '10.0.0.9',
        tlsPort: 8443,
        source: 'udp',
      ),
    ];
    var savedAny = false;
    final ok = await AutoReconnect.attempt(
      settings: saved,
      onSave: (_) async { savedAny = true; },
    );
    expect(ok, isFalse);
    expect(savedAny, isFalse);
  });

  test('discover 响应的 instance_id 与发现应答不一致 → 拒绝换址（防伪造）', () async {
    DiscoveryService.debugMdnsOverride = (_) => [
      const DiscoveredInstance(
        instanceId: kInstanceId,
        instanceName: 'imposter',
        host: '10.0.0.66',
        tlsPort: 8443,
        source: 'mdns',
      ),
    ];
    AutoReconnect.debugDiscoverOverride =
        (base) => DiscoverInfo(instanceId: kImposterId);
    var savedAny = false;
    final ok = await AutoReconnect.attempt(
      settings: saved,
      onSave: (_) async { savedAny = true; },
    );
    expect(ok, isFalse);
    expect(savedAny, isFalse);
  });

  test('冷却期内不重复尝试，reset 后恢复', () async {
    DiscoveryService.debugMdnsOverride = (_) => [
      const DiscoveredInstance(
        instanceId: kInstanceId,
        instanceName: 'nas',
        host: '10.0.0.5',
        tlsPort: 8443,
        source: 'mdns',
      ),
    ];
    AutoReconnect.debugDiscoverOverride =
        (base) => DiscoverInfo(instanceId: kInstanceId);
    final ok = await AutoReconnect.attempt(settings: saved, onSave: (_) async {});
    expect(ok, isTrue);

    // 成功后立刻再试：冷却中，直接 false 且不再保存。
    var secondSaved = false;
    final second = await AutoReconnect.attempt(
      settings: saved,
      onSave: (_) async { secondSaved = true; },
    );
    expect(second, isFalse);
    expect(secondSaved, isFalse);

    AutoReconnect.reset();
    final third = await AutoReconnect.attempt(settings: saved, onSave: (_) async {});
    expect(third, isTrue);
  });
}
