import 'package:flutter/painting.dart';

/// 浏览缓存的统一口径（**内存层**）。
///
/// 全应用有两层缓存，互相独立（见 `core/media_disk_cache.dart`）：
/// - **本文件 / ImageCache**：解码后的位图，管「同一进程内翻回去要不要重新
///   解码」；退出应用即清空，上限几十 MB，就是「浏览缓存管理」里的内存段。
/// - **MediaDiskCache**：服务端返回的原始字节，管「重启 / 隔天回来要不要重新
///   下载」；上限 GB 级，按 mtime 做 LRU。
///
/// 图的取数链路只有一条：`SignedMediaImage` → 先查磁盘 → 再走网络 → 落盘。
/// 离线图集下载是另一套（设置里的「离线缓存」按图集算容量），两者互不相干。
const int kImageCacheDefaultMb = 64;

/// 上限档位（MB）。单张 1600 档约 7MB，32MB 连 5 张都放不下，所以下限取 32。
const List<int> kImageCacheLimitOptionsMb = [32, 64, 128, 192, 256];

/// 项数上限：只约束小图（几十 KB 的碎图不该占满索引位），大图由字节上限管。
const int kImageCacheMaxEntries = 120;

int imageCacheLimitBytes(int mb) => mb * 1024 * 1024;

/// 应用字节上限。启动时和设置页改动时都走这里，避免两处口径不一致。
void applyImageCacheLimit(int mb) {
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSizeBytes = imageCacheLimitBytes(
    mb <= 0 ? kImageCacheDefaultMb : mb,
  );
  cache.maximumSize = kImageCacheMaxEntries;
}

/// 一份缓存快照。
class ImageCacheStats {
  const ImageCacheStats({
    required this.entries,
    required this.bytes,
    required this.liveImages,
    required this.pendingImages,
    required this.maxBytes,
    required this.maxEntries,
  });

  /// 缓存中的图（可被淘汰的那些）。
  final int entries;

  /// 可淘汰部分占用的字节数。
  final int bytes;

  /// 仍被界面挂着的图：不计入 [bytes]，但确实占着内存。
  final int liveImages;

  /// 解码中的图。
  final int pendingImages;

  final int maxBytes;
  final int maxEntries;

  double get usageRatio => maxBytes <= 0 ? 0 : bytes / maxBytes;
}

ImageCacheStats readImageCacheStats() {
  final cache = PaintingBinding.instance.imageCache;
  return ImageCacheStats(
    entries: cache.currentSize,
    bytes: cache.currentSizeBytes,
    liveImages: cache.liveImageCount,
    pendingImages: cache.pendingImageCount,
    maxBytes: cache.maximumSizeBytes,
    maxEntries: cache.maximumSize,
  );
}

/// 清空浏览缓存，返回清空前的快照。
///
/// `clear()` 只丢可淘汰的部分；`clearLiveImages()` 会把**正在显示的图**
/// 一起放掉——界面上的 `Image` 会立刻重新解码，在浏览页中点这个按钮
/// 会看到一次闪烁，所以默认不动 live 图，由页面文案说明。
ImageCacheStats clearImageCache({bool includeLive = false}) {
  final before = readImageCacheStats();
  final cache = PaintingBinding.instance.imageCache;
  cache.clear();
  if (includeLive) cache.clearLiveImages();
  return before;
}

/// 人类可读的容量：B / KB / MB / GB（保留一位小数）。
///
/// 磁盘层上限已到 GB 级，占用也会跟着上百 MB／几 GB，所以超过 1GB 就换单位，
/// 否则会显示「2048.0 MB」这种读起来要换算的数字。
String formatCacheBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
