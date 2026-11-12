import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/features/browse/widgets/transitioned_page.dart';

/// 切换动画的中间帧规则：**只有上层动，下层保持不透明当底**。
///
/// 以前的实现两层一起降透明度，过渡中点会露出深色底（观感像「闪一下」），
/// 用户报的「设置的淡入淡出没有用」正是这个：效果在，只是被黑底吃掉了。
void main() {
  const width = 800.0;

  /// 两页的 PageView，页面内容用带 key 的占位块，方便定位各自的透明度。
  Future<PageController> pumpPages(
    WidgetTester tester,
    TransitionEffect effect,
  ) async {
    tester.view.physicalSize = const Size(width, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final controller = PageController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PageView(
          controller: controller,
          children: [
            for (var i = 0; i < 2; i++)
              TransitionedPage(
                controller: controller,
                index: i,
                effect: effect,
                child: ColoredBox(
                  key: ValueKey('page$i'),
                  color: i == 0 ? Colors.red : Colors.blue,
                ),
              ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  /// 该页这一次绘制时的透明度（slide 没有 Opacity 包装，视为 1）。
  double layerOpacity(WidgetTester tester, int index) {
    final finder = find.ancestor(
      of: find.byKey(ValueKey('page$index')),
      matching: find.byType(Opacity),
    );
    if (finder.evaluate().isEmpty) return 1;
    return tester.widget<Opacity>(finder).opacity;
  }

  /// 走到两页正中间。
  Future<void> moveToHalf(WidgetTester tester, PageController controller) async {
    controller.jumpTo(width / 2);
    await tester.pump();
    expect(controller.page, closeTo(0.5, 0.001));
  }

  /// 除自身以外的位移（PageView 内部会带一层单位变换，按位移过滤掉）。
  List<double> translations(WidgetTester tester) => tester
      .widgetList<Transform>(find.byType(Transform))
      .map((t) => t.transform.getTranslation().x)
      .where((x) => x.abs() > 0.001)
      .toList();

  for (final effect in const [
    TransitionEffect.fade,
    TransitionEffect.zoom,
    TransitionEffect.cube,
    TransitionEffect.parallax,
  ]) {
    testWidgets('${effect.name}：过渡中点下层不透明，只有上层淡', (tester) async {
      final controller = await pumpPages(tester, effect);

      // 起点：当前页全亮（相邻页这时还没进绘制树）。
      expect(layerOpacity(tester, 0), 1.0);

      await moveToHalf(tester, controller);

      // 关键：下层仍是 1.0（铺满当底），上层 0.5 —— 不是两层都 0.5。
      expect(layerOpacity(tester, 0), 1.0);
      expect(layerOpacity(tester, 1), 0.5);
    });
  }

  testWidgets('slide：不加额外变换，交给 PageView 自己位移', (tester) async {
    final controller = await pumpPages(tester, TransitionEffect.slide);

    await moveToHalf(tester, controller);

    expect(find.byType(Opacity), findsNothing);
    expect(translations(tester), isEmpty);
  });

  testWidgets('fade：两层各自抵消 PageView 的位移，原地交叉淡入', (tester) async {
    final controller = await pumpPages(tester, TransitionEffect.fade);
    await moveToHalf(tester, controller);

    final shift = translations(tester);

    // 两页各补一个 ±viewportWidth/2 的位移，合起来抵消 PageView 自己的偏移。
    expect(shift, hasLength(2));
    expect(
      shift.map((x) => x.abs()),
      everyElement(closeTo(width / 2, 0.001)),
    );
    expect(shift.reduce((a, b) => a + b), closeTo(0, 0.001));
  });
}
