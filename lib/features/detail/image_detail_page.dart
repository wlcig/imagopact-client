import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/_diag.dart';
import '../../core/api_client.dart';
import '../../core/app_settings.dart';
import '../../core/feedback.dart';
import '../../core/file_paths.dart';
import '../../core/gallery_api.dart';
import '../../core/media_disk_cache.dart';
import '../../core/media_downloads.dart';
import '../../core/media_url.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/thumb_size.dart';
import '../../core/wallpaper.dart';
import '../../models/image_detail.dart';
import '../../widgets/capsule_toast.dart';
import '../../widgets/signed_media_image.dart';
import '../browse/widgets/zoom_viewer.dart';
import '../search/folder_images_page.dart';
import '../search/search_page.dart';
import 'image_tags_panel.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 图片详情页：大图（GIF 按动图播放）+ EXIF / 色彩 / 标签 + 反馈操作。
/// 平板横屏左右分栏，竖屏上下排布。
///
/// 收藏 / 不喜欢读写共享反馈状态（core/feedback.dart）：
/// 从标签页、图集、搜索进来的详情页改了反馈，浏览页与全部图片的角标同步跟着变。
class ImageDetailPage extends ConsumerStatefulWidget {
  const ImageDetailPage({super.key, required this.imageId});

  final int imageId;

  @override
  ConsumerState<ImageDetailPage> createState() => _ImageDetailPageState();
}

class _ImageDetailPageState extends ConsumerState<ImageDetailPage> {
  /// 后端客户端来自 provider：换地址 / Token 后新开的详情页自然用新连接。
  late final ApiClient _client = ref.read(apiClientProvider);
  late final GalleryApi _api = GalleryApi(_client);

  ImageDetail? _detail;
  ApiException? _error;
  bool _loading = true;
  bool _busy = false;

  /// 壁纸下载 / 写入中：按钮换成转圈，避免用户以为没点动。
  bool _settingWallpaper = false;

  /// 原图下载进度（0–100）；null = 还没开始下载（缓存命中时一直为 null）。
  int? _wallpaperPercent;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await _api.detail(widget.imageId);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
      // 服务端的反馈灌进共享状态（本地已有更新过的记录就不覆盖）。
      ref.read(feedbackProvider.notifier).seed(
        detail.id,
        switch (detail.feedback) {
          'like' => FeedbackType.like,
          'dislike' => FeedbackType.dislike,
          _ => null,
        },
      );
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e);
        _loading = false;
      });
    }
  }

  /// `type == null` 表示取消当前标记；状态与请求都在共享反馈里。
  Future<void> _setFeedback(FeedbackType? type) async {
    final detail = _detail;
    if (detail == null || _busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(feedbackProvider.notifier).setFeedback(detail.id, type);
      if (!mounted) return;
      _toast('反馈已更新');
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('操作失败：${e.message}', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String message, {bool error = false, CapsuleSeverity? severity}) {
    showCapsuleToast(context, message, error: error, severity: severity);
  }

  /// 放大看：复用浏览页那个可缩放窗口（双指缩放 / 双击 2.6 倍 / 复位）。
  Future<void> _openZoom() async {
    final detail = _detail;
    if (detail == null) return;
    final thumbSize = browseThumbSize(
      context,
      ref.read(appSettingsProvider).browseThumbLevel,
    );
    await showZoomViewer(
      context,
      imageId: detail.id,
      client: _client,
      // 与详情页垫底、浏览页都用同一档位，跨页不重复请求。
      thumbSize: thumbSize,
      isAnimated: detail.isAnimated,
      // 详情页语义就是「看原图」：这里也放开解码上限（默认会夹到 2560）。
      // 与主图共用同一个缓存键，等于直接命中已经解码好的那份，不重复解码。
      fullResolution: true,
      // v1.72：detail 自带签名 URL，直接复用。
      thumbRef: MediaUrls.thumbOfDetail(detail, _client, size: thumbSize),
      originalRef: MediaUrls.fileOfDetail(detail, _client),
    );
  }

  /// 以这张图为基准继续图搜图：从搜索结果进来看详情时，链路不会在这里断掉。
  Future<void> _openImageSearch() async {
    final detail = _detail;
    if (detail == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchPage(initialImageId: detail.id),
      ),
    );
  }

  /// 打开这张图**所在目录**的图片网格（`GET /api/search/folder`）。
  ///
  /// 只取父目录，不带文件名：接口要的是目录，且传根目录会被后端 400 拒掉，
  /// 所以解析不出父目录时直接给一条提示，不跳转。
  Future<void> _openFolderOf(String filePath) async {
    if (filePath.isEmpty) {
      _toast('这张图没有路径信息', severity: CapsuleSeverity.warning);
      return;
    }
    final dir = parentDirectoryOf(filePath);
    if (dir == null) {
      _toast('这已经是最顶层目录，没有可展开的同级图片', severity: CapsuleSeverity.warning);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FolderImagesPage(path: dir),
      ),
    );
  }

  /// 把这张图设为**桌面壁纸**。
  ///
  /// 取原图而不是缩略图：壁纸要铺满整块屏，最大档缩略图（1600）在 2K 屏上
  /// 一眼就糊。字节由 [_originalBytesForWallpaper] 取——先翻磁盘缓存，
  /// 解码和缩放交给原生侧。
  Future<void> _setWallpaper() async {
    final detail = _detail;
    if (detail == null || _settingWallpaper) return;
    setState(() {
      _settingWallpaper = true;
      _wallpaperPercent = null;
    });
    try {
      final bytes = await _originalBytesForWallpaper(
        detail,
        onPercent: (percent) {
          if (!mounted || percent == _wallpaperPercent) return;
          setState(() => _wallpaperPercent = percent);
        },
      );
      await Wallpaper.set(bytes);
      if (!mounted) return;
      _toast('已设为桌面壁纸');
    } on WallpaperException catch (e) {
      if (!mounted) return;
      _toast(e.message, error: true);
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast('设置失败：${e.message}', error: true);
    } on Object catch (e) {
      if (!mounted) return;
      _toast('设置失败：$e', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _settingWallpaper = false;
          _wallpaperPercent = null;
        });
      }
    }
  }

  /// 取这张图的**原图字节**：先翻磁盘缓存，未命中才下载。
  ///
  /// 详情页主图走的就是 `fileOfDetail`（原图），[SignedMediaImage] 加载完会把
  /// 服务端返回的原始编码字节落进 [MediaDiskCache]。所以正常情况下这里必然
  /// 命中，点「设为壁纸」是一两百毫秒的事。
  ///
  /// 之前每次都无条件 `openMedia` 重下一遍原图：NAS 上一张十几 MB 的原图
  /// 要几十秒，按钮就一直转「设置中…」，观感等同于卡死——而这份字节其实
  /// 早就躺在盘上了。
  ///
  /// [onPercent] 只在**真的走网络**时回调 0–100，缓存命中不会触发；
  /// 复用主图在途下载时，从订阅那一刻开始报。
  Future<Uint8List> _originalBytesForWallpaper(
    ImageDetail detail, {
    void Function(int percent)? onPercent,
  }) async {
    final media = MediaUrls.fileOfDetail(detail, _client);
    final disk = MediaDiskCache.instance;
    final diskKey = MediaDiskCache.keyFor(_client.baseUrl, media.cacheKey);

    if (disk != null) {
      final cached = await disk.read(diskKey);
      if (cached != null && cached.isNotEmpty) {
        diag('wallpaper.cache', 'hit ${media.cacheKey} ${cached.length}B');
        return cached;
      }
    }
    diag(
      'wallpaper.cache',
      'miss ${media.cacheKey}，改为下载（disk=${disk == null ? 'null' : 'on'}）',
    );

    // 兜底下载：详情页主图还没读完（用户手快）或缓存被清过。
    //
    // 走 MediaDownloads：主图多半正在下**同一份**字节（同为 `file:<id>`），
    // 这里直接复用它在途的请求，不再各发一个把带宽对半分——实测能把首次
    // 等待从 66 秒砍到 30 秒左右。
    final bytes =
        await MediaDownloads.fetch(
          diskKey,
          (report) async {
            final resp = await _client
                .openMedia(media.uri, headers: media.headers)
                .timeout(
                  const Duration(seconds: 30),
                  onTimeout: () =>
                      throw ApiException('media_timeout', '原图下载超时'),
                );
            if (resp.statusCode != 200) {
              // 错误响应体没用，读完丢掉，别当图片交给解码器。
              await resp.drain<void>();
              throw ApiException(
                'media_${resp.statusCode}',
                '原图下载失败（HTTP ${resp.statusCode}）',
              );
            }
            // 边收边数：`consolidateHttpClientResponseBytes` 拿不到「卡住」的信号，
            // 而 NAS 偶发「响应头已回、body 不再流动」，那时按钮会永远停在
            // 「设置中…」。这里按**事件间隔**判空闲，20 秒没有新数据就认输。
            final total = resp.contentLength;
            final chunks = BytesBuilder(copy: false);
            var received = 0;
            try {
              await for (final chunk in resp.timeout(
                const Duration(seconds: 20),
              )) {
                chunks.add(chunk);
                received += chunk.length;
                report(received, total > 0 ? total : null);
              }
            } on TimeoutException {
              throw ApiException('media_stalled', '原图传输中断（20 秒没有收到数据）');
            }
            final bytes = chunks.takeBytes();
            if (bytes.isEmpty) {
              throw ApiException('media_empty', '原图内容为空');
            }
            return bytes;
          },
          onProgress: (received, total) {
            if (total == null || total <= 0) return;
            onPercent?.call(received * 100 ~/ total);
          },
        ).timeout(
          // 复用的可能是别人发起的下载：它的空闲上限不归这里管，
          // 所以整体再兜一层，最坏情况也不会让按钮永远转下去。
          const Duration(minutes: 2),
          onTimeout: () => throw ApiException('media_timeout', '原图下载超时'),
        );
    // 顺手落盘：下次设壁纸 / 重开详情页都不必再下这一份。
    if (disk != null) {
      unawaited(disk.put(diskKey, bytes, original: true));
    }
    diag('wallpaper.cache', 'downloaded ${media.cacheKey} ${bytes.length}B');
    return bytes;
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return Scaffold(
      backgroundColor: AppColors.viewer,
      appBar: AppBar(
        backgroundColor: AppColors.viewer,
        foregroundColor: Colors.white,
        title: Text(
          '#${widget.imageId}${_detail == null ? '' : ' · ${_detail!.ext.toUpperCase()}'}',
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
        // 图搜图 / 放大查看的入口都收进下方信息面板：右上角重复入口太多。
      ),
      body: _buildBody(context, wide),
    );
  }

  Widget _buildBody(BuildContext context, bool wide) {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white54),
      );
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.imageOff, color: Colors.white38, size: 48),
            const SizedBox(height: 12),
            Text(
              error.message,
              style: const TextStyle(color: Colors.white70),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _load,
              icon: const Icon(LucideIcons.refreshCw),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }

    final detail = _detail!;
    // 点图即放大：详情页的图是 contain 铺满的，想看清细节直接点一下最顺手。
    final viewer = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _openZoom,
      child: _OriginalViewer(
        detail: detail,
        client: _client,
        // 垫底图必须和浏览页取**同一档位**：用户把轮播清晰度设成 800 / 200 时，
        // 用 displayThumbSize 算出来的 1600 是另一个 URL，缓存根本不会命中。
        thumbLevel: ref.watch(
          appSettingsProvider.select((s) => s.browseThumbLevel),
        ),
      ),
    );
    final info = _InfoPanel(
      detail: detail,
      api: _api,
      busy: _busy,
      onFeedback: _setFeedback,
      onImageSearch: _openImageSearch,
      onZoom: _openZoom,
      // 非 Android 没有壁纸通道，直接不出现这个入口（而不是点了才报错）。
      onSetWallpaper: Wallpaper.isSupported ? _setWallpaper : null,
      settingWallpaper: _settingWallpaper,
      wallpaperPercent: _wallpaperPercent,
      onCopyPath: () {
        _toast(detail.filePath, severity: CapsuleSeverity.info);
      },
      onOpenFolder: () => _openFolderOf(detail.filePath),
    );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: viewer),
          SizedBox(width: 400, child: info),
        ],
      );
    }
    return Column(
      children: [
        Expanded(child: viewer),
        Flexible(child: info),
      ],
    );
  }
}

/// 原图预览：**按原始像素解码**（动图按完整动画播放）。
///
/// 缩略图只有首帧、放大也看不清，所以详情页不再做「先缩略图、手点看原图」，
/// 进来就是原图；浏览页仍然走缩略图档位，避免自动轮播时拉大图。
///
/// 但原图动辄 5–20MB，下载 + 解码期间直接铺会黑屏等。这里先用**和浏览页
/// 同一档位、同一个 provider 构造函数**的缩略图垫底：那张图浏览页刚画过、
/// 还在全局 ImageCache 里（缓存键是 `thumb:<size>:<id>`，与签名 URL 无关，
/// 所以直接命中，不再发请求），因此从浏览页进详情是秒出的；原图首帧到了
/// 再把垫底整层摘掉。
class _OriginalViewer extends StatefulWidget {
  const _OriginalViewer({
    required this.detail,
    required this.client,
    required this.thumbLevel,
  });

  final ImageDetail detail;
  final ApiClient client;

  /// 浏览页当前的轮播清晰度档位：垫底图要和它取同一档，才能命中同一份缓存。
  final BrowseThumbLevel thumbLevel;

  @override
  State<_OriginalViewer> createState() => _OriginalViewerState();
}

class _OriginalViewerState extends State<_OriginalViewer> {
  bool _originalReady = false;

  /// 原图（**按原始像素解码**）的 provider。留着是为了在离开页面时把它
  /// 从 imageCache 里踢掉——24MP 原图的解码结果约 96MB，留在缓存里会把
  /// 接下来要用的缩略图全挤出去，表现就是「看完详情回浏览页，翻页开始卡」。
  ImageProvider? _originalProvider;

  @override
  void dispose() {
    final provider = _originalProvider;
    if (provider != null) {
      PaintingBinding.instance.imageCache.evict(provider);
    }
    super.dispose();
  }

  /// 原图首帧已经画出来，垫底可以摘了（frameBuilder 在 build 期间回调，
  /// 推到帧后再 setState，避免 build 中改状态）。
  void _markOriginalReady() {
    if (_originalReady) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _originalReady) return;
      setState(() => _originalReady = true);
    });
  }

  /// 签名失效时重拉详情换新 URL（v1.72，同一稳定缓存键内重试）。
  Future<MediaRef?> _refreshRef(bool original) async {
    // 解码档位只看 MediaQuery，与网络响应无关——在 await 之前算好，
    // 免得异步隙之后再用 context（lint: use_build_context_synchronously）。
    final thumbSize = browseThumbSize(context, widget.thumbLevel);
    try {
      final detail = await GalleryApi(widget.client).detail(widget.detail.id);
      return original
          ? MediaUrls.fileOfDetail(detail, widget.client)
          : MediaUrls.thumbOfDetail(detail, widget.client, size: thumbSize);
    } on Object {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final client = widget.client;
    final detail = widget.detail;

    // v1.72：媒体走签名 URL（5 分钟绑设备）。签名失效时重拉详情换新 URL，
    // 在同一个稳定缓存键内重试——缓存不失效、用户无感。
    final thumbRef = MediaUrls.thumbOfDetail(
      detail,
      client,
      size: browseThumbSize(context, widget.thumbLevel),
    );
    final originalRef = MediaUrls.fileOfDetail(detail, client);
    // 详情页按**原始像素**解码，不夹尺寸。
    //
    // `/file` 回的就是原图字节，但夹尺寸（`ResizeImage(width: 2560)`）会在
    // 解码阶段把长宽各降一次采样——看起来「能看」，实际放大或看发丝、文字、
    // 砖缝就明显发糊，且宽 >2560 的图细节直接丢。这里是「看原图」的唯一
    // 位置，所以解码上限必须放开。
    //
    // 内存代价：6000×4000 的 24MP 原图 = 96MB（RGBA）。靠三层兜住：
    // 1) 离开页面时 evict（见 dispose），不长期占着 imageCache；
    // 2) 单张超过 imageCache 上限（默认 64MB）的图每次都会重新解码，
    //    但不会把缩略图长期挤出去；
    // 3) 详情页一次只显示一张，不存在多张大图叠加。
    final ImageProvider original = _originalProvider ??= SignedMediaImage(
      client: client,
      ref: originalRef,
      onExpired: () => _refreshRef(true),
    );

    return ColoredBox(
      color: AppColors.viewer,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 这里**不用** 3.50 的 FadeInImage(fadeInOver) 替掉手写双层：
          // 它的目标层要等 frameBuilder 收到非 null frame 才变为不透明，
          // 原图加载失败时 frame 恒为 null，目标层（连同 imageErrorBuilder
          // 的破图图标）永远透明，用户只会看到垫底缩略图、误以为加载成功。
          // 保留 frameBuilder + 显式 errorBuilder 的手动口径。
          //
          // 垫底：与浏览页同一档位、同一个 provider 构造函数，
          // 命中内存缓存时无需任何网络请求。
          if (!_originalReady)
            Center(
              child: Image(
                image: browseThumbImage(
                  ref: thumbRef,
                  client: client,
                  context: context,
                  onExpired: () => _refreshRef(false),
                ),
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
                errorBuilder: (context, error, stack) =>
                    const SizedBox.shrink(),
              ),
            ),
          Center(
            child: Image(
              image: original,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              // 原图通常远大于屏幕（6000 宽压到 1200）：默认 low 是单次
              // 双线性采样，缩这么狠会有摩尔纹和锯齿。medium 带 mipmap，
              // 缩略时反而更干净；放大看时才由 GPU 做双线性，不吃额外内存。
              filterQuality: FilterQuality.medium,
              frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                if (frame != null) _markOriginalReady();
                return child;
              },
              errorBuilder: (context, error, stack) => const Center(
                child: Icon(
                  LucideIcons.imageOff,
                  color: Colors.white38,
                  size: 44,
                ),
              ),
            ),
          ),
          if (detail.isAnimated)
            const Positioned(
              left: 16,
              top: 16,
              child: _Badge(icon: LucideIcons.fileImage, label: '动图（完整播放）'),
            ),
          if (detail.isMissing)
            Positioned(
              right: 16,
              top: 16,
              child: _Badge(
                icon: LucideIcons.link2Off,
                label: '文件已缺失',
                danger: true,
              ),
            ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.label, this.danger = false});

  final IconData icon;
  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? const Color(0xFFFCA5A5) : Colors.white;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: color, fontSize: 12)),
        ],
      ),
    );
  }
}

class _InfoPanel extends ConsumerWidget {
  const _InfoPanel({
    required this.detail,
    required this.api,
    required this.busy,
    required this.onFeedback,
    required this.onImageSearch,
    required this.onZoom,
    required this.onCopyPath,
    required this.onOpenFolder,
    this.onSetWallpaper,
    this.settingWallpaper = false,
    this.wallpaperPercent,
  });

  final ImageDetail detail;
  final GalleryApi api;
  final bool busy;
  final ValueChanged<FeedbackType?> onFeedback;
  final VoidCallback onImageSearch;
  final VoidCallback onZoom;
  final VoidCallback onCopyPath;

  /// 点「路径」这一行：打开该图所在目录的网格。
  final VoidCallback onOpenFolder;

  /// 设为桌面壁纸；为 null 表示当前平台没有这个能力，按钮整颗不出现。
  final VoidCallback? onSetWallpaper;

  /// 壁纸正在下载 / 写入。
  final bool settingWallpaper;

  /// 原图下载进度（0–100）；null 表示还没开始下载或走的是磁盘缓存。
  final int? wallpaperPercent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 按钮状态取自共享反馈，别处（浏览页、图集、标签页）改了这里同步。
    final feedback = ref.watch(
      feedbackProvider.select((marks) => marks[detail.id]),
    );
    final like = feedback == FeedbackType.like;
    final dislike = feedback == FeedbackType.dislike;

    return Container(
      color: AppColors.surface,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  detail.filePath.isEmpty
                      ? '#${detail.id}'
                      : detail.filePath.split('/').last,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                onPressed: onCopyPath,
                icon: const Icon(
                  LucideIcons.link,
                  size: 18,
                  color: AppColors.textTertiary,
                ),
                tooltip: '显示完整路径',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _FeedbackButton(
                  icon: LucideIcons.thumbsUp,
                  label: like ? '已喜欢（取消）' : '喜欢',
                  active: like,
                  color: AppColors.like,
                  onPressed: busy
                      ? null
                      : () => onFeedback(like ? null : FeedbackType.like),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _FeedbackButton(
                  icon: dislike
                      ? LucideIcons.thumbsDown
                      : LucideIcons.thumbsDown,
                  label: dislike ? '不喜欢（取消）' : '不喜欢',
                  active: dislike,
                  color: AppColors.dislike,
                  onPressed: busy
                      ? null
                      : () => onFeedback(dislike ? null : FeedbackType.dislike),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // 三个动作入口：以这张图继续搜、点开可缩放的大图窗口、设为桌面壁纸。
          Row(
            children: [
              Expanded(
                child: _ActionButton(
                  icon: LucideIcons.scan,
                  label: '以图搜图',
                  onPressed: onImageSearch,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ActionButton(
                  icon: LucideIcons.zoomIn,
                  label: '放大查看',
                  onPressed: onZoom,
                ),
              ),
              if (onSetWallpaper != null) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: _ActionButton(
                    icon: LucideIcons.wallpaper,
                    label: '设为壁纸',
                    busy: settingWallpaper,
                    busyLabel: wallpaperPercent == null
                        ? '设置中…'
                        : '设置中… $wallpaperPercent%',
                    onPressed: onSetWallpaper,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 18),
          ImageTagsPanel(api: api, imageId: detail.id),
          const SizedBox(height: 20),
          const _SectionTitle('基本信息'),
          _Kv('尺寸', '${detail.dimensionLabel} · ${detail.orientation}'),
          _Kv('宽高比', detail.aspectRatio.toStringAsFixed(2)),
          _Kv('文件大小', detail.fileSizeLabel),
          _Kv('格式', detail.ext.toUpperCase()),
          _Kv(
            '路径',
            detail.filePath.isEmpty ? '-' : detail.filePath,
            // 只在有路径时开点击：空路径点进去也取不到目录。
            onTap: detail.filePath.isEmpty ? null : onOpenFolder,
            actionIcon: LucideIcons.folderOpen,
          ),
          _Kv(
            '拍摄时间',
            detail.takenAt == null ? '未知' : _formatTime(detail.takenAt!),
          ),
          _Kv('GPS', detail.gpsLabel),
          const SizedBox(height: 18),
          const _SectionTitle('色彩'),
          Row(
            children: [
              Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  color:
                      parseHexColor(detail.dominantHex) ??
                      const Color(0xFF888888),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${detail.dominantHex} · ${detail.colorTemperature}'
                '${detail.colorCategory.isEmpty ? '' : ' · ${detail.colorCategory}'}',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          if (detail.palette.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final color in detail.palette) _PaletteChip(color: color),
              ],
            ),
          ],
          const SizedBox(height: 18),
          const _SectionTitle('处理状态'),
          _Kv(
            '管线',
            '元数据 ${_statusText(detail.metadataStatus)} · '
                '色彩 ${_statusText(detail.colorStatus)} · '
                '向量 ${_statusText(detail.embeddingStatus)} · '
                '标签 ${_statusText(detail.tagStatus)}',
          ),
          if (detail.lastError != null && detail.lastError!.isNotEmpty)
            _Kv('最近错误', detail.lastError!),
        ],
      ),
    );
  }

  static String _formatTime(DateTime time) =>
      '${time.year}-${_two(time.month)}-${_two(time.day)} '
      '${_two(time.hour)}:${_two(time.minute)}';

  static String _two(int value) => value.toString().padLeft(2, '0');

  static String _statusText(int status) => switch (status) {
    0 => '未处理',
    1 => '已生成',
    2 => '失败',
    3 => '已读取',
    _ => '未知',
  };
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [AppColors.accent, AppColors.accent],
              ),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _Kv extends StatelessWidget {
  const _Kv(this.label, this.value, {this.onTap, this.actionIcon});

  final String label;
  final String value;

  /// 给了就整行可点（用于「路径」跳所在目录）。
  final VoidCallback? onTap;

  /// 行尾的引导图标，只在 [onTap] 不为空时有意义。
  final IconData? actionIcon;

  @override
  Widget build(BuildContext context) {
    final clickable = onTap != null;
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 74,
          child: Text(
            label,
            style: const TextStyle(color: AppColors.textTertiary, fontSize: 12),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              // 可点行用强调色，跟上面那些只读字段区分开。
              color: clickable ? AppColors.accent : AppColors.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
        ),
        if (clickable && actionIcon != null) ...[
          const SizedBox(width: 6),
          Icon(actionIcon, size: 14, color: AppColors.accent),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: clickable
          ? InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: row,
              ),
            )
          : row,
    );
  }
}

class _FeedbackButton extends StatelessWidget {
  const _FeedbackButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.color,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final bool active;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? color.withValues(alpha: 0.16) : AppColors.surfaceHigh,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 18,
                color: active ? color : AppColors.textSecondary,
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  color: active ? color : AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 动作按钮（非开关状态）：以图搜图 / 放大查看 / 设为壁纸，和反馈按钮同一套尺寸。
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.busyLabel = '设置中…',
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  /// 正在执行（当前只有壁纸下载用）：图标换成转圈并禁用点击。
  final bool busy;

  /// busy 时的文案。壁纸会带上百分比：十几 MB 的原图在 NAS 上要几十秒，
  /// 只有转圈没有数字，用户会以为卡死了。
  final String busyLabel;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surfaceHigh,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: busy ? null : onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.accent,
                  ),
                )
              else
                Icon(icon, size: 18, color: AppColors.accent),
              const SizedBox(width: 8),
              Text(
                busy ? busyLabel : label,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PaletteChip extends StatelessWidget {
  const _PaletteChip({required this.color});

  final PaletteColor color;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        // 复制不带 # 的 hex（如 `F2A08C`），直接能贴进取色器 / CSS。
        final hex = color.hex.replaceFirst('#', '').toUpperCase();
        Clipboard.setData(ClipboardData(text: hex));
        showCapsuleToast(context, '已复制 $hex');
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.color.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.color.withValues(alpha: 0.7)),
        ),
        child: Text(
          '${color.hex} ${color.percent}%',
          style: const TextStyle(color: AppColors.textPrimary, fontSize: 11),
        ),
      ),
    );
  }
}
