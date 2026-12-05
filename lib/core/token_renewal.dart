// 设备令牌的滑动续期（服务端 v1.74.17 `POST /api/auth/renew`）。
//
// 背景：令牌 30 天 TTL、没有 refresh token，旧逻辑下到期只能重新输密码。
// 服务端新增的 renew 是**滑动续期**——同一个 Token 字符串，把 expires_at
// 推后一个 TTL，旧凭据不撤销。于是客户端只需要在「快到期」时提前续一次，
// 常驻设备就不会再被动掉线。
//
// 为什么阈值取 7 天而不是「最后一小时」：
//   - 这是一台常驻相框，可能连续跑几周不重启；窗口留够 7 天，即使中间
//     碰上服务端停机、平板断网几天，也还有机会续上；
//   - 续期本身没有副作用（不换令牌、不踢其他设备），提前续的成本只是
//     每 30 天一次 POST，所以宁可早不愿晚。
//
// 安全边界在服务端：只有**当前有效**的凭据能续期。已过期 → 401
// `token_expired`（只能重新登录），已撤销 → 401 `device_revoked`。
// 这两种都由 [ApiClient.onAuthFailure] 送回配对页，本文件不重复处理。
import 'dart:async';

import '_diag.dart';
import 'api_client.dart';
import 'app_settings.dart';

/// 一次续期判定的结果。
enum RenewOutcome {
  /// 剩余有效期仍多于阈值，没有发请求。
  notDue,

  /// 已续期，本地 `tokenExpiresAt` 已写入新值。
  renewed,

  /// 凭据已过期 / 被撤销：`ApiClient` 已把用户送回配对页。
  reauth,

  /// 服务端版本过旧（404 / 405），本进程内不再重试。
  unsupported,

  /// 网络不通或 5xx：静默失败，等下一次触发（下一次启动 / 定时 / 回前台）。
  failed,
}

/// 滑动续期的判定与执行，纯 Dart、不依赖 widget，便于单测。
class TokenRenewal {
  TokenRenewal({
    required this.client,
    required this.settings,
    required this.save,
  });

  /// 懒取：服务地址变化后 `apiClientProvider` 会重建，续期要拿当前那个。
  final ApiClient Function() client;
  final AppSettings Function() settings;
  final Future<void> Function(AppSettings next) save;

  /// 剩余有效期 ≤ 7 天就续。服务端不限制续期窗口，这个阈值纯属客户端
  /// 的「保守提前量」，调大只是多几次 POST，调小会牺牲容错。
  static const Duration threshold = Duration(days: 7);

  /// 本进程内是否已被判定为「服务端不支持续期」（旧版本 404）。
  ///
  /// 只存在内存里：升级服务端后重启 App 即恢复，不会写进 Hive 造成
  /// 永久禁用。
  bool _unsupported = false;

  /// 纯判定：是否该发续期请求。
  ///
  /// `tokenExpiresAt == null` 时返回 true——本地不知道到期时间（v3 之前的
  /// 旧设置或服务端未下发），交给服务端裁决一次；成功后本地就有了新时间，
  /// 之后自然按 7 天阈值走。
  static bool shouldRenew(AppSettings settings, {DateTime? now}) {
    if (!settings.isConfigured) return false;
    final expires = settings.tokenExpiresAt;
    if (expires == null) return true;
    final current = (now ?? DateTime.now()).toUtc();
    return expires.toUtc().difference(current) <= threshold;
  }

  /// 执行一次检查。**永不抛异常**：续期是后台动作，失败不能影响 UI。
  Future<RenewOutcome> check({DateTime? now}) async {
    final current = settings();
    if (!shouldRenew(current, now: now)) return RenewOutcome.notDue;
    if (_unsupported) return RenewOutcome.unsupported;

    try {
      final result = await client().renewToken();
      final expires = result.expiresAt;
      if (expires == null) {
        // 服务端没回到期时间：不改本地状态，下次触发再试。
        diag('auth.renew.noExpiry', 'device=${result.deviceId}');
        return RenewOutcome.failed;
      }
      // 只写 tokenExpiresAt：Token 字符串没变，tokenHint 保持登录时那份
      // （renew 的 hint 前缀规范与 login 不同，覆盖会显示成两个省略号）。
      await save(current.copyWith(tokenExpiresAt: expires));
      diag(
        'auth.renewed',
        'device=${result.deviceId} expires=${expires.toIso8601String()}',
      );
      return RenewOutcome.renewed;
    } on ApiException catch (e) {
      if (e.requiresReauth) {
        // 已过期 / 已撤销：ApiClient 的 onAuthFailure 已切到配对页。
        diag('auth.renew.reauth', 'code=${e.code}');
        return RenewOutcome.reauth;
      }
      if (e.statusCode == 404 || e.statusCode == 405) {
        // 服务端还没有这个接口（< v1.74.17）：别再每 6 小时撞一次。
        _unsupported = true;
        diag('auth.renew.unsupported', 'status=${e.statusCode}');
        return RenewOutcome.unsupported;
      }
      diag('auth.renew.failed', 'code=${e.code} status=${e.statusCode}');
      return RenewOutcome.failed;
    } on Object catch (e) {
      diag('auth.renew.error', '$e');
      return RenewOutcome.failed;
    }
  }
}
