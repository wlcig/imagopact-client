import 'dart:math' as math;

/// 页面内容最大宽度居中时，两侧各需要多少额外内边距。
///
/// 大屏上内容不该铺到两千像素宽，但不能写成
/// `Align > ConstrainedBox(maxWidth: 760) > ListView`：
/// 那样**滚动视图本身**只有 760 宽，两侧的空白不属于任何可滚动区域 ——
/// 手指落在边上划不动，非得正好按在中间那一条才滚。
///
/// 正确做法是让滚动视图铺满整宽，用 [ScrollView.padding] 把内容挤到中间：
/// padding 在视口内部，手势落在上面照样能滚。
///
/// ```dart
/// LayoutBuilder(
///   builder: (context, constraints) {
///     final inset = centeredInset(constraints.maxWidth, 760);
///     return ListView(
///       padding: EdgeInsets.fromLTRB(20 + inset, 8, 20 + inset, 40),
///       children: [...],
///     );
///   },
/// )
/// ```
double centeredInset(double availableWidth, double maxWidth) {
  if (!availableWidth.isFinite) return 0;
  return math.max(0, (availableWidth - maxWidth) / 2);
}
