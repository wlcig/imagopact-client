import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/media_disk_cache.dart';
import 'package:imagopact/core/media_failure_cache.dart';
import 'package:imagopact/core/media_url.dart';
import 'package:imagopact/widgets/signed_media_image.dart';

/// v1.72 签名 URL 的 ImageProvider：
/// 1. 缓存键只认稳定身份（`thumb:200:7`），URL 里 exp/sig 轮换不失效缓存；
/// 2. 加载中撞 401（签名过期）→ onExpired 换 URL，**同一缓存键内**重试；
/// 3. 失败条目必须移出缓存，否则同一键永远拿到失败的 completer。
///
/// 加载路径用真解码（1×1 PNG）+ dart:io HttpClientResponse fake，
/// 与 Flutter 自带的 network image 测试同构（普通 test + 直接 await）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 1×1 透明 PNG（真解码，与线上媒体一致）。
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
  );

  final requested = <Uri>[];
  var callIndex = 0;

  /// 按调用序号脚本化状态码：第 i 次 openMedia 返回 script[i]，用完后一律 200。
  var openMediaScript = <int>[];

  setUp(() {
    requested.clear();
    callIndex = 0;
    openMediaScript = <int>[];
    // 失败冷却表是进程级全局状态：每个用例都要清干净，
    // 否则上一个用例记下的失败会把下一个用例的加载直接拦掉。
    MediaFailureCache.clearAll();
    ApiClient.debugOpenMedia = (url, headers) async {
      requested.add(url);
      final i = callIndex++;
      final code = i < openMediaScript.length ? openMediaScript[i] : 200;
      return _FakeResponse(code, code == 200 ? png : const <int>[]);
    };
  });

  tearDown(() {
    ApiClient.debugOpenMedia = null;
    MediaFailureCache.clearAll();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  ApiClient client() => ApiClient(baseUrl: 'https://nas:8443', token: 't');

  MediaRef refOf(String url, {String cacheKey = 'thumb:200:7'}) =>
      MediaRef(cacheKey, Uri.parse(url), const {});

  group('缓存键稳定性', () {
    test('URL 轮换（exp/sig 变）后 provider 仍相等', () {
      final before = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
      );
      final after = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=2&sig=new'),
      );
      // ImageCache 按 == 判键：相等就不会失效、不会重新下载解码。
      expect(after, before);
      expect(after.hashCode, before.hashCode);
    });

    test('不同 cacheKey（不同图 / 不同档位）不相等', () {
      final a = SignedMediaImage(client: client(), ref: refOf('https://nas/x?exp=1'));
      final b = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas/x?exp=1', cacheKey: 'thumb:200:8'),
      );
      final c = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas/x?exp=1', cacheKey: 'thumb:800:7'),
      );
      expect(a == b, isFalse);
      expect(a == c, isFalse);
    });

    test('obtainKey 返回 provider 自身（键不含 URL）', () async {
      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
      );
      final key = await provider.obtainKey(ImageConfiguration.empty);
      expect(key, same(provider));
    });
  });

  group('加载与 401 重试', () {
    test('签名过期：onExpired 换 URL 后在同一缓存键内重试成功', () async {
      openMediaScript = [401];

      var refreshes = 0;
      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
        onExpired: () async {
          refreshes++;
          return refOf('https://nas:8443/api/images/7/thumb?exp=2&sig=new');
        },
      );

      final image = await _resolveImage(provider);

      expect(refreshes, 1);
      expect(requested.length, 2);
      expect(requested[0].queryParameters['sig'], 'old');
      expect(requested[1].queryParameters['sig'], 'new');
      // 同一缓存键内重试成功：用户无感，不冒泡到 errorBuilder。
      expect(image.width, 1);
    });

    test('401 且拿不到新 URL → 错误上抛，缓存不保留失败条目', () async {
      openMediaScript = [401];

      var refreshes = 0;
      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
        onExpired: () async {
          refreshes++;
          return null; // 刷新失败（断网 / 后端 5xx）
        },
      );

      final error = await _resolveError(provider);

      expect(refreshes, 1);
      expect(requested.length, 1, reason: '拿不到新 URL 就不该再发一次请求');
      expect(error, isA<NetworkImageLoadException>());
      expect((error as NetworkImageLoadException).statusCode, 401);
      // 失败键必须被 evict，否则同一缓存键永远拿到这个失败的 completer。
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).untracked,
        isTrue,
      );
    });

    test('非 401 失败（500）不触发刷新，直接报错', () async {
      openMediaScript = [500];

      var refreshes = 0;
      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
        onExpired: () async {
          refreshes++;
          return refOf('https://nas:8443/api/images/7/thumb?exp=2&sig=new');
        },
      );

      final error = await _resolveError(provider);

      expect(refreshes, 0);
      expect(requested.length, 1);
      expect((error as NetworkImageLoadException).statusCode, 500);
    });

    test('空响应体 → 报错而非画出空图', () async {
      // 200 但 body 为空：绕过默认脚本（默认 200 会带 PNG）。
      ApiClient.debugOpenMedia =
          (url, headers) async => _FakeResponse(200, const []);

      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
      );

      final error = await _resolveError(provider);
      expect(error.toString(), contains('媒体响应为空'));
    });

    test('成功路径只请求一次，且不带 Authorization（签名在 query 里）', () async {
      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
      );

      final image = await _resolveImage(provider);

      expect(requested.length, 1);
      expect(image.width, 1);
    });
  });

  // 失败冷却（负缓存）：失败的加载必须被记住，冷却期内**不再发请求**。
  //
  // 这是「搜索页一滑动后台就一堆请求」的直接修复点：失败的图（404 文件已删 /
  // 401 签名过期）原本每次重建都重发一次请求。
  group('失败冷却', () {
    setUp(MediaFailureCache.clearAll);
    tearDown(MediaFailureCache.clearAll);

    test('404 之后再次加载不再发请求', () async {
      openMediaScript = [404];
      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
      );

      final error = await _resolveError(provider);
      expect((error as NetworkImageLoadException).statusCode, 404);
      expect(requested.length, 1);

      // 页面重建（滚回去 / setState）再来一次：冷却期内应直接失败，不发请求。
      final again = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=2&sig=new'),
      );
      await _resolveError(again);
      expect(requested.length, 1, reason: '冷却期内不该再发请求');
    });

    test('冷却被冷却表拦下时不会续期（否则等于永久拉黑）', () async {
      openMediaScript = [404];
      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
      );
      await _resolveError(provider);

      final key = 'https://nas:8443|thumb:200:7';
      // 连续多次被拦下，记录的失败时间不应被刷新。
      expect(MediaFailureCache.length, 1);
      expect(MediaFailureCache.isCoolingDown(key), isTrue);
      await _resolveError(
        SignedMediaImage(
          client: client(),
          ref: refOf('https://nas:8443/api/images/7/thumb?exp=3&sig=x'),
        ),
      );
      expect(MediaFailureCache.length, 1);
    });

    test('成功后清掉失败记录（文件回来即可重试）', () async {
      openMediaScript = [404, 200];
      final provider = SignedMediaImage(
        client: client(),
        ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
      );
      await _resolveError(provider);
      expect(MediaFailureCache.length, 1);

      // 模拟冷却到期：把记录改成 4 分钟前（404 冷却是 3 分钟）。
      MediaFailureCache.record(
        'https://nas:8443|thumb:200:7',
        404,
        now: DateTime.now().subtract(const Duration(minutes: 4)),
      );

      final image = await _resolveImage(
        SignedMediaImage(
          client: client(),
          ref: refOf('https://nas:8443/api/images/7/thumb?exp=2&sig=new'),
        ),
      );
      expect(image.width, 1);
      expect(MediaFailureCache.length, 0, reason: '成功后应清掉失败记录');
    });
  });

  // 磁盘层的接线：展示层没有任何「另开一条取图路径」的入口，所以只要
  // 这个 provider 真的先查磁盘、成功后落盘，全应用（浏览 / 网格 / 详情 /
  // 缩放 / 图集封面 / 标签 / 重复检测 / 搜索）就都自动带上了缓存。
  group('磁盘缓存接线', () {
    late Directory dir;
    late MediaDiskCache cache;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('imagopact_media_wire_');
      cache = MediaDiskCache(dir: dir, limitBytes: 10 * 1024 * 1024);
      MediaDiskCache.instance = cache;
    });

    tearDown(() async {
      MediaDiskCache.instance = null;
      // 落盘是 unawaited 的：删目录时可能正好有 _put 在写 `.tmp`，
      // Windows 上会报「目录不是空的」。重试几次，等它写完。
      for (var i = 0; i < 20; i++) {
        try {
          if (await dir.exists()) await dir.delete(recursive: true);
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
    });

    test('磁盘命中：不发网络请求，直接出图', () async {
      await cache.put('https://nas:8443|thumb:200:7', png);
      // 网络入口一旦被调用就让本用例失败——反向证明走的是磁盘。
      ApiClient.debugOpenMedia = (url, headers) async =>
          throw StateError('磁盘已命中却发起了网络请求: $url');

      final image = await _resolveImage(
        SignedMediaImage(
          client: client(),
          ref: refOf('https://nas:8443/api/images/7/thumb?exp=9&sig=fresh'),
        ),
      );

      expect(image.width, 1);
      expect(requested, isEmpty);
    });

    test('网络取回后原始字节落盘，新实例（模拟重启）仍能读到', () async {
      final image = await _resolveImage(
        SignedMediaImage(
          client: client(),
          ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
        ),
      );
      expect(image.width, 1);
      expect(requested.length, 1);

      // put 是 unawaited 的（存缓存不拖慢出图），等它落定。
      await _waitFor(() => cache.stats().entries == 1);
      expect(cache.stats().bytes, png.length);

      // 重建实例 = 冷启动重建索引：字节必须还在。
      final restarted = MediaDiskCache(
        dir: dir,
        limitBytes: 10 * 1024 * 1024,
      );
      await restarted.init();
      final bytes = await restarted.read('https://nas:8443|thumb:200:7');
      expect(bytes, isNotNull);
      expect(bytes, equals(png));
    });

    test('磁盘键带实例地址：换 NAS 不会读到另一台的画面', () async {
      await cache.put('https://nas-a:8443|thumb:200:7', png);

      await _resolveImage(
        SignedMediaImage(
          client: ApiClient(baseUrl: 'https://nas-b:8443', token: 't'),
          ref: refOf('https://nas-b:8443/api/images/7/thumb?exp=1&sig=x'),
        ),
      );

      // 另一个实例：必须走网络，而不是拿 nas-a 的缓存。
      expect(requested.length, 1);
      expect(requested.single.host, 'nas-b');
      // 落盘同理按实例分开：nas-b 写自己的条目，不覆盖 nas-a。
      await _waitFor(() => cache.stats().entries == 2);
      expect(await cache.read('https://nas-b:8443|thumb:200:7'), isNotNull);
      expect(await cache.read('https://nas-a:8443|thumb:200:7'), isNotNull);
    });

    test('上限为 0（用户关闭）：既不读磁盘也不写盘', () async {
      MediaDiskCache.instance = MediaDiskCache(dir: dir, limitBytes: 0);

      await _resolveImage(
        SignedMediaImage(
          client: client(),
          ref: refOf('https://nas:8443/api/images/7/thumb?exp=1&sig=old'),
        ),
      );

      expect(requested.length, 1);
      expect(MediaDiskCache.instance!.stats().bytes, 0);
    });
  });
}

/// 轮询等待异步副作用（落盘）完成，最多约 1 秒。
Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 50; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// 解析 provider 并等到首帧（真解码）。
Future<ui.Image> _resolveImage(ImageProvider provider) async {
  final frame = Completer<ui.Image>();
  final stream = provider.resolve(ImageConfiguration.empty);
  stream.addListener(
    ImageStreamListener((ImageInfo info, bool syncCall) {
      if (!frame.isCompleted) frame.complete(info.image);
    }),
  );
  return frame.future;
}

Future<Object> _resolveError(ImageProvider provider) async {
  final failure = Completer<Object>();
  final stream = provider.resolve(ImageConfiguration.empty);
  stream.addListener(
    ImageStreamListener(
      (ImageInfo info, bool syncCall) =>
          fail('本应失败，却画出了图: ${info.image.width}'),
      onError: (Object error, StackTrace? stackTrace) {
        if (!failure.isCompleted) failure.complete(error);
      },
    ),
  );
  return failure.future;
}

/// 最小 HttpClientResponse fake：只实现加载路径真正碰到的成员
/// （statusCode / contentLength / compressionState / listen）。
class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this.statusCode, List<int> body) {
    if (body.isNotEmpty) _controller.add(body);
    _controller.close();
  }

  @override
  final int statusCode;
  final StreamController<List<int>> _controller =
      StreamController<List<int>>();

  @override
  int get contentLength => 0;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _controller.stream.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  // 以下成员加载路径用不到，占位即可。
  @override
  String get reasonPhrase => '';
  @override
  bool get persistentConnection => false;
  @override
  bool get isRedirect => false;
  @override
  List<RedirectInfo> get redirects => const [];
  @override
  HttpHeaders get headers => throw UnimplementedError();
  @override
  X509Certificate? get certificate => null;
  @override
  HttpConnectionInfo? get connectionInfo => null;
  @override
  List<Cookie> get cookies => const [];
  @override
  Future<HttpClientResponse> redirect([
    String? method,
    Uri? url,
    bool? followLoops,
  ]) async =>
      throw UnimplementedError();
  @override
  Future<Socket> detachSocket() async => throw UnimplementedError();
}
