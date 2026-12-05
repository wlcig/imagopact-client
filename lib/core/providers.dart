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
import 'auto_reconnect.dart';
import 'gallery_api.dart';
import 'library_api.dart';
import 'schedule.dart';
import 'system_api.dart';
import 'token_renewal.dart';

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

/// 后端客户端：只在服务地址 / 令牌 / SPKI pin 真的变了才重建，
/// 改切换动画、改轮播间隔不会把连接与已加载的图一起丢掉。
///
/// v1.72 起额外挂两件事：
/// - **SPKI pinning**：设置里已确认的指纹随客户端重建生效；
/// - **认证失败回流**：401（invalid_token / token_expired / device_revoked）
///   与 403 password_change_required 由 [sessionStateProvider] 接管，
///   应用层据此把用户送回配对 / 改密页。
final apiClientProvider = Provider<ApiClient>((ref) {
  final (baseUrl, token, spkiPin) = ref.watch(
    appSettingsProvider.select(
      (settings) => (settings.baseUrl, settings.token, settings.spkiPin),
    ),
  );
  final client = ApiClient(
    baseUrl: baseUrl,
    token: token,
    spkiPin: spkiPin,
    onAuthFailure: (error) {
      if (error.needsPasswordChange) {
        ref.read(sessionStateProvider.notifier).requirePasswordChange();
      } else {
        ref.read(sessionStateProvider.notifier).requireReauth();
      }
    },
    // 统一的重发现入口：任何页面、任何接口的网络失败都走这里，新增功能
    // 不必各自再接一遍。AutoReconnect 自带 30s 冷却 + in-flight 去重，
    // 且用自己的一次性客户端做校验（不挂这个回调），不会递归触发。
    onNetworkFailure: () {
      unawaited(
        AutoReconnect.attempt(
          settings: ref.read(appSettingsProvider),
          onSave: ref.read(appSettingsProvider.notifier).save,
        ),
      );
    },
  );
  ref.onDispose(client.close);
  return client;
});

/// 会话状态：应用根据此在「主界面 / 配对页 / 改密页」之间切换。
///
/// - [SessionState.ok]：正常；
/// - [SessionState.reauth]：凭据失效（401 / 指纹不符），回配对页；
/// - [SessionState.passwordChangeRequired]：临时密码登录后被要求改密。
enum SessionState { ok, reauth, passwordChangeRequired }

class SessionNotifier extends Notifier<SessionState> {
  @override
  SessionState build() => SessionState.ok;

  void requireReauth() => state = SessionState.reauth;

  void requirePasswordChange() => state = SessionState.passwordChangeRequired;

  /// 配对 / 登录成功后调用，回到主界面。
  void restore() => state = SessionState.ok;
}

final sessionStateProvider = NotifierProvider<SessionNotifier, SessionState>(
  SessionNotifier.new,
);

/// 令牌滑动续期（服务端 v1.74.17 `POST /api/auth/renew`）。
///
/// 依赖全部懒取：续期可能正好发生在 AutoReconnect 改写 baseUrl 之后，
/// 必须拿到重建后的 client 与最新设置，不能在这里闭包住旧实例。
final tokenRenewalProvider = Provider<TokenRenewal>(
  (ref) => TokenRenewal(
    client: () => ref.read(apiClientProvider),
    settings: () => ref.read(appSettingsProvider),
    save: (next) => ref.read(appSettingsProvider.notifier).save(next),
  ),
);

/// 签名 URL 保鲜轮次（前端需求 §2.3）。
///
/// v1.72 媒体签名 **5 分钟有效**，协议要求「剩余有效期 <4 分钟即刷新、
/// 不长期缓存 URL」。这里用一个全局心跳代替每个页面各自记时：
/// 持有 briefs 的页面 watch 它，变了就按当前 ids 重拉一次元数据换新签名。
/// 3.5 分钟一轮：留 1.5 分钟余量，避免踩在过期边界上。
class MediaEpochNotifier extends Notifier<int> {
  Timer? _timer;

  @override
  int build() {
    _timer = Timer.periodic(
      const Duration(minutes: 3, seconds: 30),
      (_) => state++,
    );
    ref.onDispose(() => _timer?.cancel());
    return 0;
  }
}

final mediaEpochProvider = NotifierProvider<MediaEpochNotifier, int>(
  MediaEpochNotifier.new,
);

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
