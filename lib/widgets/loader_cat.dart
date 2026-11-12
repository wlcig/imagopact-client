import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';
import '../core/theme.dart';

/// 取图占位动画（猫咪 Lottie）。
///
/// 网格里一屏会有十几张同时在载，[LottieBuilder.asset] 每建一个 widget 都要
/// 重新解一次 dotLottie 包；这里把 composition 缓成单例 Future，各实例只
/// 共享同一份已解析数据，各自只负责自己的帧驱动。
///
/// 尺寸默认随可用空间自适应：动画画布是 280×200（宽高比 1.4），老实现统一按
/// 正方形边摆，`BoxFit.contain` 会把它压成正方形里的细条，看起来极小；现在
/// 按画布原始比例算，缩放时不再浪费面积。
class LoaderCat extends StatelessWidget {
  const LoaderCat({
    super.key,
    this.size,
    this.background = true,
    this.repeat = true,
    this.scale = 0.6,
  });

  /// 动画高度（宽度按画布比例推）。为 null 时自适应可用空间。
  final double? size;

  /// 是否垫一层浅色底：网格占位需要，叠加在图片上的小动画不需要。
  final bool background;

  /// 是否循环播放（一次性提示用 false）。
  final bool repeat;

  /// 自适应时高度占可用短边的比例。
  final double scale;

  /// 画布未知时的兜底宽高比（assets 里这只猫是 280×200）。
  static const _fallbackAspect = 1.4;

  /// 留白：占可用宽/高的比例，避免贴边。
  static const _inset = 0.9;

  static const assetPath = 'assets/lottie/loader_cat.lottie';

  static Future<LottieComposition>? _composition;

  static Future<LottieComposition> _load() => _composition ??= rootBundle
      .load(assetPath)
      .then(LottieComposition.fromByteData);

  /// 清掉已缓存解析结果（测试用）。
  ///
  /// 缓存的 Future 会绑定首次调用它所在的 zone；单元测试每个用例换 zone，
  /// 复用上一用例的 Future 会让 FutureBuilder 永远等不到数据。
  @visibleForTesting
  static void debugResetComposition() => _composition = null;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<LottieComposition>(
      future: _load(),
      builder: (context, snapshot) {
        final composition = snapshot.data;
        final bounds = composition?.bounds;
        final aspect = (bounds != null && bounds.height > 0)
            ? bounds.width / bounds.height
            : _fallbackAspect;
        return LayoutBuilder(
          builder: (context, constraints) {
            final box = _resolveBox(constraints, aspect);
            final cat = composition == null
                // 解析还没好（通常一两帧）：先给同尺寸静态占位，避免闪空白。
                ? SizedBox(width: box.$1, height: box.$2)
                : Lottie(
                    composition: composition,
                    width: box.$1,
                    height: box.$2,
                    fit: BoxFit.contain,
                    repeat: repeat,
                    addRepaintBoundary: true,
                  );
            if (!background) return cat;
            return ColoredBox(
              color: AppColors.surfaceHigh,
              child: Center(child: cat),
            );
          },
        );
      },
    );
  }

  /// 返回 (宽, 高)：先按短边定高度，再用画布比例折算宽度，最后夹进可用区域。
  (double, double) _resolveBox(BoxConstraints c, double aspect) {
    final fixed = size;
    if (fixed != null) return (fixed * aspect, fixed);

    final availW = c.maxWidth.isFinite ? c.maxWidth : 360.0;
    final availH = c.maxHeight.isFinite ? c.maxHeight : 360.0;
    final maxW = availW * _inset;
    final maxH = availH * _inset;

    var h = math.min(availW, availH) * scale;
    var w = h * aspect;
    if (w > maxW) {
      w = maxW;
      h = w / aspect;
    }
    if (h > maxH) {
      h = maxH;
      w = h * aspect;
    }
    // 极端小格子（或约束异常）时别退化成看不见的点，但也不许撑破可用区域。
    final floor = math.min(32.0, math.min(maxW, maxH));
    return (math.max(w, floor), math.max(h, floor));
  }
}
