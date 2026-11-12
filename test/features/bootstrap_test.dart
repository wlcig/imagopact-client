import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/discovery.dart';
import 'package:imagopact/core/schedule.dart';
import 'package:imagopact/main.dart';

/// 启动期不能干等：先出品牌启动页，本地配置读完再换成真正的应用。
void main() {
  setUp(() {
    // 未配置时落点是「局域网发现 / 配对页」，它启动即自动探测。
    // 测试里把两条广播通道换成空结果：桌面环境不支持 mDNS 的 reusePort，
    // 真跑会白等 3 秒超时。
    DiscoveryService.debugMdnsOverride = (_) => const [];
    DiscoveryService.debugUdpOverride = (_) => const [];
  });

  tearDown(() {
    DiscoveryService.debugMdnsOverride = null;
    DiscoveryService.debugUdpOverride = null;
  });

  testWidgets('先画启动页，配置就绪后才挂上应用', (tester) async {
    final pending = Completer<Bootstrap>();
    await tester.pumpWidget(BootstrapGate(bootstrap: pending.future));
    await tester.pump();

    // 还没读到配置：启动页可见，且不是白屏空窗。
    expect(find.text('imagopact'), findsOneWidget);
    expect(find.text('正在读取本地配置…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    pending.complete(
      Bootstrap(
        // baseUrl 置空：默认值是真实地址，会让发现页去连它而干等超时。
        settings: MemorySettingsStore(
          const AppSettings(baseUrl: ''),
        ),
        schedule: MemoryScheduleStore(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 启动页退场，进入「局域网发现 / 配对页」（未配置设备令牌时的落点）。
    expect(find.text('正在读取本地配置…'), findsNothing);
    expect(find.text('发现服务'), findsOneWidget);
    expect(find.text('手动输入地址'), findsWidgets);
  });
}
