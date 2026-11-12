import 'package:flutter/widgets.dart';

import '../models/image_brief.dart';
import '../widgets/signed_media_image.dart';
import 'api_client.dart';
import 'app_settings.dart';
import 'media_url.dart';

/// 后端支持的缩略图档位（`/api/images/:id/thumb?size=`）。
const int thumbBackdropSize = 200;
const int thumbGridSize = 800;
const int thumbFullSize = 1600;

/// 按屏幕物理宽度选档位：够用就好，避免解码远大于屏幕的图占内存。
/// 平板横屏 1200×1920 → 1920px → 1600；小屏手机 → 800。
int displayThumbSize(BuildContext context) {
  final media = MediaQuery.maybeOf(context);
  if (media == null) return thumbFullSize;
  final physicalWidth = media.size.width * media.devicePixelRatio;
  return physicalWidth <= 900 ? thumbGridSize : thumbFullSize;
}

/// 浏览页实际取图用的档位：设置里选了具体档位就用它，选「自动」才按屏幕算。
int browseThumbSize(BuildContext context, BrowseThumbLevel level) =>
    level.pixels > 0 ? level.pixels : displayThumbSize(context);

/// 轮播统一的图片 provider。
///
/// 两个作用：
/// 1. 让**预取**和**正式显示**拿到同一个 `ImageCache` key。provider 的相等性
///    只看 [MediaRef.cacheKey]（与签名 URL 的 exp/sig 无关，URL 轮换不失效
///    缓存），`ResizeImage` 会额外带上解码尺寸——两边必须走同一个
///    构造参数，否则预取下来的图和显示时要的图在缓存里是两份，等于没预取。
/// 2. 用 [ResizeImage] 把**解码尺寸**卡在屏幕宽度。后端 `size` 是长边像素，
///    比屏幕窄的屏拿 1600 档就是白解码；`allowUpscaling: false` 保证小档位
///    不会被放大解码（省流档不会反而更吃内存）。3.50 起宽度按**逻辑像素**传，
///    换算交给 `useLogicalSize`：预取与显示都由框架的
///    [ImageConfiguration] 提供同一份 devicePixelRatio，不用调用方各自乘一次。
///
/// 解码内存是 O(宽×高×4B)：1600×1600 就是 10MB，一张 5000 宽的原图
/// 直接 80MB——这类图两三张就能把默认 100MB 的 imageCache 打满，
/// 之后每次翻页都在「淘汰-重解码」之间抖。
ImageProvider browseThumbImage({
  required MediaRef ref,
  required ApiClient client,
  required BuildContext context,
  Future<MediaRef?> Function()? onExpired,
}) {
  final provider = SignedMediaImage(client: client, ref: ref, onExpired: onExpired);
  final media = MediaQuery.maybeOf(context);
  if (media == null) return provider;
  final logicalWidth = media.size.width;
  // 屏幕尺寸还没测出来（首帧 / 测试环境）时不做限制，避免传出 0 宽的解码请求。
  if (logicalWidth <= 0) return provider;
  // Flutter 3.50：width 按逻辑像素解释，框架在 obtainKey 时乘
  // ImageConfiguration.devicePixelRatio 得到物理像素。缓存键用的是换算后的
  // 物理尺寸，所以和旧的手工乘法同一个键（最多差 1px 的取整），预取仍然命中；
  // 但换算只由框架做一次，MediaQuery 改动时不会出现两边各读一份 dpr 的漂移。
  return ResizeImage(
    provider,
    width: logicalWidth.round(),
    allowUpscaling: false,
    useLogicalSize: true,
  );
}

/// 浏览页**整屏展示**用的 provider：静图走缩略图，动图走原图。
///
/// 两个理由必须分开处理：
/// 1. `/thumb` 对 GIF 只回**首帧静图**，用它当大图就永远不动——浏览窗口里
///    看到的就是「一张不动的 GIF」；
/// 2. 给动图套 [ResizeImage] 会让每一帧都缩一次，CPU 代价比省下的内存更贵，
///    表现为抖帧 / 卡顿（与详情页 `isAnimated` 的处理口径一致）。
ImageProvider browseDisplayImage({
  required MediaRef thumbRef,
  required MediaRef originalRef,
  required bool isAnimated,
  required ApiClient client,
  required BuildContext context,
  Future<MediaRef?> Function()? onExpired,
}) {
  if (isAnimated) {
    return SignedMediaImage(client: client, ref: originalRef, onExpired: onExpired);
  }
  return browseThumbImage(
    ref: thumbRef,
    client: client,
    context: context,
    onExpired: onExpired,
  );
}

/// 「快速看一眼原图」的解码长边上限（浏览页长按预览 / 缩放窗默认值）。
///
/// 24MP 是 6000×4000，按原尺寸解码就是 6000×4000×4B ≈ 92MB —— 一张就能
/// 把默认 64MB 的 imageCache 冲空，返回浏览页后每翻一页都在重新下载解码。
/// 夹到 2560（约 20MB/张）后，2.6 倍放大依然够看清，且不会挤掉缩略图缓存。
///
/// **详情页不用这个上限**：那里是「看原图」的正式入口，夹了就等于在客户端
/// 做了一次降采样，放大看细节会发糊（见 `image_detail_page._OriginalViewer`）。
///
/// 动图不要用这个上限：`cacheWidth` 会让每一帧都缩一次，CPU 代价比省下的
/// 内存更贵。
const int kOriginalDecodeCap = 2560;

/// 网格 / 卡片小图的解码宽度：按格子的物理像素算，再量化到固定档。
///
/// 800 档缩略图按原尺寸解码是 800×600×4B ≈ 1.83MB；一页几十张就会超过
/// imageCache 上限，滚动时反复「淘汰-重解码」，每帧都有 JPEG 解码任务。
/// 夹到格子物理宽度通常只有 0.5–0.7MB，而画面完全一样（本来就要缩到这个
/// 尺寸显示）。
///
/// 量化成固定档而不是直接用 `round()`：沉浸模式收放、窗口宽度差几个像素
/// 这类布局抖动，否则会生成新的缓存键，把同一张图解码成好几份。
///
/// 这里**不用** 3.50 的 `useLogicalSize`：量化档位本身是物理像素，交给框架
/// 按 dpr 换算会让档位跟着设备漂移，反而产生更多缓存键；这里要的正是
/// 「先算物理宽度、再夹到固定档」这个次序。
int gridDecodeWidth(double logicalWidth, double devicePixelRatio) {
  if (!logicalWidth.isFinite || logicalWidth <= 0) return 0;
  if (!devicePixelRatio.isFinite || devicePixelRatio <= 0) return 0;
  final px = (logicalWidth * devicePixelRatio).round();
  if (px <= 0) return 0;
  for (final step in _decodeSteps) {
    if (px <= step) return step;
  }
  return px;
}

const List<int> _decodeSteps = [320, 480, 640, 800, 1200];

/// 网格小图的 provider，与 [gridDecodeWidth] 配套。
///
/// 不设 `allowUpscaling: false`：这里的大小由布局决定，本来就是「缩到格子
/// 尺寸」，没有放大解码的场景，保持与 `Image.network(cacheWidth:)` 同键。
ImageProvider gridThumbImage({
  required MediaRef ref,
  required ApiClient client,
  required double logicalWidth,
  required double devicePixelRatio,
  Future<MediaRef?> Function()? onExpired,
}) {
  final provider = SignedMediaImage(client: client, ref: ref, onExpired: onExpired);
  final px = gridDecodeWidth(logicalWidth, devicePixelRatio);
  if (px == 0) return provider;
  return ResizeImage(provider, width: px);
}

/// 网格小图按 [ImageBrief] 取 provider：签名 URL 优先（v1.72）。
///
/// [onBriefRefresh] 在签名失效（401）时重拉该 brief 换新 URL；
/// 不传则靠 `mediaEpochProvider` 的定期刷新兜底。
ImageProvider gridThumbImageOf({
  required ImageBrief brief,
  required ApiClient client,
  required double logicalWidth,
  required double devicePixelRatio,
  int size = thumbGridSize,
  Future<ImageBrief?> Function(int imageId)? onBriefRefresh,
}) {
  Future<MediaRef?> onExpired() async {
    if (onBriefRefresh == null) return null;
    final fresh = await onBriefRefresh(brief.id);
    return fresh == null ? null : MediaUrls.thumbOf(fresh, client, size: size);
  }

  return gridThumbImage(
    ref: MediaUrls.thumbOf(brief, client, size: size),
    client: client,
    logicalWidth: logicalWidth,
    devicePixelRatio: devicePixelRatio,
    onExpired: onBriefRefresh == null ? null : onExpired,
  );
}
