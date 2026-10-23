import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/api_client.dart';
import '../../../core/gallery_api.dart';
import '../../../core/keyboard.dart';
import '../../../core/layout.dart';
import '../../../core/providers.dart';
import '../../../core/theme.dart';

/// 后端服务：地址、Token、连接测试。
///
/// 首启（[firstRun]）时以「嵌入」形态出现（没有返回按钮），
/// 已配置后从设置列表进来则是普通子页。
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
  late final TextEditingController _baseUrl;
  late final TextEditingController _token;

  bool _obscure = true;
  bool _testing = false;
  String? _testMessage;
  bool _testOk = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(appSettingsProvider);
    _baseUrl = TextEditingController(text: settings.baseUrl);
    _token = TextEditingController(text: settings.token);
  }

  @override
  void dispose() {
    _baseUrl.dispose();
    _token.dispose();
    super.dispose();
  }

  ApiClient _buildClient() =>
      ApiClient(baseUrl: _baseUrl.text.trim(), token: _token.text.trim());

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    final client = _buildClient();
    try {
      final health = await client.health();
      if (!mounted) return;
      if (health == null) {
        setState(() {
          _testOk = false;
          _testMessage = '连接失败：检查服务地址、Token 与内网连通性';
        });
        return;
      }
      final images = (health['images'] as Map?)?['active'];
      final summary = 'v${health['version']} · 图库 $images 张';
      // /api/health 是免鉴权的：Token 填错也会「连接成功」。再用一个需要
      // 鉴权的轻量接口确认一次（limit=1，只回一个 id），否则首启时用户
      // 会以为自己填对了，进主页才发现全空。
      try {
        await GalleryApi(client).images(limit: 1);
        if (!mounted) return;
        setState(() {
          _testOk = true;
          _testMessage = '连接成功 · $summary';
        });
      } on Object catch (e) {
        if (!mounted) return;
        final error = toApiException(e);
        setState(() {
          _testOk = false;
          _testMessage = error.statusCode == 401 || error.statusCode == 403
              ? '服务地址可访问，但 Token 无效'
              : '连接成功 · $summary，但鉴权失败：${error.display}';
        });
      }
    } on Object catch (e) {
      // 地址格式非法时 Uri.parse 抛的是 FormatException，之前没有任何 catch，
      // 异常穿透后 _testing 永远是 true —— 按钮永久禁用、页面像卡死。
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testMessage = '连接失败：${toApiException(e).display}';
      });
    } finally {
      client.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    final baseUrl = _baseUrl.text.trim();
    final token = _token.text.trim();
    if (baseUrl.isEmpty) {
      setState(() {
        _testOk = false;
        _testMessage = '服务地址不能为空';
      });
      return;
    }
    // isConfigured 要求地址和 Token 都非空：只填地址就保存会停在首启页，
    // 却提示「已保存」，用户根本不知道差在哪。
    if (token.isEmpty) {
      setState(() {
        _testOk = false;
        _testMessage = 'Token 不能为空（后端所有接口都要 Bearer 鉴权）';
      });
      return;
    }
    setState(() => _saving = true);
    final current = ref.read(appSettingsProvider);
    await ref
        .read(appSettingsProvider.notifier)
        .save(current.copyWith(baseUrl: baseUrl, token: token));
    if (!mounted) return;
    setState(() => _saving = false);
    _snack('已保存，其它页面已切换到这个服务');
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    // 限宽折进 padding：滚动视图铺满整宽，两侧空白也能划动。
    Widget body(double inset) => ListView(
      padding: EdgeInsets.fromLTRB(24 + inset, 12, 24 + inset, 48),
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
            '填入内网后端地址与 Token 后即可开始按设备方向推荐浏览。',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 26),
        ],
        SettingsSection(
          title: '后端服务',
          description: '内网 NAS 上的 imagopact 服务；图片与向量不出端。',
          children: [
            TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _baseUrl,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '服务地址',
                hintText: 'http://192.168.2.11:8082',
                prefixIcon: Icon(LucideIcons.server, size: 20),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              onTapOutside: dismissKeyboardOnTapOutside,
              controller: _token,
              obscureText: _obscure,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Token',
                hintText: '静态 Token（Bearer）',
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
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _testing ? null : _test,
                  icon: _testing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(LucideIcons.wifi, size: 18),
                  label: const Text('测试连接'),
                ),
                if (_testMessage != null) ...[
                  const SizedBox(width: 14),
                  Expanded(
                    child: Row(
                      children: [
                        Icon(
                          _testOk
                              ? LucideIcons.checkCircle
                              : LucideIcons.alertCircle,
                          size: 18,
                          color: _testOk ? AppColors.ok : AppColors.danger,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _testMessage!,
                            style: TextStyle(
                              fontSize: 13,
                              color: _testOk ? AppColors.ok : AppColors.danger,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: const Icon(LucideIcons.save, size: 18),
              label: Text(_saving ? '保存中…' : '保存连接设置'),
            ),
          ],
        ),
      ],
    );

    if (widget.embedded) {
      return Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) =>
                body(centeredInset(constraints.maxWidth, 760)),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('后端服务')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) =>
              body(centeredInset(constraints.maxWidth, 760)),
        ),
      ),
    );
  }
}
