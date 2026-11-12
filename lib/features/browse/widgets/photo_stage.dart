import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/api_client.dart';
import '../../../core/gallery_api.dart';
import '../../../core/media_url.dart';
import '../../../core/theme.dart';
import '../../../core/thumb_size.dart';
import '../../../models/image_brief.dart';
import '../../../widgets/brand_loading.dart';
import '../../../widgets/signed_media_image.dart';

/// 全屏出图舞台：封面铺满整屏（cover），低清缩略图铺底 + 高清缩略图叠加。
/// 手势：点按显隐界面、双击收藏 / 取消收藏、长按详情；
/// 上下滑动不做任何事（曾经的上滑收藏 / 下滑不喜欢按需求去掉），
/// 左右切换交给外层 PageView。
///
/// 性能要点（MI Pad 4 实测，面板 89Hz → 每帧预算只有 11.2ms）：
/// 低清底图 + 压暗层是**两层整屏填充**，高清图铺满后它们被完全盖住，
/// 但 Flutter 不做遮挡剔除，会一直参与每帧合成（过渡时两页叠加，单帧光栅 13–37ms）。
/// 所以高清图一画出来就把底图整层摘掉，稳态只剩一层图；
/// 底图也不再套 `ImageFiltered`（整屏高斯模糊在 Adreno 512 上单独就吃掉约 10ms）。
/// 改后过渡帧光栅 2–8ms。
class PhotoStage extends StatefulWidget {
  const PhotoStage({
    super.key,
    required this.brief,
    required this.client,
    required this.thumbSize,
    required this.onToggleLike,
    required this.onAdvance,
    required this.onToggleChrome,
    this.onOpenDetail,
    this.onFirstFrame,
    this.onBackdropFrame,
  });

  final ImageBrief brief;
  final ApiClient client;

  /// 这张图取哪一档缩略图（200 / 800 / 1600）。由浏览页按设置算好传进来，
  /// 预取用的也是同一个值，否则两边缓存键不同、预取白做。
  final int thumbSize;

  final VoidCallback onToggleLike;
  final VoidCallback onAdvance;
  final VoidCallback onToggleChrome;
  final VoidCallback? onOpenDetail;

  /// 高清图（按屏幕档位取的那张）的首个画面画出来时回调一次。
  /// 外层用它撤掉「正在取图」的等待版式：正常情况下用户看到的是
  /// 启动页 → 清晰图两段，中间的模糊底图被等待版式盖住，不会露出来。
  final VoidCallback? onFirstFrame;

  /// 底图（模糊小图）的首个画面画出来时回调一次。
  /// 外层的等待版式在高清图迟迟不到时，可以放心揭开露出底图。
  final VoidCallback? onBackdropFrame;

  @override
  State<PhotoStage> createState() => _PhotoStageState();
}

class _PhotoStageState extends State<PhotoStage> {
  /// 高清图已经画出来了，底图就没必要留着占合成开销。
  bool _sharpReady = false;

  /// 高清首帧（或失败态）已经处理过一次。与 [_sharpReady] 分开：
  /// 后者要等淡入结束才置真，若拿它当防重入守卫，errorBuilder 每次
  /// rebuild 都会再挂一个 postFrameCallback + 重排延时器，形成无限重建循环。
  bool _sharpFrameHandled = false;

  /// 底图或高清图任一画出了内容：等待版式就该撤了。
  bool _anyFrame = false;

  /// 等待版式（和启动页同一张图）已经浮现。给 150ms 宽限：
  /// 预取命中的图直接出画面，不会闪一下加载页。
  bool _placeholderShown = false;

  /// 等待版式淡出完毕、已从树上摘掉（免得转圈一直空转占帧）。
  bool _placeholderGone = false;
  Timer? _placeholderTimer;

  /// 已经通知过「有画面了」，只通知一次。
  bool _firstFrameNotified = false;

  /// 已经通知过「底图有画面了」，只通知一次。
  bool _backdropNotified = false;

  /// 高清图淡入完成后摘底图的延时器；页面销毁时取消，
  /// 避免 widget 树已释放还回来改状态（测试里也会因此挂掉）。
  Timer? _sharpDelayTimer;

  @override
  void initState() {
    super.initState();
    _placeholderTimer = Timer(const Duration(milliseconds: 150), () {
      if (!mounted || _anyFrame) return;
      setState(() => _placeholderShown = true);
    });
  }

  void _notifyFirstFrame() {
    if (_firstFrameNotified) return;
    _firstFrameNotified = true;
    // frameBuilder 在 build 期间回调，推到帧后再通知外层，避免 build 中 setState。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFirstFrame?.call();
    });
  }

  void _markSharpReady() {
    if (_sharpFrameHandled) return;
    _notifyFirstFrame();
    // frameBuilder 在 build 期间回调，推到帧后再改状态。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _sharpFrameHandled) return;
      _sharpFrameHandled = true;
      setState(() => _anyFrame = true);
      // 高清图在 _RemoteImage 里做 220ms 淡入；等淡入走完再摘底图，
      // 过渡期两层都在——不然底图先消失、高清还是透明的，会闪一帧兜底色
      //（观感就是用户说的「上一张图停在原地，然后直接切成下一张」）。
      _sharpDelayTimer?.cancel();
      _sharpDelayTimer = Timer(const Duration(milliseconds: 300), () {
        if (!mounted || _sharpReady) return;
        setState(() => _sharpReady = true);
      });
    });
  }

  void _markBackdropReady() {
    if (_backdropNotified) return;
    _backdropNotified = true;
    // frameBuilder 在 build 期间回调，推到帧后再改状态 / 通知外层，
    // 避免 build 中 setState。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_anyFrame) setState(() => _anyFrame = true);
      widget.onBackdropFrame?.call();
    });
  }

  @override
  void dispose() {
    _sharpDelayTimer?.cancel();
    _placeholderTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // v1.72：媒体走签名 URL（5 分钟绑设备）。URL 过期时 _refreshRef
    // 重拉详情换新 URL，在同一个稳定缓存键内重试——缓存不失效、用户无感。
    final backdropRef = MediaUrls.thumbOf(
      widget.brief,
      widget.client,
      size: thumbBackdropSize,
    );
    final sharpThumbRef = MediaUrls.thumbOf(
      widget.brief,
      widget.client,
      size: widget.thumbSize,
    );
    final originalRef = MediaUrls.fileOf(widget.brief, widget.client);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onToggleChrome,
      onDoubleTap: widget.onToggleLike,
      onLongPress: widget.onOpenDetail,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 兜底底色：本页必须不透明（快速滑动翻到的页，缩略图可能还在
          // 后端生成，两层图都是透明的，没这层就会露出 PageView 底下的黑；
          // 过渡动画的混合计算也假设每页自带不透明底）。
          // 与下面的等待版式同色，淡出前后不会跳色。
          const ColoredBox(color: AppColors.background),
          // 等待版式：直接复用启动页那张（淡底 + 图标 + 转圈），
          // 任意一张图画出来就淡出。以前这里是「淡紫底 + 26px 小转圈」，
          // 页级等待版式撤掉后露出来就是一块灰底加一个小点——用户看到的
          // 就是「正在取图消失了还在转圈」。
          if (_placeholderShown && !_placeholderGone)
            AnimatedOpacity(
              opacity: _anyFrame ? 0 : 1,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              onEnd: () {
                if (!mounted || !_anyFrame || _placeholderGone) return;
                setState(() => _placeholderGone = true);
              },
              child: const BrandLoading(message: '正在取图…'),
            ),
          // 低清铺底：只在高清图还没到的那一小段时间可见（预取命中时基本看不到）。
          // 用 200 档小图 + 双线性放大就够「糊」，不再做整屏模糊。
          // 两个子节点都带 key：底图被摘掉后下标会变，靠 key 保住高清图的 Element，
          // 否则会重建 Image、白闪一帧。
          if (!_sharpReady)
            _LoadingBackdrop(
              key: const ValueKey('browse-backdrop'),
              ref: backdropRef,
              client: widget.client,
              onExpired: () => _refreshRef(size: thumbBackdropSize, original: false),
              onReady: _markBackdropReady,
            ),
          // 高清：按设置档位取图（够清晰又不至于过大），cover 铺满整屏。
          // 动图（GIF / 动图 WebP）改走原图，缩略图只有首帧、放上来不会动。
          _RemoteImage(
            key: const ValueKey('browse-sharp'),
            thumbRef: sharpThumbRef,
            originalRef: originalRef,
            isAnimated: widget.brief.isAnimated,
            client: widget.client,
            onExpired: (original) =>
                _refreshRef(size: widget.thumbSize, original: original),
            fit: BoxFit.cover,
            onFrameReady: _markSharpReady,
          ),
        ],
      ),
    );
  }

  /// 签名失效时重拉详情换新 URL（`GET /api/images/:id` 的 detail 同样带签名）。
  Future<MediaRef?> _refreshRef({required int size, required bool original}) async {
    try {
      final detail = await GalleryApi(widget.client).detail(widget.brief.id);
      return original
          ? MediaUrls.fileOfDetail(detail, widget.client)
          : MediaUrls.thumbOfDetail(detail, widget.client, size: size);
    } on Object {
      return null;
    }
  }
}

/// 加载期的整屏底图：小图双线性放大压暗，够糊且几乎不占光栅。
class _LoadingBackdrop extends StatefulWidget {
  const _LoadingBackdrop({
    super.key,
    required this.ref,
    required this.client,
    this.onExpired,
    this.onReady,
  });

  final MediaRef ref;
  final ApiClient client;

  /// 签名失效时换新 URL（v1.72）。
  final Future<MediaRef?> Function()? onExpired;

  /// 底图首帧画出来时回调（失败不算——深色占位不算「有内容」，
  /// 揭开等待版式仍是黑的，交给高清图的失败态来撤）。
  final VoidCallback? onReady;

  @override
  State<_LoadingBackdrop> createState() => _LoadingBackdropState();
}

class _LoadingBackdropState extends State<_LoadingBackdrop> {
  /// 底图真的画出来了。压暗层必须等它到位再叠：
  /// 提前叠会把兜底的淡紫压成灰、把中间的转圈一起压暗，
  /// 观感就是「正在取图没了，剩一块灰底和看不见的加载动画」。
  bool _painted = false;

  void _markPainted() {
    if (_painted) return;
    _painted = true;
    // frameBuilder 在 build 期间回调，推到帧后再改状态。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    widget.onReady?.call();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image(
          image: SignedMediaImage(
            client: widget.client,
            ref: widget.ref,
            onExpired: widget.onExpired,
          ),
          fit: BoxFit.cover,
          filterQuality: FilterQuality.low,
          // 底图拿不到就留空，露出下面的淡紫兜底 + 加载指示；
          // 正式图会照常覆盖上来（失败态由高清图的 errorBuilder 呈现）。
          errorBuilder: (context, error, stack) => const SizedBox.shrink(),
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (frame != null) _markPainted();
            return child;
          },
        ),
        if (_painted) const ColoredBox(color: Color(0x66000000)),
      ],
    );
  }
}

class _RemoteImage extends StatefulWidget {
  const _RemoteImage({
    super.key,
    required this.thumbRef,
    required this.originalRef,
    required this.isAnimated,
    required this.client,
    this.onExpired,
    required this.fit,
    this.onFrameReady,
  });

  /// 缩略图请求（静图用；含稳定缓存键）。
  final MediaRef thumbRef;

  /// 原图请求（动图用；`/file` 才会回完整动图）。
  final MediaRef originalRef;

  /// 动图：走原图且不夹解码尺寸，否则每一帧都会被缩一次。
  final bool isAnimated;

  final ApiClient client;

  /// 签名失效时换新 URL；`original` 区分缩略图 / 原图各自刷新。
  final Future<MediaRef?> Function(bool original)? onExpired;

  final BoxFit fit;

  /// 首帧（含缓存直出）画出来时回调，用来摘底图 / 撤等待版式。
  final VoidCallback? onFrameReady;

  @override
  State<_RemoteImage> createState() => _RemoteImageState();
}

/// 高清图就绪后淡入显示（220ms）：翻到新页时图从兜底/糊底图上「浮现」，
/// 而不是解码完成的一瞬间直接砸出来。缓存直出同样走淡入——预取命中的图
/// 在翻页动画期间淡入，正好与页面过渡衔接。
class _RemoteImageState extends State<_RemoteImage> {
  /// 首帧已就绪（开始淡入）。frameBuilder 在 build 期间回调，
  /// 这里同步记状态、推帧后再 setState 触发透明度过渡。
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: AnimatedOpacity(
        opacity: _shown ? 1 : 0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        child: Image(
          image: browseDisplayImage(
            thumbRef: widget.thumbRef,
            originalRef: widget.originalRef,
            isAnimated: widget.isAnimated,
            client: widget.client,
            context: context,
            // await 掉 `?.call` 的 null 传播：外层要求返回 Future<MediaRef?>，
            // 不 await 的话闭包返回类型是 Future<MediaRef?>?。
            onExpired: () async =>
                await widget.onExpired?.call(widget.isAnimated),
          ),
          fit: widget.fit,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: (context, error, stack) {
            // 失败也要露出失败态（转圈/底图撤掉），不淡入。
            if (!_shown) {
              _shown = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) setState(() {});
              });
            }
            widget.onFrameReady?.call();
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    LucideIcons.imageOff,
                    color: AppColors.textTertiary,
                    size: 40,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.isAnimated ? '动图加载失败' : '缩略图加载失败',
                    style: TextStyle(
                      color: AppColors.textTertiary.withValues(alpha: 0.9),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            );
          },
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (frame != null && !_shown) {
              _shown = true;
              widget.onFrameReady?.call();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) setState(() {});
              });
            }
            return child;
          },
        ),
      ),
    );
  }
}
