import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/api_client.dart';
import '../../core/app_settings.dart';
import '../../core/discovery.dart';
import '../../core/keyboard.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/tls_pin.dart';
import '../../models/auth.dart';

/// 客户端版本号，登录时随 `app_version` 上报，设备列表里可见。
const String kAppVersion = 'flutter-1.0.0';

/// 测试钩子：替换页面内部新建的 [ApiClient]。
///
/// 探测页要对**候选地址**新建客户端（地址来自发现结果，不是配置），
/// 不能用 `apiClientProvider` 注入，所以留这个工厂钩子给 widget 测试用。
/// 置为 null 恢复真实行为。
@visibleForTesting
typedef DiscoveryClientFactory =
    ApiClient Function(
      String baseUrl,
      String token, {
      String spkiPin,
      void Function(SpkiFingerprint fingerprint)? onFirstSeenCertificate,
    });

/// 测试钩子：模拟「握手现场捕获到证书指纹」。
///
/// MockClient 不走真实 TLS 握手，拿不到指纹；没有这个钩子就测不到
/// 「核对指纹 → 输入密码」这一段流程。置为 null 恢复真实行为。
@visibleForTesting
SpkiFingerprint? debugFingerprintOverride;

/// 测试钩子：替换系统 UI 模式（状态栏 / 导航栏显隐）的切换。
///
/// `SystemChrome.setEnabledSystemUIMode` 在 widget test 里**抓不到**——
/// 它在 `initState` 中调用，而那时的平台通道消息还没接上 mock handler
/// （实测：放在 `build` 里能抓到，放在 `initState` 里抓不到）。
/// 用钩子把「要切到什么模式」暴露出来，测试就能断言整页确实是沉浸式。
@visibleForTesting
void Function(SystemUiMode mode)? debugSetSystemUiMode;

/// 局域网发现 / 配对页（前端需求 §2.3）。
///
/// **为什么单独一页而不是设置里的一个子页**：
/// 客户端状态机（§2.3）的第一态是 `unpaired`——没有可用凭据时用户什么都做不了，
/// 这一步必须是一段**连续的、不被打断的任务**：发现 → 核对指纹 → 输密码。
/// 把它做成设置页里的表单，用户得先「设置 → 连接与服务」才能发现服务，
/// 而服务地址本来就是 DHCP 变的，每次重装 App 都要重来一遍。
///
/// **三步流程**（每步都有明确指示，避免用户不知道自己在哪）：
/// 1. **发现**：启动即自动探测（mDNS + UDP 兜底 + 上次地址快速回连），
///    结果以网格卡片呈现，同名多实例全部列出由用户选；
/// 2. **核对指纹**：展示握手现场拿到的 SPKI 指纹，用户与 NAS 上
///    `docker logs <容器> 2>&1 | grep spki=` 的输出比对，确认后才落 pin；
/// 3. **输入密码**：管理员密码换设备令牌（30 天 TTL）。
///
/// **顺序不可调换**：指纹核对在密码进入请求体**之前**（局域网文档 §6.2）。
/// 顺序反了就等于「先交密码再验身份」，那是最容易被钓鱼的形态。
///
/// 整页沉浸式：隐藏系统状态栏与底部导航栏，只留应用自己的界面。
class DiscoveryPage extends ConsumerStatefulWidget {
  const DiscoveryPage({super.key, this.immersive = true});

  /// 是否整页沉浸（隐藏系统状态栏与底部导航栏）。
  ///
  /// 启动落点用 `true`：这一页就是全部界面，系统栏只是噪音。
  /// 从设置页 push 进来时用 `false`——设置本身是在有系统栏的环境里用的，
  /// 突然把系统栏藏掉会让人以为进了别的 App。
  final bool immersive;

  /// 测试钩子：替换页面内部新建的客户端（见 [DiscoveryClientFactory]）。
  @visibleForTesting
  static DiscoveryClientFactory? debugClientFactory;

  @override
  ConsumerState<DiscoveryPage> createState() => _DiscoveryPageState();
}

/// 配对流程的三步。
enum _Stage {
  /// 找服务。
  discover,

  /// 核对证书指纹。
  fingerprint,

  /// 输入管理员密码。
  password;

  String get label => switch (this) {
    _Stage.discover => '发现服务',
    _Stage.fingerprint => '核对指纹',
    _Stage.password => '输入密码',
  };
}

class _DiscoveryPageState extends ConsumerState<DiscoveryPage> {
  /// 新建一个指向候选地址的客户端（未配凭据，仅用于免鉴权的 discover）。
  ApiClient _newClient(
    String baseUrl, {
    String spkiPin = '',
    Duration timeout = const Duration(seconds: 12),
    void Function(SpkiFingerprint fingerprint)? onFirstSeenCertificate,
  }) {
    final factory = DiscoveryPage.debugClientFactory;
    if (factory != null) {
      return factory(
        baseUrl,
        '',
        spkiPin: spkiPin,
        onFirstSeenCertificate: onFirstSeenCertificate,
      );
    }
    return ApiClient(
      baseUrl: baseUrl,
      token: '',
      spkiPin: spkiPin,
      timeout: timeout,
      onFirstSeenCertificate: onFirstSeenCertificate,
    );
  }

  _Stage _stage = _Stage.discover;

  // ---------------- 发现 ----------------

  /// 候选节点。来源可能是 mDNS / UDP / 上次地址 / 手动输入。
  final List<_Candidate> _candidates = [];

  bool _scanning = false;
  String? _scanNote;

  // ---------------- 指纹 ----------------

  /// 当前选中的候选节点。
  _Candidate? _selected;

  /// 探测结果（免凭据的实例身份）。
  DiscoverInfo? _info;

  /// 握手现场捕获的证书指纹（未经用户确认）。
  SpkiFingerprint? _liveFingerprint;

  /// 用户已确认指纹与 NAS 日志一致。
  bool _fingerprintConfirmed = false;

  /// 指纹不符：本地 pin 与现场指纹都带上，供人工判断。
  String? _mismatchLocalPin;
  String? _mismatchLivePin;

  bool _probing = false;

  // ---------------- 密码 ----------------

  final TextEditingController _password = TextEditingController();
  final TextEditingController _deviceName = TextEditingController();
  bool _obscure = true;
  bool _loggingIn = false;

  /// `auth_locked` 倒计时（秒）；>0 时禁止重复登录。
  int _lockCountdown = 0;
  Timer? _lockTimer;

  String? _error;

  @override
  void initState() {
    super.initState();
    // 沉浸式：隐藏顶部状态栏与底部导航栏（页面自己就是全部界面）。
    if (widget.immersive) {
      _applySystemUiMode(SystemUiMode.immersiveSticky);
    }
    final settings = ref.read(appSettingsProvider);
    _deviceName.text = settings.deviceName;
    unawaited(_scan());
  }

  @override
  void dispose() {
    _password.dispose();
    _deviceName.dispose();
    _lockTimer?.cancel();
    // 交还系统栏：主界面（AppShell）自己管沉浸态。
    if (widget.immersive) {
      _applySystemUiMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  /// 切换系统 UI 模式（状态栏 / 导航栏显隐）。
  void _applySystemUiMode(SystemUiMode mode) {
    final hook = debugSetSystemUiMode;
    if (hook != null) {
      hook(mode);
      return;
    }
    SystemChrome.setEnabledSystemUIMode(mode);
  }

  AppSettings get _settings => ref.read(appSettingsProvider);

  // ---------------- 发现流程 ----------------

  /// 启动即自动探测（局域网文档 §4.5 的客户端发现流程）。
  ///
  /// 三路并行：
  /// 1. **上次地址快速路径**：`baseUrl` 已配置时先直连试一次（上次成功 <5 分钟
  ///    就能连上的场景不必等广播），省掉一次广播等待；
  /// 2. **mDNS** 浏览 `_imagopact._tcp.local.`（3s 超时）；
  /// 3. **UDP 48899** 兜底广播（部分 AP 屏蔽多播）。
  Future<void> _scan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _scanNote = null;
    });

    final found = <String, _Candidate>{};

    try {
      // 1) 上次地址快速路径。
      final saved = _settings.baseUrl.trim();
      final savedTask = saved.isEmpty
          ? Future<List<_Candidate>>.value(const [])
          : _probeSaved(saved);

      final results = await Future.wait<Object>([
        savedTask,
        DiscoveryService.browseMdns(),
        DiscoveryService.probeUdp(),
      ]);

      for (final candidate in results[0] as List<_Candidate>) {
        found[candidate.key] = candidate;
      }
      for (final instance in results[1] as List<DiscoveredInstance>) {
        final candidate = _Candidate.fromInstance(instance);
        found.putIfAbsent(candidate.key, () => candidate);
      }
      for (final instance in results[2] as List<DiscoveredInstance>) {
        final candidate = _Candidate.fromInstance(instance);
        found.putIfAbsent(candidate.key, () => candidate);
      }
    } on Object catch (e) {
      // 单条通道异常不该让整页卡在「探测中」——兜底后走空态。
      if (!mounted) return;
      setState(() {
        _scanNote = '探测出错：${toApiException(e).display}';
      });
      return;
    } finally {
      // 无论如何都要解除「探测中」，否则界面永远停在这一步。
      if (mounted) setState(() => _scanning = false);
    }

    if (!mounted) return;
    setState(() {
      _candidates
        ..clear()
        ..addAll(found.values);
      if (_candidates.isEmpty) {
        _scanNote = '没有发现服务。请确认平板与 NAS 在同一局域网，'
            '或用右下角「手动输入地址」直接连接。';
      }
    });
  }

  /// 用已保存的地址探一次（快速路径）。
  ///
  /// **超时压到 3 秒**：这条路径是「顺手试一下」，不能拖住整个探测。
  /// 默认地址是 `https://192.168.2.11:8443`——用户换网络后它多半连不上，
  /// 按默认 12 秒等下去，首屏会白等十几秒才出广播结果。
  Future<List<_Candidate>> _probeSaved(String address) async {
    final client = _newClient(address, timeout: const Duration(seconds: 3));
    try {
      final info = await client.discover();
      if (!info.isSupported) return const [];
      return [
        _Candidate(
          key: info.instanceId.isEmpty ? address : info.instanceId,
          name: info.instanceName.isEmpty ? address : info.instanceName,
          host: Uri.parse(address).host,
          baseUrl: address,
          source: 'saved',
          apiVersion: info.apiVersion,
          instanceId: info.instanceId,
        ),
      ];
    } on Object {
      // 快速路径失败不报错：继续走广播发现。
      return const [];
    } finally {
      client.close();
    }
  }

  // ---------------- 指纹核对 ----------------

  /// 选中一个节点 → 探测它（免凭据）+ 捕获握手现场指纹。
  Future<void> _openCandidate(_Candidate candidate) async {
    setState(() {
      _selected = candidate;
      _stage = _Stage.fingerprint;
      _probing = true;
      _error = null;
      _info = null;
      _liveFingerprint = null;
      _fingerprintConfirmed = false;
      _mismatchLocalPin = null;
      _mismatchLivePin = null;
    });

    final storedPin = _settings.spkiPin;
    final client = _newClient(
      candidate.baseUrl,
      spkiPin: storedPin,
      onFirstSeenCertificate: (fp) {
        if (mounted) setState(() => _liveFingerprint = fp);
      },
    );
    try {
      final info = await client.discover();
      if (!mounted) return;
      final verdict = client.lastTlsVerdict;
      setState(() {
        _info = info;
        _liveFingerprint =
            verdict?.fingerprint ?? _liveFingerprint ?? debugFingerprintOverride;
        // 已有 pin 且握手一致：视为已核对，但**不自动跳阶段**——
        // 仍停在这一屏展示实例名与指纹，让用户看清连的是哪台机器。
        // 注意：确认标记不能再用来禁用按钮（见下方按钮的 onPressed），
        // 否则「已确认」就成了死路：标签说已确认、按钮却点不动。
        _fingerprintConfirmed =
            storedPin.isNotEmpty && verdict?.level == TrustLevel.pinned;
        if (!info.isSupported) {
          _error = info.authScheme.isEmpty
              ? '服务端未返回认证方式信息'
              : '服务端认证方式为 ${info.authScheme}，本客户端仅支持密码登录';
        } else if (!info.passwordSet) {
          _error = '服务端尚未设置管理员密码：请先在 NAS 本机执行 '
              'docker exec 重置密码（reset 仅接受环回来源）';
        }
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isIdentityMismatch) {
        final verdict = client.lastTlsVerdict;
        setState(() {
          _mismatchLocalPin = storedPin;
          _mismatchLivePin = verdict?.fingerprint.hex;
          _error = null;
        });
      } else {
        setState(() => _error = e.display);
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _error = toApiException(e).display);
    } finally {
      client.close();
      if (mounted) setState(() => _probing = false);
    }
  }

  void _backToDiscover() {
    setState(() {
      _stage = _Stage.discover;
      _selected = null;
      _info = null;
      _liveFingerprint = null;
      _fingerprintConfirmed = false;
      _mismatchLocalPin = null;
      _mismatchLivePin = null;
      _error = null;
    });
  }

  void _confirmFingerprint() {
    final fingerprint = _liveFingerprint;
    if (fingerprint == null) return;
    setState(() {
      _fingerprintConfirmed = true;
      _stage = _Stage.password;
      _error = null;
    });
    FocusScope.of(context).unfocus();
  }

  // ---------------- 登录 ----------------

  Future<void> _login() async {
    final candidate = _selected;
    final fingerprint = _liveFingerprint;
    if (candidate == null || fingerprint == null) return;
    final password = _password.text;
    if (password.isEmpty) {
      setState(() => _error = '请输入管理员密码');
      return;
    }
    if (!_fingerprintConfirmed) {
      setState(() => _error = '请先核对证书指纹并确认');
      return;
    }
    setState(() {
      _loggingIn = true;
      _error = null;
    });

    final client = _newClient(candidate.baseUrl);
    try {
      final result = await client.login(
        password,
        deviceId: _settings.deviceId,
        deviceName: _deviceName.text.trim().isEmpty
            ? AppSettings.defaultDeviceName
            : _deviceName.text.trim(),
        appVersion: kAppVersion,
      );
      if (!mounted) return;
      await _persistLogin(candidate, result, fingerprint);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthLocked) {
        _startLockCountdown(e.retryAfterSeconds ?? 600);
        setState(() => _error = '登录失败次数过多，服务端已临时锁定');
      } else if (e.isTooManyDevices) {
        setState(() => _error = '活动设备数已达上限（32）：请先在管理页撤销其他设备');
      } else if (e.statusCode == 401) {
        setState(() => _error = '密码错误');
      } else {
        setState(() => _error = e.display);
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _error = toApiException(e).display);
    } finally {
      client.close();
      if (mounted) setState(() => _loggingIn = false);
    }
  }

  Future<void> _persistLogin(
    _Candidate candidate,
    LoginResult result,
    SpkiFingerprint fingerprint,
  ) async {
    final next = _settings.copyWith(
      baseUrl: candidate.baseUrl,
      token: result.token,
      tokenHint: result.tokenHint,
      tokenExpiresAt: result.expiresAt,
      instanceId: _info?.instanceId ?? candidate.instanceId,
      instanceName: _info?.instanceName ?? candidate.name,
      apiVersion: _info?.apiVersion ?? candidate.apiVersion,
      spkiPin: fingerprint.hex,
      deviceName: _deviceName.text.trim().isEmpty
          ? AppSettings.defaultDeviceName
          : _deviceName.text.trim(),
    );
    await ref.read(appSettingsProvider.notifier).save(next);
    if (!mounted) return;
    ref.read(sessionStateProvider.notifier).restore();
    // 从主界面错误态手动进来的（路由栈上有主界面）：配对成功后自己关掉，
    // 底下已是按新地址重建的主界面。首启 / 被踢回配对页时它就是 home，
    // canPop 为 false，维持原有行为。
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
    if (result.passwordChangeRequired) {
      // 临时密码登录：任何业务接口都会 403，先去改密。
      ref.read(sessionStateProvider.notifier).requirePasswordChange();
    }
  }

  void _startLockCountdown(int seconds) {
    _lockTimer?.cancel();
    setState(() => _lockCountdown = seconds);
    _lockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _lockCountdown -= 1;
        if (_lockCountdown <= 0) timer.cancel();
      });
    });
  }

  // ---------------- 手动输入地址 ----------------

  Future<void> _askManualAddress() async {
    final controller = TextEditingController(text: _settings.baseUrl);
    final address = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('手动输入服务地址'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: '服务地址',
            hintText: '192.168.2.11:8443',
            helperText: '只填 IP 或 IP:端口也可以，缺省按 HTTPS 处理',
          ),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('连接'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (address == null || address.isEmpty || !mounted) return;

    final normalized = address.contains('://') ? address : 'https://$address';
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.host.isEmpty) {
      setState(() => _error = '地址格式不正确');
      return;
    }
    final candidate = _Candidate(
      key: 'manual:$normalized',
      name: uri.host,
      host: uri.host,
      baseUrl: normalized,
      source: 'manual',
      apiVersion: '',
      instanceId: '',
    );
    setState(() => _candidates.insert(0, candidate));
    await _openCandidate(candidate);
  }

  // ---------------- 界面 ----------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 20, 28, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(theme),
              const SizedBox(height: 20),
              _stepIndicator(),
              const SizedBox(height: 20),
              Expanded(child: _body()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(ThemeData theme) {
    // 从设置页 push 进来（immersive: false）时必须给一个显式返回入口：
    // 这一页没有 AppBar，原来只有应用内「返回列表」能退到第 1 步，
    // 用户想回设置页只能靠系统手势/返回键——与其它设置子页的风格也不一致。
    final canPop = !widget.immersive && Navigator.of(context).canPop();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (canPop) ...[
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(LucideIcons.arrowLeft, size: 22),
            color: AppColors.textPrimary,
            tooltip: '返回设置',
            // 与标题首行对齐，不让 48dp 的触摸区把标题压低。
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 48, minHeight: 40),
          ),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'imagopact',
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                  letterSpacing: -0.4,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _stage == _Stage.discover
                    ? '正在搜索局域网中的服务'
                    : _stage == _Stage.fingerprint
                    ? '第 2 步 · 核对服务证书指纹'
                    : '第 3 步 · 输入管理员密码',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        if (_stage == _Stage.discover)
          OutlinedButton.icon(
            onPressed: _scanning ? null : _scan,
            icon: _scanning
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.refreshCw, size: 18),
            label: Text(_scanning ? '探测中' : '重新探测'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 20),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
      ],
    );
  }

  /// 三步指示器：当前步高亮，已完成的步可点回去。
  Widget _stepIndicator() {
    const steps = _Stage.values;
    return Row(
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          if (i > 0)
            Expanded(
              child: Container(
                height: 2,
                margin: const EdgeInsets.symmetric(horizontal: 12),
                color: i <= steps.indexOf(_stage)
                    ? AppColors.accent
                    : AppColors.outline,
              ),
            ),
          _stepDot(steps[i], steps.indexOf(_stage) >= i),
        ],
      ],
    );
  }

  Widget _stepDot(_Stage stage, bool reached) {
    final active = stage == _stage;
    final color = reached ? AppColors.accent : AppColors.textTertiary;
    // 只有「已到达且不是当前步」的第一步可点回去；其余步骤不可点。
    final tappable = reached && !active && stage == _Stage.discover;
    return Semantics(
      button: tappable,
      label: tappable ? '回到第 1 步：${stage.label}' : stage.label,
      child: InkWell(
        onTap: tappable ? _backToDiscover : null,
        borderRadius: BorderRadius.circular(24),
        // 视觉圆点只有 28dp，但可点区域补到 48dp——Material 的最小触摸目标。
        // 原来用 GestureDetector 包 28dp 的圆点，手指头很难点准。
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active ? AppColors.accent : Colors.transparent,
                  border: Border.all(
                    color: reached ? AppColors.accent : AppColors.outline,
                    width: 2,
                  ),
                ),
                child: reached && !active
                    ? const Icon(
                        LucideIcons.check,
                        size: 15,
                        color: AppColors.accent,
                      )
                    : Text(
                        '${stage.index + 1}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: active ? Colors.white : color,
                        ),
                      ),
              ),
              const SizedBox(width: 8),
              Text(
                stage.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? AppColors.textPrimary : AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body() {
    switch (_stage) {
      case _Stage.discover:
        return _discoverBody();
      case _Stage.fingerprint:
        return _fingerprintBody();
      case _Stage.password:
        return _passwordBody();
    }
  }

  // ---------------- 第一步：发现 ----------------

  Widget _discoverBody() {
    if (_scanning && _candidates.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              LucideIcons.radar,
              size: 44,
              color: AppColors.accent,
            ),
            const SizedBox(height: 16),
            Text(
              '正在搜索局域网…',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'mDNS 与 UDP 广播并行探测，最长 3 秒',
              style: TextStyle(fontSize: 13, color: AppColors.textTertiary),
            ),
          ],
        ),
      );
    }

    if (_candidates.isEmpty) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: const Icon(
                  LucideIcons.wifi,
                  size: 34,
                  color: AppColors.textTertiary,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                '没有发现服务',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _scanNote ?? '请确认平板与 NAS 在同一局域网。',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.6,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _scan,
                    icon: const Icon(LucideIcons.refreshCw, size: 18),
                    label: const Text('重新探测'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: _askManualAddress,
                    icon: const Icon(LucideIcons.plus, size: 18),
                    label: const Text('手动输入地址'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: GridView.builder(
            padding: EdgeInsets.zero,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 340,
              // 196 而不是 172：窄屏（分屏 / 小窗）下底部的来源与版本
              // chip 会换行成两行，172 高会溢出 20 多像素。196 留够两行。
              mainAxisExtent: 196,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
            ),
            itemCount: _candidates.length,
            itemBuilder: (context, index) {
              final candidate = _candidates[index];
              return _InstanceCard(
                candidate: candidate,
                onTap: () => _openCandidate(candidate),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        _footer(),
      ],
    );
  }

  /// 底部信息条：扫描状态 + 手动输入入口。
  Widget _footer() {
    return Row(
      children: [
        Expanded(
          child: Text(
            _scanning
                ? '正在探测…'
                : '发现 ${_candidates.length} 个服务，点击卡片开始连接',
            style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
        ),
        TextButton.icon(
          onPressed: _askManualAddress,
          icon: const Icon(LucideIcons.plus, size: 18),
          label: const Text('手动输入地址'),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            foregroundColor: AppColors.accent,
          ),
        ),
      ],
    );
  }

  // ---------------- 第二步：核对指纹 ----------------

  Widget _fingerprintBody() {
    final candidate = _selected;
    if (candidate == null) return const SizedBox.shrink();

    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _panel(
                title: '核对服务证书指纹',
                subtitle:
                    '这是确认「你连的是自己家 NAS」的唯一一步。'
                    '请与 NAS 上执行 docker logs 后 grep spki= 得到的指纹比对。',
                icon: LucideIcons.shieldCheck,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _kv('服务地址', candidate.baseUrl),
                    if (_info != null) ...[
                      _kv('实例名称', _info!.instanceName),
                      _kv('API 版本', _info!.apiVersion),
                    ],
                    const SizedBox(height: 8),
                    if (_probing)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 12),
                            Text('正在握手并读取指纹…'),
                          ],
                        ),
                      )
                    else if (_mismatchLocalPin != null)
                      _mismatchPanel()
                    else if (_liveFingerprint != null)
                      _fingerprintPanel(_liveFingerprint!)
                    else
                      const Text(
                        '未取得证书指纹：请确认地址可达后重试。',
                        style: TextStyle(color: AppColors.danger),
                      ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      _errorBox(_error!),
                    ],
                    if (_fingerprintConfirmed) ...[
                      const SizedBox(height: 12),
                      const Text(
                        '已与本地保存的指纹一致，无需重新核对，直接继续即可。',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        TextButton.icon(
                          onPressed: _backToDiscover,
                          icon: const Icon(LucideIcons.arrowLeft, size: 18),
                          label: const Text('返回列表'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          // 只有「没拿到指纹」才禁用。已确认也必须可点——
                          // 上一版把 _fingerprintConfirmed 也塞进这个条件，
                          // 导致复登时按钮显示「指纹已确认」却永远是禁用态。
                          onPressed:
                              _liveFingerprint == null ? null : _confirmFingerprint,
                          icon: const Icon(LucideIcons.check, size: 18),
                          label: Text(
                            _fingerprintConfirmed ? '继续' : '指纹一致，继续',
                          ),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 指纹展示：4 字符分组，等宽，行距拉开。
  Widget _fingerprintPanel(SpkiFingerprint fingerprint) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'SPKI 指纹（SHA-256 · 十六进制）',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          SelectableText(
            fingerprint.groupedHex,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 17,
              height: 1.7,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.2,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          SelectableText(
            'Base64  ${fingerprint.base64}',
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11.5,
              height: 1.5,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'NAS 上的对照命令：docker logs <容器> 2>&1 | grep spki=（十六进制）',
            style: TextStyle(
              fontSize: 12,
              fontFamily: 'monospace',
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  /// 指纹不符：硬失败，两侧指纹都摆出来，不静默覆盖旧 pin。
  Widget _mismatchPanel() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.pinkSoft,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                LucideIcons.alertTriangle,
                size: 20,
                color: AppColors.danger,
              ),
              const SizedBox(width: 8),
              const Text(
                '证书与已配对的不一致',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.danger,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            '可能是服务端重装了私钥，也可能是中间人。请与 NAS 日志核对后再继续，'
            '本机不会自动覆盖旧指纹。',
            style: TextStyle(fontSize: 13, height: 1.6, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 12),
          _kv('本机已存指纹', _pinDisplay(_mismatchLocalPin)),
          _kv('现场指纹', _pinDisplay(_mismatchLivePin)),
        ],
      ),
    );
  }

  // ---------------- 第三步：输入密码 ----------------

  Widget _passwordBody() {
    final candidate = _selected;
    if (candidate == null) return const SizedBox.shrink();

    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _panel(
                title: '输入管理员密码',
                subtitle: '密码通过已核验指纹的 TLS 通道提交，服务端只保存 '
                    'argon2id 哈希。登录后本机保存一枚 30 天有效的设备令牌。',
                icon: LucideIcons.terminal,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _kv('服务地址', candidate.baseUrl),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _deviceName,
                      onTapOutside: dismissKeyboardOnTapOutside,
                      decoration: const InputDecoration(
                        labelText: '本机名称',
                        helperText: '显示在服务端的设备列表里',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _password,
                      obscureText: _obscure,
                      autofocus: true,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _login(),
                      onTapOutside: dismissKeyboardOnTapOutside,
                      decoration: InputDecoration(
                        labelText: '管理员密码',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          tooltip: _obscure ? '显示密码' : '隐藏密码',
                          onPressed: () => setState(() => _obscure = !_obscure),
                          icon: Icon(
                            _obscure ? LucideIcons.eye : LucideIcons.eyeOff,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      _errorBox(_error!),
                    ],
                    if (_lockCountdown > 0) ...[
                      const SizedBox(height: 12),
                      _errorBox('请 $_lockCountdown 秒后再试（服务端已锁定该地址）'),
                    ],
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        TextButton.icon(
                          onPressed: _backToDiscover,
                          icon: const Icon(LucideIcons.arrowLeft, size: 18),
                          label: const Text('返回'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          onPressed: _loggingIn || _lockCountdown > 0
                              ? null
                              : _login,
                          icon: _loggingIn
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(LucideIcons.shieldCheck, size: 18),
                          label: Text(_loggingIn ? '连接中…' : '连接'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 28),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------- 零件 ----------------

  Widget _panel({
    required String title,
    required String subtitle,
    required IconData icon,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.outline),
        boxShadow: [
          BoxShadow(
            color: AppColors.accent.withValues(alpha: 0.06),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, size: 22, color: AppColors.accent),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.6,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          child,
        ],
      ),
    );
  }

  Widget _kv(String key, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              key,
              style: const TextStyle(fontSize: 13, color: AppColors.textTertiary),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 13,
                fontFamily: 'monospace',
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorBox(String message) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.pinkSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            LucideIcons.alertCircle,
            size: 18,
            color: AppColors.danger,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 13,
                height: 1.5,
                color: AppColors.danger,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 已存 / 现场指纹的统一展示：十六进制（主，与服务端 `spki=` 行同格式）
  /// + base64（副）。旧安装里存的是 base64，这里也能还原成十六进制。
  static String _pinDisplay(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '-';
    final fingerprint = SpkiFingerprint.tryParse(raw);
    if (fingerprint == null) return raw;
    return '${fingerprint.groupedHex}\nBase64  ${fingerprint.base64}';
  }
}

/// 一个候选服务节点。
class _Candidate {
  const _Candidate({
    required this.key,
    required this.name,
    required this.host,
    required this.baseUrl,
    required this.source,
    required this.apiVersion,
    required this.instanceId,
  });

  /// 去重键：instance_id 优先，没有就用地址。
  final String key;
  final String name;
  final String host;
  final String baseUrl;

  /// mdns / udp / saved / manual。
  final String source;
  final String apiVersion;
  final String instanceId;

  factory _Candidate.fromInstance(DiscoveredInstance instance) => _Candidate(
    key: instance.instanceId.isEmpty
        ? instance.baseUrl
        : instance.instanceId,
    name: instance.instanceName.isEmpty ? instance.host : instance.instanceName,
    host: instance.host,
    baseUrl: instance.baseUrl,
    source: instance.source,
    apiVersion: instance.apiVersion,
    instanceId: instance.instanceId,
  );

  String get sourceLabel => switch (source) {
    'mdns' => 'mDNS',
    'udp' => 'UDP 广播',
    'saved' => '上次地址',
    'manual' => '手动输入',
    _ => source,
  };
}

/// 服务节点卡片（网格）。
///
/// 视觉取「信任与权威」的路子：证书/身份信息摆在明面上，
/// 地址与实例 id 用等宽字体，来源与版本做成小徽标。
class _InstanceCard extends StatelessWidget {
  const _InstanceCard({required this.candidate, required this.onTap});

  final _Candidate candidate;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppColors.outline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.accentSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      LucideIcons.server,
                      size: 20,
                      color: AppColors.accent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          candidate.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          candidate.instanceId.isEmpty
                              ? candidate.host
                              : 'id ${candidate.instanceId.substring(0, 8)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                            color: AppColors.textTertiary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                candidate.baseUrl,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  color: AppColors.textSecondary,
                ),
              ),
              const Spacer(),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _chip(candidate.sourceLabel, LucideIcons.radar),
                  if (candidate.apiVersion.isNotEmpty)
                    _chip('API ${candidate.apiVersion}', LucideIcons.network),
                  _chip('TLS', LucideIcons.shieldCheck),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: AppColors.textSecondary),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
