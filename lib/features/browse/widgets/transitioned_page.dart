import 'package:material_ui/material_ui.dart';

import '../../../core/app_settings.dart';

/// 单页的切换动画：跟随 PageView 的实时偏移量做变换，手动滑动与自动轮播走同一套。
///
/// 关键约束：PageView 里 index 大的页画在上面，而每页都自带一层不透明的深色底
/// （照片按 cover 铺满，但加载中 / 边缘会露出底色）。如果上下两层同时降透明度，
/// 中间帧的合成结果是 `b·上层 + (1-b)·(a·下层 + (1-a)·深色底)`，会在过渡中点
/// 掉进黑底（观感不是淡入淡出，而是「闪一下」）。
///
/// 所以规则是「**只有上层动，下层保持不透明**」：下层始终铺满整屏当底，
/// 上层淡入（index 变大时）或淡出（index 变小时）盖在它上面，
/// 这样中间帧永远是两张图按 alpha 混合，不会露出深色底。
class TransitionedPage extends StatelessWidget {
  const TransitionedPage({
    super.key,
    required this.controller,
    required this.index,
    required this.effect,
    required this.child,
  });

  final PageController controller;

  /// 本页在 PageView 里的下标。
  final int index;
  final TransitionEffect effect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (effect == TransitionEffect.slide) return child;
    // 页面内容单独成层：过渡时只有外层的变换 / 透明度在变，
    // 内容（一张整屏图）作为保留图层直接复用，不会被逐帧重新光栅化。
    final content = RepaintBoundary(child: child);
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        // 0 = 当前页，±1 = 左右相邻页。未挂载 / 未测尺寸时按原样画。
        if (!controller.hasClients || !controller.position.haveDimensions) {
          return content;
        }
        final page = controller.page ?? controller.initialPage.toDouble();
        final delta = (page - index).clamp(-1.0, 1.0);
        final away = delta.abs();
        // 视口宽度用 PageView 自己的，界面显示 / 隐藏时宽度不同也不会错位。
        final width = controller.position.viewportDimension;
        // 本页是否画在上面（index 不小于当前位置的那页后画，所以在上面）。
        final onTop = delta <= 0;
        final alpha = onTop ? (1 - away).clamp(0.0, 1.0) : 1.0;

        switch (effect) {
          // 淡入淡出：抵消 PageView 的位移动画，原地交叉淡入。
          case TransitionEffect.fade:
            return Transform.translate(
              offset: Offset(delta * width, 0),
              child: Opacity(opacity: alpha, child: content),
            );
          // 缩放：同样原地，上层从 0.86 放大到 1.0 并淡入。
          case TransitionEffect.zoom:
            return Transform.translate(
              offset: Offset(delta * width, 0),
              child: Opacity(
                opacity: alpha,
                child: onTop
                    ? Transform.scale(scale: 1 - away * 0.14, child: content)
                    : content,
              ),
            );
          // 立方体：绕贴近的一侧竖轴翻转（这层靠 PageView 自己的位移，不抵消）。
          case TransitionEffect.cube:
            return Transform(
              alignment: delta >= 0
                  ? Alignment.centerLeft
                  : Alignment.centerRight,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.0015)
                ..rotateY(delta * 1.5707963),
              child: Opacity(opacity: alpha, child: content),
            );
          // 景深：上层比容器走得慢一些（视差）并轻微缩放，下层定住做底。
          case TransitionEffect.parallax:
            return Transform.translate(
              offset: Offset(onTop ? -delta * width * 0.55 : delta * width, 0),
              child: Opacity(
                opacity: alpha,
                child: onTop
                    ? Transform.scale(scale: 1 - away * 0.07, child: content)
                    : content,
              ),
            );
          case TransitionEffect.slide:
            return content;
        }
      },
    );
  }
}
