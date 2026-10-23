import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/gallery_api.dart';
import 'package:imagopact/features/browse/browse_controller.dart';

import '../support/fake_backend.dart';

/// 内存版游标存储：测试里不碰 Hive。
class MemoryCursorStore extends BrowseCursorStore {
  MemoryCursorStore({this.cursor, this.scopes = const [], this.scope = ''});

  String? cursor;
  List<String> scopes;
  String scope;
  int clears = 0;

  @override
  Future<({String cursor, List<String> orientations, String scope})?>
  read() async => cursor == null
      ? null
      : (cursor: cursor!, orientations: scopes, scope: scope);

  @override
  Future<void> save({
    required String cursor,
    required List<String> orientations,
    required String scope,
  }) async {
    this.cursor = cursor;
    scopes = orientations;
    this.scope = scope;
  }

  @override
  Future<void> clear() async {
    cursor = null;
    clears++;
  }
}

BrowseController controllerFor(
  FakeBackend backend, {
  int pageSize = 2,
  BrowseCursorStore? store,
}) => BrowseController(
  api: GalleryApi(
    ApiClient(
      baseUrl: 'http://nas:8082',
      token: 't',
      httpClient: backend.client,
    ),
  ),
  deviceId: 'test-device',
  pageSize: pageSize,
  cursorStore: store ?? MemoryCursorStore(),
);

/// `controllerFor` 里那个控制器的存储作用域（服务地址 + 设备 ID）。
const _scope = 'http://nas:8082|test-device';

void main() {
  test('取图：ids → 批量元数据，按推荐顺序落到 items', () async {
    final backend = FakeBackend(
      pages: [
        [11, 12],
      ],
    );
    final controller = controllerFor(backend);

    await controller.loadMore();

    expect(controller.items.map((i) => i.id), [11, 12]);
    expect(controller.items.first.dimensionLabel, '4032 × 3024');
    expect(controller.items.first.fileSizeLabel, '3.0 MB');
    expect(controller.roundTotal, 3);
    expect(backend.batchCalls.single, [11, 12]);
    expect(
      backend.suggestionCalls.single.queryParameters['device_id'],
      'test-device',
    );
  });

  test('翻页：游标往下带，服务端给什么就追加什么（客户端不去重）', () async {
    // 游标是唯一状态：不记录「看过哪些」。跨轮重复是服务端洗牌的必然结果，
    // 由服务端的滑动窗口负责挡近期，客户端自己判重只会把流砍断。
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [2, 3],
      ],
    );
    final controller = controllerFor(backend);

    await controller.loadMore();
    await controller.loadMore();

    expect(controller.items.map((i) => i.id), [1, 2, 2, 3]);
    expect(backend.suggestionCalls[1].queryParameters['cursor'], 'c1');
  });

  test('空页也把新游标接住，下一次请求带的是它', () async {
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [],
      ],
    );
    final controller = controllerFor(backend);

    await controller.loadMore();
    await controller.loadMore();
    expect(controller.items.map((i) => i.id), [1, 2]);

    // 空页是有效响应（可能已经换轮），游标必须往前带，不能丢。
    expect(backend.suggestionCalls.last.queryParameters['cursor'], 'c1');
    backend.pages.add([3]);
    await controller.loadMore();
    expect(backend.suggestionCalls.last.queryParameters['cursor'], 'c2');
    expect(controller.items.map((i) => i.id), [1, 2, 3]);
  });

  test('同时发起的取图串行执行，不会用同一个游标并发请求', () async {
    // 同一个 cursor 发两次会拿回同一页，还重复写浏览日志。
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [3, 4],
      ],
    );
    final gate = Completer<void>();
    backend.suggestionGate = gate;
    final controller = controllerFor(backend);

    final first = controller.loadMore();
    final second = controller.loadMore();
    await Future<void>.delayed(Duration.zero);

    expect(backend.suggestionCalls.length, 1, reason: '第一次还在飞，第二次必须排队等它');

    gate.complete();
    backend.suggestionGate = null;
    await first;
    await second;

    expect(backend.suggestionCalls.length, 2);
    expect(
      backend.suggestionCalls[1].queryParameters['cursor'],
      'c1',
      reason: '第二个请求要带第一个响应给的新游标',
    );
    expect(controller.items.map((i) => i.id), [1, 2, 3, 4]);
  });

  test('重启后接着上次的游标取图', () async {
    final store = MemoryCursorStore(
      cursor: 'saved',
      scopes: const ['portrait'],
      scope: _scope,
    );
    final backend = FakeBackend(
      pages: [
        [1, 2],
      ],
    );
    final controller = controllerFor(backend, store: store);

    controller.setOrientations(const ['portrait']); // 首次确定方向
    await Future<void>.delayed(Duration.zero);

    expect(
      backend.suggestionCalls.single.queryParameters['cursor'],
      'saved',
      reason: '方向没变，接着上次的游标继续往下看',
    );
  });

  test('筛选条件变了就丢掉旧游标', () async {
    final store = MemoryCursorStore(
      cursor: 'saved',
      scopes: const ['portrait'],
      scope: _scope,
    );
    final backend = FakeBackend(
      pages: [
        [1, 2],
      ],
    );
    final controller = controllerFor(backend, store: store);

    // 上次是竖屏，这次横屏：旧游标是按竖屏洗出来的，不能用。
    controller.setOrientations(const ['landscape']);
    await Future<void>.delayed(Duration.zero);

    expect(
      backend.suggestionCalls.single.queryParameters.containsKey('cursor'),
      isFalse,
    );
    expect(store.clears, 1, reason: '旧游标必须被清掉');
  });

  test('换了连接（服务地址 / 设备 ID）就丢掉旧游标', () async {
    // 游标里只有 seed/offset/t，不含筛选条件与设备信息：换个后端或换台设备，
    // offset 对应的候选池就是另一批图，接着翻会重复或漏图。
    final store = MemoryCursorStore(
      cursor: 'saved',
      scopes: const ['portrait'],
      scope: 'http://other-nas:8082|test-device',
    );
    final backend = FakeBackend(
      pages: [
        [1, 2],
      ],
    );
    final controller = controllerFor(backend, store: store);

    controller.setOrientations(const ['portrait']);
    await Future<void>.delayed(Duration.zero);

    expect(
      backend.suggestionCalls.single.queryParameters.containsKey('cursor'),
      isFalse,
    );
    expect(store.clears, 1, reason: '连接换了，旧游标必须作废');
  });

  test('断网（拿不到响应）不丢游标：位置本身没问题', () async {
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [3, 4],
      ],
      // 第 2 次请求模拟连接失败（不是服务端拒绝）。
      suggestionError: (call, cursor) => call == 2 ? -1 : null,
    );
    final store = MemoryCursorStore();
    final controller = controllerFor(backend, store: store);

    await controller.loadMore();
    await controller.loadMore();

    expect(controller.error, isNotNull);
    expect(controller.isLoading, isFalse);
    expect(store.clears, 0, reason: '断网不该把游标扔掉');
    expect(backend.suggestionCalls, hasLength(2), reason: '断网不触发无游标重试');
  });

  test('每次拿到新游标都落盘', () async {
    final store = MemoryCursorStore();
    final backend = FakeBackend(
      pages: [
        [1, 2],
      ],
    );
    final controller = controllerFor(backend, store: store);

    await controller.loadMore();
    await Future<void>.delayed(Duration.zero);

    expect(store.cursor, 'c1');
    expect(store.scope, _scope, reason: '作用域也要存，重启后才能判断游标能不能用');
  });

  test('方向变化：以 include.orientation 重新请求并清空上一轮', () async {
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [7],
      ],
    );
    final controller = controllerFor(backend);

    await controller.loadMore();
    expect(controller.orientations, isEmpty);

    controller.setOrientations(const ['portrait']);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final include =
        backend.suggestionCalls.last.queryParameters['include'] ?? '';
    expect(include, contains('"portrait"'));
    expect(controller.items.map((i) => i.id), [7]);
  });

  test('相同方向重复设置不触发重新取图', () async {
    final backend = FakeBackend(
      pages: [
        [1],
      ],
    );
    final controller = controllerFor(backend);

    controller.setOrientations(const ['portrait']);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final calls = backend.suggestionCalls.length;

    controller.setOrientations(const ['portrait']);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(backend.suggestionCalls.length, calls);
  });

  test('取图失败时暴露错误，重试可恢复', () async {
    final backend = FakeBackend(
      pages: [
        [1, 2],
      ],
      batchFails: true,
    );
    final controller = controllerFor(backend);

    await controller.loadMore();
    expect(controller.error, isNotNull);
    expect(controller.error!.code, 'internal');
    expect(controller.items, isEmpty);

    // 恢复后再试：追加一页数据。
    backend.pages.add([3]);
    await controller.loadMore();
    expect(controller.items, isEmpty); // 仍未成功（本页 batch 依旧失败）
  });

  test('坏游标（服务端 5xx）：丢掉游标换一轮重取，不把错误抛到界面', () async {
    // 真机上遇到过：服务端对某个游标恒定 500，客户端一直拿它重试 → 永远取不到图。
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [3, 4],
      ],
      // 第 2 次请求带的是首页发的游标 → 500；之后（重新开轮、无游标）放行。
      suggestionError: (call, cursor) => call == 2 ? 500 : null,
    );
    final store = MemoryCursorStore();
    final controller = controllerFor(backend, store: store);

    await controller.loadMore();
    expect(controller.items.map((i) => i.id), [1, 2]);

    await controller.loadMore();

    expect(controller.error, isNull, reason: '换一轮取到图了就不该报错');
    expect(controller.items.map((i) => i.id), [1, 2, 3, 4]);
    expect(backend.suggestionCalls, hasLength(3), reason: '失败后只重试一次');
    expect(
      backend.suggestionCalls.last.queryParameters.containsKey('cursor'),
      isFalse,
      reason: '重试必须丢掉坏游标，重新开一轮',
    );
    expect(store.clears, greaterThanOrEqualTo(1), reason: '坏游标也要从本地清掉');
  });

  test('游标非法（400 invalid_param）：清掉本地游标，从第一页重来', () async {
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [3, 4],
      ],
      // 第 2 次请求带的是首页发的游标 → 服务端判定为非法。
      suggestionError: (call, cursor) => call == 2 ? 400 : null,
    );
    final store = MemoryCursorStore();
    final controller = controllerFor(backend, store: store);

    await controller.loadMore();
    await controller.loadMore();

    expect(controller.error, isNull);
    expect(controller.items.map((i) => i.id), [1, 2, 3, 4]);
    expect(store.cursor, isNot('c1'), reason: '非法游标不能留在本地');
    expect(
      backend.suggestionCalls.last.queryParameters.containsKey('cursor'),
      isFalse,
    );
  });

  test('坏游标重试仍失败：只重试一次，错误如实暴露', () async {
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [3],
      ],
      suggestionError: (call, cursor) => call >= 2 ? 500 : null,
    );
    final controller = controllerFor(backend);

    await controller.loadMore();
    await controller.loadMore();

    expect(controller.error, isNotNull);
    expect(controller.error!.code, 'internal');
    // 首页 + 失败 + 重试失败 = 3 次，不再无限重试。
    expect(backend.suggestionCalls, hasLength(3));
    expect(controller.items.map((i) => i.id), [1, 2]);
  });

  test('取图途中换方向：新一轮照常发出，不能永久停在加载态', () async {
    // 这条守的是曾经的一个死锁：refresh() 里 _generation++ 之后调 loadMore()，
    // 而 _loading 还是旧请求的 true → 新请求被挡回；旧请求的 finally 又因为
    // generation 已变而不复位 → isLoading 永远为 true，页面彻底不可用
    // （转屏 / 改方向 / 点「清空重看」都能触发）。
    final backend = FakeBackend(
      pages: [
        [1, 2],
        [7],
      ],
    );
    final gate = Completer<void>();
    backend.suggestionGate = gate;
    final controller = controllerFor(backend);

    final first = controller.loadMore();
    await Future<void>.delayed(Duration.zero);
    expect(controller.isLoading, isTrue);
    expect(controller.items, isEmpty);

    // 请求还在飞的时候换方向 → 触发新一轮（排队，等旧请求收尾）。
    controller.setOrientations(const ['portrait']);
    await Future<void>.delayed(Duration.zero);

    gate.complete();
    await first;
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(controller.isLoading, isFalse);
    expect(controller.items.map((i) => i.id), [7]);
    expect(
      backend.suggestionCalls.last.queryParameters['include'] ?? '',
      contains('"portrait"'),
    );
  });
}
