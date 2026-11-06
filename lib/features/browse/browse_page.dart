import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/api_client.dart';
import '../../core/app_settings.dart';
import '../../core/feedback.dart';
import '../../core/gallery_api.dart';
import '../../core/media_url.dart';
import '../../core/orientation_match.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/thumb_size.dart';
import '../../models/image_brief.dart';
import '../../widgets/brand_loading.dart';
import '../detail/image_detail_page.dart';
import '../discovery/discovery_page.dart';
import '../search/search_page.dart';
import 'browse_controller.dart';
import 'widgets/add_to_collection.dart';
import 'widgets/photo_stage.dart';
import 'widgets/transitioned_page.dart';
import 'widgets/zoom_viewer.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 浏览页：全屏沉浸式推荐出图（前端需求 2. 浏览）。
/// 打开即全屏无界面：封面铺满、屏幕常亮、按设置间隔自动轮换；
/// 点按显示界面与系统栏，双击收藏 / 取消收藏，右滑下一张、左滑上一张。
const Key chromeKey = ValueKey('browse-chrome');

/// 锁定全屏后右侧常驻的解锁角标（界面隐藏后唯一可点的入口）。
const Key lockBadgeKey = ValueKey('browse-lock-badge');

/// 底部一排操作按钮之间的水平间距（五者相同，整体居中）。
const double _actionGap = 30;

/// 「不喜欢」点亮后在照片上的颜色。
///
/// 只替换了浏览页这一颗按钮：全局 [AppColors.dislike] 是给浅色界面用的灰紫，
/// 压在照片上点亮后只是一团灰，分不出跟没点亮。这里用主色系的亮紫，
/// 32% 的圆底 + 同色图标在深色画面上能看清，也跟淡紫主题连得上。
const Color _dislikeLit = Color(0xFFB79AF0);

class BrowsePage extends ConsumerStatefulWidget {
  const BrowsePage({
    super.key,
    required this.immersive,
    required this.onSetImmersive,
    required this.onOpenSettings,
    this.active = true,
  });

  /// 沉浸态：界面与系统栏都隐藏（打开时默认如此）。
  final bool immersive;
  final ValueChanged<bool> onSetImmersive;
  final VoidCallback onOpenSettings;

  /// 当前是否为可见页面（壳里被切走时暂停轮换与常亮）。
  final bool active;

  @override
  ConsumerState<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends ConsumerState<BrowsePage>
    with WidgetsBindingObserver {
  late BrowseController _controller;
  // keepPage: false —— 重开一轮（换方向 / 清空重看）后总是从第 1 张开始。
  final PageController _pageController = PageController(keepPage: false);

  /// 后端客户端从 provider 取（换地址 / Token 由外壳的 key 重建整个页面）。
  late final ApiClient _client = ref.read(apiClientProvider);
  late final GalleryApi _api = GalleryApi(_client);

  /// 已经向服务端确认过反馈的图片 id：按钮状态要「已知」才准，不能一直当未标记。
  final Set<int> _feedbackRequested = {};

  int _index = 0;
  bool? _healthy;

  /// 固定当前图片：暂停自动轮换与滑动切换（「像相框一样停在这张」）。
  ///
  /// 实现上**不要**用「换 PageView 的 physics 类型」来锁页（曾经就是
  /// `_pinned ? NeverScrollableScrollPhysics() : null`）：`Scrollable._shouldUpdatePosition()`
  /// 只比较 physics 的 runtimeType 链，类型一变就销毁 ScrollPosition 重建一个，
  /// PageView 的子项跟着重新挂载，`PhotoStage._sharpReady` 与高清图的 `_shown`
  /// 归零 → 画面瞬间退回「底图 + 40% 黑蒙版」（实测亮度正好掉到 0.60 倍）
  /// 再 220ms 淡入，观感就是 pin / 取消 pin 时黑一下。现在改用 IgnorePointer 摘手势。
  bool _pinned = false;

  /// 锁定全屏：界面不再响应点按唤出，只在右侧留一个锁图标可解。
  ///
  /// 与 [_pinned] 是两件事——锁**不**暂停自动轮换，它只锁「界面显隐」这一层，
  /// 用来防误触（相框 / 投屏时点一下就把界面顶出来最烦人）。
  bool _locked = false;

  /// 锁图标当前是否亮着：锁定后亮 3 秒自动淡出（不挡画面），
  /// 点一下画面会再亮一次，点图标本身才解锁。
  bool _lockBadgeShown = false;
  Timer? _lockBadgeTimer;

  /// 锁图标亮着多久后自动淡出（淡入淡出本身的快慢见 [_lockBadgeFade]）。
  static const Duration _lockBadgeStay = Duration(seconds: 3);

  /// 锁图标显隐的过渡时长：点一下就要「立刻」出现/消失，
  /// 200ms 那种慢吞吞的淡入会显得发黏，这里压到 90ms。
  static const Duration _lockBadgeFade = Duration(milliseconds: 90);
  Timer? _rotateTimer;
  Timer? _toastTimer;
  _ToastData? _toast;
  bool _toastVisible = false;

  /// 首屏也要预取一批（`_onPageChanged` 只在翻页时触发）。
  bool _prefetchSeeded = false;

  /// 「正在取图」版式还盖着时，底下的深色底图看不见。
  /// 高清图首帧到达才撤；或等满 1.2s 且底图（模糊小图）确实画出来了才提前揭。
  /// 底图也没到就继续盖着——揭开只会露出 viewer 的近黑底色（缩略图按需
  /// 生成时首帧可能远超 1.2s），那就是用户看到的「黑屏」。
  bool _splashVisible = true;
  double _splashOpacity = 1;

  /// 底图已经画出了内容（只在等待层还没撤时有意义）。
  bool _backdropFrame = false;

  /// 1.2s 兜底是否已到点（到点后底图首帧一到就揭）。
  bool _fallbackElapsed = false;
  Timer? _firstFrameFallback;
  Timer? _splashFadeTimer;

  /// 尾页「取下一段」是在哪个 items 长度上触发的；-1 = 还没触发过。
  /// 用来避免空页时每次重建都发一次请求（空转轮询）。
  int _tailFetchedAt = -1;

  /// 预取窗口越界时「补下一批」是在哪个 items 长度上触发的（同上，防重复请求）。
  int _moreRequestedAt = -1;

  /// 界面可见 = 非沉浸态且未锁定。锁定时即使外壳因为别的原因退回了非沉浸，
  /// 界面也不跟着冒出来（锁是自己这一层的事）。
  bool get _chromeVisible => !_locked && !widget.immersive;

  /// 屏幕常亮：沉浸观看时不让平板自动熄屏。平台不支持时静默忽略。
  Future<void> _setWakelock(bool enable) async {
    try {
      await WakelockPlus.toggle(enable: enable);
    } catch (_) {
      // 常亮只是体验增强，失败不影响出图。
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 设置变化（改间隔 / 换方向模式）在这里承接；连接相关字段变了
    // 通常伴随外壳按新 client 重建页面，这里只是同帧兜底。
    ref.listenManual(appSettingsProvider, _onSettingsChanged);
    // v1.72 媒体签名 5 分钟有效：保鲜轮到就按当前 ids 重拉元数据换新 URL。
    // 缓存键稳定（与签名无关），已解码的图不受影响，只是新加载用新 URL。
    ref.listenManual(mediaEpochProvider, (prev, next) {
      if (prev != next) unawaited(_controller.refreshMediaUrls());
    });
    _controller = _createController();
    _probeHealth();
    if (widget.active) {
      _setWakelock(true);
      _scheduleRotation();
    }
  }

  void _onSettingsChanged(AppSettings? prev, AppSettings next) {
    if (prev == null) return;
    final connectionChanged =
        prev.baseUrl != next.baseUrl ||
        prev.token != next.token ||
        prev.deviceId != next.deviceId;
    if (connectionChanged) {
      _controller.dispose();
      _controller = _createController();
      _index = 0;
      // 换后端等于重开一轮：等待版式复位，别让用户只看到转圈。
      setState(_resetSplash);
      _probeHealth();
    }
    if (prev.playbackIntervalMs != next.playbackIntervalMs) {
      _scheduleRotation();
    }
    _syncOrientation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 设备旋转会走到这里：按新方向重新取图。
    _syncOrientation();
  }

  @override
  void didUpdateWidget(covariant BrowsePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 界面显示 / 隐藏切换（点按）：隐藏后必须重新排程，否则自动换图不会恢复。
    _syncActive(oldWidget.active);
    if (oldWidget.immersive != widget.immersive) _scheduleRotation();
  }

  void _syncActive(bool wasActive) {
    if (widget.active == wasActive) return;
    if (widget.active) {
      _setWakelock(true);
      _scheduleRotation();
    } else {
      _setWakelock(false);
      _rotateTimer?.cancel();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (widget.active) _setWakelock(true);
      _scheduleRotation();
    } else {
      _setWakelock(false);
      _rotateTimer?.cancel();
    }
  }

  /// 系统报内存吃紧（Android 的 `onTrimMemory(RUNNING_CRITICAL)` 等）：
  /// 把解码后的位图缓存全部丢掉。默认 `imageCache` 上限 100MB / 1000 张，
  /// 正常轮播靠 LRU 就能兜住；这里是在「后台堆了很多 App」时主动让出内存，
  /// 避免下一次解码大图时被系统直接杀进程。正在显示的图由 ImageStream 持有，
  /// `clear()` 不动它们，所以画面不会黑；翻回去时重新解码（慢一点，但不崩）。
  @override
  void didHaveMemoryPressure() {
    super.didHaveMemoryPressure();
    PaintingBinding.instance.imageCache.clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rotateTimer?.cancel();
    _toastTimer?.cancel();
    _lockBadgeTimer?.cancel();
    _firstFrameFallback?.cancel();
    _splashFadeTimer?.cancel();
    _controller.dispose();
    _pageController.dispose();
    _setWakelock(false);
    super.dispose();
  }

  BrowseController _createController() => BrowseController(
    api: _api,
    deviceId: ref.read(appSettingsProvider).deviceId,
  );

  /// 错误态的「重新发现」：直接进配对页，人工挑节点重连。
  Future<void> _openRediscovery() async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const DiscoveryPage()));
  }

  /// 把当前这张图的反馈从服务端灌进共享状态（`GET /api/images/:id`），
  /// 这样收藏 / 不喜欢按钮反映的是真实状态，而不是永远显示「未标记」。
  Future<void> _seedFeedback(int imageId) async {
    if (!_feedbackRequested.add(imageId)) return;
    final notifier = ref.read(feedbackProvider.notifier);
    if (notifier.knows(imageId)) return;
    try {
      final detail = await _api.detail(imageId);
      if (!mounted) return;
      notifier.seed(imageId, switch (detail.feedback) {
        'like' => FeedbackType.like,
        'dislike' => FeedbackType.dislike,
        _ => null,
      });
    } on ApiException {
      // 确认失败就当作未知，下次翻到再试。
      _feedbackRequested.remove(imageId);
    }
  }

  int get _safeIndex =>
      (_index >= 0 && _index < _controller.items.length) ? _index : 0;

  Future<void> _probeHealth() async {
    final health = await _client.health();
    if (!mounted) return;
    setState(() => _healthy = health != null);
  }

  void _syncOrientation() {
    final wanted = orientationsFor(
      MediaQuery.orientationOf(context),
      ref.read(appSettingsProvider).orientationMode,
    );
    if (!listEquals(wanted, _controller.orientations)) {
      _index = 0;
      // 重开一轮：等待版式也要跟着复位，否则又只剩 PhotoStage 的转圈占位。
      _resetSplash();
      _controller.setOrientations(wanted);
      if (_pageController.hasClients) _pageController.jumpToPage(0);
    }
  }

  /// 回到「等着看第一张图」的状态。
  ///
  /// 等待版式（BrandLoading）属于**每一轮取图**，不是整个页面生命周期只演一次：
  /// 清空重看 / 换方向 / 换连接都会清空重取，如果这里不复位，用户就会看到
  /// 「正在取图」撤掉之后又冒出一个转圈——那其实是下一轮取图时 PhotoStage
  /// 自己的占位（淡紫底 + 小转圈），只是没了等待版式盖着。
  void _resetSplash() {
    _firstFrameFallback?.cancel();
    _firstFrameFallback = null;
    _splashFadeTimer?.cancel();
    _prefetchSeeded = false;
    _backdropFrame = false;
    _fallbackElapsed = false;
    _splashVisible = true;
    _splashOpacity = 1;
  }

  // ---------------- 自动轮换 ----------------

  /// 每次用户操作后重新计时。界面显示（用户在操作）或已固定时不排程，
  /// 这就是「单击显示界面后暂停滚动」。
  void _scheduleRotation() {
    _rotateTimer?.cancel();
    if (!widget.active || _pinned || _chromeVisible) return;
    final interval = ref.read(appSettingsProvider).playbackIntervalMs;
    if (interval <= 0) return;
    _rotateTimer = Timer(Duration(milliseconds: interval), _rotateNext);
  }

  void _rotateNext() {
    _rotateTimer?.cancel();
    if (!mounted || !widget.active || _pinned || _chromeVisible) return;
    // 上一张还在过渡（用户正在拖动 / 动画没落地）时不顺跳：
    // 叠着动画跳页就是「连跳 2-3 张」的来源，等下一轮再试。
    if (_pageController.hasClients &&
        _pageController.position.isScrollingNotifier.value) {
      _scheduleRotation();
      return;
    }
    final items = _controller.items;
    if (items.isEmpty) {
      _scheduleRotation();
      return;
    }
    if (_index + 1 < items.length) {
      _goTo(_index + 1);
    } else {
      // 末尾：接着要下一段。游标一直在推进，服务端会给后续的图（一轮到底
      // 就自动换轮），所以这里不再「回到第一张」——那正是循环播放的来源。
      _requestMore();
    }
    _scheduleRotation();
  }

  void _goTo(int index) {
    // 固定当前图片时暂停滚动切换，取消固定后恢复。
    if (_pinned) return;
    if (!_pageController.hasClients) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutCubic,
    );
  }

  void _togglePin() {
    setState(() => _pinned = !_pinned);
    if (_pinned) {
      _rotateTimer?.cancel();
      _showToast(
        '已固定这张 · 自动换图已暂停',
        icon: LucideIcons.pin,
        color: AppColors.pink,
      );
    } else {
      _scheduleRotation();
      _showToast(
        '已取消固定 · 继续自动换图',
        icon: LucideIcons.pinOff,
        color: AppColors.pink,
      );
    }
  }

  void _restart() {
    _index = 0;
    setState(_resetSplash);
    _controller.refresh();
    if (_pageController.hasClients) _pageController.jumpToPage(0);
    _scheduleRotation();
  }

  // ---------------- 交互 ----------------

  void _toggleChrome() {
    // 锁定后点按一律不唤出界面：只把已淡出的锁图标再亮 3 秒，
    // 要真正恢复浏览必须点这个图标。
    if (_locked) {
      _showLockBadge();
      return;
    }
    // 只切状态：排程统一交给 didUpdateWidget（此处 widget.immersive 还是旧值）。
    widget.onSetImmersive(!widget.immersive);
    // 显示界面时侧边导航会出现，PageView 视口会变窄；若此刻自动翻页动画
    // 还在飞行中，旧宽度算出的落点在重布局后会错位，PageView 连环纠偏
    // （表现为「单击后接连跳 2-3 张」）。这里把飞行中的翻页直接落到最近一页。
    if (!_immersiveAfterToggle && _pageController.hasClients) {
      final page = _pageController.page;
      if (page != null && _pageController.position.isScrollingNotifier.value) {
        _pageController.jumpToPage(page.round());
      }
    }
  }

  /// toggle 后的沉浸态（toggle 前 widget.immersive 是旧值，取反即为目标态）。
  bool get _immersiveAfterToggle => !widget.immersive;

  /// 锁定全屏浏览：收起界面并让点按失效，只在右侧留一个锁图标。
  ///
  /// 从「界面可见」点进来时外壳还是非沉浸态，所以要显式压到沉浸；
  /// 排程交给 didUpdateWidget（immersive 变化时它会重新计时），
  /// 锁定期间 [_chromeVisible] 为 false，自动轮换照常跑——锁的是界面，不是画面。
  void _lockChrome() {
    if (_locked) return;
    setState(() => _locked = true);
    widget.onSetImmersive(true);
    _showLockBadge();
    _showToast(
      '已锁定全屏 · 点按画面唤出锁图标',
      icon: LucideIcons.lock,
      color: AppColors.accent,
    );
  }

  /// 亮出右侧锁图标，[_lockBadgeStay] 后自动淡出（重复调用只重新计时）。
  ///
  /// 图标 3 秒后消失是为了不挡画面；锁定期间点一下画面就能再叫出来一次，
  /// 所以「解锁入口」始终是可达的，不需要常驻可见。
  void _showLockBadge() {
    if (!_locked) return;
    _lockBadgeTimer?.cancel();
    if (!_lockBadgeShown) setState(() => _lockBadgeShown = true);
    _lockBadgeTimer = Timer(_lockBadgeStay, () {
      if (!mounted || !_locked) return;
      setState(() => _lockBadgeShown = false);
    });
  }

  /// 解锁：只解除「点按不再唤出界面」这条限制，**画面仍留在全屏浏览**。
  ///
  /// 解锁后不把外壳拉回非沉浸（那会直接把界面顶出来、画面被侧边导航挤窄）；
  /// 想要界面时点一下画面即可，跟没锁过一样。
  void _unlockChrome() {
    if (!_locked) return;
    _lockBadgeTimer?.cancel();
    setState(() {
      _locked = false;
      _lockBadgeShown = false;
    });
    widget.onSetImmersive(true);
  }

  /// 喜欢 / 取消喜欢（双击或界面按钮）：状态在共享反馈里，别处改了这里立刻一致。
  Future<void> _toggleLike(ImageBrief brief) async {
    final liked = ref.read(feedbackProvider)[brief.id] == FeedbackType.like;
    try {
      await ref.read(feedbackProvider.notifier).toggleLike(brief.id);
      if (!mounted) return;
      _showToast(
        liked ? '已取消喜欢' : '已喜欢',
        icon: liked ? LucideIcons.heart : LucideIcons.thumbsUp,
        color: liked ? AppColors.pink : AppColors.like,
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      _showToast(
        '操作失败：${e.message}',
        icon: LucideIcons.alertCircle,
        color: AppColors.danger,
      );
    }
    _scheduleRotation();
  }

  /// 不喜欢 / 取消不喜欢（界面按钮）。
  Future<void> _toggleDislike(ImageBrief brief) async {
    final disliked =
        ref.read(feedbackProvider)[brief.id] == FeedbackType.dislike;
    try {
      await ref.read(feedbackProvider.notifier).toggleDislike(brief.id);
      if (!mounted) return;
      _showToast(
        disliked ? '已取消不喜欢' : '已标记不喜欢',
        icon: disliked ? LucideIcons.thumbsDown : LucideIcons.thumbsDown,
        color: disliked ? AppColors.pink : AppColors.dislike,
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      _showToast(
        '反馈失败：${e.message}',
        icon: LucideIcons.alertCircle,
        color: AppColors.danger,
      );
    }
    _scheduleRotation();
  }

  void _showToast(
    String text, {
    IconData icon = LucideIcons.info,
    Color color = Colors.white,
  }) {
    _toastTimer?.cancel();
    setState(() {
      _toast = _ToastData(text, icon, color);
      _toastVisible = true;
    });
    _toastTimer = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      setState(() => _toastVisible = false);
    });
  }

  /// 首张高清图已经画出来了：撤掉等待版式。
  void _markFirstFrame() {
    if (!mounted) return;
    _revealImage(fade: true);
  }

  /// 当前页的底图（模糊小图）画出了内容：
  /// 兜底已到点就立刻揭开露出底图，否则等兜底到点再揭。
  void _markBackdropFrame() {
    if (!mounted || _backdropFrame) return;
    _backdropFrame = true;
    if (_fallbackElapsed) _revealImage(fade: false);
  }

  /// 撤掉「正在取图」版式。`fade` 为 true 时做一次短淡出，
  /// 否则浅色版式会直接硬切成照片。
  void _revealImage({required bool fade}) {
    if (!_splashVisible || _splashOpacity == 0) return;
    _firstFrameFallback?.cancel();
    if (!fade) {
      setState(() {
        _splashOpacity = 0;
        _splashVisible = false;
      });
      return;
    }
    setState(() => _splashOpacity = 0);
    _splashFadeTimer?.cancel();
    _splashFadeTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) setState(() => _splashVisible = false);
    });
  }

  void _onPageChanged(int index) {
    setState(() => _index = index);
    // 越接近末尾越要提前补：留 4 张的余量，滑到底之前就已经排上了下一批。
    if (index >= _controller.items.length - 4) _requestMore();
    // 又滑到尾页：允许再试一次「取下一段」（上次可能是空页）。
    if (index >= _controller.items.length) _tailFetchedAt = -1;
    WidgetsBinding.instance.addPostFrameCallback((_) => _precache(index));
    // 用户手动切换后重新计时。
    _scheduleRotation();
  }

  /// 预取后面 N 张（N 由设置决定），用的是与展示同档位的图，
  /// 这样切过去时已经在解码缓存里，不会当场拉大图。
  ///
  /// 预取窗口一旦越过已有的 items 末尾，说明后面几张根本还没取到——这时候
  /// 顺手把下一批要回来（不是等播到最后一张才取），流才真的连续。
  void _precache(int index) {
    if (!mounted) return;
    final items = _controller.items;
    // 档位必须与 PhotoStage 显示时一致：`browseThumbImage` 把解码尺寸也编进
    // 缓存键，两边不同就是两份缓存（预取不仅白做，还多占一份内存）。
    final size = browseThumbSize(
      context,
      ref.read(appSettingsProvider).browseThumbLevel,
    );
    final count = ref.read(appSettingsProvider).prefetchCount.clamp(0, 10);
    // 预取窗口（index+1 … index+count）已经越过末尾：后面几张压根不在列表里，
    // 补一批回来让它继续长；否则就只能等播到最后一张或滑到底才取。
    if (count > 0 && index + count >= items.length) _requestMore();
    for (var offset = 1; offset <= count; offset++) {
      final target = index + offset;
      if (target < 0 || target >= items.length) continue;
      final brief = items[target];
      precacheImage(
        browseDisplayImage(
          thumbRef: MediaUrls.thumbOf(brief, _client, size: size),
          originalRef: MediaUrls.fileOf(brief, _client),
          // 动图预取的也是原图：给它预取缩略图等于缓存一份用不上的首帧。
          isAnimated: brief.isAnimated,
          client: _client,
          context: context,
          // 预取撞 401 就地刷新：控制器按当前 ids 重拉元数据换新签名。
          onExpired: () => _refreshMediaRef(
            brief.id,
            size: size,
            original: brief.isAnimated,
          ),
        ),
        context,
        // 预取失败不影响主流程（正式渲染时由 errorBuilder 兜底）。
        onError: (error, stack) {},
      );
    }
  }

  /// 签名失效时按当前控制器数据换新 URL（同一稳定缓存键内重试）。
  Future<MediaRef?> _refreshMediaRef(
    int imageId, {
    required int size,
    required bool original,
  }) async {
    await _controller.refreshMediaUrls();
    if (!mounted) return null;
    for (final brief in _controller.items) {
      if (brief.id == imageId) {
        return original
            ? MediaUrls.fileOf(brief, _client)
            : MediaUrls.thumbOf(brief, _client, size: size);
      }
    }
    return null;
  }

  /// 补下一批（预取窗口越界 + 尾页都会走这里）。
  ///
  /// 同一个 items 长度只请求一次，避免重建/连滑时重复排队；但**上一次失败**
  /// （`error` 非空）时放行，否则一次失败就把这条路彻底堵死，界面永远停在
  /// 那一格转圈上。
  void _requestMore() {
    if (_controller.isLoading) return;
    final length = _controller.items.length;
    if (_moreRequestedAt == length && _controller.error == null) return;
    _moreRequestedAt = length;
    unawaited(_controller.loadMore());
  }

  /// 「浏览」：弹出可缩放的窗口看原图（窗口开着时暂停自动换图）。
  Future<void> _openZoom(ImageBrief brief) async {
    _rotateTimer?.cancel();
    final thumbSize = browseThumbSize(
      context,
      ref.read(appSettingsProvider).browseThumbLevel,
    );
    await showZoomViewer(
      context,
      imageId: brief.id,
      client: _client,
      // 与浏览页取同一档位，垫底图才能命中已经解码好的那份。
      thumbSize: thumbSize,
      isAnimated: brief.isAnimated,
      // v1.72：直接复用 brief 里的签名 URL，缓存键与浏览页一致。
      thumbRef: MediaUrls.thumbOf(brief, _client, size: thumbSize),
      originalRef: MediaUrls.fileOf(brief, _client),
    );
    if (!mounted) return;
    _scheduleRotation();
  }

  /// 长按图片 / 点「详情」进入详情页；收藏状态在共享反馈里，回来不用同步。
  Future<void> _openDetail(ImageBrief brief) async {
    // 子页面期间不换图（回来后按当时的界面状态重新计时）。
    _rotateTimer?.cancel();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImageDetailPage(imageId: brief.id),
      ),
    );
    if (!mounted) return;
    _scheduleRotation();
  }

  /// 图搜图：以当前这张为基准找相似图（前端需求 2 · 搜索的图搜图入口）。
  Future<void> _openImageSearch(ImageBrief brief) async {
    // 结果页要能看清界面与系统栏，先把沉浸态放下（回来保持界面可见）。
    if (widget.immersive) widget.onSetImmersive(false);
    // 看结果时不要让底下的推荐默默换图。
    _rotateTimer?.cancel();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchPage(initialImageId: brief.id),
      ),
    );
    if (!mounted) return;
    _scheduleRotation();
  }

  /// 加入图集：列出可写的手动图集，点一条就把当前这张收进去。
  Future<void> _addToCollection(ImageBrief brief) async {
    // 弹窗期间别让推荐默默换图，否则选完回来看到的是另一张。
    _rotateTimer?.cancel();
    final name = await showAddToCollectionDialog(
      context,
      api: ref.read(libraryApiProvider),
      imageId: brief.id,
    );
    if (!mounted) return;
    _scheduleRotation();
    if (name == null) return;
    _showToast(
      '已加入「$name」',
      icon: LucideIcons.folderPlus,
      color: AppColors.accent,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.viewer,
      body: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          if (_controller.items.isEmpty) {
            return _FullScreenStatus(
              controller: _controller,
              healthy: _healthy,
              onOpenSettings: widget.onOpenSettings,
              onRediscover: _openRediscovery,
            );
          }
          final index = _safeIndex;
          final currentId = _controller.items[index].id;
          // 轮播清晰度设置：改了档位就地生效（下一张起换新档，预取同步跟着换）。
          final thumbLevel = ref.watch(
            appSettingsProvider.select((s) => s.browseThumbLevel),
          );
          // 锁图标是否该亮着：界面可见时作为「进入锁定」的入口常驻；
          // 锁定后只亮 [_lockBadgeStay]（点画面会再亮一次）。
          final lockBadgeShown = _locked ? _lockBadgeShown : _chromeVisible;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _seedFeedback(currentId);
          });
          if (!_prefetchSeeded) {
            _prefetchSeeded = true;
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _precache(_index),
            );
            // 兜底：高清图慢但底图已经画出来时，1.2s 后先露出底图，
            // 高清到了再覆盖；底图也没画出来就继续等（绝不揭开盖子露黑屏），
            // 直到高清首帧 / 底图首帧 / 失败态任意一个出现。
            _firstFrameFallback ??= Timer(
              const Duration(milliseconds: 1200),
              () {
                if (!mounted) return;
                _fallbackElapsed = true;
                if (_backdropFrame) _revealImage(fade: false);
              },
            );
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              // 标准翻页方向：左滑下一张（新图从右侧进），右滑上一张。
              //
              // 固定时**不能**换 physics 类型（`NeverScrollableScrollPhysics`）：
              // `Scrollable._shouldUpdatePosition()` 只比较 physics 的 runtimeType，
              // 类型一变就销毁 ScrollPosition 重建一个，PageView 的子项跟着重新挂载，
              // `PhotoStage._sharpReady` 与高清图的 `_shown` 归零 → 画面瞬间退回
              // 「底图 + 40% 黑蒙版」（实测亮度正好掉到 0.60 倍）再 220ms 淡入，
              // 观感就是 pin / 取消 pin 时黑一下。改用 IgnorePointer 摘手势，
              // 树结构不变、图片层一帧都不重画。
              IgnorePointer(
                ignoring: _pinned,
                child: PageView.builder(
                  controller: _pageController,
                  onPageChanged: _onPageChanged,
                  // 末尾恒留一格「正在取下一段」：流是没有尽头的，滑到底就发
                  // 下一次请求，而不是把 itemCount 定死（那样会划不动）。
                  itemCount: _controller.items.length + 1,
                  itemBuilder: (context, i) {
                    if (i >= _controller.items.length) {
                      // 尾页只取一次：服务端回空页时列表长度不变，若每次重建
                      // 都触发取图，就成了对着同一个空段空转轮询。
                      if (_tailFetchedAt != _controller.items.length) {
                        _tailFetchedAt = _controller.items.length;
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => _requestMore(),
                        );
                      }
                      // 取失败了就别让这一格永远转圈：给个能点的重试。
                      final failed =
                          _controller.error != null && !_controller.isLoading;
                      return failed
                          ? _FetchingMore(
                              onRetry: () {
                                _tailFetchedAt = -1;
                                _requestMore();
                              },
                            )
                          : const _FetchingMore();
                    }
                    final brief = _controller.items[i];
                    return TransitionedPage(
                      controller: _pageController,
                      index: i,
                      effect: ref.watch(
                        appSettingsProvider.select(
                          (settings) => settings.transitionEffect,
                        ),
                      ),
                      child: PhotoStage(
                        key: ValueKey(brief.id),
                        brief: brief,
                        client: _client,
                        thumbSize: browseThumbSize(context, thumbLevel),
                        onToggleLike: () => _toggleLike(brief),
                        onAdvance: () => _goTo(i + 1),
                        onOpenDetail: () => _openDetail(brief),
                        onToggleChrome: _toggleChrome,
                        // 只有当前页的首帧才用来撤掉等待版式（相邻页也会被预先构建）。
                        onFirstFrame: i == index ? _markFirstFrame : null,
                        onBackdropFrame: i == index ? _markBackdropFrame : null,
                      ),
                    );
                  },
                ),
              ),
              // 固定后 PageView 不再收手势（上面那层 IgnorePointer），
              // 点按显隐界面 / 双击喜欢 / 长按详情改由这层接管——
              // 不然固定后连「点一下把界面叫出来」都做不到。
              // 这层始终在树上，只用 ignoring 开关，避免增删子节点导致重排。
              IgnorePointer(
                ignoring: !_pinned,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggleChrome,
                  onDoubleTap: () => _toggleLike(_controller.items[index]),
                  onLongPress: () => _openDetail(_controller.items[index]),
                ),
              ),
              _ToastLayer(toast: _toast, visible: _toastVisible),
              _Chrome(
                visible: _chromeVisible,
                pinned: _pinned,
                controller: _controller,
                brief: _controller.items[index],
                index: index,
                healthy: _healthy,
                onRefresh: _restart,
                onTogglePin: _togglePin,
                onLike: () => _toggleLike(_controller.items[index]),
                onDislike: () => _toggleDislike(_controller.items[index]),
                onOpenZoom: () => _openZoom(_controller.items[index]),
                onOpenDetail: () => _openDetail(_controller.items[index]),
                onImageSearch: () => _openImageSearch(_controller.items[index]),
                onAddToCollection: () =>
                    _addToCollection(_controller.items[index]),
              ),
              // 沉浸观看时也要能看出「已固定」并一键解除。
              if (_pinned && !_chromeVisible)
                Positioned(
                  top: 12,
                  right: 16,
                  child: SafeArea(child: _PinBadge(onTap: _togglePin)),
                ),
              // 屏幕右侧**中部**的锁图标（不是右上角工具栏）：界面可见时是
              // 「进入锁定」的入口；锁定后界面全隐，它亮 [_lockBadgeStay] 再
              // 自动淡出，点一下画面会立刻再亮一次，点图标本身才解锁。
              // 常驻渲染、只用 opacity 开关：跟着界面一起淡，不会「啪」地消失。
              // 用 Align 而不是铺满的点击层——图标以外的手势照旧穿透到画面。
              Positioned.fill(
                child: IgnorePointer(
                  // 不可见时不接收点击，让下面的画面层接住「点一下唤出图标」。
                  ignoring: !lockBadgeShown,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: AnimatedOpacity(
                          key: lockBadgeKey,
                          opacity: lockBadgeShown ? 1 : 0,
                          duration: _lockBadgeFade,
                          child: _LockBadge(
                            locked: _locked,
                            onTap: _locked ? _unlockChrome : _lockChrome,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // 首张高清图出来之前盖住深色 viewer 底：版式与启动页完全一致，
              // 视觉上只是文案从「正在读取本地配置」换成「正在取图」。
              if (_splashVisible)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: _splashOpacity == 0,
                    child: AnimatedOpacity(
                      opacity: _splashOpacity,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      child: const BrandLoading(message: '正在取图…'),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// 常驻的「已固定」角标：即使界面隐藏也可见、可点。
class _PinBadge extends StatelessWidget {
  const _PinBadge({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.pin, size: 15, color: AppColors.pink),
              SizedBox(width: 7),
              Text(
                '已固定 · 点按取消',
                style: TextStyle(color: Colors.white, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 锁定全屏时常驻的解锁角标：界面全隐，只有它在右侧可点。
/// 屏幕右侧中部的锁图标：未锁定时是「进入锁定」的入口，锁定后变成「解锁」。
class _LockBadge extends StatelessWidget {
  const _LockBadge({required this.locked, required this.onTap});

  final bool locked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: locked ? '解除锁定 · 留在全屏浏览' : '锁定全屏 · 点按不再唤出界面',
      child: Material(
        color: Colors.black.withValues(alpha: 0.55),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Icon(
              locked ? LucideIcons.lock : LucideIcons.lockOpen,
              size: 20,
              color: locked ? AppColors.accent : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

/// 一条瞬时不打断画面的提示（收藏 / 固定 …）。
class _ToastData {
  const _ToastData(this.text, this.icon, this.color);

  final String text;
  final IconData icon;
  final Color color;
}

/// 收藏 / 固定等操作的瞬时提示：沉浸观看时不打断画面。
class _ToastLayer extends StatelessWidget {
  const _ToastLayer({required this.toast, required this.visible});

  final _ToastData? toast;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    final data = toast;
    if (data == null) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 96,
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.62),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: data.color.withValues(alpha: 0.38)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(data.icon, size: 16, color: data.color),
                  const SizedBox(width: 8),
                  Text(
                    data.text,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Chrome extends ConsumerWidget {
  const _Chrome({
    required this.visible,
    required this.pinned,
    required this.controller,
    required this.brief,
    required this.index,
    required this.healthy,
    required this.onRefresh,
    required this.onTogglePin,
    required this.onLike,
    required this.onDislike,
    required this.onOpenZoom,
    required this.onOpenDetail,
    required this.onImageSearch,
    required this.onAddToCollection,
  });

  final bool visible;
  final bool pinned;
  final BrowseController controller;
  final ImageBrief brief;
  final int index;
  final bool? healthy;
  final VoidCallback onRefresh;
  final VoidCallback onTogglePin;
  final VoidCallback onLike;
  final VoidCallback onDislike;

  /// 弹出可缩放的浏览窗口。
  final VoidCallback onOpenZoom;
  final VoidCallback onOpenDetail;
  final VoidCallback onImageSearch;

  /// 把当前这张加入某个图集。
  final VoidCallback onAddToCollection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 只看这张图的标记，别处改了会立刻反映到按钮与角标。
    final feedback = ref.watch(
      feedbackProvider.select((marks) => marks[brief.id]),
    );

    return AnimatedOpacity(
      key: chromeKey,
      opacity: visible ? 1 : 0,
      duration: const Duration(milliseconds: 180),
      child: Stack(
        children: [
          // 背景遮罩单独一层且不吃手势（DecoratedBox 会吸收命中），
          // 这样界面显示时点空白处仍能切回「沉浸观看」。
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xCC000000),
                      Color(0x00000000),
                      Color(0x00000000),
                      Color(0xCC000000),
                    ],
                    stops: [0, 0.22, 0.68, 1],
                  ),
                ),
              ),
            ),
          ),
          IgnorePointer(
            ignoring: !visible,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              child: SafeArea(
                child: Column(
                  children: [
                    Row(
                      children: [
                        // 设置入口只在左侧导航里（浏览页不再重复一个图标）。
                        _Pill(
                          icon: LucideIcons.crop,
                          label: describeOrientations(controller.orientations),
                        ),
                        const SizedBox(width: 8),
                        _Pill(
                          icon: LucideIcons.library,
                          label:
                              '${index + 1}/${controller.items.length}'
                              '${controller.roundTotal > 0 ? ' · 池 ${controller.roundTotal}' : ''}',
                        ),
                        const Spacer(),
                        if (healthy == false)
                          const _Pill(
                            icon: LucideIcons.cloudOff,
                            label: '服务未连接',
                            danger: true,
                          ),
                        const SizedBox(width: 8),
                        IconButton(
                          onPressed: onTogglePin,
                          icon: Icon(
                            pinned ? LucideIcons.pin : LucideIcons.pinOff,
                          ),
                          color: pinned ? AppColors.pink : Colors.white,
                          tooltip: pinned ? '取消固定' : '固定当前图片',
                        ),
                        IconButton(
                          onPressed: onOpenDetail,
                          icon: const Icon(LucideIcons.info),
                          color: Colors.white,
                          tooltip: '详情',
                        ),
                        IconButton(
                          onPressed: onRefresh,
                          icon: const Icon(LucideIcons.refreshCw),
                          color: Colors.white,
                          tooltip: '清空重看',
                        ),
                      ],
                    ),
                    const Spacer(),
                    _InfoLine(text: _describe(brief), feedback: feedback),
                    const SizedBox(height: 10),
                    // 五个按钮作为一个整体居中，按钮之间距离一致；
                    // 两侧留白不参与均分（spaceEvenly 会把首尾间距也拉开，看起来偏散）。
                    // 排列：喜欢 / 不喜欢 / 浏览 / 图搜图 / 加入图集。
                    // 「下一张」已去掉——左右滑动本来就能翻页，按钮里再放一个是重复入口。
                    Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _CircleAction(
                            icon: LucideIcons.thumbsUp,
                            label: feedback == FeedbackType.like
                                ? '取消喜欢'
                                : '喜欢',
                            color: AppColors.like,
                            active: feedback == FeedbackType.like,
                            onPressed: onLike,
                          ),
                          const SizedBox(width: _actionGap),
                          _CircleAction(
                            icon: LucideIcons.thumbsDown,
                            label: feedback == FeedbackType.dislike
                                ? '取消不喜欢'
                                : '不喜欢',
                            color: _dislikeLit,
                            active: feedback == FeedbackType.dislike,
                            onPressed: onDislike,
                          ),
                          const SizedBox(width: _actionGap),
                          _CircleAction(
                            icon: LucideIcons.zoomIn,
                            label: '浏览',
                            color: Colors.white,
                            onPressed: onOpenZoom,
                          ),
                          const SizedBox(width: _actionGap),
                          _CircleAction(
                            icon: LucideIcons.scan,
                            label: '图搜图',
                            color: AppColors.accent,
                            onPressed: onImageSearch,
                          ),
                          const SizedBox(width: _actionGap),
                          _CircleAction(
                            icon: LucideIcons.folderPlus,
                            label: '加入图集',
                            color: AppColors.pink,
                            onPressed: onAddToCollection,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      controller.isLoading
                          ? '正在补充更多图片…'
                          : pinned
                          ? '已固定这张 · 取消固定后继续自动换图'
                          : '双击喜欢 · 左滑下一张 · 右滑上一张 · 点按隐藏界面',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.5),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _describe(ImageBrief brief) {
    final parts = <String>[
      '#${brief.id}',
      brief.orientation,
      brief.dimensionLabel,
      brief.fileSizeLabel,
      brief.ext.toUpperCase(),
      if (brief.isAnimated) '动图',
    ];
    return parts.where((p) => p.isNotEmpty).join(' · ');
  }
}

class _InfoLine extends StatelessWidget {
  const _InfoLine({required this.text, this.feedback});

  final String text;
  final FeedbackType? feedback;

  @override
  Widget build(BuildContext context) {
    final (badge, badgeColor) = switch (feedback) {
      FeedbackType.like => ('已喜欢', AppColors.like),
      FeedbackType.dislike => ('不喜欢', AppColors.dislike),
      null => (null, Colors.white),
    };
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.82),
              fontSize: 13,
            ),
          ),
        ),
        if (badge != null) ...[
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 用图标而不是 emoji，避免和提示条里的心重复。
                Icon(
                  feedback == FeedbackType.like
                      ? LucideIcons.heart
                      : LucideIcons.thumbsDown,
                  size: 12,
                  color: badgeColor,
                ),
                const SizedBox(width: 5),
                Text(
                  badge,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.label, this.danger = false});

  final IconData icon;
  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? const Color(0xFFFCA5A5) : Colors.white;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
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

class _CircleAction extends StatelessWidget {
  const _CircleAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.color,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final Color color;
  final bool active;

  @override
  Widget build(BuildContext context) {
    // 整列都能点：图标走 InkWell（有水波），文字单独补一层手势，
    // 否则用户点下面的说明文字会没反应。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: active
                ? color.withValues(alpha: 0.32)
                : Colors.white.withValues(alpha: 0.14),
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Icon(
                  icon,
                  color: active ? color : Colors.white,
                  size: 26,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.66),
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

class _FetchingMore extends StatelessWidget {
  const _FetchingMore({this.onRetry});

  /// 取失败时的重试回调；为空 = 还在取，只显示转圈。
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final retry = onRetry;
    if (retry == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white54),
      );
    }
    return Center(
      child: TextButton.icon(
        onPressed: retry,
        icon: const Icon(LucideIcons.refreshCw, size: 18),
        label: const Text('取图失败 · 点一下重试'),
        style: TextButton.styleFrom(foregroundColor: Colors.white70),
      ),
    );
  }
}

class _FullScreenStatus extends StatelessWidget {
  const _FullScreenStatus({
    required this.controller,
    required this.healthy,
    required this.onOpenSettings,
    required this.onRediscover,
  });

  final BrowseController controller;
  final bool? healthy;
  final VoidCallback onOpenSettings;
  final VoidCallback onRediscover;

  @override
  Widget build(BuildContext context) {
    final error = controller.error;

    // 拉第一批图同样是一小段等待：沿用启动页的浅色版式，
    // 免得启动页（浅）→ 这里（深色空屏）→ 底图 → 高清图，一路闪三次。
    if (controller.isLoading) {
      return const BrandLoading(message: '正在取图…');
    }

    final Widget body;
    if (error != null) {
      // 网络错误才给「重新发现」：换 IP 的场景值得去配对页人工挑节点，
      // 业务错误（500 等）重试/看日志才有意义。
      body = _Hint(
        icon: LucideIcons.cloudOff,
        title: error.isNetworkIssue ? '无法连接后端服务' : '取图失败（${error.code}）',
        message: error.message,
        onRetry: controller.loadMore,
        onOpenSettings: onOpenSettings,
        onRediscover: error.isNetworkIssue ? onRediscover : null,
      );
    } else {
      body = _Hint(
        icon: LucideIcons.imageOff,
        title: '当前方向没有可推荐的图片',
        message: healthy == false ? '后端未连接' : '换个方向或稍后再试',
        onRetry: controller.refresh,
        onOpenSettings: onOpenSettings,
      );
    }
    return SafeArea(child: Center(child: body));
  }
}

class _Hint extends StatelessWidget {
  const _Hint({
    required this.icon,
    required this.title,
    required this.message,
    required this.onRetry,
    required this.onOpenSettings,
    this.onRediscover,
  });

  final IconData icon;
  final String title;
  final String message;
  final VoidCallback onRetry;
  final VoidCallback onOpenSettings;

  /// 非 null 时显示「重新发现」按钮（仅网络错误场景传入）。
  final VoidCallback? onRediscover;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 52, color: Colors.white38),
          const SizedBox(height: 18),
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white60, fontSize: 13),
          ),
          const SizedBox(height: 22),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(LucideIcons.refreshCw),
                label: const Text('重试'),
              ),
              if (onRediscover != null)
                OutlinedButton.icon(
                  onPressed: onRediscover,
                  icon: const Icon(LucideIcons.radar),
                  label: const Text('重新发现'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: Colors.transparent,
                    side: const BorderSide(color: Colors.white38),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: onOpenSettings,
                icon: const Icon(LucideIcons.slidersHorizontal),
                label: const Text('设置'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.transparent,
                  side: const BorderSide(color: Colors.white38),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
