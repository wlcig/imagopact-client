import 'package:material_ui/material_ui.dart';

/// 让贴在底部的固定条也能当滑动区用。
///
/// 分页条、筛选条这类东西占满整个宽度贴在底部，手指落在它上面上下划时
/// 什么都不会发生——想继续滚列表得把手指挪到条上面去，很容易一滑就点到了
/// 「上一页 / 下一页」。这里把落在条上的垂直拖拽转发给外面的列表，
/// 让它和列表用同一套手势。
///
/// 只转**垂直**拖拽：条上的按钮是点击，没有位移就不会进拖拽竞技场，
/// 点击手感不受影响。
class ScrollDragThrough extends StatelessWidget {
  const ScrollDragThrough({
    super.key,
    required this.controller,
    required this.child,
  });

  /// 要带动的那条列表的控制器；还没挂上客户端时自动忽略手势。
  final ScrollController controller;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragUpdate: (details) {
        if (!controller.hasClients) return;
        final position = controller.position;
        // 手指往上划（delta.dy 为负）→ 内容往上走 → 偏移变大。
        final next = (position.pixels - details.delta.dy).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if (next != position.pixels) position.jumpTo(next);
      },
      child: child,
    );
  }
}
