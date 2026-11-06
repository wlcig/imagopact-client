import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/auth.dart' show DiscoverInfo;
import '_diag.dart';
import 'api_client.dart';
import 'app_settings.dart';
import 'discovery.dart';

/// 断连自动重发现（前端需求 §2.3 的补充路径）。
///
/// 现状缺口：mDNS/UDP 发现只活在 [DiscoveryPage]（配对页），而配对页只在
/// 「未配置」或「401 / 指纹不符」时出现；后端 IP 变化抛的是网络错误，
/// 会话状态机不动，用户只会看到「无法连接后端服务」。
///
/// 这里补一条接线：网络失败后跑一次发现，找到 **instance_id 与已配对实例
/// 一致** 的候选，再现场核对 SPKI pin（同实例换 IP，证书不变，pin 应当
/// 原样通过），两关都过才改写 baseUrl——由设置回流自动重建客户端与页面。
///
/// 安全边界：
/// - 只认 instance_id 完全一致的实例；发现不到 / 对不上就放弃，不猜测；
/// - SPKI pin 为空（老安装未配对）一律不动，不存在「首次信任」的自动放行；
/// - discover 响应里的 instance_id 做二次核对，防 TXT/UDP 应答伪造。
class AutoReconnect {
  AutoReconnect._();

  /// 冷却窗：错误态会反复重建，不给尝试限频就会打爆局域网广播。
  static const _cooldown = Duration(seconds: 30);

  static DateTime? _lastAttemptAt;
  static bool _inFlight = false;

  /// 是否正在尝试（UI 可用来显示「正在重新发现…」）。
  static bool get inFlight => _inFlight;

  /// 距上次尝试是否还在冷却期内。
  static bool get coolingDown {
    final last = _lastAttemptAt;
    return last != null && DateTime.now().difference(last) < _cooldown;
  }

  /// 清空状态（测试用）。
  @visibleForTesting
  static void reset() {
    _lastAttemptAt = null;
    _inFlight = false;
  }

  /// 测试替身：替换现场校验的 discover 调用（避免测试真去建 TLS 连接）。
  /// 置为 null 恢复真实行为。
  @visibleForTesting
  static DiscoverInfo Function(String baseUrl)? debugDiscoverOverride;

  /// 尝试一次自动重发现。返回是否成功换址。
  ///
  /// 成功后 [onSave] 写入新设置，客户端与页面由 provider 回流自动重建，
  /// 调用方无需再做别的。
  static Future<bool> attempt({
    required AppSettings settings,
    required Future<void> Function(AppSettings next) onSave,
  }) async {
    if (_inFlight || coolingDown) return false;
    // 未配对（无 instance_id / 无 pin）没有「同一实例」可依据，不自动连。
    final savedId = settings.instanceId.trim();
    final savedPin = settings.spkiPin.trim();
    if (savedId.isEmpty || savedPin.isEmpty) return false;
    _inFlight = true;
    _lastAttemptAt = DateTime.now();
    try {
      final results = await Future.wait<List<DiscoveredInstance>>([
        DiscoveryService.browseMdns(),
        DiscoveryService.probeUdp(),
      ]);
      DiscoveredInstance? match;
      for (final instance in [...results[0], ...results[1]]) {
        if (instance.isSupported && instance.instanceId == savedId) {
          match = instance;
          break;
        }
      }
      if (match == null) {
        diag('reconnect.miss', 'saved=$savedId');
        return false;
      }
      final newBase = match.baseUrl;
      if (newBase == settings.baseUrl.trim()) {
        diag('reconnect.same', newBase);
        return false;
      }
      // 现场校验：pin 不匹配（换钥 / 中间人）会在 TLS 层直接失败；
      // discover 响应的 instance_id 再核一遍，防发现应答伪造。
      DiscoverInfo info;
      final override = debugDiscoverOverride;
      if (override != null) {
        info = override(newBase);
      } else {
        final client = ApiClient(
          baseUrl: newBase,
          token: settings.token,
          spkiPin: savedPin,
          timeout: const Duration(seconds: 5),
        );
        try {
          info = await client.discover();
        } finally {
          client.close();
        }
      }
      if (info.instanceId.isNotEmpty && info.instanceId != savedId) {
        diag('reconnect.mismatch', '${info.instanceId} != $savedId');
        return false;
      }
      await onSave(settings.copyWith(baseUrl: newBase));
      diag('reconnect.ok', newBase);
      return true;
    } on Object catch (e, st) {
      // 发现不到 / 校验失败都只是「这次没连上」：错误态仍在，用户可以手动重试。
      diag('reconnect.failed', '$e\n$st');
      return false;
    } finally {
      _inFlight = false;
    }
  }
}
