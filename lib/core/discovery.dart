import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:multicast_dns/multicast_dns.dart';

import '../models/auth.dart';
import '_diag.dart';
import 'api_client.dart';
import 'multicast_lock.dart';

/// 一个被发现的 imagopact 实例（前端需求 §2.3 发现通道）。
class DiscoveredInstance {
  const DiscoveredInstance({
    required this.instanceId,
    required this.instanceName,
    required this.host,
    required this.tlsPort,
    this.apiVersion = '',
    this.authScheme = 'password',
    this.tls = true,
    this.source = '',
  });

  /// instance_id（32 位小写十六进制）：仅用于匹配，不构成信任。
  final String instanceId;

  /// 显示名（TXT name）。
  final String instanceName;

  /// 解析到的地址（IPv4 / IPv6 / 主机名）。
  final String host;

  /// TXT tls_port / discover tls_port。
  final int tlsPort;

  final String apiVersion;

  /// 恒 `password`；其他值客户端应拒绝连接。
  final String authScheme;

  /// 来源：mdns / udp / http。
  final String source;

  /// TXT `tls`：0/1。为 0（不提供 TLS）的实例直接放弃。
  final bool tls;

  String get baseUrl => 'https://${_formatHost(host)}:$tlsPort';

  /// 可连接：认证方式为 password 且提供 TLS。`auth≠password` / `tls=0`
  /// 的实例应在列表里标明原因，不静默尝试。
  bool get isSupported => authScheme == 'password' && tls;

  /// IPv6 字面量要加方括号才能拼 URL。
  static String _formatHost(String host) =>
      host.contains(':') && !host.startsWith('[') ? '[$host]' : host;

  factory DiscoveredInstance.fromJson(
    Map<String, dynamic> json, {
    required String host,
    String source = '',
  }) {
    final tls = json['tls'];
    return DiscoveredInstance(
      instanceId: (json['id'] as String?) ?? '',
      instanceName: (json['name'] as String?) ?? '',
      host: host,
      tlsPort: (json['tls_port'] as num?)?.toInt() ?? 8443,
      apiVersion: (json['api'] as String?) ?? '',
      authScheme: (json['auth'] as String?) ?? 'password',
      // discover 接口没有 tls 字段（其存在即 TLS）；缺省视为开。
      tls: tls == null ? true : tls.toString() == '1',
      source: source,
    );
  }

  @override
  String toString() =>
      'DiscoveredInstance($instanceName @ $host:$tlsPort, api $apiVersion, $source)';
}

/// 局域网自动发现（前端需求 §2.3）。
///
/// 三路通道，按代价从低到高：
/// 1. **mDNS / DNS-SD**：浏览 `_imagopact._tcp.local.`（3s 超时）；
/// 2. **UDP 48899 兜底**：广播 `IMAGOPACT/2 DISCOVER`，收集单行 JSON 应答；
/// 3. **HTTP 探测**：用户手输地址后 `GET /api/discover`（降级路径）。
///
/// TXT / UDP 应答的键集合是白名单（v / id / name / api / auth / tls / tls_port），
/// 出现任何其他字段直接忽略——不得把凭据、指纹、统计塞进发现协议。
class DiscoveryService {
  const DiscoveryService._();

  /// mDNS 服务类型。
  ///
  /// **结尾不能带点**。`multicast_dns`（0.3.3+1）里请求名是原样参与匹配的：
  /// `LookupResolver.responseMatches` 只给**收到的**记录名去尾点，请求名带点
  /// 时会被补成 `_imagopact._tcp.local.._tcp.local`，永远匹配不上；
  /// 同时 `encodeMDnsQuery` 会把尾点拆出的空标签也编进报文，导致 QTYPE
  /// 整体错位为 0，服务端直接丢弃这个非法查询。
  /// 两种效应叠加的表现就是「电脑能发现、App 永远空列表且无报错」。
  static const serviceType = '_imagopact._tcp.local';

  /// UDP 兜底端口与魔术字（22 字节 ASCII）。
  static const udpPort = 48899;
  static const udpProbe = 'IMAGOPACT/2 DISCOVER';

  /// 测试替身：替换 mDNS 浏览的结果，避免 widget 测试真去发多播包
  /// （桌面环境不支持 `reusePort`，`MDnsClient.start()` 必然抛错）。
  /// 置为 null 恢复真实行为。
  @visibleForTesting
  static List<DiscoveredInstance> Function(Duration timeout)? debugMdnsOverride;

  /// 测试替身：替换 UDP 兜底的结果。置为 null 恢复真实行为。
  @visibleForTesting
  static List<DiscoveredInstance> Function(Duration timeout)? debugUdpOverride;

  /// mDNS 浏览，超时内返回所有候选。网络异常（无 Wi-Fi 等）返回空列表，
  /// 由调用方回落到 UDP / 手输。
  ///
  /// 总预算 [timeout] 内会**多次重发**查询（见 [_queryWindow]），但一旦拿到
  /// 可用实例立即返回，不会为「可能还有第二个实例」把预算死等完。
  static Future<List<DiscoveredInstance>> browseMdns({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final override = debugMdnsOverride;
    if (override != null) return override(timeout);
    // Android 上没有多播锁就收不到 mDNS 应答（症状：电脑能发现、平板发现不了，
    // 且应用不报错）。见 core/multicast_lock.dart。
    await MulticastLock.acquire();
    try {
      return await _browseMdns(timeout);
    } finally {
      await MulticastLock.release();
    }
  }

  /// 单次 PTR 查询的收集窗口。
  ///
  /// `multicast_dns` 的 `lookup` 是 RFC 6762 §5.1 的 one-shot 查询：一个包发
  /// 出去就等，**不重传**。Wi-Fi 省电、AP 缓冲、客户端漫游都可能让这一个包
  /// 消失，丢掉就是整轮空。所以把总预算切成几个窗口重发，而不是等满 3s 才
  /// 换一次。
  static const _queryWindow = Duration(milliseconds: 800);

  /// 单条记录（SRV / TXT / A）的等待上限；实际取它与剩余预算的较小值。
  static const _recordTimeout = Duration(milliseconds: 800);

  static Future<List<DiscoveredInstance>> _browseMdns(Duration timeout) async {
    MDnsClient? client;
    try {
      final mdns = await _startMdnsClient();
      client = mdns;
      final deadline = DateTime.now().add(timeout);
      final found = <String, DiscoveredInstance>{};
      final pending = <String>{};

      while (_left(deadline) > Duration.zero) {
        await _collectPtrNames(mdns, pending, deadline);
        // 所有候选**并发**解析：串行时第二个实例要吃满第一个的等待时间，
        // 3s 预算里很容易被挤掉。同一份 FQDN 每轮只试一次，失败留在
        // pending 里下一轮再来。
        final names = pending.toList();
        final resolved = await Future.wait(
          names.map((name) => _resolveInstance(mdns, name, deadline)),
        );
        for (var i = 0; i < names.length; i++) {
          final instance = resolved[i];
          if (instance == null) continue;
          pending.remove(names[i]);
          // 同名不同 id 全部展示由用户选；这里按 instance_id 去重。
          found.putIfAbsent(instance.instanceId, () => instance);
        }
        // 有结果就收工；连 PTR 都没收到（pending 为空）才说明这轮查询丢了，
        // 继续下一轮重发。PTR 收到但 SRV/TXT 没解析出来时不重发——那已经是
        // 对端的问题，再发同一个包也不会变。
        if (found.isNotEmpty || pending.isNotEmpty) break;
      }
      if (pending.isNotEmpty) {
        diag('mdns.unresolved', 'names=${pending.toList()}');
      }
      diag('mdns.result', 'instances=${found.values.toList()}');
      return found.values.toList();
    } on Object catch (e, st) {
      // mDNS 不可用（无多播权限 / 接口异常）不是错误：返回空让调用方降级。
      diag('mdns.failed', '$e\n$st');
      return const [];
    } finally {
      client?.stop();
    }
  }

  /// 启动 mDNS 客户端，只在**确认能加入多播组**的接口上监听。
  ///
  /// 为什么不能直接用 `client.start()`：它把「绑定 5353 + 遍历
  /// `NetworkInterface.list()` 逐个 `joinMulticast`」放在同一个 Future 里，
  /// 任何一次 join 抛错（Android 上常见：down 掉的 rmnet、没有地址的
  /// dummy0）都会让整个 start 失败；而且失败时库不会关闭已绑定的 socket，
  /// `_starting` 也留在 true，连 `stop()` 都调不了。异常再被 [_browseMdns]
  /// 吞成空列表——表现同样是「电脑能发现、App 一个都没有」。
  static Future<MDnsClient> _startMdnsClient() async {
    final interfaces = await _joinableInterfaces();
    final client = MDnsClient();
    await client.start(
      interfacesFactory: (type) async => interfaces.where(
        (interface) => interface.addresses.any((a) => a.type == type),
      ),
    );
    return client;
  }

  /// 候选接口：有 IPv4 地址、非环回、非链路本地。
  ///
  /// 环回接口上加入多播组只会收到本机自己发的包，没有意义；链路本地地址
  /// （169.254.x.x）说明这台机器没拿到 DHCP，广播也出不去。
  static Future<List<NetworkInterface>> _usableInterfaces() async {
    try {
      final all = await NetworkInterface.list(type: InternetAddressType.IPv4);
      final usable = all.where((i) => i.addresses.isNotEmpty).toList();
      if (usable.isNotEmpty) return usable;
    } on Object catch (e, st) {
      diag('mdns.interfaces.failed', '$e\n$st');
    }
    // 枚举失败或全被滤掉：交回库的默认口径（含环回 / 链路本地），
    // 至少不比改动前更差。
    final all = await NetworkInterface.list(
      includeLinkLocal: true,
      includeLoopback: true,
      type: InternetAddressType.IPv4,
    );
    return all.toList();
  }

  /// 在临时 socket 上预检 `joinMulticast`，剔除加入不了组播的接口。
  ///
  /// 探针绑随机端口、用完立刻关闭，所以不会像「start 失败再重试」那样每次
  /// 失败都漏一个 5353 socket。调用口径与库内部一致（`anyIPv4` 上 join
  /// 224.0.0.251），失败原因打日志便于真机排查。
  static Future<List<NetworkInterface>> _joinableInterfaces() async {
    final candidates = await _usableInterfaces();
    final joinable = <NetworkInterface>[];
    for (final interface in candidates) {
      RawDatagramSocket? probe;
      try {
        probe = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        probe.joinMulticast(InternetAddress('224.0.0.251'), interface);
        joinable.add(interface);
      } on Object catch (e) {
        diag('mdns.iface.skip', '${interface.name}: $e');
      } finally {
        probe?.close();
      }
    }
    return joinable;
  }

  /// 发一次 PTR 查询（命中缓存时库不会重复发包），把实例 FQDN 收进 [out]。
  static Future<void> _collectPtrNames(
    MDnsClient client,
    Set<String> out,
    DateTime deadline,
  ) async {
    final query = ResourceRecordQuery.serverPointer(_dnsName(serviceType));
    await for (final ptr in _lookupWithin<PtrResourceRecord>(
      client,
      query,
      deadline,
      maxWait: _queryWindow,
    )) {
      out.add(_dnsName(ptr.domainName));
    }
  }

  /// 在剩余预算内取记录：最多等 [maxWait]（默认 [_recordTimeout]），预算更少
  /// 就按预算来。
  ///
  /// `timeout` 同时是库内部「待处理请求」的计时器，按窗口传进去可以避免
  /// 没人监听的请求滞留到库的 5s 默认值。
  static Stream<T> _lookupWithin<T extends ResourceRecord>(
    MDnsClient client,
    ResourceRecordQuery query,
    DateTime deadline, {
    Duration maxWait = _recordTimeout,
  }) {
    final left = _left(deadline);
    if (left <= Duration.zero) return Stream<T>.empty();
    final window = left < maxWait ? left : maxWait;
    return client
        .lookup<T>(query, timeout: window)
        .timeout(window, onTimeout: (sink) => sink.close());
  }

  /// 距离 [deadline] 还剩多少时间；已过期返回 0，避免负 Duration 传给
  /// `Stream.timeout`。
  static Duration _left(DateTime deadline) {
    final left = deadline.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// 解析单个 mDNS 实例：SRV（target + port）→ TXT（七字段）→ A 记录（IPv4）。
  static Future<DiscoveredInstance?> _resolveInstance(
    MDnsClient client,
    String instanceName,
    DateTime deadline,
  ) async {
    try {
      String? target;
      var port = 8443;
      await for (final srv in _lookupWithin<SrvResourceRecord>(
        client,
        ResourceRecordQuery.service(instanceName),
        deadline,
      )) {
        target = srv.target;
        port = srv.port;
        break;
      }
      if (target == null) return null;

      Map<String, dynamic>? txt;
      await for (final record in _lookupWithin<TxtResourceRecord>(
        client,
        ResourceRecordQuery.text(instanceName),
        deadline,
      )) {
        txt = parseTxtStrings(record.text);
        break;
      }

      String? address;
      await for (final a in _lookupWithin<IPAddressResourceRecord>(
        client,
        ResourceRecordQuery.addressIPv4(target),
        deadline,
      )) {
        address = a.address.address;
        break;
      }

      final merged = <String, dynamic>{
        ...?txt,
        // SRV 的端口优先于 TXT（TXT 缺 tls_port 时的兜底）。
        'tls_port': port,
      };
      // 没解析到 A 记录时退回 SRV target（可能是 imagopact.local. 之类）。
      final host = address ?? _stripMdnsSuffix(target);
      return DiscoveredInstance.fromJson(
        merged,
        host: host,
        source: 'mdns',
      );
    } on Object {
      return null;
    }
  }

  /// `imagopact.local.` → `imagopact.local`（尾部点只用于 DNS 协议）。
  static String _stripMdnsSuffix(String target) =>
      target.endsWith('.') ? target.substring(0, target.length - 1) : target;

  /// 交给 `ResourceRecordQuery` 的名字必须无尾点（见 [serviceType] 注释）。
  static String _dnsName(String name) => _stripMdnsSuffix(name);

  /// UDP 48899 广播兜底。应答是单行 JSON（键集合同 TXT）。
  static Future<List<DiscoveredInstance>> probeUdp({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final override = debugUdpOverride;
    if (override != null) return override(timeout);
    // 广播包同样受 Android 的多播/广播过滤影响，一并持锁。
    await MulticastLock.acquire();
    try {
      return await _probeUdp(timeout);
    } finally {
      await MulticastLock.release();
    }
  }

  static Future<List<DiscoveredInstance>> _probeUdp(Duration timeout) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      socket.send(
        udpProbe.codeUnits,
        InternetAddress('255.255.255.255'),
        udpPort,
      );
      final found = <String, DiscoveredInstance>{};
      await for (final event in socket.timeout(
        timeout,
        onTimeout: (sink) => sink.close(),
      )) {
        if (event != RawSocketEvent.read) continue;
        final datagram = socket.receive();
        if (datagram == null) continue;
        final instance = parseUdpResponse(
          utf8.decode(datagram.data, allowMalformed: true),
          datagram.address.address,
        );
        if (instance != null && !found.containsKey(instance.instanceId)) {
          found[instance.instanceId] = instance;
        }
      }
      diag('udp.result', 'instances=${found.values.toList()}');
      return found.values.toList();
    } on Object catch (e, st) {
      diag('udp.failed', '$e\n$st');
      return const [];
    } finally {
      socket?.close();
    }
  }

  /// 手输地址后的 HTTP 探测：`GET /api/discover`。
  ///
  /// **不做指纹核对**：discover 接口本身不含凭据也不返回 SPKI；
  /// 指纹必须由配对页在正式连接时从 TLS 握手现场拿到。
  static Future<DiscoverInfo> probeHttp(String baseUrl) async {
    final client = ApiClient(baseUrl: baseUrl, token: '');
    try {
      return await client.discover();
    } finally {
      client.close();
    }
  }

  /// 解析 mDNS TXT 记录原文。multicast_dns 把多个长度前缀字符串用换行
  /// 拼接成单个 [raw]，这里逐行解析 `k=v`；白名单外的键丢弃。
  ///
  /// 白名单（§2.3）：v / id / name / api / auth / tls / tls_port。
  static Map<String, dynamic> parseTxtStrings(String raw) {
    const whitelist = {'v', 'id', 'name', 'api', 'auth', 'tls', 'tls_port'};
    final map = <String, dynamic>{};
    for (final entry in raw.split('\n')) {
      final idx = entry.indexOf('=');
      if (idx <= 0) continue;
      final key = entry.substring(0, idx);
      if (!whitelist.contains(key)) continue;
      map[key] = entry.substring(idx + 1);
    }
    return map;
  }

  /// 解析 UDP 48899 单行 JSON 应答。畸形行返回 null（不抛）。
  static DiscoveredInstance? parseUdpResponse(String line, String fromHost) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return null;
      return DiscoveredInstance.fromJson(
        decoded.cast<String, dynamic>(),
        host: fromHost,
        source: 'udp',
      );
    } on FormatException {
      return null;
    }
  }
}
