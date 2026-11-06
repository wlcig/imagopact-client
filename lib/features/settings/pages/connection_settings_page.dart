import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/api_client.dart';
import '../../../core/app_settings.dart';
import '../../discovery/discovery_page.dart';
import '../../../core/keyboard.dart';
import '../../../core/layout.dart';
import '../../../core/providers.dart';
import '../../../core/theme.dart';
import '../../../core/tls_pin.dart';
import '../../../models/auth.dart';
import '../settings_common.dart';

/// 客户端版本号，登录时随 `app_version` 上报，设备列表里可见。
const _appVersion = 'flutter-1.0.0';

/// 后端服务配对页（前端需求 §2.3）。
///
/// v1.72 起静态 Token 认证移除，连接分三步：
/// 1. **探测**：填地址 → `GET /api/discover`（免凭据）拿实例身份；
///    同时 TLS 握手现场捕获证书 SPKI 指纹；
/// 2. **核对指纹**：把现场指纹展示给用户，与 NAS 上
///    `docker logs <容器> 2>&1 | grep spki=` 的输出比对，确认后才落盘 pin；
/// 3. **登录**：管理员密码 → `POST /api/auth/login` 换设备令牌（30 天）。
///
/// 已配对后本页转为「连接管理」：实例信息、令牌状态、重新登录 / 退出登录。
class ConnectionSettingsPage extends ConsumerStatefulWidget {
  const ConnectionSettingsPage({
    super.key,
    this.embedded = false,
    this.firstRun = false,
  });

  final bool embedded;
  final bool firstRun;

  @override
  ConsumerState<ConnectionSettingsPage> createState() =>
      _ConnectionSettingsPageState();
}

class _ConnectionSettingsPageState
    extends ConsumerState<ConnectionSettingsPage> {
  late final TextEditingController _address;
  late final TextEditingController _password;
  late final TextEditingController _deviceName;

  bool _obscure = true;

  /// 探测到的实例身份（免凭据）。
  DiscoverInfo? _info;

  /// 握手现场捕获的证书指纹（未经确认）。
  SpkiFingerprint? _firstSeen;

  /// 用户已确认指纹与 NAS 日志一致。
  bool _fingerprintConfirmed = false;

  /// 指纹不符（有 pin 但现场不同）：本地 pin 与现场指纹都带上。
  String? _mismatchLocalPin;
  String? _mismatchLivePin;

  String? _error;
  bool _probing = false;
  bool _loggingIn = false;
  bool _saving = false;

  /// `auth_locked` 倒计时（秒）；>0 时禁止重复登录。
  int _lockCountdown = 0;
  Timer? _lockTimer;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(appSettingsProvider);
    _address = TextEditingController(text: settings.baseUrl);
    _password = TextEditingController();
    _deviceName = TextEditingController(text: settings.deviceName);
  }

  @override
  void dispose() {
    _address.dispose();
    _password.dispose();
    _deviceName.dispose();
    _lockTimer?.cancel();
    super.dispose();
  }

  AppSettings get _settings => ref.read(appSettingsProvider);

  /// 已配对且会话正常时，本页显示连接管理而不是配对表单。
  /// 「重新登录」把 [_showPairForm] 置真，显式切回表单。
  bool get _paired =>
      _settings.isConfigured &&
      !_showPairForm &&
      ref.read(sessionStateProvider) == SessionState.ok;

  /// 强制显示配对表单（已配对用户点「重新登录」）。
  bool _showPairForm = false;

  // ---------------- 探测 ----------------

  Future<void> _probe() async {
    final address = _address.text.trim();
    if (address.isEmpty) {
      setState(() => _error = '服务地址不能为空');
      return;
    }
    setState(() {
      _probing = true;
      _error = null;
      _info = null;
      _firstSeen = null;
      _fingerprintConfirmed = false;
      _mismatchLocalPin = null;
      _mismatchLivePin = null;
    });
    // 带上已存 pin：握手时比对，不符会抛 identity_mismatch。
    final storedPin = _settings.spkiPin;
    final client = ApiClient(
      baseUrl: address,
      token: '',
      spkiPin: storedPin,
      onFirstSeenCertificate: (fp) {
        if (mounted) setState(() => _firstSeen = fp);
      },
    );
    try {
      final info = await client.discover();
      if (!mounted) return;
      final verdict = client.lastTlsVerdict;
      setState(() {
        _info = info;
        _firstSeen = verdict?.fingerprint ?? _firstSeen;
        // 已有 pin 且握手一致：无需再让用户核对一遍。
        _fingerprintConfirmed =
            storedPin.isNotEmpty &&
            verdict?.level == TrustLevel.pinned;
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

  // ---------------- 登录 ----------------

  Future<void> _login() async {
    final address = _address.text.trim();
    final password = _password.text;
    if (address.isEmpty || password.isEmpty) {
      setState(() => _error = '地址与密码均不能为空');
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
    final client = ApiClient(baseUrl: address, token: '');
    try {
      final result = await client.login(
        password,
        deviceId: _settings.deviceId,
        deviceName: _deviceName.text.trim().isEmpty
            ? AppSettings.defaultDeviceName
            : _deviceName.text.trim(),
        appVersion: _appVersion,
      );
      if (!mounted) return;
      await _persistLogin(address, result, _firstSeen);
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
    String address,
    LoginResult result,
    SpkiFingerprint? fingerprint,
  ) async {
    final pin = fingerprint?.hex ?? _settings.spkiPin;
    final next = _settings.copyWith(
      baseUrl: address,
      token: result.token,
      tokenHint: result.tokenHint,
      tokenExpiresAt: result.expiresAt,
      instanceId: _info?.instanceId ?? '',
      instanceName: _info?.instanceName ?? '',
      apiVersion: _info?.apiVersion ?? '',
      spkiPin: pin,
      deviceName: _deviceName.text.trim().isEmpty
          ? AppSettings.defaultDeviceName
          : _deviceName.text.trim(),
    );
    setState(() => _saving = true);
    await ref.read(appSettingsProvider.notifier).save(next);
    if (!mounted) return;
    setState(() => _saving = false);
    _showPairForm = false;
    ref.read(sessionStateProvider.notifier).restore();
    _snack(
      result.replaced ? '已换发新设备令牌（旧登录已失效）' : '登录成功',
    );
    if (result.passwordChangeRequired) {
      // 临时密码登录：任何业务接口都会 403，先去改密。
      ref.read(sessionStateProvider.notifier).requirePasswordChange();
    } else if (widget.embedded) {
      // 首启 / 失效重登：门控会自动切回主界面，这里不需要手动 pop。
    } else {
      Navigator.of(context).maybePop();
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

  // ---------------- 退出登录 ----------------

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text(
          '将清除本机保存的设备令牌，下次使用需要重新输入密码。'
          '服务端的其他设备不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // 只清令牌：地址与 pin 保留，重新登录一步完成。
    await ref.read(appSettingsProvider.notifier).save(
      _settings.copyWith(
        token: '',
        tokenHint: '',
        tokenExpiresAt: null,
        instanceId: '',
        instanceName: '',
        apiVersion: '',
      ),
    );
    if (!mounted) return;
    ref.read(sessionStateProvider.notifier).restore();
  }

  // ---------------- 局域网发现 ----------------

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final body = ListView(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 48),
      children: [
        if (widget.firstRun) ...[
          const Text(
            'imagopact',
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '连接内网 NAS 上的 imagopact 服务：发现设备 → 核对证书指纹 → 密码登录。'
            '图片与向量不出端。',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 26),
        ],
        if (_paired) _pairedCard(),
        if (!_paired) ...[
          _addressSection(),
          _discoverySection(),
          if (_mismatchLocalPin != null) _mismatchCard(),
          if (_info != null && _mismatchLocalPin == null) _instanceCard(),
          if (_error != null) _errorCard(),
          if (_info != null &&
              _mismatchLocalPin == null &&
              _fingerprintConfirmed)
            _loginSection(),
        ],
      ],
    );

    if (widget.embedded) {
      return Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) =>
                Padding(padding: EdgeInsets.symmetric(horizontal: centeredInset(constraints.maxWidth, 760)), child: body),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('后端服务')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) =>
              Padding(padding: EdgeInsets.symmetric(horizontal: centeredInset(constraints.maxWidth, 760)), child: body),
        ),
      ),
    );
  }

  // ---------------- 各分区 ----------------

  Widget _pairedCard() {
    final settings = _settings;
    final expires = settings.tokenExpiresAt;
    final days = expires?.difference(DateTime.now().toUtc()).inDays;
    return SettingsSection(
      title: '已连接',
      description: '设备令牌保存在系统安全存储（Keystore）中，30 天有效。',
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.outline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _kv('实例', settings.instanceName.isEmpty ? 'imagopact' : settings.instanceName),
              _kv('地址', settings.baseUrl),
              _kv('API 版本', settings.apiVersion.isEmpty ? '-' : settings.apiVersion),
              _kv('设备令牌', 'ipt_…${settings.tokenHint}'),
              _kv(
                '有效期',
                expires == null
                    ? '-'
                    : '${_formatTime(expires)}（约 $days 天）',
              ),
              _kv('证书指纹', _shortPin(settings.spkiPin)),
              const SizedBox(height: 12),
              Row(
                children: [
              OutlinedButton.icon(
                onPressed: () => setState(() {
                  // 回到配对表单换令牌（保留地址）。
                  _showPairForm = true;
                  _address.text = settings.baseUrl;
                  _info = null;
                  _firstSeen = null;
                  _fingerprintConfirmed = false;
                }),
                icon: const Icon(LucideIcons.refreshCw, size: 18),
                label: const Text('重新登录'),
              ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: _logout,
                    icon: const Icon(LucideIcons.logOut, size: 18),
                    label: const Text('退出登录'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _addressSection() => SettingsSection(
    title: '服务地址',
    description: 'v1.72 起服务端只有 TLS 8443 一个端口（无明文）。'
        '地址形如 https://192.168.2.11:8443，省略 scheme 时按 https 处理。',
    children: [
      TextField(
        controller: _address,
        keyboardType: TextInputType.url,
        autocorrect: false,
        onTapOutside: dismissKeyboardOnTapOutside,
        decoration: const InputDecoration(
          labelText: '服务地址',
          hintText: 'https://192.168.2.11:8443',
          prefixIcon: Icon(LucideIcons.server, size: 20),
        ),
      ),
      const SizedBox(height: 14),
      Row(
        children: [
          FilledButton.icon(
            onPressed: _probing ? null : _probe,
            icon: _probing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.wifi, size: 18),
            label: Text(_probing ? '探测中…' : '探测'),
          ),
        ],
      ),
    ],
  );

  Widget _discoverySection() => SettingsSection(
    title: '局域网发现',
    description: '通过 mDNS（_imagopact._tcp.local.）与 UDP 48899 广播查找同网段的服务。'
        '发现页会列出候选节点，选中后核对证书指纹并登录。',
    children: [
      OutlinedButton.icon(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const DiscoveryPage(immersive: false),
          ),
        ),
        icon: const Icon(LucideIcons.radar, size: 18),
        label: const Text('打开发现页'),
      ),
    ],
  );

  Widget _mismatchCard() => SettingsSection(
    title: '证书指纹不符',
    description: '该地址的证书与首次配对时记录的不是同一张。'
        '这可能意味着中间人攻击，或服务端更换了证书。已中断连接，不会覆盖旧记录。',
    children: [
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.danger.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.danger),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '本机记录的指纹（首次配对）',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            SelectableText(
              _pinDisplay(_mismatchLocalPin),
              style: const TextStyle(fontSize: 12.5, height: 1.5, fontFamily: 'monospace'),
            ),
            const SizedBox(height: 10),
            const Text(
              '本次握手现场指纹',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            SelectableText(
              _pinDisplay(_mismatchLivePin),
              style: const TextStyle(fontSize: 12.5, height: 1.5, fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            const Text(
              '如确认是服务端主动更换了证书，可在 NAS 上执行 '
              'docker logs <容器> 2>&1 | grep spki= 核对新指纹，'
              '然后在设置中清除配对记录后重新登录。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _clearPinAndRetry,
              icon: const Icon(LucideIcons.shieldOff, size: 18),
              label: const Text('清除旧指纹并重新探测'),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _instanceCard() {
    final info = _info!;
    final pin = _firstSeen;
    return SettingsSection(
      title: '实例信息',
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.outline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _kv('实例名称', info.instanceName.isEmpty ? 'imagopact' : info.instanceName),
              _kv('实例 ID', info.instanceId),
              _kv('API 版本', info.apiVersion.isEmpty ? '-' : info.apiVersion),
              _kv('认证方式', info.authScheme),
              _kv('TLS 端口', '${info.tlsPort}'),
              const Divider(height: 24),
              const Text(
                '证书指纹（SHA-256 · SPKI · 十六进制）',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '请在 NAS 上执行 docker logs <容器> 2>&1 | grep spki= ，'
                '与下方十六进制指纹核对；第二行 base64 供 openssl 对照。',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              if (pin != null) ...[
                // 十六进制为准（与服务端 `spki=` 日志同格式）；base64 同时给出，
                // 方便与 openssl `dgst -sha256 -binary | base64` 的结果对照。
                SelectableText(
                  pin.groupedHex,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    fontFamily: 'monospace',
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  'Base64  ${pin.base64}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    fontFamily: 'monospace',
                    color: AppColors.textSecondary,
                  ),
                ),
              ] else
                const Text(
                  '未捕获到指纹（连接未建立？）',
                  style: TextStyle(fontSize: 12.5, color: AppColors.danger),
                ),
              const SizedBox(height: 10),
              if (_fingerprintConfirmed)
                Row(
                  children: [
                    Icon(LucideIcons.checkCircle, size: 16, color: AppColors.ok),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _settings.spkiPin.isNotEmpty ? '与首次配对记录的指纹一致' : '指纹已确认',
                        style: const TextStyle(fontSize: 12.5, color: AppColors.ok),
                      ),
                    ),
                  ],
                )
              else
                const SettingsInfoRow(
                  icon: LucideIcons.shieldQuestion,
                  text: '核对一致后点下方按钮确认。确认前不会发送任何凭据。',
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // 「已确认」是进入下一步的前提：用显式按钮而不是一次性勾选，
        // 防误触，也避免 Checkbox 状态与流程状态两份真相。
        if (!_fingerprintConfirmed)
          FilledButton.icon(
            onPressed: pin == null
                ? null
                : () => setState(() => _fingerprintConfirmed = true),
            icon: const Icon(LucideIcons.shieldCheck, size: 18),
            label: const Text('我确认指纹一致'),
          ),
      ],
    );
  }

  Widget _loginSection() => SettingsSection(
    title: '密码登录',
    description: '用管理员密码换取设备令牌（ipt_ 开头，30 天有效）。'
        '同一设备重复登录会换发新令牌，旧登录立即失效。',
    children: [
      TextField(
        controller: _deviceName,
        autocorrect: false,
        onTapOutside: dismissKeyboardOnTapOutside,
        decoration: const InputDecoration(
          labelText: '本机名称（设备列表里显示）',
          hintText: AppSettings.defaultDeviceName,
          prefixIcon: Icon(LucideIcons.tablet, size: 20),
        ),
      ),
      const SizedBox(height: 14),
      TextField(
        controller: _password,
        obscureText: _obscure,
        autocorrect: false,
        onSubmitted: (_) => _login(),
        onTapOutside: dismissKeyboardOnTapOutside,
        decoration: InputDecoration(
          labelText: '管理员密码',
          prefixIcon: const Icon(LucideIcons.key, size: 20),
          suffixIcon: IconButton(
            onPressed: () => setState(() => _obscure = !_obscure),
            icon: Icon(
              _obscure ? LucideIcons.eyeOff : LucideIcons.eye,
              size: 20,
            ),
          ),
        ),
      ),
      const SizedBox(height: 14),
      FilledButton.icon(
        onPressed: (_loggingIn || _saving || _lockCountdown > 0) ? null : _login,
        icon: _loggingIn || _saving
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(LucideIcons.logIn, size: 18),
        label: Text(
          _lockCountdown > 0
              ? '已锁定（${_lockCountdown}s）'
              : _loggingIn
                  ? '登录中…'
                  : '登录',
        ),
      ),
    ],
  );

  Widget _errorCard() => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.danger),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(LucideIcons.alertCircle, size: 16, color: AppColors.danger),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _error!,
              style: const TextStyle(fontSize: 12.5, height: 1.5, color: AppColors.danger),
            ),
          ),
        ],
      ),
    ),
  );

  Future<void> _clearPinAndRetry() async {
    await ref.read(appSettingsProvider.notifier).save(
      _settings.copyWith(spkiPin: ''),
    );
    if (!mounted) return;
    setState(() {
      _mismatchLocalPin = null;
      _mismatchLivePin = null;
    });
    _probe();
  }

  Widget _kv(String key, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 72,
          child: Text(
            key,
            style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: const TextStyle(fontSize: 12.5, color: AppColors.textPrimary),
          ),
        ),
      ],
    ),
  );

  String _shortPin(String pin) =>
      pin.length <= 20 ? pin : '${pin.substring(0, 16)}…${pin.substring(pin.length - 6)}';

  /// 指纹展示：十六进制（主）+ base64（副）。旧安装里的 base64 pin
  /// 也能还原成十六进制，保证两侧始终按同一种格式对照。
  static String _pinDisplay(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '-';
    final fingerprint = SpkiFingerprint.tryParse(raw);
    if (fingerprint == null) return raw;
    return '${fingerprint.groupedHex}\nBase64  ${fingerprint.base64}';
  }

  String _formatTime(DateTime time) {
    final utc = time.toUtc();
    final local = utc.add(DateTime.now().timeZoneOffset);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }
}
