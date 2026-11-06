import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android 多播锁桥接（局域网文档 §11.5 C3）。
///
/// **为什么必需**：Android 9（API 28）起，系统默认**丢弃**发给未持有
/// `WifiManager.MulticastLock` 的应用的多播包。即使声明了
/// `CHANGE_WIFI_MULTICAST_STATE`，不 acquire 这个锁，mDNS
/// （224.0.0.251:5353）的应答同样收不到——表现就是「电脑能发现、平板发现不了」。
///
/// **为什么是引用计数而不是布尔**：发现流程里 mDNS 与 UDP 两条通道是
/// **并发**跑的（`Future.wait`）。谁先结束谁就 release，若用布尔记账，
/// 先结束的那条会把原生锁放掉，另一条还在收包却已经没了过滤豁免——
/// 于是「有时能发现、有时发现不了」，比稳定失败更难查。
/// 计数降到 0 才真正 release。
///
/// **非 Android 平台**（Windows / iOS / 桌面测试）没有这个通道，
/// 方法调用会抛 [MissingPluginException]——直接忽略：那些平台没有
/// Android 的多播过滤机制，不需要锁。
class MulticastLock {
  const MulticastLock._();

  /// 与 `android/.../MainActivity.kt` 的 MethodChannel 同名。
  static const MethodChannel _channel = MethodChannel('imagopact/net');

  /// 当前持有者数量（每条发现通道各算一个）。
  static int _holders = 0;

  /// 原生锁是否已被 acquire 过（含「已尝试但失败」与「非 Android 平台」两种
  /// 不需要再调原生的情形）。
  static bool _acquired = false;

  /// 申请多播锁。失败不抛——拿不到锁只是「可能收不到多播包」，
  /// 不该让整个发现流程崩掉（UDP 通道仍可工作）。
  static Future<void> acquire() async {
    _holders += 1;
    if (_acquired) return;
    try {
      await _channel.invokeMethod<bool>('acquireMulticastLock');
      _acquired = true;
    } on MissingPluginException {
      // 非 Android 平台：没有多播过滤，不需要原生锁。
      _acquired = true;
    } on Object catch (e) {
      // 原生侧拒绝（PlatformException）与「没有 PlatformChannel 绑定」
      // （纯 Dart 测试）都走这里：同样只是少一层过滤豁免，不能中断发现。
      debugPrint('MulticastLock.acquire 失败：$e');
      // 拿不到锁也不能反复调：标记后 release 不再碰原生。
      _acquired = true;
    }
  }

  /// 释放多播锁。**只有最后一个持有者退出时才真正放锁**。
  static Future<void> release() async {
    if (_holders <= 0) return;
    _holders -= 1;
    if (_holders > 0) return;
    if (!_acquired) return;
    _acquired = false;
    try {
      await _channel.invokeMethod<bool>('releaseMulticastLock');
    } on MissingPluginException {
      // 非 Android 平台：无事可做。
    } on Object catch (e) {
      debugPrint('MulticastLock.release 失败：$e');
    }
  }

  /// 当前持有者数量（测试用）。
  @visibleForTesting
  static int get holders => _holders;

  /// 重置进程内记账（测试用）。
  @visibleForTesting
  static void resetForTest() {
    _holders = 0;
    _acquired = false;
  }
}
