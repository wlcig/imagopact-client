import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/api_client.dart';
import '../../../core/layout.dart';
import '../../../core/providers.dart';
import '../../../core/theme.dart';

/// 修改管理员密码（前端需求 §2.3）。
///
/// 两个入口：
/// - **强制**：初始 / 临时密码登录后，所有业务接口返回 403
///   `password_change_required`，应用门控直接把用户送到本页；
/// - **设置内**：已登录用户主动改密。
///
/// 成功后服务端**撤销全部设备令牌**（含本机），客户端必须清掉本地凭据
/// 回配对页，用新密码重新登录。
class ChangePasswordPage extends ConsumerStatefulWidget {
  const ChangePasswordPage({
    super.key,
    this.embedded = false,
    this.forced = false,
  });

  /// 以应用根形态展示（无返回按钮）：门控的 403 分流走这条。
  final bool embedded;

  /// 强制改密：未完成不能进入主界面。
  final bool forced;

  @override
  ConsumerState<ChangePasswordPage> createState() =>
      _ChangePasswordPageState();
}

class _ChangePasswordPageState extends ConsumerState<ChangePasswordPage> {
  final _old = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();

  bool _obscureAll = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _old.dispose();
    _new.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final oldPassword = _old.text;
    final newPassword = _new.text;
    if (oldPassword.isEmpty || newPassword.isEmpty) {
      setState(() => _error = '旧密码与新密码均不能为空');
      return;
    }
    if (newPassword != _confirm.text) {
      setState(() => _error = '两次输入的新密码不一致');
      return;
    }
    if (newPassword.length < 12 || newPassword.length > 128) {
      setState(() => _error = '新密码长度须为 12–128 个字符');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final settings = ref.read(appSettingsProvider);
    // 改密必须带旧密码：一个被偷的令牌不能单独改密踢掉主人。
    //
    // 用统一客户端而不是 new 一个：一来带着 SPKI pin（不能为了改密就把证书
    // 校验绕过去），二来网络失败会走 providers.dart 里挂的自动重发现。
    final client = ref.read(apiClientProvider);
    try {
      await client.changePassword(
        oldPassword: oldPassword,
        newPassword: newPassword,
      );
      if (!mounted) return;
      // 服务端已撤销全部令牌：清本地凭据，回配对页重新登录。
      await ref.read(appSettingsProvider.notifier).save(
        settings.copyWith(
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('密码已修改，请用新密码重新登录')),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.statusCode == 401
            ? '旧密码不正确'
            : e.statusCode == 403
                ? '当前令牌无权改密，请重新登录后再试'
                : e.display;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _error = toApiException(e).display);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = ListView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 48),
      children: [
        const Text(
          '修改管理员密码',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Text(
          widget.forced
              ? '服务端要求先修改密码：当前是初始 / 临时密码，'
                  '修改完成并重新登录后才能使用全部功能。'
              : '修改成功后，所有设备的登录都会失效，需要重新登录。',
          style: const TextStyle(
            fontSize: 13,
            height: 1.6,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _old,
          obscureText: _obscureAll,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: '当前密码',
            prefixIcon: Icon(LucideIcons.key, size: 20),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _new,
          obscureText: _obscureAll,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: '新密码（12–128 字符）',
            prefixIcon: Icon(LucideIcons.keyRound, size: 20),
            helperText: '不要使用服务端实例名或常见弱口令',
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _confirm,
          obscureText: _obscureAll,
          autocorrect: false,
          onSubmitted: (_) => _submit(),
          decoration: const InputDecoration(
            labelText: '确认新密码',
            prefixIcon: Icon(LucideIcons.keyRound, size: 20),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => _obscureAll = !_obscureAll),
            icon: Icon(
              _obscureAll ? LucideIcons.eye : LucideIcons.eyeOff,
              size: 16,
            ),
            label: Text(_obscureAll ? '显示密码' : '隐藏密码'),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Container(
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
        ],
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: _busy ? null : _submit,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(LucideIcons.check, size: 18),
          label: Text(_busy ? '提交中…' : '修改密码'),
        ),
      ],
    );

    if (widget.embedded) {
      return Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) => Center(
              child: SizedBox(
                width: 760,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: centeredInset(constraints.maxWidth, 760),
                  ),
                  child: form,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('修改密码')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => Padding(
            padding: EdgeInsets.symmetric(
              horizontal: centeredInset(constraints.maxWidth, 760),
            ),
            child: form,
          ),
        ),
      ),
    );
  }
}
