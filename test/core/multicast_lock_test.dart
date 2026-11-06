import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/multicast_lock.dart';

/// 多播锁的引用计数（局域网文档 §11.5 C3）。
///
/// 关键不变量：**mDNS 与 UDP 两条发现通道并发跑**，谁先结束谁就 release。
/// 若用布尔记账，先结束的那条会把原生锁放掉，另一条还在收包却已经没了
/// 过滤豁免——症状是「有时能发现、有时发现不了」，比稳定失败更难查。
void main() {
  // 平台通道的 mock 需要 binding 就绪。
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    MulticastLock.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('imagopact/net'),
          (call) async {
            calls.add(call);
            return true;
          },
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('imagopact/net'), null);
    MulticastLock.resetForTest();
  });

  test('单次 acquire/release：原生锁成对调用', () async {
    await MulticastLock.acquire();
    expect(calls.map((c) => c.method), ['acquireMulticastLock']);

    await MulticastLock.release();
    expect(
      calls.map((c) => c.method),
      ['acquireMulticastLock', 'releaseMulticastLock'],
    );
  });

  test('并发两条通道：只 acquire 一次，且最后一个退出才 release', () async {
    // mDNS 与 UDP 同时开始。
    await MulticastLock.acquire();
    await MulticastLock.acquire();
    expect(
      calls.where((c) => c.method == 'acquireMulticastLock').length,
      1,
      reason: '原生侧本来就幂等，但重复调用没有意义',
    );
    expect(MulticastLock.holders, 2);

    // 先结束的那条通道退出：锁不能放。
    await MulticastLock.release();
    expect(
      calls.where((c) => c.method == 'releaseMulticastLock'),
      isEmpty,
      reason: '还有一条通道在收包，提前放锁会让它收不到应答',
    );
    expect(MulticastLock.holders, 1);

    // 最后一条退出才真正放锁。
    await MulticastLock.release();
    expect(calls.where((c) => c.method == 'releaseMulticastLock').length, 1);
    expect(MulticastLock.holders, 0);
  });

  test('原生通道不可用（非 Android）不抛异常', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('imagopact/net'), null);

    // 桌面 / 测试环境没有这个插件：调用会抛 MissingPluginException，
    // 必须被吞掉——拿不到锁只是「可能收不到多播包」，不该让发现流程崩。
    await MulticastLock.acquire();
    await MulticastLock.release();
    expect(MulticastLock.holders, 0);
  });

  test('原生 acquire 抛错时不阻断流程', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('imagopact/net'),
          (call) async => throw PlatformException(code: 'multicast_failed'),
        );

    await MulticastLock.acquire();
    expect(MulticastLock.holders, 1);
    await MulticastLock.release();
    expect(MulticastLock.holders, 0);
  });
}
