import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/schedule.dart';
import 'package:imagopact/main.dart';

/// 启动期不能干等：先出品牌启动页，本地配置读完再换成真正的应用。
void main() {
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
        settings: MemorySettingsStore(),
        schedule: MemoryScheduleStore(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 启动页退场，进入首启配置（未配置地址时的默认落点）。
    expect(find.text('正在读取本地配置…'), findsNothing);
    expect(find.text('后端服务'), findsWidgets);
  });
}
