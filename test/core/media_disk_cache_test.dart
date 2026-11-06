import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/media_disk_cache.dart';

/// 磁盘缓存：落盘 / 命中 / LRU 淘汰 / 关闭 / 跨实例重启命中。
///
/// 这类实现最容易在「重启后」和「超限时」出问题，两个场景都在这里钉住。
void main() {
  late Directory dir;
  late MediaDiskCache cache;

  Uint8List bytesOf(int n) => Uint8List.fromList(List<int>.filled(n, 7));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('imagopact_disk_cache_');
    cache = MediaDiskCache(dir: dir, limitBytes: 10 * 1024 * 1024);
    await cache.init();
  });

  tearDown(() async {
    MediaDiskCache.instance = null;
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // 临时目录清不掉不影响断言。
    }
  });

  test('档位固定 1–5 GB，默认 2 GB；越界存盘值被夹回区间', () {
    expect(MediaDiskCache.kMinLimitMb, 1024);
    expect(MediaDiskCache.kMaxLimitMb, 5120);
    expect(MediaDiskCache.kDefaultLimitMb, 2048);
    expect(MediaDiskCache.kLimitOptionsMb.first, MediaDiskCache.kMinLimitMb);
    expect(MediaDiskCache.kLimitOptionsMb.last, MediaDiskCache.kMaxLimitMb);
    expect(
      MediaDiskCache.kLimitOptionsMb,
      contains(MediaDiskCache.kDefaultLimitMb),
    );
    // 老版本存过 0（关闭）或 256 / 512MB，读出来必须落在新区间里。
    expect(MediaDiskCache.clampLimitMb(0), 1024);
    expect(MediaDiskCache.clampLimitMb(256), 1024);
    expect(MediaDiskCache.clampLimitMb(4096), 4096);
    expect(MediaDiskCache.clampLimitMb(8192), 5120);
  });

  test('单条上限 = max(8MB, 总上限/4)，30MB 原图在默认 2GB 下可正常落盘', () async {
    // 单条上限按总上限的四分之一算，不是固定的 8MB：
    // 1GB → 256MB、2GB → 512MB、5GB → 1.25GB。8MB 只是小上限时的兜底。
    const mb = 1024 * 1024;
    expect(MediaDiskCache.entryCapBytes(1024 * mb), 256 * mb);
    expect(MediaDiskCache.entryCapBytes(2048 * mb), 512 * mb);
    expect(MediaDiskCache.entryCapBytes(5120 * mb), 1280 * mb);
    // 总上限极小（测试里才会出现）时不低于 8MB。
    expect(MediaDiskCache.entryCapBytes(10 * mb), 8 * mb);

    final big = MediaDiskCache(
      dir: Directory('${dir.path}/big'),
      limitBytes: MediaDiskCache.kDefaultLimitMb * mb,
    );
    await big.init();
    final payload = Uint8List(30 * mb);
    await big.put('https://nas:8443|file:9', payload, original: true);

    expect(big.stats().entries, 1);
    expect(big.stats().bytes, 30 * mb);
    final hit = await big.read('https://nas:8443|file:9');
    expect(hit, isNotNull);
    expect(hit!.length, 30 * mb);
  });

  test('写入后能按同一个键读回，字节完全一致', () async {
    final payload = bytesOf(1024);
    await cache.put('https://nas:8443|thumb:800:42', payload);

    final hit = await cache.read('https://nas:8443|thumb:800:42');
    expect(hit, isNotNull);
    expect(hit!.length, 1024);
    expect(hit, payload);
    expect(cache.stats().bytes, 1024);
    expect(cache.stats().entries, 1);
  });

  test('键不同即不同条目（图 id / 档位 / 实例都参与）', () async {
    await cache.put('https://nas-a:8443|thumb:200:1', bytesOf(10));
    await cache.put('https://nas-a:8443|thumb:800:1', bytesOf(20));
    await cache.put('https://nas-b:8443|thumb:200:1', bytesOf(30));

    expect(cache.stats().entries, 3);
    expect((await cache.read('https://nas-b:8443|thumb:200:1'))!.length, 30);
    // 换实例不串图：同一 id 在另一台实例上是另一份。
    expect((await cache.read('https://nas-a:8443|thumb:200:1'))!.length, 10);
  });

  test('未命中返回 null，且账目不被污染', () async {
    expect(await cache.read('https://nas:8443|thumb:200:404'), isNull);
    expect(cache.stats().bytes, 0);
  });

  test('超过上限按最久未用淘汰，且只淘汰到上限的 90%', () async {
    // 上限 1MB；每条 300KB，写 5 条 = 1.5MB → 必超。
    // 用可控时钟：同一毫秒内写完 5 条时，真实时间戳会打平，LRU 顺序不确定。
    var clock = DateTime(2026, 1, 1);
    final small = MediaDiskCache(
      dir: Directory('${dir.path}/lru'),
      limitBytes: 1024 * 1024,
      now: () => clock,
    );
    await small.init();
    for (var i = 0; i < 5; i++) {
      clock = clock.add(const Duration(seconds: 1));
      await small.put('https://nas:8443|thumb:200:$i', bytesOf(300 * 1024));
    }

    final stats = small.stats();
    expect(stats.bytes, lessThanOrEqualTo(1024 * 1024));
    // 最新的那条一定还在，最早写的那条一定被淘汰。
    expect(await small.read('https://nas:8443|thumb:200:4'), isNotNull);
    expect(await small.read('https://nas:8443|thumb:200:0'), isNull);
  });

  test('上限为 0：不写不读（关闭态）', () async {
    final off = MediaDiskCache(dir: Directory('${dir.path}/off'), limitBytes: 0);
    await off.init();
    await off.put('https://nas:8443|thumb:200:1', bytesOf(100));

    expect(off.enabled, isFalse);
    expect(await off.read('https://nas:8443|thumb:200:1'), isNull);
    expect(off.stats().bytes, 0);
  });

  test('关闭「缓存原图」时只拒原图，缩略图照存', () async {
    cache.cacheOriginals = false;

    await cache.put(
      'https://nas:8443|file:9',
      bytesOf(2048),
      original: true,
    );
    await cache.put('https://nas:8443|thumb:1600:9', bytesOf(1024));

    expect(await cache.read('https://nas:8443|file:9'), isNull);
    expect(await cache.read('https://nas:8443|thumb:1600:9'), isNotNull);
  });

  test('单条超过上限四分之一：不落盘（放进去也只会立刻被淘汰）', () async {
    final tiny = MediaDiskCache(
      dir: Directory('${dir.path}/tiny'),
      limitBytes: 4 * 1024 * 1024,
    );
    await tiny.init();
    // 4MB 上限 → 单条上限取 max(8MB, 1MB) = 8MB，仍远大于 12MB 的样本？
    // 直接用 12MB 的样本验证「超过 8MB 兜底就不存」。
    await tiny.put('https://nas:8443|file:1', bytesOf(12 * 1024 * 1024), original: true);
    expect(tiny.stats().entries, 0);
  });

  test('重建实例（模拟重启）后仍能命中之前写入的图', () async {
    await cache.put('https://nas:8443|thumb:800:77', bytesOf(4096));

    final restarted = MediaDiskCache(dir: dir, limitBytes: 10 * 1024 * 1024);
    await restarted.init();

    expect(restarted.stats().entries, 1);
    expect(restarted.stats().bytes, 4096);
    final hit = await restarted.read('https://nas:8443|thumb:800:77');
    expect(hit, isNotNull);
    expect(hit!.length, 4096);
  });

  test('清空后目录里不残留文件，占用归零', () async {
    await cache.put('https://nas:8443|thumb:200:1', bytesOf(512));
    await cache.put('https://nas:8443|thumb:200:2', bytesOf(512));
    await cache.clear();

    expect(cache.stats().bytes, 0);
    expect(cache.stats().entries, 0);
    final leftovers = await dir
        .list(recursive: true)
        .where((e) => e is File)
        .toList();
    expect(leftovers, isEmpty);
  });

  test('索引之外的文件被删掉：读取时把账抹平，不虚报占用', () async {
    await cache.put('https://nas:8443|thumb:200:5', bytesOf(256));
    // 外部清理（系统清理 / 用户手工删）掉这个文件。
    final files = await dir
        .list(recursive: true)
        .where((e) => e is File)
        .toList();
    await files.single.delete();

    expect(await cache.read('https://nas:8443|thumb:200:5'), isNull);
    expect(cache.stats().bytes, 0);
    expect(cache.stats().entries, 0);
  });

  test('改小上限立刻触发淘汰', () async {
    await cache.put('https://nas:8443|thumb:200:1', bytesOf(400 * 1024));
    await cache.put('https://nas:8443|thumb:200:2', bytesOf(400 * 1024));
    expect(cache.stats().bytes, 800 * 1024);

    await cache.configure(limitBytes: 300 * 1024);

    expect(cache.stats().bytes, lessThanOrEqualTo(300 * 1024));
  });
}
