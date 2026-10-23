import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:imagopact/core/schedule.dart';
import 'package:imagopact/models/holiday.dart';

/// 休眠调度（前端需求 8 的端侧部分）：默认规则、可自定义规则、条件重叠取优先级、
/// 节假日判定与降级。执行靠 root 命令，这里用假执行器记录「到底发了哪条命令」。
class _FakeExecutor implements ScheduleExecutor {
  _FakeExecutor({this.root = true, this.ok = true});

  bool root;
  bool ok;
  final List<String> commands = [];
  int probes = 0;

  @override
  Future<ScheduleExecResult> probeRoot() async {
    probes++;
    return ScheduleExecResult(root, root ? 'uid=0(root)' : 'Permission denied');
  }

  @override
  Future<ScheduleExecResult> sleep() async {
    commands.add('sleep');
    return ScheduleExecResult(ok, ok ? '' : 'boom');
  }

  @override
  Future<ScheduleExecResult> wake() async {
    commands.add('wake');
    return ScheduleExecResult(ok, ok ? '' : 'boom');
  }

  @override
  Future<ScheduleExecResult> keepAwake(bool on) async {
    commands.add('keepAwake($on)');
    return ScheduleExecResult(ok, ok ? '' : 'boom');
  }

  @override
  Future<ScheduleExecResult> setBrightness(int percent) async {
    commands.add('brightness($percent)');
    return ScheduleExecResult(ok, ok ? '' : 'boom');
  }

  /// 模拟设备当前亮度（`mode\nraw`）；null = 读不到。
  String? brightnessState = '1\n180';

  @override
  Future<ScheduleExecResult> getBrightness() async {
    commands.add('getBrightness');
    final state = brightnessState;
    if (state == null) return const ScheduleExecResult(true, 'null\nnull');
    return ScheduleExecResult(true, state);
  }

  @override
  Future<ScheduleExecResult> restoreBrightness(
    int rawValue,
    bool autoMode,
  ) async {
    commands.add('restoreBrightness($rawValue, auto=$autoMode)');
    brightnessState = '${autoMode ? 1 : 0}\n$rawValue';
    return ScheduleExecResult(ok, ok ? '' : 'boom');
  }
}

/// 2026-10-21 是周三，2026-10-24 是周六。
DateTime _at(int year, int month, int day, int hour, [int minute = 0]) =>
    DateTime(year, month, day, hour, minute);

void main() {
  group('默认规则', () {
    test('工作日：08:00–08:20 亮屏，08:20 起熄屏到 22:00', () {
      final wake = pickScheduleRule(_at(2026, 10, 21, 8), isFreeDay: false);
      expect(wake?.id, 'workday_awake_morning');
      expect(wake?.action, ScheduleAction.keepAwake);
      expect(
        pickScheduleRule(_at(2026, 10, 21, 8, 19), isFreeDay: false)?.id,
        'workday_awake_morning',
      );

      final sleep = pickScheduleRule(
        _at(2026, 10, 21, 8, 20),
        isFreeDay: false,
      );
      expect(sleep?.id, 'workday_sleep_day');
      expect(sleep?.action, ScheduleAction.sleep);
      expect(
        pickScheduleRule(_at(2026, 10, 21, 21, 59), isFreeDay: false)?.id,
        'workday_sleep_day',
      );
    });

    test('工作日：22:00 亮屏跨零点到 01:30', () {
      final night = pickScheduleRule(_at(2026, 10, 21, 22), isFreeDay: false);
      expect(night?.id, 'workday_awake_night');
      expect(night?.action, ScheduleAction.keepAwake);
      expect(night?.windowLabel, '22:00–01:30');
      expect(night?.windowLength, 3 * 60 + 30);
      expect(
        pickScheduleRule(_at(2026, 10, 21, 23, 45), isFreeDay: false)?.id,
        'workday_awake_night',
      );
      // 次日凌晨 01:29 仍在这条跨零点规则里。
      expect(
        pickScheduleRule(_at(2026, 10, 22, 1, 29), isFreeDay: false)?.id,
        'workday_awake_night',
      );
    });

    test('工作日：01:30 熄屏到 08:00', () {
      final rule = pickScheduleRule(_at(2026, 10, 21, 1, 30), isFreeDay: false);
      expect(rule?.id, 'workday_sleep_night');
      expect(rule?.action, ScheduleAction.sleep);
      expect(
        pickScheduleRule(_at(2026, 10, 21, 7, 59), isFreeDay: false)?.id,
        'workday_sleep_night',
      );
    });

    test('休息日：08:00 亮屏到次日 01:30，其余时间熄屏', () {
      expect(
        pickScheduleRule(_at(2026, 10, 24, 8), isFreeDay: true)?.id,
        'free_awake',
      );
      expect(
        pickScheduleRule(_at(2026, 10, 24, 12), isFreeDay: true)?.id,
        'free_awake',
      );
      expect(
        pickScheduleRule(_at(2026, 10, 24, 23, 59), isFreeDay: true)?.id,
        'free_awake',
      );
      expect(
        pickScheduleRule(_at(2026, 10, 25, 1, 29), isFreeDay: true)?.id,
        'free_awake',
      );

      final sleep = pickScheduleRule(_at(2026, 10, 25, 1, 30), isFreeDay: true);
      expect(sleep?.id, 'free_sleep');
      expect(sleep?.action, ScheduleAction.sleep);
      expect(
        pickScheduleRule(_at(2026, 10, 25, 7, 59), isFreeDay: true)?.id,
        'free_sleep',
      );
    });

    test('排班表铺满 24 小时：每分钟恰好命中一条，且两两不重叠', () {
      final day = DateTime(2026, 10, 21);
      for (final isFree in [false, true]) {
        final kind = isFree ? ScheduleDayKind.free : ScheduleDayKind.workday;
        final own = defaultScheduleRules
            .where((rule) => rule.dayKind == kind)
            .toList();
        for (var minute = 0; minute < 1440; minute++) {
          final moment = day.add(Duration(minutes: minute));
          final hits = own
              .where((rule) => rule.matches(moment, isFreeDay: isFree))
              .toList();
          expect(
            hits,
            hasLength(1),
            reason:
                '${isFree ? '休息日' : '工作日'} '
                '${ScheduleRule.timeLabel(minute)} 命中了 ${hits.length} 条：'
                '${hits.map((r) => r.id).join(',')}',
          );
        }
        for (var i = 0; i < own.length; i++) {
          for (var j = i + 1; j < own.length; j++) {
            expect(
              own[i].overlaps(own[j]),
              isFalse,
              reason: '${own[i].label} 与 ${own[j].label} 不该重叠',
            );
          }
        }
      }
    });

    test('会亮屏的动作包含「保持亮屏」（熄屏期间靠它排原生闹钟）', () {
      expect(ScheduleAction.wake.wakesScreen, isTrue);
      expect(ScheduleAction.keepAwake.wakesScreen, isTrue);
      expect(ScheduleAction.sleep.wakesScreen, isFalse);
      expect(ScheduleAction.brightness.wakesScreen, isFalse);
    });

    test('条件重叠时取优先级高的动作', () {
      const overlapping = <ScheduleRule>[
        ScheduleRule(
          id: 'low',
          label: '低优先级',
          dayKind: ScheduleDayKind.any,
          startMinute: 10 * 60,
          endMinute: 12 * 60,
          action: ScheduleAction.brightness,
          brightnessPercent: 80,
          priority: 10,
        ),
        ScheduleRule(
          id: 'high',
          label: '高优先级',
          dayKind: ScheduleDayKind.any,
          startMinute: 10 * 60,
          endMinute: 12 * 60,
          action: ScheduleAction.sleep,
          priority: 90,
        ),
      ];
      final rule = pickScheduleRule(
        _at(2026, 10, 21, 11),
        isFreeDay: false,
        rules: overlapping,
      );
      expect(rule?.id, 'high');
    });

    test('停用的规则不参与评估，空时间窗永远不命中', () {
      const disabled = ScheduleRule(
        id: 'off',
        label: '停用',
        dayKind: ScheduleDayKind.any,
        startMinute: 10 * 60,
        endMinute: 11 * 60,
        action: ScheduleAction.sleep,
        enabled: false,
      );
      expect(
        pickScheduleRule(
          _at(2026, 10, 21, 10, 30),
          isFreeDay: false,
          rules: const [disabled],
        ),
        isNull,
      );
      const empty = ScheduleRule(
        id: 'empty',
        label: '空窗口',
        dayKind: ScheduleDayKind.any,
        startMinute: 10 * 60,
        endMinute: 10 * 60,
        action: ScheduleAction.wake,
      );
      expect(empty.windowLength, 0);
      expect(
        pickScheduleRule(
          _at(2026, 10, 21, 10),
          isFreeDay: false,
          rules: const [empty],
        ),
        isNull,
      );
    });

    test('时间重叠判定：跨零点 / 同类日期 / 不同日期类型', () {
      ScheduleRule byId(String id) =>
          defaultScheduleRules.firstWhere((rule) => rule.id == id);
      final nightAwake = byId('workday_awake_night');
      final nightSleep = byId('workday_sleep_night');
      final workdaySleep = byId('workday_sleep_day');
      final freeAwake = byId('free_awake');

      expect(
        nightAwake.overlaps(nightSleep),
        isFalse,
        reason: '22:00–01:30 与 01:30–08:00 首尾相接，不该算重叠',
      );
      expect(
        workdaySleep.overlaps(freeAwake),
        isFalse,
        reason: '只有工作日和休息日同时命中才重叠',
      );

      // 跨零点的窗口要按「绕一圈」算：23:00–02:00 与 01:00–03:00 重叠。
      const lateNight = ScheduleRule(
        id: 'late',
        label: '跨零点',
        dayKind: ScheduleDayKind.any,
        startMinute: 23 * 60,
        endMinute: 2 * 60,
        action: ScheduleAction.sleep,
      );
      const earlyMorning = ScheduleRule(
        id: 'early',
        label: '凌晨',
        dayKind: ScheduleDayKind.workday,
        startMinute: 1 * 60,
        endMinute: 3 * 60,
        action: ScheduleAction.brightness,
        brightnessPercent: 30,
      );
      expect(lateNight.overlaps(earlyMorning), isTrue);
      expect(
        lateNight.overlaps(
          const ScheduleRule(
            id: 'late_morning',
            label: '三点后',
            dayKind: ScheduleDayKind.workday,
            startMinute: 3 * 60,
            endMinute: 5 * 60,
            action: ScheduleAction.brightness,
            brightnessPercent: 30,
          ),
        ),
        isFalse,
      );
    });

    test('规则 JSON 往返不丢字段', () {
      const rule = ScheduleRule(
        id: 'custom_1',
        label: '喝茶时间',
        dayKind: ScheduleDayKind.free,
        startMinute: 15 * 60 + 30,
        endMinute: 16 * 60,
        action: ScheduleAction.brightness,
        brightnessPercent: 65,
        priority: 30,
        description: '随手记',
        enabled: false,
      );
      final back = ScheduleRule.fromJson(rule.toJson());
      expect(back.id, rule.id);
      expect(back.label, rule.label);
      expect(back.dayKind, rule.dayKind);
      expect(back.startMinute, rule.startMinute);
      expect(back.endMinute, rule.endMinute);
      expect(back.action, rule.action);
      expect(back.brightnessPercent, 65);
      expect(back.priority, 30);
      expect(back.description, '随手记');
      expect(back.enabled, isFalse);
      expect(back.conditionLabel, '周末 / 节假日 15:30–16:00');
      expect(back.actionLabel, '亮度 65%');
    });
  });

  group('节假日判定', () {
    final calendar = HolidayCalendar.fromJson({
      'year': 2026,
      'versioncode': 24,
      'work_dates': ['2026-10-10'],
      'free_dates': ['2026-01-01', '2026-05-01'],
    });

    test('调休上班的周末不算休息日', () {
      // 2026-10-10 是周六，但在调休上班表里。
      expect(calendar.isFreeDay(_at(2026, 10, 10, 9)), isFalse);
    });

    test('放假日历优先于周末判定', () {
      expect(calendar.isFreeDay(_at(2026, 1, 1, 9)), isTrue);
    });

    test('没数据的日期按周末判定', () {
      expect(calendar.isFreeDay(_at(2026, 10, 24, 9)), isTrue); // 周六
      expect(calendar.isFreeDay(_at(2026, 10, 21, 9)), isFalse); // 周三
      expect(HolidayCalendar.empty(2026).isEmpty, isTrue);
    });
  });

  group('调度控制器', () {
    test('熄屏时段开启调度：只发一条休眠命令，并记录上次执行', () async {
      final executor = _FakeExecutor();
      final store = MemoryScheduleStore();
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 2),
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      controller.stop();

      expect(executor.commands, ['sleep']);
      expect(store.enabled, isTrue);
      expect(store.lastRun?.ruleId, 'workday_sleep_night');
      expect(store.lastRun?.ok, isTrue);
    });

    test('同一规则不会每分钟重复执行', () async {
      final executor = _FakeExecutor();
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => _at(2026, 10, 21, 8, 10),
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      await controller.tick();
      await controller.tick();

      expect(executor.commands, ['keepAwake(true)']);
    });

    test('亮屏时段结束后先摘掉 stayon，再熄屏', () async {
      var now = _at(2026, 10, 21, 8, 10);
      final executor = _FakeExecutor();
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      expect(executor.commands, ['keepAwake(true)']);

      // 08:20 切到「工作日白天熄屏」：必须先把 stayon 关掉，
      // 否则屏幕被标记为常亮，休眠后又被系统点亮。
      now = _at(2026, 10, 21, 8, 20);
      await controller.tick();

      expect(executor.commands, [
        'keepAwake(true)',
        'keepAwake(false)',
        'sleep',
      ]);
      expect(controller.keepAwakeActive, isFalse);
    });

    test('规则消失后取消保持亮屏', () async {
      var now = _at(2026, 10, 21, 10);
      final executor = _FakeExecutor();
      const awake = ScheduleRule(
        id: 'awake',
        label: '白天保持亮屏',
        dayKind: ScheduleDayKind.any,
        startMinute: 9 * 60,
        endMinute: 17 * 60,
        action: ScheduleAction.keepAwake,
      );
      final controller = ScheduleController(
        store: MemoryScheduleStore(rules: const [awake]),
        executor: executor,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      expect(executor.commands, ['keepAwake(true)']);

      now = _at(2026, 10, 21, 20);
      await controller.tick();

      expect(executor.commands, ['keepAwake(true)', 'keepAwake(false)']);
    });

    test('关掉调度时把「保持亮屏」还原', () async {
      final executor = _FakeExecutor();
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => _at(2026, 10, 21, 8, 10),
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      await controller.setEnabled(false);

      expect(executor.commands, ['keepAwake(true)', 'keepAwake(false)']);
      expect(controller.enabled, isFalse);
    });

    test('执行失败会记下错误，但不抛异常', () async {
      final executor = _FakeExecutor(ok: false);
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);

      expect(controller.lastError, 'boom');
      expect(controller.lastRun?.ok, isFalse);
    });

    test('自动路径不跑 su（不弹系统授权提示），只有手动检测才探测并落盘', () async {
      final executor = _FakeExecutor(root: false);
      final store = MemoryScheduleStore();
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(controller.dispose);

      expect(controller.rootProbed, isFalse);
      await controller.load();
      // 自动路径（进页面 / 开调度）只读缓存，一次 su 都不发。
      await controller.probeRoot();
      expect(executor.probes, 0);
      expect(controller.rootProbed, isFalse);
      expect(controller.rootAvailable, isNull);

      // 手动点「检测并授权」才真正探测。
      await controller.probeRoot(force: true);
      expect(executor.probes, 1);
      expect(controller.rootAvailable, isFalse);
      expect(controller.rootDetail, 'Permission denied');
      expect(controller.rootVerified, isTrue);
      expect(controller.rootProbed, isTrue);
      expect(controller.rootCheckedAt, isNotNull);
      expect(store.rootProbe?.ok, isFalse);

      // 重新进入页面（load）只把上次结论读回来，不再跑 su。
      final again = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(again.dispose);
      await again.load();
      expect(executor.probes, 1);
      expect(again.rootProbed, isTrue);
      expect(again.rootAvailable, isFalse);
      expect(again.rootVerified, isFalse); // 缓存态，不是本次验证。
      expect(again.rootCheckedAt, isNotNull);
    });

    test('应用重启后自动验证一次 root，之后不重复跑 su', () async {
      final executor = _FakeExecutor(root: true);
      final store = MemoryScheduleStore();
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(controller.dispose);

      await controller.autoVerifyOnLaunch();

      expect(executor.probes, 1);
      expect(controller.rootAvailable, isTrue);
      expect(controller.rootVerified, isTrue);
      expect(store.rootProbe?.ok, isTrue);

      // 同一个应用生命周期内重复调用（进页面、重建外壳）不会再调 su。
      await controller.autoVerifyOnLaunch();
      await controller.load();
      expect(executor.probes, 1);
    });

    test('重启后的自动验证会覆盖上次的缓存结论', () async {
      final store = MemoryScheduleStore();
      await store.setRootProbe(
        RootProbeRecord(
          ok: false,
          at: _at(2026, 10, 17, 9),
          detail: 'Permission denied',
        ),
      );
      final executor = _FakeExecutor(root: true);
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(controller.dispose);

      await controller.autoVerifyOnLaunch();

      expect(executor.probes, 1);
      expect(controller.rootAvailable, isTrue);
      expect(controller.rootVerified, isTrue);
      expect(controller.rootDetail, 'uid=0(root)');
      expect(store.rootProbe?.ok, isTrue);
      expect(store.rootProbe?.at, _at(2026, 10, 21, 10));
    });

    test('已知 root 不可用时自动执行直接跳过，不反复发 su', () async {
      final executor = _FakeExecutor(root: false);
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(controller.dispose);

      await controller.probeRoot(force: true);
      await controller.setEnabled(true);

      expect(executor.commands, isEmpty);
      expect(controller.lastRun?.ok, isFalse);
      expect(controller.lastRun?.detail, contains('root 不可用'));
    });

    // 默认排班表里已经没有「保持亮屏之外的持久动作」和「亮度」时段了，
    // 下面这些机制用自定义规则集测，不受内置规则调整影响。
    const dimRules = <ScheduleRule>[
      ScheduleRule(
        id: 'dim',
        label: '夜间降亮度',
        dayKind: ScheduleDayKind.any,
        startMinute: 21 * 60,
        endMinute: 23 * 60,
        action: ScheduleAction.brightness,
        brightnessPercent: 20,
        priority: 20,
      ),
      ScheduleRule(
        id: 'night',
        label: '深夜休眠',
        dayKind: ScheduleDayKind.any,
        startMinute: 23 * 60 + 30,
        endMinute: 7 * 60,
        action: ScheduleAction.sleep,
        priority: 100,
      ),
    ];

    test('没有规则命中时手动执行只提示，不发任何命令', () async {
      final executor = _FakeExecutor();
      final controller = ScheduleController(
        store: MemoryScheduleStore(rules: const []),
        executor: executor,
        clock: () => _at(2026, 10, 21, 19, 30),
      );
      addTearDown(controller.dispose);

      final record = await controller.runNow();

      expect(executor.commands, isEmpty);
      expect(record.ruleId, 'none');
      expect(record.actionLabel, '未执行');
    });

    test('08:10 手动执行走「工作日早晨亮屏」', () async {
      final executor = _FakeExecutor();
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => _at(2026, 10, 21, 8, 10),
      );
      addTearDown(controller.dispose);

      final record = await controller.runNow();

      expect(executor.commands, ['keepAwake(true)']);
      expect(record.ruleLabel, '工作日早晨亮屏');
      expect(record.actionLabel, '保持亮屏');
    });

    test('降亮度前备份设备亮度，离开窗口自动恢复', () async {
      var now = _at(2026, 10, 21, 22);
      final executor = _FakeExecutor();
      final store = MemoryScheduleStore(rules: dimRules);
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      // 22:00 进入夜间降亮度：先备份（自动亮度开、raw=180），再压到 20%。
      await controller.setEnabled(true);
      controller.stop();
      expect(executor.commands, ['getBrightness', 'brightness(20)']);
      expect(store.brightnessBackup?.rawValue, 180);
      expect(store.brightnessBackup?.autoMode, isTrue);

      // 23:35 深夜休眠接管：先恢复亮度，再休眠。备份清空。
      now = _at(2026, 10, 21, 23, 35);
      await controller.tick();
      expect(executor.commands, [
        'getBrightness',
        'brightness(20)',
        'restoreBrightness(180, auto=true)',
        'sleep',
      ]);
      expect(store.brightnessBackup, isNull);
    });

    test('规则消失 / 关闭调度也会恢复亮度', () async {
      final executor = _FakeExecutor();
      final store = MemoryScheduleStore(rules: dimRules);
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 22),
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      controller.stop();
      expect(executor.commands, ['getBrightness', 'brightness(20)']);

      // 关掉调度：恢复亮度，备份清掉。
      await controller.setEnabled(false);
      expect(executor.commands, [
        'getBrightness',
        'brightness(20)',
        'restoreBrightness(180, auto=true)',
      ]);
      expect(store.brightnessBackup, isNull);
    });

    test('重启后（内存里没有生效标记）遗留的备份也会被恢复', () async {
      final executor = _FakeExecutor();
      final store = MemoryScheduleStore();
      // 模拟上一场会话在降亮度窗口内崩溃：备份还留在 store 里。
      await store.setBrightnessBackup(
        const BrightnessSnapshot(autoMode: false, rawValue: 200),
      );
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 8, 10),
      );
      addTearDown(controller.dispose);

      // 08:10 已不在亮度窗口：第一次 tick 就把遗留的降亮度恢复掉。
      await controller.setEnabled(true);
      controller.stop();

      expect(executor.commands, [
        'restoreBrightness(200, auto=false)',
        'keepAwake(true)',
      ]);
      expect(store.brightnessBackup, isNull);
    });

    test('下一次定点亮屏：10:00 时排在今天 22:00；关闭调度则取消', () async {
      final executor = _FakeExecutor();
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      controller.stop();
      // 工作日 10:00 处于白天熄屏段，下一次亮屏是当天 22:00。
      expect(await controller.nextWakeOccurrence(), _at(2026, 10, 21, 22));

      // 关闭调度：没有可排的亮屏。
      await controller.setEnabled(false);
      expect(await controller.nextWakeOccurrence(), isNull);
    });

    test('亮度快照解析：mode + raw，异常输入返回 null', () {
      final auto = parseBrightnessSnapshot('1\n180');
      expect(auto?.autoMode, isTrue);
      expect(auto?.rawValue, 180);
      final manual = parseBrightnessSnapshot('0\n95');
      expect(manual?.autoMode, isFalse);
      expect(manual?.rawValue, 95);
      expect(parseBrightnessSnapshot('null\nnull'), isNull);
      expect(parseBrightnessSnapshot(''), isNull);
    });
  });

  group('自定义规则', () {
    const custom = ScheduleRule(
      id: 'custom_wake',
      label: '下午亮屏',
      dayKind: ScheduleDayKind.any,
      startMinute: 14 * 60,
      endMinute: 14 * 60 + 5,
      action: ScheduleAction.wake,
      priority: 80,
    );

    test('store 里有自定义规则时就用它，不再用默认集', () async {
      final executor = _FakeExecutor();
      final store = MemoryScheduleStore(rules: const [custom]);
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 14, 2),
      );
      addTearDown(controller.dispose);

      expect(controller.usingDefaultRules, isFalse);
      expect(controller.rules.single.id, 'custom_wake');
      expect(controller.effectiveRule?.id, 'custom_wake');

      await controller.setEnabled(true);
      controller.stop();

      expect(executor.commands, ['wake']);
      expect(store.lastRun?.ruleId, 'custom_wake');
      expect(store.lastRun?.actionLabel, '亮屏');
    });

    test('新增 / 删除 / 恢复默认都会落到 store，并能立刻生效', () async {
      var now = _at(2026, 10, 21, 8, 10);
      final executor = _FakeExecutor();
      final store = MemoryScheduleStore();
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      expect(executor.commands, ['keepAwake(true)']);

      // 把当前生效的规则改成「亮度 40%」：id 没变但动作变了，必须重新执行。
      // 切出「保持亮屏」要先摘 stayon，进入亮度窗口前会先备份设备当前亮度。
      final workday = controller.rules.firstWhere(
        (r) => r.id == 'workday_awake_morning',
      );
      await controller.upsertRule(
        workday.copyWith(
          action: ScheduleAction.brightness,
          brightnessPercent: 40,
        ),
      );
      expect(executor.commands, [
        'keepAwake(true)',
        'keepAwake(false)',
        'getBrightness',
        'brightness(40)',
      ]);

      // 新增一条自定义规则并落库。
      await controller.upsertRule(custom);
      expect(store.rules?.length, defaultScheduleRules.length + 1);
      expect(controller.rules.last.id, 'custom_wake');

      // 覆盖编辑：同 id 只替换，不追加。
      await controller.upsertRule(custom.copyWith(label: '改过名字'));
      expect(controller.rules.length, defaultScheduleRules.length + 1);
      expect(
        controller.rules.firstWhere((r) => r.id == 'custom_wake').label,
        '改过名字',
      );

      await controller.removeRule('custom_wake');
      expect(controller.rules.any((r) => r.id == 'custom_wake'), isFalse);

      // 恢复默认：回到内置 6 条，并清掉自定义动作。
      await controller.resetRules();
      expect(controller.rules.length, defaultScheduleRules.length);
      expect(
        controller.rules
            .firstWhere((r) => r.id == 'workday_awake_morning')
            .action,
        ScheduleAction.keepAwake,
      );
      expect(store.rules, isNotNull);
    });

    test('解除当前生效的规则后，保持亮屏会被还原', () async {
      final executor = _FakeExecutor();
      const awake = ScheduleRule(
        id: 'awake',
        label: '白天保持亮屏',
        dayKind: ScheduleDayKind.any,
        startMinute: 9 * 60,
        endMinute: 17 * 60,
        action: ScheduleAction.keepAwake,
      );
      final store = MemoryScheduleStore(rules: const [awake]);
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      expect(controller.keepAwakeActive, isTrue);

      // 把规则删掉 → 没有匹配 → 取消保持亮屏。
      await controller.removeRule('awake');

      expect(controller.rules, isEmpty);
      expect(executor.commands, ['keepAwake(true)', 'keepAwake(false)']);
      expect(controller.keepAwakeActive, isFalse);
      expect(store.lastRun?.ruleId, 'off_window');
    });

    test('load() 幂等且不碰 root（su 只在启动验证 / 手动检测时跑）', () async {
      final executor = _FakeExecutor();
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => _at(2026, 10, 21, 10),
      );
      addTearDown(controller.dispose);

      await controller.load();
      await controller.load();

      expect(executor.probes, 0);
      expect(controller.rootProbed, isFalse);
    });
  });

  group('规则集与失败重试', () {
    test('写过空数组 = 用户清空：不再回落默认集，也不执行任何动作', () async {
      // 曾经的 bug：`rules.isEmpty ? null : rules` 把「删光了」当成「没配过」，
      // 于是删掉最后一条会立刻复活默认 6 条，并顺手用默认集评估当前时刻执行
      //（落在 08:20–22:00 就直接熄屏）。
      final dir = await Directory.systemTemp.createTemp('imagopact_sched');
      Hive.init(dir.path);
      final box = await Hive.openBox('schedule_rules_test');
      addTearDown(() async {
        await box.close();
        dir.deleteSync(recursive: true);
      });

      final store = HiveScheduleStore(box);
      expect(store.rules, isNull, reason: '从未写过 → 交给默认集');

      await store.setRules(const []);
      expect(store.rules, isEmpty, reason: '写过空数组 → 就是「没有规则」');

      final executor = _FakeExecutor();
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => _at(2026, 10, 21, 9),
      );
      addTearDown(controller.dispose);

      expect(controller.usingDefaultRules, isFalse);
      expect(controller.rules, isEmpty);

      await controller.setEnabled(true);
      controller.stop();
      expect(executor.commands, isEmpty, reason: '没有规则就不该碰设备');
    });

    test('执行失败不推进签名：退避窗口过后会重试', () async {
      // 曾经无论成败都写签名：一次 su 超时就把整段窗口判成「已执行」，
      // 之后再也不试，表现为「规则命中但屏幕没动」。
      var now = _at(2026, 10, 21, 8, 10);
      final executor = _FakeExecutor()..ok = false;
      final controller = ScheduleController(
        store: MemoryScheduleStore(),
        executor: executor,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      controller.stop();
      expect(executor.commands, ['keepAwake(true)']);

      // 同一分钟内不重复敲 su。
      await controller.tick();
      expect(executor.commands, ['keepAwake(true)']);

      // 退避（5 分钟）过后必须重试。
      executor.ok = true;
      now = _at(2026, 10, 21, 8, 16);
      await controller.tick();
      expect(executor.commands, ['keepAwake(true)', 'keepAwake(true)']);
    });

    test('恢复亮度失败时保留备份：用户原亮度不能被永久覆盖', () async {
      // 曾经先 setBrightnessBackup(null) 再恢复：su 被拒时这次恢复失败，
      // 备份已经没了 → 用户原亮度永久丢失，下次进窗口还会把压低后的值
      // 当成「原亮度」备份。
      var now = _at(2026, 10, 21, 9, 0);
      final executor = _FakeExecutor()..ok = false;
      final store = MemoryScheduleStore(
        rules: const [
          ScheduleRule(
            id: 'keep_awake_all_day',
            label: '全天保持亮屏',
            dayKind: ScheduleDayKind.any,
            startMinute: 0,
            endMinute: 1439,
            action: ScheduleAction.keepAwake,
          ),
        ],
      );
      await store.setBrightnessBackup(
        const BrightnessSnapshot(rawValue: 180, autoMode: true),
      );
      final controller = ScheduleController(
        store: store,
        executor: executor,
        clock: () => now,
      );
      addTearDown(controller.dispose);

      await controller.setEnabled(true);
      controller.stop();

      expect(
        executor.commands.any((c) => c.startsWith('restoreBrightness')),
        isTrue,
      );
      expect(store.brightnessBackup, isNotNull, reason: '恢复失败要留着下次再试');

      // 恢复成功后备份才允许丢掉。
      executor.ok = true;
      now = _at(2026, 10, 21, 9, 30);
      await controller.tick();
      expect(store.brightnessBackup, isNull);
    });
  });
}
