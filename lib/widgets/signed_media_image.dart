import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../core/_diag.dart';
import '../core/api_client.dart';
import '../core/media_disk_cache.dart';
import '../core/media_downloads.dart';
import '../core/media_failure_cache.dart';
import '../core/media_url.dart';

/// 带**稳定缓存键**的媒体 [ImageProvider]（v1.72 签名 URL 专用）。
///
/// 解决的核心问题：签名 URL 里带 `exp`/`sig`，每 3.5 分钟轮换一次
/// （见 `mediaEpochProvider`）。若直接用完整 URL 做 `NetworkImage` 的
/// 缓存键，URL 一变整库缓存全部失效——几百张缩略图重新下载解码，
/// 滚动时反复「淘汰-重下」，白白吃带宽与 CPU。
///
/// 做法：缓存键取 [MediaRef.cacheKey]（`thumb:200:123` 这种与签名无关的
/// 稳定身份），URL 只在**加载那一刻**参与取数。于是：
/// - URL 轮换 → 缓存键不变 → 已下载解码的图继续命中，不重新下载；
/// - 缓存未命中时加载 → 用的是当前 brief 的最新 URL，不会拿到过期签名；
/// - 极端竞态（URL 在构建后、加载前过期）→ 401 时经 [onExpired] 换新 URL
///   **在同一缓存键内重试**，不把过期冒泡到 errorBuilder。
///
/// 取数走 [ApiClient.openMedia]：与 JSON 接口共用同一个带 SPKI pinning 的
/// HttpClient——媒体地址也是 `https://<配对实例>:8443`，自签证书必须放行。
///
/// 两级缓存（键都是 [MediaRef.cacheKey]，与签名无关）：
/// 1. **磁盘**（[MediaDiskCache]，跨重启）：命中直接解码，不发请求；
/// 2. **内存**（Flutter `ImageCache`，本进程）：由框架按 provider 相等性管理。
/// 磁盘键额外拼上 `client.baseUrl`——同一 id 在不同实例上是不同的图。
class SignedMediaImage extends ImageProvider<SignedMediaImage> {
  const SignedMediaImage({
    required this.client,
    required this.ref,
    this.onExpired,
  });

  final ApiClient client;

  /// 当前媒体请求（含稳定缓存键）。URL 会随刷新轮换，缓存键不会。
  final MediaRef ref;

  /// 401（`signature_expired` / `invalid_signature` / `device_revoked`）时
  /// 取新 [MediaRef] 的重试回调；返回 null = 刷新失败，把错误抛给上层。
  final Future<MediaRef?> Function()? onExpired;

  @override
  Future<SignedMediaImage> obtainKey(ImageConfiguration configuration) async {
    // 键就是 provider 自身，而 == 只比 cacheKey（见下）：
    // 同一张图的两次构建（URL 不同）在 ImageCache 里是同一个键。
    return this;
  }

  @override
  bool operator ==(Object other) =>
      other is SignedMediaImage && other.ref.cacheKey == ref.cacheKey;

  @override
  int get hashCode => ref.cacheKey.hashCode;

  @override
  ImageStreamCompleter loadImage(
    SignedMediaImage key,
    ImageDecoderCallback decode,
  ) {
    // 所有权移交给 _loadAsync：由它负责在结束时关闭流。
    final chunkEvents = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, chunkEvents, decode: decode),
      scale: 1.0,
      chunkEvents: chunkEvents.stream,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ApiClient>('client', client),
        DiagnosticsProperty<Uri>('url', key.ref.uri),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    SignedMediaImage key,
    StreamController<ImageChunkEvent> chunkEvents, {
    required ImageDecoderCallback decode,
  }) async {
    // 磁盘缓存 / 失败冷却共用的键：与 baseUrl 绑定，换实例不会串。
    final disk = MediaDiskCache.instance;
    final diskKey = MediaDiskCache.keyFor(client.baseUrl, key.ref.cacheKey);
    final isOriginal = key.ref.cacheKey.startsWith('file:');
    try {
      // 磁盘缓存在网络之前：键带上服务地址，换实例不会拿到上一台的画面；
      // 与签名 URL 的 exp/sig 无关，所以 URL 轮换照样命中。
      if (disk != null) {
        final cached = await disk.read(diskKey);
        if (cached != null) {
          // 磁盘里有 = 文件回来了，之前记的失败作废。
          MediaFailureCache.clear(diskKey);
          return await decode(await ui.ImmutableBuffer.fromUint8List(cached));
        }
      }

      // 失败冷却：冷却期内直接失败，**不发请求**。
      //
      // 没有这一步的话，失败的图（404 文件已删 / 401 签名过期）会在每次
      // 重建时重发一次请求——列表页滚回去就变成「后台一堆请求」。
      if (MediaFailureCache.isCoolingDown(diskKey)) {
        throw const _SuppressedFailure();
      }

      // 网络段交给 MediaDownloads：详情页「设为壁纸」取的是同一份
      // `file:<id>`，如果那边同时在下载，这里直接 await 同一个 Future，
      // 不再各发一个请求把带宽对半分。
      final bytes = await MediaDownloads.fetch(
        diskKey,
        (report) async {
          var current = key.ref;
          var response = await client.openMedia(
            current.uri,
            headers: current.headers,
          );
          if (response.statusCode == HttpStatus.unauthorized &&
              key.onExpired != null) {
            // 签名过期：换 URL 重试一次。失败（拿不到新 URL）才把 401 抛出去，
            // 由 errorBuilder 走页面级刷新。
            //
            // 临时诊断：401 时读掉响应体拿服务端的 error code
            // （signature_expired / invalid_signature / device_revoked 三者
            // 处置完全不同，不看到 code 只能猜）。读完再抛，单订阅流不影响后续。
            final detail = await response.transform(utf8.decoder).join();
            final q = current.uri.queryParameters;
            diag(
              'media.unauthorized',
              'path=${current.uri.path} keys=${q.keys.toList()} '
                  'exp=${q['exp']} now=${DateTime.now().millisecondsSinceEpoch ~/ 1000} '
                  'did=${q['did']} hasSig=${q['sig'] != null} '
                  'body=${detail.length > 300 ? detail.substring(0, 300) : detail}',
            );
            final fresh = await key.onExpired!();
            if (fresh != null) {
              current = fresh;
              response = await client.openMedia(
                current.uri,
                headers: current.headers,
              );
            } else {
              // 拿不到新 URL：这个响应已经 drain 过（单订阅流不能听两次），
              // 直接抛 401，别再走下面那段通用 drain。
              throw NetworkImageLoadException(
                statusCode: response.statusCode,
                uri: current.uri,
              );
            }
          }
          if (response.statusCode != HttpStatus.ok) {
            // 与 NetworkImage 一致：先 drain 再抛，连接才能被复用。
            await response.drain();
            throw NetworkImageLoadException(
              statusCode: response.statusCode,
              uri: current.uri,
            );
          }
          final bytes = await consolidateHttpClientResponseBytes(
            response,
            onBytesReceived: report,
          );
          if (bytes.isEmpty) {
            throw Exception('媒体响应为空: ${current.uri}');
          }
          return bytes;
        },
        // 进度只喂给**自己的** chunkEvents，不动别人的 stream：多个订阅
        // 者（主图、壁纸）各自独立消费同一份进度。
        onProgress: (cumulative, total) {
          // 下载可能比这次 load 活得久（复用的是别人的请求），
          // 流关了就别再往里塞，否则会抛 StateError。
          if (chunkEvents.isClosed) return;
          chunkEvents.add(
            ImageChunkEvent(
              cumulativeBytesLoaded: cumulative,
              expectedTotalBytes: total,
            ),
          );
        },
      );
      // 落盘不阻塞出图：存的是服务端原始编码字节，下次冷启动直接命中。
      if (disk != null) {
        unawaited(disk.put(diskKey, bytes, original: isOriginal));
      }
      MediaFailureCache.clear(diskKey);
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (error) {
      // 失败要**记住**：否则下一次重建就会重发同一个请求。
      // 被冷却表拦下的失败不再续期（否则冷却会被无限延长，等于永久拉黑）。
      if (error is! _SuppressedFailure) {
        MediaFailureCache.record(diskKey, _statusOf(error));
      }
      // 失败的键必须移出缓存，否则同一缓存键永远拿到这个失败的 completer，
      // 重试也加载不回来（NetworkImage 的同款处理）。
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      rethrow;
    } finally {
      // ignore: unawaited_futures
      chunkEvents.close().catchError((Object error, StackTrace stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'painting library',
            context: ErrorSummary(
              'while closing chunkEvents stream in SignedMediaImage.load',
            ),
          ),
        );
      });
    }
  }

  @override
  String toString() =>
      '${objectRuntimeType(this, 'SignedMediaImage')}("${ref.uri}", key: ${ref.cacheKey})';
}

/// 「被失败冷却拦下」的内部异常：不发请求直接失败。
///
/// 与真正的加载失败区分开，是为了不让它在 catch 里**续期冷却**——
/// 否则每次重建都把冷却窗口往后推，等于把这张图永久拉黑。
class _SuppressedFailure implements Exception {
  const _SuppressedFailure();

  @override
  String toString() => 'MediaFailureCache: 冷却期内，跳过本次加载';
}

/// 从异常里取 HTTP 状态码；没有就是网络层错误（null）。
int? _statusOf(Object error) {
  try {
    final code = (error as dynamic).statusCode;
    return code is int ? code : null;
  } on Object {
    return null;
  }
}
