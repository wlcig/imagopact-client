/// 应用级状态的 provider 集合。
///
/// 分层约定：
/// - **应用级 / 跨页共享**的状态（设置、后端客户端、图片反馈、休眠调度）走 Riverpod，
///   谁 watch 谁跟着重建，不再靠构造函数层层传、也不再各页各存一份。
/// - **页面自己的一次性状态**（滑动到第几张、输入框内容、展开收起）留在 State 里，
///   没必要为了统一而搬进 provider。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api_client.dart';
import 'app_settings.dart';
import 'gallery_api.dart';
import 'library_api.dart';
import 'schedule.dart';
import 'system_api.dart';

/// 本地设置存储：`main()` 里打开 Hive 后 override 进来；测试里 override 成内存实现。
final settingsStoreProvider = Provider<SettingsStore>(
  (ref) =>
      throw StateError('settingsStoreProvider 必须在 ProviderScope 里 override'),
);

/// 当前设置（值对象）。
/// 改设置走 `ref.read(appSettingsProvider.notifier).save(next)`：写进存储后
/// 由 store 的通知回流到这里，所有 watch 的页面自动重建。
class AppSettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() {
    final store = ref.watch(settingsStoreProvider);
    void sync() => state = store.settings;
    store.addListener(sync);
    ref.onDispose(() => store.removeListener(sync));
    return store.settings;
  }

  Future<void> save(AppSettings next) =>
      ref.read(settingsStoreProvider).save(next);
}

final appSettingsProvider = NotifierProvider<AppSettingsNotifier, AppSettings>(
  AppSettingsNotifier.new,
);

/// 后端客户端：只在服务地址 / Token 真的变了才重建，
/// 改切换动画、改轮播间隔不会把连接与已加载的图一起丢掉。
final apiClientProvider = Provider<ApiClient>((ref) {
  final (baseUrl, token) = ref.watch(
    appSettingsProvider.select(
      (settings) => (settings.baseUrl, settings.token),
    ),
  );
  final client = ApiClient(baseUrl: baseUrl, token: token);
  ref.onDispose(client.close);
  return client;
});

final galleryApiProvider = Provider<GalleryApi>(
  (ref) => GalleryApi(ref.watch(apiClientProvider)),
);

/// 标签 / 图集 / 候选标签集。
final libraryApiProvider = Provider<LibraryApi>(
  (ref) => LibraryApi(ref.watch(apiClientProvider)),
);

/// 扫描 / 任务 / 运行参数 / 浏览设置。
final systemApiProvider = Provider<SystemApi>(
  (ref) => SystemApi(ref.watch(apiClientProvider)),
);

/// 标签数据版本号：候选集 / 标签的写操作成功后 `bump()`。
///
/// 标签页与设置页的候选集都在 `IndexedStack` 里保活，只在 `initState` 拉一次，
/// 从另一处改完再切回来看到的是旧列表。这里用一个全局信号把它们串起来：
/// 写完 bump → 另一边静默重拉。不做页面间直接调用，避免两边互相持有。
class TagRevisionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final tagRevisionProvider = NotifierProvider<TagRevisionNotifier, int>(
  TagRevisionNotifier.new,
);

/// 休眠调度的本地存储：`main()` 里打开（打不开就降级成内存实现）。
final scheduleStoreProvider = Provider<ScheduleStore>(
  (ref) =>
      throw StateError('scheduleStoreProvider 必须在 ProviderScope 里 override'),
);

/// 调度控制器：外壳一启动就 watch 它，所以没进过调度页也在跑。
/// 换后端地址会重建控制器，节假日来源跟着换。
final scheduleControllerProvider = Provider<ScheduleController>((ref) {
  final controller = ScheduleController(
    store: ref.watch(scheduleStoreProvider),
    holidays: HolidayService(ref.watch(apiClientProvider)),
  );
  ref.onDispose(controller.dispose);
  unawaited(controller.load());
  return controller;
});
