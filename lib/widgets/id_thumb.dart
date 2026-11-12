import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/api_client.dart';
import '../core/gallery_api.dart';
import '../core/media_url.dart';
import '../core/theme.dart';
import '../models/image_brief.dart';
import 'grid_thumb.dart';
import 'loader_cat.dart';
import 'signed_media_image.dart';

/// 只有图片 id 时的缩略图（封面 / 播放页 / 文件夹封面）。
///
/// v1.72 媒体只认签名 URL，而 id 本身拼不出签名。解析顺序：
/// 1. [brief] 非空（调用方已批量拿过元数据）→ 直接用里面的 `thumbnail_url`；
/// 2. 否则自己拉一次 `GET /api/images/:id`，用 detail 的 `thumbnail_url`；
/// 3. 两条都失败 → 退回 Authorization 头直取（老后端可用；v1.72 会 401，
///    再由 [onExpired] 重试一次 detail）。
///
/// 这样封面类场景不必等整页 briefs 就位，也不会在「后端只认签名」时
/// 永远显示占位图。
class IdThumb extends StatefulWidget {
  const IdThumb({
    super.key,
    required this.imageId,
    required this.client,
    this.brief,
    this.size = 800,
    this.decodeWidth,
    this.errorBuilder,
  });

  final int imageId;
  final ApiClient client;

  /// 调用方已持有的 brief（带签名 URL）；没有就自己拉详情。
  final ImageBrief? brief;

  /// 请求的缩略图档位（回退路径用）。
  final int size;

  /// 固定解码宽度（封面用）；传 null 走 GridThumb 的按格子解码。
  final int? decodeWidth;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  State<IdThumb> createState() => _IdThumbState();
}

class _IdThumbState extends State<IdThumb> {
  MediaRef? _ref;
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant IdThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.brief?.id != widget.brief?.id ||
        oldWidget.imageId != widget.imageId) {
      _sync();
    }
  }

  void _sync() {
    final brief = widget.brief;
    if (brief != null) {
      _ref = MediaUrls.thumbOf(brief, widget.client, size: widget.size);
      return;
    }
    if (_resolving || _ref != null) return;
    _resolving = true;
    _resolveDetail();
  }

  Future<void> _resolveDetail() async {
    try {
      final detail = await GalleryApi(widget.client).detail(widget.imageId);
      if (!mounted) return;
      setState(() {
        _ref = MediaUrls.thumbOfDetail(
          detail,
          widget.client,
          size: widget.size,
        );
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _ref ??= MediaUrls.thumbById(widget.imageId, widget.client, size: widget.size);
      });
    } finally {
      _resolving = false;
    }
  }

  /// 签名失效：重拉详情换新 URL（同一稳定缓存键内重试，用户无感）。
  Future<MediaRef?> _refresh() async {
    try {
      final detail = await GalleryApi(widget.client).detail(widget.imageId);
      if (!mounted) return null;
      final fresh = MediaUrls.thumbOfDetail(
        detail,
        widget.client,
        size: widget.size,
      );
      setState(() => _ref = fresh);
      return fresh;
    } on Object {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ref = _ref;
    if (ref == null) {
      // 还在解析签名 URL：给占位而不是空白，否则封面格看起来像「空的」。
      return const LoaderCat();
    }
    final decodeWidth = widget.decodeWidth;
    if (decodeWidth != null) {
      return Image(
        image: ResizeImage(
          SignedMediaImage(
            client: widget.client,
            ref: ref,
            onExpired: _refresh,
          ),
          width: decodeWidth,
        ),
        fit: BoxFit.cover,
        gaplessPlayback: false,
        // 换图时先灰底 + 猫咪动效，出帧后再换成图（同 GridThumb 口径）。
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) return child;
          return const LoaderCat();
        },
        errorBuilder: widget.errorBuilder,
      );
    }
    return GridThumb(
      ref: ref,
      client: widget.client,
      onExpired: _refresh,
      errorBuilder: widget.errorBuilder,
    );
  }
}

/// 默认的「图破了」占位（与各网格原来的写法一致）。
Widget defaultThumbErrorBuilder(BuildContext context, Object error, StackTrace? stack) =>
    const Center(
      child: Icon(
        LucideIcons.imageOff,
        color: AppColors.textTertiary,
        size: 28,
      ),
    );
