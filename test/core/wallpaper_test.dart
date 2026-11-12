import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/wallpaper.dart';

/// 壁纸桥接的边界：只负责「把原图字节和写到哪」交给原生，
/// 解码 / 缩放都在原生侧。测试用 [Wallpaper.debugSetWallpaper] 顶替通道。
void main() {
  tearDown(() {
    Wallpaper.debugSetWallpaper = null;
    debugDefaultTargetPlatformOverride = null;
  });

  test('把原图字节和目标一起交给原生', () async {
    final calls = <(Uint8List, WallpaperTarget)>[];
    Wallpaper.debugSetWallpaper = (bytes, target) async {
      calls.add((bytes, target));
    };

    await Wallpaper.set(Uint8List.fromList([1, 2, 3]));

    expect(calls, hasLength(1));
    expect(calls.single.$1, [1, 2, 3]);
    // 详情页只提供桌面入口，默认值必须是 home。
    expect(calls.single.$2, WallpaperTarget.home);
  });

  test('空字节直接拒绝，不打扰原生', () async {
    var called = false;
    Wallpaper.debugSetWallpaper = (_, _) async => called = true;

    await expectLater(
      Wallpaper.set(Uint8List(0)),
      throwsA(
        isA<WallpaperException>().having((e) => e.message, 'message', '图片数据为空'),
      ),
    );
    expect(called, isFalse);
  });

  test('非 Android 平台不支持壁纸', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(Wallpaper.isSupported, isFalse);
    await expectLater(
      Wallpaper.set(Uint8List.fromList([1])),
      throwsA(isA<WallpaperException>()),
    );
  });
}
