import 'package:flutter/widgets.dart';

import 'app_settings.dart';

/// 方向匹配：横屏只出横图 / 宽图，竖屏只出竖图（需求文档验收标准 1）。
///
/// `panorama` 不自动纳入——后端口径里 panorama 同时覆盖「宽高比 ≥2.5」与
/// 「≤0.4」，混进来会把超长竖图带进横屏，破坏「横图占比 ≥90%」。
const List<String> landscapeOrientations = ['landscape', 'wide'];
const List<String> portraitOrientations = ['portrait'];

/// 由屏幕方向 + 用户模式推导请求给后端的 `orientation` 取值集合。
List<String> orientationsFor(Orientation screen, OrientationMode mode) {
  final effective = switch (mode) {
    OrientationMode.auto => screen,
    OrientationMode.landscape => Orientation.landscape,
    OrientationMode.portrait => Orientation.portrait,
  };
  return effective == Orientation.landscape
      ? landscapeOrientations
      : portraitOrientations;
}

/// 用于 UI 展示的方向描述。
String describeOrientations(List<String> orientations) {
  if (orientations.contains('landscape')) return '横屏 · 横图 / 宽图';
  return '竖屏 · 竖图';
}
