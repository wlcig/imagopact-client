import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/providers.dart';
import 'core/theme.dart';
import 'core/token_renewal.dart';
import 'features/discovery/discovery_page.dart';
import 'features/home/app_shell.dart';
import 'features/settings/pages/change_password_page.dart';

/// 应用根：设置、后端客户端都由 provider 提供，
/// 所以任何一处改了设置（含切换动画、轮播间隔）都会立刻反映到所有页面。
///
/// v1.72 起多了会话门控（需求 §2.3 客户端状态机）：
/// - 未配置 / 凭据失效（401 / 指纹不符）→ [DiscoveryPage]（启动即自动探测，
///   网格选节点 → 核对指纹 → 输密码）；
/// - 临时密码登录后被要求改密（403 password_change_required）→ 改密页；
/// - 正常 → 主界面。
///
/// v1.74.17 起主界面外套了一层 [_TokenRenewalHost]：令牌剩余 ≤ 7 天时
/// 主动续期，避免这台常驻相框每次到期都要人工重新登录。
class ImagopactApp extends ConsumerWidget {
  const ImagopactApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final session = ref.watch(sessionStateProvider);

    return MaterialApp(
      title: 'imagopact',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: _TokenRenewalHost(
        // 停在配对 / 改密页时不要续期：那里的凭据本来就是坏的或受限的，
        // 续期只会换来 401，把用户在两页之间来回踢。
        active: session == SessionState.ok && settings.isConfigured,
        child: _home(session, settings.isConfigured),
      ),
    );
  }

  static Widget _home(SessionState session, bool configured) {
    if (!configured || session == SessionState.reauth) {
      return const DiscoveryPage();
    }
    if (session == SessionState.passwordChangeRequired) {
      return const ChangePasswordPage(embedded: true, forced: true);
    }
    return const AppShell();
  }
}

/// 令牌滑动续期的驱动器。
///
/// 这是一台常驻相框，可能连续跑几周不重启——只靠「启动时检查」会漏掉
/// 「一直不重启、跑满 30 天」这种最坏情况，所以设三个触发点：
///   1. 启动 / 重新进入主界面（登录成功、AutoReconnect 修好地址后补一次）；
///   2. 每 6 小时定时（覆盖「一直亮着不重启」，息屏时定时器可能不跑，
///      由第 3 点兜底）；
///   3. 从后台回到前台（相框夜里息屏、早上亮起）。
///
/// 三个触发点共用节流：成功一次后 6 小时内不再发请求。判定阈值是「剩余
/// ≤ 7 天」，所以正常运行一年也就发十几次 POST。
class _TokenRenewalHost extends ConsumerStatefulWidget {
  const _TokenRenewalHost({required this.active, required this.child});

  /// 仅当已配对且会话正常时才续期。
  final bool active;
  final Widget child;

  @override
  ConsumerState<_TokenRenewalHost> createState() => _TokenRenewalHostState();
}

class _TokenRenewalHostState extends ConsumerState<_TokenRenewalHost>
    with WidgetsBindingObserver {
  static const Duration _tick = Duration(hours: 6);

  Timer? _timer;

  /// 上一次**实际发请求**的时间（不是触发时间）。
  DateTime? _lastCheck;

  /// 下一次允许发请求的最小间隔。失败时缩短到 1 小时，
  /// 避免「启动时 NAS 还在休眠」把重试拖到 6 小时后。
  Duration _gap = _tick;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(_tick, (_) => _maybeRenew());
    if (widget.active) {
      // 首帧之后再发请求：启动阶段 TLS 握手、设置加载都在抢同一段时间。
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeRenew());
    }
  }

  @override
  void didUpdateWidget(_TokenRenewalHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.active && widget.active) _maybeRenew();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _maybeRenew();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _maybeRenew() {
    if (!widget.active || !mounted) return;
    final now = DateTime.now();
    final last = _lastCheck;
    if (last != null && now.difference(last) < _gap) return;
    _lastCheck = now;
    unawaited(_run(now));
  }

  Future<void> _run(DateTime now) async {
    final outcome = await ref.read(tokenRenewalProvider).check(now: now);
    if (!mounted) return;
    _gap = outcome == RenewOutcome.failed
        ? const Duration(hours: 1)
        : _tick;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
