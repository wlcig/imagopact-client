import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/settings/filter_widgets.dart';
import 'package:imagopact/models/collection.dart';

/// 因子滑块步进 0.05，显示不能只留一位小数。
void main() {
  test('formatFactorWeight：0.05 的相邻两档不再显示成同一个数', () {
    // 曾经的 bug：toStringAsFixed(1) 把 0.05 和 0.10 都写成「0.1」。
    expect(formatFactorWeight(0.05), '0.05');
    expect(formatFactorWeight(0.1), '0.1');
    expect(formatFactorWeight(0.15), '0.15');
    // 默认值 ε = 0.65 曾经显示成「0.7」，和存的值对不上。
    expect(formatFactorWeight(0.65), '0.65');
    // 整数与一位小数不额外补零。
    expect(formatFactorWeight(0), '0.0');
    expect(formatFactorWeight(1), '1.0');
    expect(formatFactorWeight(1.5), '1.5');
    expect(formatFactorWeight(3), '3.0');
    // 滑块算出来的浮点尾巴要吃掉。
    expect(formatFactorWeight(0.15000000000000002), '0.15');
  });

  test('BrowseFactors 默认值与接口文档一致（v1.68）', () {
    // 文档 Factors 字段：α 1.3 / β 1.0 / γ 0.5 / δ 0.3 / ε 0.2 / ζ 0.8 / η 1.0。
    // 客户端默认值只在后端缺字段时兜底，但「恢复默认」按钮直接用它，
    // 对不上就等于按错的基线调参。
    const f = BrowseFactors.defaults;
    expect(f.toMap(), {
      'alpha': 1.3,
      'beta': 1.0,
      'gamma': 0.5,
      'delta': 0.3,
      'epsilon': 0.2,
      'zeta': 0.8,
      'eta': 1.0,
    });
    // fromJson 缺字段时也要落到同一批值上。
    final parsed = BrowseFactors.fromJson(const {});
    expect(parsed.toMap(), f.toMap());
  });

  test('因子名称与接口文档对齐：ε 是新鲜度，不是重复惩罚', () {
    // 旧表把 γ 写成「新鲜度」、ε 写成「浏览历史重复惩罚」，照说明拧旋钮会调错因子。
    expect(BrowseFactors.labels['epsilon']!.$2, '新鲜度');
    expect(BrowseFactors.labels['gamma']!.$2, '主色调匹配');
    expect(BrowseFactors.labels['eta']!.$2, '负向筛选命中惩罚');
    // 每个因子都得有调参提示，且提示里带默认值区间说明。
    for (final key in BrowseFactors.labels.keys) {
      expect(BrowseFactors.hints[key], isNotEmpty, reason: '$key 缺提示');
    }
  });

  testWidgets('FactorSlider：数值与滑块标签都用两位显示', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: FactorSlider(
            factorKey: 'alpha',
            // 0.65 这类两位值曾经被 toStringAsFixed(1) 写成「0.7」。
            value: 0.65,
            onChanged: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('0.65'), findsOneWidget);
    expect(find.text('0.7'), findsNothing);

    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.label, '0.65');
    // 步进 0.05 = 0–3 分 60 档，改显示精度不能顺手把档位也改粗。
    expect(slider.divisions, 60);
  });

  testWidgets('FactorSlider：拖到下一档落在 0.05 的格点上', (tester) async {
    double? got;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: FactorSlider(
            factorKey: 'gamma',
            value: 0.5,
            onChanged: (v) => got = v,
          ),
        ),
      ),
    );

    final slider = find.byType(Slider);
    await tester.drag(slider, const Offset(40, 0));
    await tester.pumpAndSettle();

    expect(got, isNotNull);
    expect(got, greaterThan(0.5));
    // 落在 0.05 的整数倍上（容差吃掉双精度尾巴）。
    expect((got! * 20 - (got! * 20).round()).abs(), lessThan(1e-9));
  });
}
