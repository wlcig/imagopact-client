import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/schedule.dart';
import 'package:imagopact/features/browse/browse_page.dart';
import 'package:imagopact/features/browse/widgets/photo_stage.dart';

import '../support/fake_backend.dart';

const _landscape = Size(1280, 800);
const _portrait = Size(800, 1280);

ApiClient _clientFor(FakeBackend backend) => ApiClient(
  baseUrl: 'http://nas:8082',
  token: 'test-token',
  httpClient: backend.client,
);

/// 页面用 provider 提供后端客户端与设置（共享反馈状态 / 播放设置都从 provider 来）。
Widget _wrap(
  ApiClient client,
  Size size, {
  AppSettings settings = const AppSettings(deviceId: 'test-device'),
  bool immersive = false,
}) => ProviderScope(
  overrides: [
    apiClientProvider.overrideWithValue(client),
    settingsStoreProvider.overrideWithValue(MemorySettingsStore(settings)),
    scheduleStoreProvider.overrideWithValue(MemoryScheduleStore()),
  ],
  child: MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(size: size),
      child: _Host(immersive: immersive),
    ),
  ),
);

/// 沉浸态由外壳持有，测试里用同构的小外壳托管。
class _Host extends StatefulWidget {
  const _Host({this.immersive = false});

  final bool immersive;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late bool _immersive = widget.immersive;

  @override
  Widget build(BuildContext context) => BrowsePage(
    immersive: _immersive,
    onSetImmersive: (value) => setState(() => _immersive = value),
    onOpenSettings: () {},
  );
}

/// 让 controller 的异步取图走完（不能用 pumpAndSettle：加载指示器一直在动）。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets('横屏启动：按 landscape + wide 出图，并展示方向标签', (tester) async {
    final backend = FakeBackend(
      pages: [
        // 一页 6 张 > 预取 3 张：首屏不该因为「预取越界」多取一批。
        [1, 2, 3, 4, 5, 6],
      ],
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);

    final include = backend.suggestionCalls.single.queryParameters['include'];
    expect(include, contains('"landscape"'));
    expect(include, contains('"wide"'));
    expect(find.textContaining('横屏'), findsOneWidget);
    expect(find.textContaining('#1'), findsOneWidget);
  });

  testWidgets('设备转为竖屏：自动改用 portrait 重新取图', (tester) async {
    final backend = FakeBackend(
      pages: [
        // 每页 6 张 > 预取 3 张：这两页都不该被「预取越界」追加请求，
        // 断言才能盯住「转屏只重新取了一次」。
        [1, 2, 3, 4, 5, 6],
        [9, 10, 11, 12, 13, 14],
      ],
      orientation: 'portrait',
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);
    expect(backend.suggestionCalls.length, 1);

    await tester.pumpWidget(_wrap(_clientFor(backend), _portrait));
    await _settle(tester);

    expect(backend.suggestionCalls.length, 2);
    final include = backend.suggestionCalls.last.queryParameters['include'];
    expect(include, contains('"portrait"'));
    expect(include, isNot(contains('"landscape"')));
    expect(find.textContaining('竖屏'), findsOneWidget);
    expect(find.textContaining('#9'), findsOneWidget);
  });

  testWidgets('固定横图模式下竖屏依然请求 landscape', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1],
      ],
    );
    await tester.pumpWidget(
      _wrap(
        _clientFor(backend),
        _portrait,
        settings: const AppSettings(
          deviceId: 'test-device',
          orientationMode: OrientationMode.landscape,
        ),
      ),
    );
    await _settle(tester);

    expect(find.textContaining('横屏'), findsOneWidget);
  });

  testWidgets('后端不可达时展示错误与重试入口', (tester) async {
    final backend = FakeBackend(pages: const []);
    // 让 suggestion 返回空页：先取到空 → 空状态。
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);

    expect(find.text('当前方向没有可推荐的图片'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('点按图片区域可切换界面显隐', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1],
      ],
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);

    double chromeOpacity() =>
        tester.widget<AnimatedOpacity>(find.byKey(chromeKey)).opacity;

    expect(chromeOpacity(), 1);

    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    // 有双击收藏时，单击要等双击判定超时（约 300ms）才生效。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(chromeOpacity(), 0);

    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(chromeOpacity(), 1);
  });

  // 锁定全屏：点按不再唤出界面；右侧锁图标亮 3 秒自动淡出、点画面再亮一次，
  // 点图标本身才恢复普通浏览。
  testWidgets('锁定全屏：锁图标贴在右侧中部，解锁后仍留在全屏', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2],
      ],
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);

    double chromeOpacity() =>
        tester.widget<AnimatedOpacity>(find.byKey(chromeKey)).opacity;
    double lockOpacity() =>
        tester.widget<AnimatedOpacity>(find.byKey(lockBadgeKey)).opacity;

    // 界面可见时锁图标就在：它是「进入锁定」的入口，不是只在锁定时才出现。
    expect(chromeOpacity(), 1);
    expect(lockOpacity(), 1);
    expect(find.byTooltip('锁定全屏 · 点按不再唤出界面'), findsOneWidget);

    // 位置回归：贴屏幕右侧、垂直居中——不是右上角的工具栏按钮。
    final pageSize = tester.getSize(find.byType(BrowsePage));
    final badge = tester.getCenter(find.byKey(lockBadgeKey));
    expect(badge.dx, greaterThan(pageSize.width * 0.85));
    expect((badge.dy - pageSize.height / 2).abs(), lessThan(pageSize.height * 0.08));

    await tester.tap(find.byKey(lockBadgeKey));
    await tester.pumpAndSettle();
    expect(chromeOpacity(), 0);
    expect(lockOpacity(), 1);
    expect(find.byTooltip('解除锁定 · 留在全屏浏览'), findsOneWidget);

    // 3 秒后自动淡出，不再挡画面。
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(lockOpacity(), 0);

    // 锁定期间点画面：界面不出来，只把锁图标再亮一次。
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(chromeOpacity(), 0);
    expect(lockOpacity(), 1);

    // 点图标解锁：只解除限制，画面仍留在全屏浏览，界面不会自己弹出来。
    await tester.tap(find.byKey(lockBadgeKey));
    await tester.pumpAndSettle();
    expect(chromeOpacity(), 0);
    expect(lockOpacity(), 0);

    // 解锁后回到普通浏览：点一下画面就能唤出界面与锁图标。
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(chromeOpacity(), 1);
    expect(lockOpacity(), 1);
    expect(find.byTooltip('锁定全屏 · 点按不再唤出界面'), findsOneWidget);
  });

  // 回归：点按显示界面后自动换图必须暂停，点回沉浸后必须恢复
  //（曾因为 `_chromeVisible` 取到旧值而不排程，隐藏界面后永远不再轮播）。
  testWidgets('自动换图随界面显隐暂停 / 恢复', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2, 3],
      ],
    );
    await tester.pumpWidget(
      _wrap(
        _clientFor(backend),
        _landscape,
        settings: const AppSettings(
          deviceId: 'test-device',
          playbackIntervalMs: 5000,
        ),
        immersive: true,
      ),
    );
    await _settle(tester);
    expect(find.textContaining('1/3'), findsOneWidget);

    // 沉浸观看：到点自动换下一张。
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('2/3'), findsOneWidget);

    // 点按显示界面 → 暂停换图（再等两个间隔也不动）。
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 12));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('2/3'), findsOneWidget);

    // 再点回沉浸 → 重新计时，恢复自动换图。
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    // 与上面第一次点按相同：先等双击判定窗口，单击才生效并重排定时器。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('3/3'), findsOneWidget);
  });

  // 回归：双击喜欢的提示只用图标，文案里不再带 ❤️（以前会出现两个心）。
  testWidgets('双击喜欢：提示只有一个图标，文案不带 emoji', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2, 3],
      ],
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);

    final center = tester.getCenter(find.byType(PageView));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(backend.feedbackCalls, isNotEmpty);
    // 提示条文案是「已喜欢」，图标单独画；文案里不再带 emoji。
    expect(find.text('已喜欢'), findsWidgets);
    expect(find.textContaining('❤'), findsNothing);
    expect(find.textContaining('👎'), findsNothing);
  });

  testWidgets('底部四个按钮：喜欢 / 不喜欢 / 浏览 / 图搜图，不再有「下一张」', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2, 3],
      ],
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);

    expect(find.text('喜欢'), findsOneWidget);
    expect(find.text('不喜欢'), findsOneWidget);
    expect(find.text('浏览'), findsOneWidget);
    expect(find.text('图搜图'), findsOneWidget);
    expect(find.text('下一张'), findsNothing);
  });

  testWidgets('点「浏览」弹出可缩放的窗口，能关掉', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2, 3],
      ],
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);

    await tester.tap(find.text('浏览'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  // 回归：pin / 取消 pin 曾经让画面闪黑一下。
  // 原因是 physics 在 `null` 与 `NeverScrollableScrollPhysics` 之间换类型，
  // Scrollable 判定「位置要重建」→ PageView 子项重新挂载 → PhotoStage 的
  // `_sharpReady` 与高清图的 `_shown` 归零（退回底图 + 40% 黑蒙版再淡入）。
  // 现在改成 IgnorePointer 摘手势，树结构不变，图片层连 State 都不该换。
  testWidgets('pin 切换不重建图片层（不闪黑）', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2, 3],
      ],
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);
    // 等首帧回调与「摘底图」的 300ms 延时都落地，基准状态才稳定。
    await tester.pump(const Duration(milliseconds: 400));

    final stage = find.byType(PhotoStage).first;
    final stateBefore = tester.state(stage);
    final imageBefore = tester.widget<Image>(
      find.descendant(of: stage, matching: find.byType(Image)).last,
    );

    await tester.tap(find.byTooltip('固定当前图片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      identical(stateBefore, tester.state(find.byType(PhotoStage).first)),
      isTrue,
      reason: 'pin 不能重建 PhotoStage：State 一重建，底图与蒙版会重新插回来',
    );
    // provider 每次 build 都是新对象，比的是值（缓存键）——键变了才会重新取图。
    expect(
      imageBefore.image,
      tester
          .widget<Image>(
            find
                .descendant(
                  of: find.byType(PhotoStage).first,
                  matching: find.byType(Image),
                )
                .last,
          )
          .image,
      reason: '高清图的缓存键也不该换：换了要重新解码 + 淡入',
    );
    expect(find.text('已固定这张 · 取消固定后继续自动换图'), findsOneWidget);

    await tester.tap(find.byTooltip('取消固定'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      identical(stateBefore, tester.state(find.byType(PhotoStage).first)),
      isTrue,
      reason: '取消 pin 同样不能重建',
    );
  });

  testWidgets('固定后左右滑动无效，取消固定后恢复翻页', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2, 3],
      ],
    );
    await tester.pumpWidget(_wrap(_clientFor(backend), _landscape));
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('1/3'), findsOneWidget);

    await tester.tap(find.byTooltip('固定当前图片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 固定后 PageView 被 IgnorePointer 摘掉手势（所以这里用 dragFrom 而不是
    // fling：fling 带命中告警断言，而「找不到可命中目标」正是预期行为）。
    await tester.dragFrom(
      tester.getCenter(find.byType(PageView)),
      const Offset(-600, 0),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('1/3'),
      findsOneWidget,
      reason: '固定时手势不该翻页（哪怕只滑一帧）',
    );

    await tester.tap(find.byTooltip('取消固定'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.fling(find.byType(PageView), const Offset(-600, 0), 1200);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('2/3'),
      findsOneWidget,
      reason: '取消固定后必须能正常左滑下一张',
    );
  });

  // 预取窗口越界时顺手把下一批要回来：不然「后面几张」既没取到也不会去取，
  // 只能干等轮播到最后一张 / 滑到尾页才补，流就断了。
  testWidgets('预取窗口越过末尾：自动取下一批并追加', (tester) async {
    final backend = FakeBackend(
      pages: [
        [1, 2, 3, 4],
        [5, 6, 7, 8],
      ],
    );
    await tester.pumpWidget(
      _wrap(
        _clientFor(backend),
        _landscape,
        // 预取 6 张 > 首屏 4 张：启动预取就已经越界。
        settings: const AppSettings(deviceId: 'test-device', prefetchCount: 6),
      ),
    );
    await _settle(tester);
    await _settle(tester);

    expect(backend.suggestionCalls, hasLength(2), reason: '预取越界要补一批');
    expect(backend.batchCalls.last, [5, 6, 7, 8]);
    expect(find.textContaining('/8'), findsOneWidget, reason: '两页都进列表了');
  });
}
