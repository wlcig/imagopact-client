import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/layout.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/settings/settings_common.dart';

/// 大屏上「内容限宽居中、但滚动区域要铺满整宽」；滑块不要被擦一下就改值。
void main() {
  test('centeredInset：屏幕比目标宽度窄时不吃内边距', () {
    expect(centeredInset(600, 760), 0);
    expect(centeredInset(760, 760), 0);
    expect(centeredInset(1200, 760), 220);
    // 约束无界时（例如放在可滚动的内容里）不加内边距。
    expect(centeredInset(double.infinity, 760), 0);
  });

  testWidgets('设置子页：滚动视图铺满整宽，只有内容限宽居中', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: SettingsSubPage(
          title: '示例',
          children: [
            Container(key: const Key('block'), height: 40, color: Colors.red),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 关键：滚动视图本身是整宽的。原来是 Align > ConstrainedBox > ListView，
    // ListView 只有 760 宽，两侧空白不属于任何可滚动区域 —— 从边上根本划不动。
    expect(
      tester.getSize(find.byType(ListView)).width,
      1400,
      reason: '滚动区域必须铺满整宽，两侧空白也要能手势滚动',
    );
    // 内容仍限制在 760 内（扣掉左右各 24 的基础内边距）。
    expect(tester.getSize(find.byKey(const Key('block'))).width, 760 - 48);
  });

  testWidgets('滑块只认拖动：在轨道上点一下不改值（避免误触）', (tester) async {
    var value = 0.5;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: StatefulBuilder(
                builder: (context, setState) => Slider(
                  value: value,
                  onChanged: (v) => setState(() => value = v),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // 设置页一屏好几个滑块，上下滚动时手指擦过去不该把值改掉。
    await tester.tapAt(
      tester.getCenter(find.byType(Slider)) + const Offset(120, 0),
    );
    await tester.pumpAndSettle();
    expect(value, 0.5, reason: '点轨道不应该跳值，只有拖动才算数');

    // 拖动照样生效。
    await tester.drag(find.byType(Slider), const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(value, greaterThan(0.5));
  });
}
