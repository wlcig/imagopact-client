import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/media_failure_cache.dart';

/// 失败冷却表（负缓存）：
///
/// 失败的媒体加载必须被「记住」并在冷却期内**不再发请求**。
/// 没有它，404 / 401 的图会在每次重建时重发一次请求——列表页滚回去就变成
/// 「后台一堆请求」。
void main() {
  const key = 'https://nas:8443|thumb:800:7';

  setUp(MediaFailureCache.clearAll);
  tearDown(MediaFailureCache.clearAll);

  group('冷却时长分档', () {
    test('404 最长（文件不会自己回来）', () {
      expect(
        MediaFailureCache.cooldownFor(404),
        greaterThan(MediaFailureCache.cooldownFor(401)),
      );
      expect(
        MediaFailureCache.cooldownFor(404),
        greaterThan(MediaFailureCache.cooldownFor(500)),
      );
    });

    test('401 / 403 走签名过期档', () {
      expect(
        MediaFailureCache.cooldownFor(401),
        MediaFailureCache.cooldownFor(403),
      );
    });

    test('5xx / 网络错误（无状态码）走瞬时抖动档', () {
      expect(
        MediaFailureCache.cooldownFor(500),
        MediaFailureCache.cooldownFor(null),
      );
    });
  });

  group('记录与命中', () {
    test('未记录过 → 不在冷却', () {
      expect(MediaFailureCache.isCoolingDown(key), isFalse);
    });

    test('记录后 → 冷却期内命中', () {
      MediaFailureCache.record(key, 404);
      expect(MediaFailureCache.isCoolingDown(key), isTrue);
    });

    test('冷却到期 → 自动放行并清掉记录', () {
      // 记录成「3 分钟前」：404 的冷却是 3 分钟，已过期。
      MediaFailureCache.record(
        key,
        404,
        now: DateTime.now().subtract(const Duration(minutes: 4)),
      );
      expect(MediaFailureCache.isCoolingDown(key), isFalse);
      expect(MediaFailureCache.length, 0);
    });

    test('clear() 清掉记录（加载成功后调用）', () {
      MediaFailureCache.record(key, 404);
      MediaFailureCache.clear(key);
      expect(MediaFailureCache.isCoolingDown(key), isFalse);
    });

    test('不同键互不影响（换实例不串）', () {
      MediaFailureCache.record(key, 404);
      expect(
        MediaFailureCache.isCoolingDown('https://other:8443|thumb:800:7'),
        isFalse,
      );
    });

    test('clearAll() 清空全部', () {
      MediaFailureCache.record(key, 404);
      MediaFailureCache.record('k2', 401);
      expect(MediaFailureCache.length, 2);
      expect(MediaFailureCache.clearAll(), 2);
      expect(MediaFailureCache.length, 0);
    });

    test('超过上限时丢最旧的一条（表不会无限膨胀）', () {
      for (var i = 0; i < MediaFailureCache.maxRecords + 20; i++) {
        MediaFailureCache.record('k$i', 404);
      }
      expect(MediaFailureCache.length, MediaFailureCache.maxRecords);
      // 最旧的已经被丢掉。
      expect(MediaFailureCache.isCoolingDown('k0'), isFalse);
      expect(
        MediaFailureCache.isCoolingDown('k${MediaFailureCache.maxRecords + 19}'),
        isTrue,
      );
    });
  });
}
