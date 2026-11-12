import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 壁纸写在哪个位置。
///
/// 目前只有详情页的「设为桌面壁纸」在用 [home]；另外两个值留给后续入口，
/// 原生侧已经按 `target` 分派（`android/.../MainActivity.kt`）。
enum WallpaperTarget {
  home('home'),
  lock('lock'),
  both('both');

  const WallpaperTarget(this.wireValue);

  final String wireValue;
}

/// 壁纸设置失败：原生侧拒绝（OOM、系统限制）或平台不支持。
class WallpaperException implements Exception {
  const WallpaperException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Android 桌面壁纸桥接。
///
/// **为什么要走原生**：Flutter 没有壁纸 API，只能把图片字节交给
/// `WallpaperManager`。字节由 Dart 侧下载——签名 URL 的归一与鉴权只在
/// `core/media_url.dart` 里，原生不该重造一遍。
///
/// **为什么不在 Dart 侧解码**：壁纸要的是位图，解码 + 缩放交给
/// `BitmapFactory` 的 `inSampleSize` 能在解码前就把内存降下来；
/// 先 `toByteData` 反而会多一份满尺寸像素的开销。
///
/// 非 Android 平台 [isSupported] 为 false，调用方据此隐藏入口。
class Wallpaper {
  const Wallpaper._();

  /// 与 `android/.../MainActivity.kt` 的 MethodChannel 同名。
  static const MethodChannel _channel = MethodChannel('imagopact/wallpaper');

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 测试替身：widget 测试里没有原生侧，替换掉真实通道（置 null 恢复）。
  @visibleForTesting
  static Future<void> Function(Uint8List bytes, WallpaperTarget target)?
  debugSetWallpaper;

  /// 把整张图设为壁纸。
  ///
  /// [bytes] 是**原图**字节；动图取首帧。解码与缩放都在原生侧完成，
  /// 这里不做任何像素处理。
  static Future<void> set(
    Uint8List bytes, {
    WallpaperTarget target = WallpaperTarget.home,
  }) async {
    if (!isSupported) {
      throw const WallpaperException('当前平台不支持设置壁纸');
    }
    if (bytes.isEmpty) {
      throw const WallpaperException('图片数据为空');
    }
    final fake = debugSetWallpaper;
    if (fake != null) {
      await fake(bytes, target);
      return;
    }
    try {
      // 兜一层超时：原生侧解码 + 写系统壁纸偶尔会被厂商 ROM 拖住，
      // 不设上限的话按钮会永远停在「设置中…」，用户只能杀进程。
      await _channel
          .invokeMethod<bool>('setWallpaper', {
            'bytes': bytes,
            'target': target.wireValue,
          })
          .timeout(
            const Duration(seconds: 60),
            onTimeout: () => throw const WallpaperException('设置壁纸超时，请重试'),
          );
    } on MissingPluginException {
      throw const WallpaperException('当前安装包缺少壁纸能力，请更新后重试');
    } on PlatformException catch (e) {
      throw WallpaperException(e.message ?? '设置壁纸失败');
    }
  }
}
