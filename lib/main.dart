import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import 'app.dart';
import 'core/app_settings.dart';
import 'core/providers.dart';
import 'core/schedule.dart';
import 'core/theme.dart';
import 'widgets/brand_loading.dart';

/// 启动流程拆成两步：
/// 1. 立刻 `runApp`，先画出品牌启动页（不再是原生白屏干等）；
/// 2. 本地配置 / 调度状态在后台并行准备，就绪后再挂上真正的 App。
///
/// 之前是所有存储都在 `runApp` 之前 `await`（Hive init → settings box →
/// 安全存储读 Token → schedule box，四步串行），这期间一帧都没有，
/// 原生启动背景又是纯白，于是就是「较长一段白屏」。
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  _configureImageCache();
  // 逐帧耗时探针，排查卡顿用。默认关闭（构建期常量，关掉时这段代码不产生任何开销）：
  //   flutter build apk --profile --dart-define=frameStats=true
  //   adb logcat | grep FRAME
  // total 是含等 vsync 的总时长，真正要盯的是 build（UI 线程）与 raster（GPU/光栅线程）。
  // ignore: dead_code
  if (const bool.fromEnvironment('frameStats')) {
    WidgetsBinding.instance.addTimingsCallback((timings) {
      for (final t in timings) {
        final total = t.totalSpan.inMicroseconds / 1000;
        final build = t.buildDuration.inMicroseconds / 1000;
        final raster = t.rasterDuration.inMicroseconds / 1000;
        debugPrint(
          'FRAME total=${total.toStringAsFixed(1)} '
          'build=${build.toStringAsFixed(1)} '
          'raster=${raster.toStringAsFixed(1)}',
        );
      }
    });
  }
  runApp(BootstrapGate(bootstrap: _bootstrap()));
}

/// 全局图片缓存上限 + 内存压力处理。
///
/// Flutter 默认是 100MB / 1000 项。浏览页 1600 档单张解码约 7MB，也就是说
/// 只装得下十几张；一次进详情页（原图更大）就能把它整个冲空，之后翻页
/// 每张都要重新下载解码。这里收到 64MB —— 配合详情页/缩放窗把原图夹到
/// 2560、标签与图集网格按格子宽度解码，单张都小了一个量级，64MB 反而更耐用。
///
/// 内存压力回调必须挂在**根级**：原来只在浏览页注册，用户在标签页 / 图集页
/// 遇到内存压力时，那些页面解码出来的大图不会被释放。
void _configureImageCache() {
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSizeBytes = 64 << 20;
  // 项数上限只约束小图；大图由字节上限管。压低项数避免缓存被大量
  // 几十 KB 的碎图占满索引位，把真正要复用的图挤出去。
  cache.maximumSize = 120;
  WidgetsBinding.instance.addObserver(const _ImageCachePressureReliever());
}

class _ImageCachePressureReliever with WidgetsBindingObserver {
  const _ImageCachePressureReliever();

  @override
  void didHaveMemoryPressure() {
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    // clear() 不动「还被 Image 挂着」的 live 图，压力大时这些才是大头。
    cache.clearLiveImages();
  }
}

/// 启动期准备好的本地状态。
class Bootstrap {
  const Bootstrap({required this.settings, required this.schedule});

  final SettingsStore settings;
  final ScheduleStore schedule;
}

Future<Bootstrap> _bootstrap() async {
  try {
    // Hive 只初始化一次，之后两个 box 并行打开（原来是串行）。
    await Hive.initFlutter();
  } on Object catch (error, stack) {
    debugPrint('Hive 初始化失败，降级为内存存储：$error\n$stack');
    return Bootstrap(
      settings: MemorySettingsStore(),
      schedule: MemoryScheduleStore(),
    );
  }

  final (settings, schedule) = await (_openSettings(), _openSchedule()).wait;
  return Bootstrap(settings: settings, schedule: schedule);
}

Future<SettingsStore> _openSettings() async {
  try {
    return await HiveSettingsStore.open(initHive: false);
  } on Object catch (error, stack) {
    // 本地存储不可用时降级为内存配置，至少让用户能进入设置页填地址。
    debugPrint('本地配置读取失败，降级为内存存储：$error\n$stack');
    return MemorySettingsStore();
  }
}

Future<ScheduleStore> _openSchedule() async {
  try {
    return await ScheduleStore.open();
  } on Object catch (error) {
    debugPrint('调度状态读取失败，降级为内存存储：$error');
    return MemoryScheduleStore();
  }
}

/// 启动门：先启动页，就绪后换成真正的应用。
class BootstrapGate extends StatefulWidget {
  const BootstrapGate({super.key, required this.bootstrap});

  final Future<Bootstrap> bootstrap;

  @override
  State<BootstrapGate> createState() => _BootstrapGateState();
}

class _BootstrapGateState extends State<BootstrapGate> {
  Bootstrap? _ready;

  @override
  void initState() {
    super.initState();
    // _bootstrap 内部已逐段兜底，这里的 onError 只是最后一道保险。
    widget.bootstrap.then<void>(
      (value) {
        if (mounted) setState(() => _ready = value);
      },
      onError: (Object error, StackTrace stack) {
        debugPrint('启动准备失败，降级为内存存储：$error\n$stack');
        if (!mounted) return;
        setState(
          () => _ready = Bootstrap(
            settings: MemorySettingsStore(),
            schedule: MemoryScheduleStore(),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _ready;
    if (ready == null) return const _SplashApp();
    return ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(ready.settings),
        scheduleStoreProvider.overrideWithValue(ready.schedule),
      ],
      child: const ImagopactApp(),
    );
  }
}

/// 启动页：与正式界面同一套主题，避免切进来时闪一下。
class _SplashApp extends StatelessWidget {
  const _SplashApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'imagopact',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: const _SplashPage(),
    );
  }
}

class _SplashPage extends StatelessWidget {
  const _SplashPage();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: AppColors.background,
      // 与浏览页「首次取图」共用同一套版式，换到取图阶段不会再闪一下深色底。
      body: BrandLoading(message: '正在读取本地配置…'),
    );
  }
}
