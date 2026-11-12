import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/settings/runtime_fields.dart';

/// 运行参数的三个专用控件：cron 解析/回写、时区下拉、容量点选。
void main() {
  group('CronSpec', () {
    test('每天：解析与回写保持一致', () {
      final spec = CronSpec.parse('0 3 * * *')!;
      expect(spec.mode, CronMode.daily);
      expect(spec.hour, 3);
      expect(spec.minute, 0);
      expect(spec.toCron(), '0 3 * * *');
      expect(spec.summary, '每天 03:00 执行');
    });

    test('每周：多个星期可解析，回写按升序', () {
      final spec = CronSpec.parse('30 2 * * 3,1,7')!;
      expect(spec.mode, CronMode.weekly);
      // 7 与 0 同义（周日），排序后 0 在最前。
      expect(spec.weekdays, {1, 3, 0});
      expect(spec.toCron(), '30 2 * * 0,1,3');
    });

    test('每月：解析日期', () {
      final spec = CronSpec.parse('0 4 15 * *')!;
      expect(spec.mode, CronMode.monthly);
      expect(spec.day, 15);
      expect(spec.toCron(), '0 4 15 * *');
    });

    test('每小时：分固定、其余全星', () {
      final spec = CronSpec.parse('15 * * * *')!;
      expect(spec.mode, CronMode.hourly);
      expect(spec.minute, 15);
      expect(spec.toCron(), '15 * * * *');
    });

    test('步进 / 区间 / 非法值一律归为自定义', () {
      for (final raw in ['*/30 * * * *', '0 */2 * * *', '0 9 * * 1-5', '坏了']) {
        expect(CronSpec.parse(raw), isNull, reason: raw);
      }
      // 月份字段非 * 也不认（避免误读成「每年某月」）。
      expect(CronSpec.parse('0 3 1 6 *'), isNull);
    });
  });

  Widget host(Widget child) => MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  testWidgets('扫描计划：点选「每周」出现星期片，勾选后回写 cron', (tester) async {
    var value = '0 3 * * *';
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => host(
          ScanCronField(
            label: '扫描计划（Cron）',
            value: value,
            hint: '默认 0 3 * * *',
            changed: false,
            onChanged: (next) => setState(() => value = next),
          ),
        ),
      ),
    );

    // 默认每天 03:00：时间按钮直接显示当前时刻。
    expect(find.widgetWithText(OutlinedButton, '03:00'), findsOneWidget);
    expect(find.text('0 3 * * *'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, '每周'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilterChip, '周一'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilterChip, '周一'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, '周三'));
    await tester.pumpAndSettle();
    expect(value, '0 3 * * 1,3');
  });

  testWidgets('扫描计划：自定义表达式原样回写', (tester) async {
    var value = '0 3 * * *';
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => host(
          ScanCronField(
            label: '扫描计划（Cron）',
            value: value,
            hint: '',
            changed: false,
            onChanged: (next) => setState(() => value = next),
          ),
        ),
      ),
    );

    await tester.tap(find.widgetWithText(ChoiceChip, '自定义'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '*/30 * * * *');
    await tester.pumpAndSettle();
    expect(value, '*/30 * * * *');
  });

  testWidgets('扫描时区：下拉选常用时区', (tester) async {
    var value = 'Asia/Shanghai';
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => host(
          TimezoneField(
            label: '扫描时区',
            value: value,
            hint: '',
            changed: false,
            onChanged: (next) => setState(() => value = next),
          ),
        ),
      ),
    );

    expect(find.text('Asia/Shanghai'), findsWidgets);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Asia/Tokyo').last);
    await tester.pumpAndSettle();
    expect(value, 'Asia/Tokyo');
  });

  testWidgets('缩略图上限：点 10 GB 直接得到字节数', (tester) async {
    int? value = 5 * 1024 * 1024 * 1024;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => host(
          ByteSizeField(
            label: '缩略图缓存上限',
            value: value,
            hint: '默认 5 GB',
            changed: false,
            describe: (v) => '${(v / 1073741824).round()} GB',
            onChanged: (next) => setState(() => value = next),
          ),
        ),
      ),
    );

    await tester.tap(find.widgetWithText(ChoiceChip, '10 GB'));
    await tester.pumpAndSettle();
    expect(value, 10737418240);
  });
}
