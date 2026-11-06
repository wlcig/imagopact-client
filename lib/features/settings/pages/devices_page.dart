import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/api_client.dart';
import '../../../core/layout.dart';
import '../../../core/providers.dart';
import '../../../core/theme.dart';
import '../../../models/auth.dart';

/// 设备管理（前端需求 §2.3「设备管理（设置页）」）。
///
/// - `GET /api/devices` 列出已登录设备（活动行在前，`current` 标记本机）；
/// - `DELETE /api/devices/{device_id}` 下线设备，**允许撤销自己**
///   （等价退出登录：服务端立即失效本令牌，客户端清凭据回配对页）；
/// - 改密 / 撤销自己后服务端会主动断开该设备 WS（close 4401），
///   客户端不做 WS 重连，直接回登录页即可。
class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({super.key});

  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  List<DeviceInfo> _devices = const [];
  bool _loading = true;
  bool _includeRevoked = false;
  String? _error;

  /// 正在撤销的 device_id（按钮转圈用）。
  String? _revoking;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final devices = await ref
          .read(apiClientProvider)
          .devices(includeRevoked: _includeRevoked);
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        // 401 / device_revoked 由 apiClientProvider 的 onAuthFailure 全局分流，
        // 到这里只剩网络类错误需要本页展示。
        _error = e.display;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e).display;
        _loading = false;
      });
    }
  }

  Future<void> _revoke(DeviceInfo device) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(device.current ? '退出登录？' : '下线该设备？'),
        content: Text(
          device.current
              ? '将立即注销本机：需要重新输入密码才能继续使用。'
              : '「${device.deviceName.isEmpty ? device.deviceId : device.deviceName}」'
                  '的令牌会立即失效，该设备需要重新登录。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(device.current ? '退出登录' : '下线'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _revoking = device.deviceId);
    try {
      await ref.read(apiClientProvider).revokeDevice(device.deviceId);
      if (!mounted) return;
      if (device.current) {
        // 撤销自己 = 退出登录：清本地凭据，回配对页。
        await _logoutLocally();
        return;
      }
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已下线「${device.deviceName}」')),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.display)),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(toApiException(e).display)),
      );
    } finally {
      if (mounted) setState(() => _revoking = null);
    }
  }

  Future<void> _logoutLocally() async {
    final settings = ref.read(appSettingsProvider);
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
  }

  @override
  Widget build(BuildContext context) {
    final activeCount = _devices.where((d) => !d.isRevoked).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('设备管理'),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(LucideIcons.refreshCw, size: 20),
            tooltip: '刷新',
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inset = centeredInset(constraints.maxWidth, 760);
            return ListView(
              padding: EdgeInsets.fromLTRB(20 + inset, 12, 20 + inset, 48),
              children: [
                Text(
                  '已登录 $activeCount 台设备（上限 32）。重复登录同一设备会换发新令牌，旧令牌立即失效。',
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                SwitchListTile(
                  value: _includeRevoked,
                  onChanged: (value) {
                    setState(() => _includeRevoked = value);
                    _load();
                  },
                  title: const Text('显示已撤销的设备'),
                  subtitle: const Text('撤销记录保留用于审计'),
                  contentPadding: EdgeInsets.zero,
                ),
                const SizedBox(height: 8),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 48),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_error != null)
                  _ErrorBox(message: _error!, onRetry: _load)
                else if (_devices.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 48),
                    child: Center(
                      child: Text(
                        '暂无已登录设备',
                        style: TextStyle(color: AppColors.textTertiary),
                      ),
                    ),
                  )
                else
                  for (final device in _devices)
                    _DeviceCard(
                      device: device,
                      revoking: _revoking == device.deviceId,
                      onRevoke: () => _revoke(device),
                    ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({
    required this.device,
    required this.revoking,
    required this.onRevoke,
  });

  final DeviceInfo device;
  final bool revoking;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final name = device.deviceName.isEmpty ? device.deviceId : device.deviceName;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: device.current ? AppColors.accent : AppColors.outline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                device.current ? LucideIcons.smartphone : LucideIcons.monitorSmartphone,
                size: 18,
                color: device.current ? AppColors.accent : AppColors.textTertiary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  name,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              if (device.current)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.accentSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '本机',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent,
                    ),
                  ),
                ),
              if (device.isRevoked)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceHigh,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '已撤销',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          _row('设备 ID', device.deviceId),
          _row('令牌', device.tokenHint.isEmpty ? '—' : '…${device.tokenHint}'),
          if (device.appVersion.isNotEmpty) _row('应用版本', device.appVersion),
          _row('登录时间', _formatDateTime(device.createdAt)),
          _row('令牌到期', _formatDateTime(device.expiresAt)),
          _row(
            '最近活跃',
            device.lastSeenAt == null
                ? '—'
                : '${_formatDateTime(device.lastSeenAt)}'
                    '${device.lastSeenIp.isEmpty ? '' : ' · ${device.lastSeenIp}'}',
          ),
          if (device.isRevoked)
            _row('撤销时间', _formatDateTime(device.revokedAt)),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: device.isRevoked ? null : onRevoke,
              icon: revoking
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      device.current ? LucideIcons.logOut : LucideIcons.trash2,
                      size: 15,
                    ),
              label: Text(device.current ? '退出登录' : '下线该设备'),
              style: TextButton.styleFrom(
                foregroundColor: device.current
                    ? AppColors.danger
                    : AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textTertiary,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(
              fontSize: 12.5,
              color: AppColors.textPrimary,
            ),
          ),
        ),
      ],
    ),
  );
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.danger),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            message,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: AppColors.danger,
            ),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(LucideIcons.refreshCw, size: 15),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

String _formatDateTime(DateTime? time) {
  if (time == null) return '—';
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
