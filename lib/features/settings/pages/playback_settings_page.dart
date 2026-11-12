import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/app_settings.dart';
import '../../../core/providers.dart';
import '../../../core/theme.dart';
import '../../../core/thumb_size.dart';
import '../settings_common.dart';

/// 浏览与播放：默认方向、图片停留时间、预取张数、切换动画。
///
/// **改动即保存**：以前这些选项要点页面底部的「保存本地设置」才写进存储，
/// 于是改完切换动画回浏览页看不到变化（看起来像没生效）。现在每个选项一改就写，
/// 浏览页 watch 的 `appSettingsProvider` 立刻更新。
class PlaybackSettingsPage extends ConsumerWidget {
  const PlaybackSettingsPage({super.key});

  static const _intervals = <int>[5000, 10000, 20000, 30000, 60000];
  static const _prefetchOptions = <int>[0, 1, 2, 3, 4, 5];

  static String _intervalLabel(int ms) =>
      ms >= 60000 ? '${ms ~/ 60000} 分钟' : '${ms ~/ 1000} 秒';

  /// 某个档位在当前屏幕上会解码多大一张图（RGBA 估算，仅用于提示）。
  static String _memoryHint(BuildContext context, BrowseThumbLevel level) {
    final px = level.pixels > 0 ? level.pixels : displayThumbSize(context);
    // 后端按长边出图，内容多是 4:3~16:9；按 4:3 估，结论只会偏保守。
    final mb = px * (px * 0.75) * 4 / (1024 * 1024);
    return '${px}px 档 · 单张约 ${mb.toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    void save(AppSettings next) =>
        ref.read(appSettingsProvider.notifier).save(next);

    final intervalOptions = ({
      ..._intervals,
      settings.playbackIntervalMs,
    }.toList()..sort());

    return SettingsSubPage(
      title: '浏览与播放',
      description: '这里的每一项都即时保存：改完切回浏览页就是新效果，不需要再点保存。',
      children: [
        SettingsSection(
          title: '默认方向',
          description: '自动 = 跟随设备旋转，横屏只出横图 / 宽图，竖屏只出竖图。',
          children: [
            SegmentedButton<OrientationMode>(
              segments: [
                for (final mode in OrientationMode.values)
                  ButtonSegment(value: mode, label: Text(mode.label)),
              ],
              selected: {settings.orientationMode},
              onSelectionChanged: (value) =>
                  save(settings.copyWith(orientationMode: value.first)),
              showSelectedIcon: false,
            ),
          ],
        ),
        SettingsSection(
          title: '图片停留时间',
          description: '每张图停留多久；手动滑动或显示界面后重新计时。',
          children: [
            SegmentedButton<int>(
              segments: [
                for (final ms in intervalOptions)
                  ButtonSegment(value: ms, label: Text(_intervalLabel(ms))),
              ],
              selected: {settings.playbackIntervalMs},
              onSelectionChanged: (value) =>
                  save(settings.copyWith(playbackIntervalMs: value.first)),
              showSelectedIcon: false,
            ),
          ],
        ),
        SettingsSection(
          title: '预取张数',
          description: '提前把后面几张按屏幕档位取好，切过去不再等图。',
          children: [
            SegmentedButton<int>(
              segments: [
                for (final count in _prefetchOptions)
                  ButtonSegment(
                    value: count,
                    label: Text(count == 0 ? '关闭' : '后 $count 张'),
                  ),
              ],
              selected: {settings.prefetchCount},
              onSelectionChanged: (value) =>
                  save(settings.copyWith(prefetchCount: value.first)),
              showSelectedIcon: false,
            ),
          ],
        ),
        SettingsSection(
          title: '轮播清晰度',
          description:
              '全屏轮播取哪一档缩略图。档位越高越清晰，单张解码后占的内存也越大；'
              '翻页预取跟着这个档位走，所以改这里同时也决定「预取占多少内存」。',
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final level in BrowseThumbLevel.values)
                  ChoiceChip(
                    label: Text(
                      level == BrowseThumbLevel.auto
                          ? '自动（按屏幕）'
                          : '${level.label} ${level.pixels}px',
                    ),
                    selected: settings.browseThumbLevel == level,
                    onSelected: (_) =>
                        save(settings.copyWith(browseThumbLevel: level)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SettingsInfoRow(
              icon: LucideIcons.info,
              text:
                  '当前按「${settings.browseThumbLevel.label}」取图：'
                  '${_memoryHint(context, settings.browseThumbLevel)}。'
                  '解码后的图进 Flutter 的图片缓存，上限 ${settings.imageCacheLimitMb} MB'
                  '（可在「存储与设备 → 浏览缓存」调整），'
                  '超出按最久未用淘汰——不会因为连续轮播一直涨到 OOM。',
            ),
          ],
        ),
        SettingsSection(
          title: '切换动画',
          description: '图与图之间怎么过渡；自动轮播与手动左右滑动都生效，改完立即应用。',
          children: [
            SegmentedButton<TransitionEffect>(
              segments: [
                for (final effect in TransitionEffect.values)
                  ButtonSegment(value: effect, label: Text(effect.label)),
              ],
              selected: {settings.transitionEffect},
              onSelectionChanged: (value) =>
                  save(settings.copyWith(transitionEffect: value.first)),
              showSelectedIcon: false,
            ),
            const SizedBox(height: 12),
            SettingsInfoRow(
              icon: LucideIcons.info,
              text:
                  '当前使用「${settings.transitionEffect.label}」。'
                  '若浏览页正在播放，下一次切换就会用新动画。',
            ),
          ],
        ),
      ],
    );
  }
}
