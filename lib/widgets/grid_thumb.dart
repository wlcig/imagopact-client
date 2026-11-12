import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/api_client.dart';
import '../core/media_url.dart';
import '../core/theme.dart';
import '../core/thumb_size.dart';
import 'loader_cat.dart';

/// 网格 / 卡片里的缩略图：按**格子的物理像素**解码，而不是 800 档原尺寸。
///
/// 800 档一张解码就是 800×600×4B ≈ 1.83MB。标签页一页 60 张就是 110MB，
/// 直接超过默认 100MB 的图片缓存 —— 滚动时会持续「淘汰-重解码」，每帧都有
/// JPEG 解码任务，4 核设备上表现为稳定掉帧。夹到格子宽度后单张约 0.6MB。
///
/// v1.72 起取图改走 [MediaRef]（签名 URL 优先）：缓存键与签名无关，
/// URL 每 3.5 分钟轮换也不会让网格缓存整体失效。
class GridThumb extends StatelessWidget {
  const GridThumb({
    super.key,
    required this.ref,
    required this.client,
    this.fit = BoxFit.cover,
    this.gaplessPlayback = false,
    this.filterQuality = FilterQuality.medium,
    this.onExpired,
    this.errorBuilder,
  });

  /// 当前媒体请求（含稳定缓存键）。签名失效时经 [onExpired] 换新 URL 重试。
  final MediaRef ref;
  final ApiClient client;
  final BoxFit fit;
  final bool gaplessPlayback;
  final FilterQuality filterQuality;

  /// 401（签名过期）时取新 [MediaRef]；不传则靠 mediaEpoch 定期刷新兜底。
  final Future<MediaRef?> Function()? onExpired;

  /// 不传时用「图片破了」的默认占位（与各网格原来的写法一致）。
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        return Image(
          image: gridThumbImage(
            ref: ref,
            client: client,
            logicalWidth: constraints.maxWidth,
            devicePixelRatio: dpr,
            onExpired: onExpired,
          ),
          fit: fit,
          gaplessPlayback: gaplessPlayback,
          filterQuality: filterQuality,
          // 新图未出第一帧（frame == null）就显示灰底 + 猫咪动效：
          // 换页 / 换排序后旧图不会继续顶在格子里，用户一眼能看出
          // 「这张还没好」而不是「已经加载完了」。
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) return child;
            return const LoaderCat();
          },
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
