import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/theme.dart';
import '../core/thumb_size.dart';

/// 网格 / 卡片里的缩略图：按**格子的物理像素**解码，而不是 800 档原尺寸。
///
/// 800 档一张解码就是 800×600×4B ≈ 1.83MB。标签页一页 60 张就是 110MB，
/// 直接超过默认 100MB 的图片缓存 —— 滚动时会持续「淘汰-重解码」，每帧都有
/// JPEG 解码任务，4 核设备上表现为稳定掉帧。夹到格子宽度后单张约 0.6MB。
///
/// 用法上等价于 `Image.network(url, cacheWidth: ...)`，只是把
/// 「按约束宽度算解码尺寸」这件事收在一处，避免各处手写漂移。
class GridThumb extends StatelessWidget {
  const GridThumb({
    super.key,
    required this.uri,
    required this.headers,
    this.fit = BoxFit.cover,
    this.gaplessPlayback = true,
    this.filterQuality = FilterQuality.medium,
    this.errorBuilder,
  });

  final Uri uri;
  final Map<String, String> headers;
  final BoxFit fit;
  final bool gaplessPlayback;
  final FilterQuality filterQuality;

  /// 不传时用「图片破了」的默认占位（与各网格原来的写法一致）。
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        return Image(
          image: gridThumbImage(
            uri: uri,
            headers: headers,
            logicalWidth: constraints.maxWidth,
            devicePixelRatio: dpr,
          ),
          fit: fit,
          gaplessPlayback: gaplessPlayback,
          filterQuality: filterQuality,
          errorBuilder:
              errorBuilder ??
              (context, error, stack) => const Center(
                child: Icon(
                  LucideIcons.imageOff,
                  color: AppColors.textTertiary,
                  size: 28,
                ),
              ),
        );
      },
    );
  }
}
