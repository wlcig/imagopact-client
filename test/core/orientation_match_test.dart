import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/orientation_match.dart';

void main() {
  group('orientationsFor', () {
    test('自动模式下横屏只出横图与宽图', () {
      expect(
        orientationsFor(Orientation.landscape, OrientationMode.auto),
        landscapeOrientations,
      );
      expect(landscapeOrientations, ['landscape', 'wide']);
    });

    test('自动模式下竖屏只出竖图', () {
      expect(
        orientationsFor(Orientation.portrait, OrientationMode.auto),
        portraitOrientations,
      );
    });

    test('固定模式忽略设备方向', () {
      expect(
        orientationsFor(Orientation.landscape, OrientationMode.portrait),
        portraitOrientations,
      );
      expect(
        orientationsFor(Orientation.portrait, OrientationMode.landscape),
        landscapeOrientations,
      );
    });

    test('panorama 不自动纳入（后端口径含超长竖图）', () {
      expect(
        orientationsFor(Orientation.landscape, OrientationMode.auto),
        isNot(contains('panorama')),
      );
      expect(
        orientationsFor(Orientation.portrait, OrientationMode.auto),
        isNot(contains('panorama')),
      );
    });
  });

  test('describeOrientations 给出可读描述', () {
    expect(describeOrientations(landscapeOrientations), contains('横'));
    expect(describeOrientations(portraitOrientations), contains('竖'));
  });
}
