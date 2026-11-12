import 'dart:async';
import 'dart:typed_data';

/// 下载进度回调：已收字节数 + 总字节数（服务端没给 Content-Length 时为 null）。
typedef MediaProgressSink = void Function(int received, int? total);

/// **同一条媒体字节**的并发下载去重。
///
/// 详情页主图（`SignedMediaImage`）和「设为壁纸」取的是同一份 `file:<id>`：
/// 主图进页面就开始下，用户几秒后点壁纸。若各自发请求，同一份十几 MB 的
/// 字节会被下两遍，而且各分一半带宽——实测把原本 30 秒的下载拖到 66 秒，
/// 用户看到的就是「设置中…」一直转。
///
/// 做法：按**磁盘缓存键**（`<baseUrl>|<cacheKey>`，见 `MediaDiskCache.keyFor`）
/// 登记在途下载。先到的执行 [fetch] 的 task，后到的直接 await 同一个 Future，
/// 并作为订阅者接收进度。
///
/// 关键取舍：
/// - **只合并进行中的请求**，不缓存结果。字节落盘由调用方负责（主图会
///   `MediaDiskCache.put`），所以完成后再点，走的是磁盘缓存；
/// - **失败不记住**：Future 一结束就销号，下一次点击照常重新请求，不会把
///   一张图永久卡在错误状态；
/// - core 层保持纯 Dart（不依赖 Flutter），便于单测。
class MediaDownloads {
  MediaDownloads._();

  /// 在途下载登记表。键是磁盘缓存键，值是所有订阅者共用的那个 Future。
  static final Map<String, _Entry> _inflight = {};

  /// 发起或复用在途下载。
  ///
  /// [task] 只在**没有同键在途下载**时执行一次；它的参数 [MediaProgressSink]
  /// 会向所有订阅者广播进度。返回值是完整的媒体字节。
  ///
  /// [onProgress] 是本次调用的进度订阅：新建下载时从一开始就能收到；
  /// 复用别人的下载时，从订阅那一刻起收到后续进度（之前的部分补不了）。
  static Future<Uint8List> fetch(
    String key,
    Future<Uint8List> Function(MediaProgressSink report) task, {
    MediaProgressSink? onProgress,
  }) {
    final existing = _inflight[key];
    if (existing != null) {
      if (onProgress != null) existing.listeners.add(onProgress);
      return existing.future;
    }

    final entry = _Entry();
    if (onProgress != null) entry.listeners.add(onProgress);
    // 先登记再启动：task 同步执行到第一个 await 之前不会让出，这段窗口里
    // 另一个调用方进来必然能拿到 entry.future。
    _inflight[key] = entry;
    final future = task(entry.broadcast);
    entry.future = future;
    // 结束就销号（成功失败都销）：用 then 而不是 whenComplete，避免
    // 返回的那个 Future 把异常再次抛成未捕获错误。
    future.then<void>(
      (_) => _release(key, entry),
      onError: (Object _, StackTrace _) => _release(key, entry),
    );
    return future;
  }

  /// 是否已有同键下载在途（测试与诊断用）。
  static bool isInFlight(String key) => _inflight.containsKey(key);

  /// 在途下载数（测试用）。
  static int get inFlightCount => _inflight.length;

  /// 清空登记表。进程级全局状态，**测试之间必须调用**，否则上一个用例的
  /// 在途下载会串到下一个用例。
  static void reset() => _inflight.clear();

  static void _release(String key, _Entry entry) {
    if (identical(_inflight[key], entry)) _inflight.remove(key);
    entry.listeners.clear();
  }
}

class _Entry {
  late final Future<Uint8List> future;
  final List<MediaProgressSink> listeners = [];

  /// 广播给当前所有订阅者：回调里可能有人退订，先复制一份再遍历。
  void broadcast(int received, int? total) {
    if (listeners.isEmpty) return;
    for (final listener in List<MediaProgressSink>.of(listeners)) {
      listener(received, total);
    }
  }
}
