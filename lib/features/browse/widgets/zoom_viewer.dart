import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/api_client.dart';
import '../../../core/thumb_size.dart';

/// 弹出可缩放的浏览窗口：原图 + 双指缩放 / 双击放大。
///
/// 浏览页与详情页共用：只要给一个图片 id 就行（两边取的都是
/// `thumb?size=<档位>` 垫底 + `file` 原图，URL 与 provider 一致时跨页也能
/// 命中内存缓存）。[thumbSize] 由调用方按用户选的轮播清晰度传入。
///
/// - 先用**同一档位**的缩略图垫底（上一页刚解码过，内存缓存里就有），
///   原图到了直接覆盖，不会先黑一下；
/// - 双击在「原始比例」和「2.6 倍」之间切换，放大以双击点为中心；
/// - 复位 / 关闭放在底部，避免误触关掉窗口。
Future<void> showZoomViewer(
  BuildContext context, {
  required int imageId,
  required ApiClient client,
  int thumbSize = thumbFullSize,
  bool isAnimated = false,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.92),
    builder: (_) => _ZoomViewer(
      imageId: imageId,
      client: client,
      thumbSize: thumbSize,
      isAnimated: isAnimated,
    ),
  );
}

class _ZoomViewer extends StatefulWidget {
  const _ZoomViewer({
    required this.imageId,
    required this.client,
    required this.thumbSize,
    required this.isAnimated,
  });

  final int imageId;
  final ApiClient client;
  final int thumbSize;

  /// 动图：原图不夹解码尺寸，否则每一帧都会被缩一次（卡顿）。
  final bool isAnimated;

  @override
  State<_ZoomViewer> createState() => _ZoomViewerState();
}

class _ZoomViewerState extends State<_ZoomViewer> {
  final TransformationController _transform = TransformationController();

  /// 双击落点，用来决定放大后把哪块留在视野中心。
  TapDownDetails? _tapDown;

  /// 当前可视区域尺寸（双击时按它夹住平移量，避免放大后滑出黑边）。
  Size _viewport = Size.zero;

  /// 原图是否已经画出来（决定左上角显示「原图」还是「正在加载原图」）。
  bool _originalReady = false;

  /// 原图 provider（夹过解码尺寸）。关闭窗口时从 imageCache 里踢掉，
  /// 否则一张 2560 的解码结果会长期占着 20MB，把后面的缩略图挤出去。
  ImageProvider? _originalProvider;

  static const _doubleTapScale = 2.6;

  @override
  void dispose() {
    _transform.dispose();
    final provider = _originalProvider;
    if (provider != null) {
      PaintingBinding.instance.imageCache.evict(provider);
    }
    super.dispose();
  }

  void _toggleZoom() {
    if (_transform.value.getMaxScaleOnAxis() > 1.2) {
      _transform.value = Matrix4.identity();
      return;
    }
    final pos = _tapDown?.localPosition ?? _viewport.center(Offset.zero);
    const scale = _doubleTapScale;
    final matrix = Matrix4.identity();
    matrix.setEntry(0, 0, scale);
    matrix.setEntry(1, 1, scale);
    // 平移量 = -落点 × (缩放-1)，再夹到合法范围，保证不会拉出空白边。
    matrix.setEntry(
      0,
      3,
      (-pos.dx * (scale - 1)).clamp(-_viewport.width * (scale - 1), 0.0),
    );
    matrix.setEntry(
      1,
      3,
      (-pos.dy * (scale - 1)).clamp(-_viewport.height * (scale - 1), 0.0),
    );
    _transform.value = matrix;
  }

  void _resetZoom() {
    _transform.value = Matrix4.identity();
  }

  /// 原图 provider（只建一次）。
  ///
  /// 静图把解码尺寸夹到 2560（24MP 原图按原尺寸是 92MB，一张就能把整个
  /// 图片缓存冲空）；动图不夹——每帧都缩一次的 CPU 开销比省下的内存更贵，
  /// 会明显掉帧。关闭窗口时按同一个对象从 imageCache 里踢掉。
  ImageProvider _original(Map<String, String> headers) {
    final cached = _originalProvider;
    if (cached != null) return cached;
    final uri = widget.client.fileUri(widget.imageId).toString();
    final ImageProvider provider = widget.isAnimated
        ? NetworkImage(uri, headers: headers)
        : ResizeImage(
            NetworkImage(uri, headers: headers),
            width: kOriginalDecodeCap,
          );
    _originalProvider = provider;
    return provider;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final width = size.width - 28;
    final height = size.height - 28;
    final headers = widget.client.imageHeaders;

    return Dialog(
      insetPadding: const EdgeInsets.all(14),
      backgroundColor: Colors.transparent,
      child: SizedBox(
        width: width,
        height: height,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: ColoredBox(
            color: const Color(0xFF0E0D12),
            child: Stack(
              children: [
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      _viewport = constraints.biggest;
                      return GestureDetector(
                        onDoubleTapDown: (details) => _tapDown = details,
                        onDoubleTap: _toggleZoom,
                        child: InteractiveViewer(
                          transformationController: _transform,
                          minScale: 1,
                          maxScale: 6,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              // 垫底：与浏览页同一档位、同一个 provider 构造函数，
                              // 命中内存缓存时零请求。
                              Image(
                                image: browseThumbImage(
                                  uri: widget.client.thumbUri(
                                    widget.imageId,
                                    size: widget.thumbSize,
                                  ),
                                  headers: headers,
                                  context: context,
                                ),
                                fit: BoxFit.contain,
                                errorBuilder: (context, error, stack) =>
                                    const SizedBox.shrink(),
                              ),
                              // 原图：到了就盖上去，缩放时能看清细节。
                              // 静图把解码尺寸夹到 2560（24MP 原图按原尺寸是 92MB，
                              // 一张就能把整个图片缓存冲空）；动图不夹——每帧都缩
                              // 一次的 CPU 开销比省下的内存更贵，会明显掉帧。
                              Image(
                                image: _original(headers),
                                fit: BoxFit.contain,
                                gaplessPlayback: true,
                                errorBuilder: (context, error, stack) =>
                                    const SizedBox.shrink(),
                                frameBuilder:
                                    (
                                      context,
                                      child,
                                      frame,
                                      wasSynchronouslyLoaded,
                                    ) {
                                      if (frame != null && !_originalReady) {
                                        WidgetsBinding.instance
                                            .addPostFrameCallback((_) {
                                              if (!mounted) return;
                                              setState(
                                                () => _originalReady = true,
                                              );
                                            });
                                      }
                                      return child;
                                    },
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Positioned(
                  top: 10,
                  left: 12,
                  child: _Badge(text: _originalReady ? '原图' : '正在加载原图…'),
                ),
                Positioned(
                  bottom: 12,
                  left: 0,
                  right: 0,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _PillButton(
                        icon: LucideIcons.minimize2,
                        label: '复位',
                        onPressed: _resetZoom,
                      ),
                      const SizedBox(width: 10),
                      _PillButton(
                        icon: LucideIcons.x,
                        label: '关闭',
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                const Positioned(
                  bottom: 62,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Text(
                      '双指缩放 · 双击放大 / 复位',
                      style: TextStyle(color: Colors.white60, fontSize: 11.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white70, fontSize: 11.5),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: Colors.white),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
