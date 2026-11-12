import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';

/// 胶囊提示的分级：图标与描边色都取自现有色系（淡紫 / 灰紫 / 淡粉 / 粉红）。
enum CapsuleSeverity { success, info, warning, error }

/// 顶部胶囊提示（灵动岛风格）：全局同一时刻至多一条。
///
/// 进场：小圆点横向**伸长**成胶囊 + 淡入；退场：先淡出内容再**缩短**收回。
/// 连续触发时：旧的**立即**开始退场，新的**同时**进场，互相衔接不等待、不排队。
/// 上滑胶囊可手动关闭（跟手移动，松手过阈值即退场，否则回弹）。
/// [severity] 分级决定缺省图标与颜色；[icon] / [iconColor] 可完全自定义
/// （如浏览页的喜欢 / 固定），给了就以它为准。[error] 是旧入口，等价
/// [CapsuleSeverity.error]；[severity] 与 [error] 同时给时 [severity] 优先。
void showCapsuleToast(
  BuildContext context,
  String message, {
  CapsuleSeverity? severity,
  bool error = false,
  IconData? icon,
  Color? iconColor,
}) {
  _CapsuleToastHost.instance.show(
    Overlay.of(context, rootOverlay: true),
    message,
    severity: severity ?? (error ? CapsuleSeverity.error : null),
    icon: icon,
    iconColor: iconColor,
  );
}

/// 全局宿主：持有最新一条胶囊；新请求到来时旧的立即退场、新的立刻进场。
class _CapsuleToastHost {
  static final _CapsuleToastHost instance = _CapsuleToastHost._();

  _CapsuleToastHost._();

  _CapsuleStage? _current;

  void show(
    OverlayState overlay,
    String message, {
    CapsuleSeverity? severity,
    IconData? icon,
    Color? iconColor,
  }) {
    // 旧的立即播退场动画（与新胶囊的进场并行，不等它播完）。
    _current?.dismiss();
    final stage = _CapsuleStage(
      _CapsuleRequest(
        overlay: overlay,
        message: message,
        severity: severity,
        icon: icon,
        iconColor: iconColor,
      ),
    );
    _current = stage;
    stage.show();
  }
}

/// 一条待展示的请求参数。
class _CapsuleRequest {
  const _CapsuleRequest({
    required this.overlay,
    required this.message,
    required this.severity,
    required this.icon,
    required this.iconColor,
  });

  final OverlayState overlay;
  final String message;
  final CapsuleSeverity? severity;
  final IconData? icon;
  final Color? iconColor;
}

/// 一条胶囊的在场生命周期：插 Overlay → 播放动画 → 自动退场 / 被顶掉 → 移除。
class _CapsuleStage {
  _CapsuleStage(this._request);

  final _CapsuleRequest _request;

  OverlayEntry? _entry;
  _CapsuleViewState? _view;
  bool _removed = false;

  void show() {
    _entry = OverlayEntry(
      builder: (_) => _CapsuleView(
        message: _request.message,
        severity: _request.severity,
        icon: _request.icon,
        iconColor: _request.iconColor,
        onViewReady: (view) => _view = view,
        onFinished: _remove,
      ),
    );
    _request.overlay.insert(_entry!);
  }

  /// 退场：视图还在就播反向动画，播完回调 [_remove]；
  /// 还没来得及建视图（极快连续调用）就直接移除。可重复调用（幂等）。
  void dismiss() {
    if (_removed) return;
    final view = _view;
    _view = null;
    if (view == null || !view.mounted) {
      _remove();
    } else {
      view.playExit();
    }
  }

  void _remove() {
    if (_removed) return;
    _removed = true;
    _entry?.remove();
    _entry = null;
  }
}

class _CapsuleView extends StatefulWidget {
  const _CapsuleView({
    required this.message,
    required this.severity,
    required this.icon,
    required this.iconColor,
    required this.onViewReady,
    required this.onFinished,
  });

  final String message;
  final CapsuleSeverity? severity;
  final IconData? icon;
  final Color? iconColor;
  final ValueChanged<_CapsuleViewState> onViewReady;
  final VoidCallback onFinished;

  @override
  State<_CapsuleView> createState() => _CapsuleViewState();
}

class _CapsuleViewState extends State<_CapsuleView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 360),
    reverseDuration: const Duration(milliseconds: 220),
  );

  // 灵动岛式「伸长」：从近圆点横向拉长成胶囊，easeOutBack 带一次超过 1 的
  // 回弹；反向播放即是退出时的「缩短」。图标文字延迟出现，避免拉伸中途
  // 文字被横向压扁的观感。
  late final Animation<double> _stretchX = Tween(begin: 0.18, end: 1.0).animate(
    CurvedAnimation(parent: _controller, curve: Curves.easeOutBack),
  );
  late final Animation<double> _stretchY = Tween(begin: 0.4, end: 1.0).animate(
    CurvedAnimation(parent: _controller, curve: Curves.easeOutBack),
  );
  late final Animation<double> _shellFade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0, 0.35, curve: Curves.easeOut),
  );
  late final Animation<double> _contentFade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.3, 0.85, curve: Curves.easeOut),
  );
  late final Animation<double> _drop = Tween(begin: -14.0, end: 0.0).animate(
    CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic),
  );

  Timer? _autoHide;

  // 上滑手动关闭：跟手位移（只允许向上），松手过阈值即退场，否则回弹。
  double _dragDy = 0;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    widget.onViewReady(this);
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.dismissed) widget.onFinished();
    });
    _controller.forward();
    _armAutoHide();
  }

  void _armAutoHide() {
    _autoHide?.cancel();
    _autoHide = Timer(const Duration(milliseconds: 2200), playExit);
  }

  void playExit() {
    _autoHide?.cancel();
    _autoHide = null;
    if (!mounted) return;
    _controller.reverse();
  }

  void _onDragStart(DragStartDetails details) {
    if (!mounted || _controller.status != AnimationStatus.completed) return;
    _dragging = true;
    // 手指接管了生命周期，自动退场先停。
    _autoHide?.cancel();
    _autoHide = null;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging || !mounted) return;
    setState(() {
      // 只跟手向上（负方向），向下拖不动。
      _dragDy = (_dragDy + details.delta.dy).clamp(-160, 0);
    });
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_dragging || !mounted) return;
    _dragging = false;
    // 门槛放低：胶囊本身小，轻扫一下就该走（位移 16px 或轻甩即可）。
    final flingUp = (details.primaryVelocity ?? 0) < -250;
    final movedEnough = _dragDy < -16;
    if (flingUp || movedEnough) {
      playExit();
    } else {
      setState(() => _dragDy = 0);
      _armAutoHide();
    }
  }

  @override
  void dispose() {
    _autoHide?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 分级 → 缺省图标与颜色；调用方给了自定义 icon/iconColor 就以它为准。
    final severity = widget.severity ?? CapsuleSeverity.success;
    final (defaultIcon, defaultColor) = switch (severity) {
      CapsuleSeverity.success => (Icons.check_circle_outline, AppColors.accent),
      CapsuleSeverity.info => (Icons.info_outline, AppColors.textTertiary),
      CapsuleSeverity.warning => (
        Icons.warning_amber_rounded,
        AppColors.pink,
      ),
      CapsuleSeverity.error => (Icons.error_outline, AppColors.danger),
    };
    final icon = widget.icon ?? defaultIcon;
    final iconColor = widget.iconColor ?? defaultColor;

    // 上滑跟手：拖动位移叠加在入场动画之外；同时随上移距离渐隐。
    final dragOpacity = _dragging || _dragDy < 0
        ? (1 + _dragDy / 140).clamp(0.0, 1.0)
        : 1.0;

    return Positioned(
      top: MediaQuery.paddingOf(context).top + 10,
      left: 0,
      right: 0,
      child: Center(
        // GestureDetector 只包住胶囊本体（宽随内容），不挡页面手势；
        // Overlay 不在 Material 子树里，缺 Material 会让文字出黄色双下划线。
        child: Material(
          type: MaterialType.transparency,
          child: GestureDetector(
            onVerticalDragStart: _onDragStart,
            onVerticalDragUpdate: _onDragUpdate,
            onVerticalDragEnd: _onDragEnd,
            behavior: HitTestBehavior.opaque,
            child: Opacity(
              opacity: dragOpacity,
              child: Transform.translate(
                offset: Offset(0, _dragDy),
                child: AnimatedBuilder(
                  animation: _controller,
                  builder: (context, child) => Transform.translate(
                    offset: Offset(0, _drop.value),
                    child: Transform(
                      transform: Matrix4.diagonal3Values(
                        _stretchX.value,
                        _stretchY.value,
                        1,
                      ),
                      alignment: Alignment.topCenter,
                      // FadeTransition 自订阅动画、直接更新渲染层；不能用
                      // Opacity 读 .value——child 是 AnimatedBuilder 缓存的，
                      // 值会在首次 build 时被冻结（初次显示文字不出现的根因）。
                      child: FadeTransition(opacity: _shellFade, child: child),
                    ),
                  ),
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 520),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: iconColor.withValues(alpha: 0.4),
                      ),
                    ),
                    child: FadeTransition(
                      opacity: _contentFade,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 16, color: iconColor),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              widget.message,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                decoration: TextDecoration.none,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
