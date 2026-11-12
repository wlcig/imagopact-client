import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/widgets/loader_cat.dart';
import 'package:lottie/lottie.dart';

/// 占位动画本身：确认 assets/lottie/loader_cat.lottie（dotLottie zip）
/// 能被 lottie 包解析出来，而不是运行时才炸。
void main() {
  // 每个用例换 zone，缓存的 Future 不能跨用例复用。
  setUp(LoaderCat.debugResetComposition);

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('LoaderCat 解析 dotLottie 并渲染 Lottie', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Center(child: LoaderCat()))),
    );
    await settle(tester);

    expect(find.byType(Lottie), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('按画布比例放大：200×200 格子里动画明显大于旧版 56', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 200, height: 200, child: LoaderCat()),
          ),
        ),
      ),
    );
    await settle(tester);

    final lottie = tester.widget<Lottie>(find.byType(Lottie));
    final w = lottie.width!;
    final h = lottie.height!;
    // 画布 280×200 → 宽高比 1.4，高度取短边 60%。
    expect(h, closeTo(120, 1));
    expect(w, closeTo(168, 1));
    expect(w / h, closeTo(1.4, 0.01));
    // 远大于旧实现（56×56 正方形 → 实际内容 56×40）。
    expect(h, greaterThan(60));
  });

  testWidgets('大格子不撑破、小格子不溢出', (tester) async {
    for (final edge in [80.0, 320.0, 900.0]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: edge,
                height: edge,
                child: const LoaderCat(),
              ),
            ),
          ),
        ),
      );
      await settle(tester);

      final lottie = tester.widget<Lottie>(find.byType(Lottie));
      expect(lottie.width, lessThanOrEqualTo(edge), reason: 'edge=$edge');
      expect(lottie.height, lessThanOrEqualTo(edge), reason: 'edge=$edge');
      expect(tester.takeException(), isNull, reason: 'edge=$edge');
    }
  });
}
