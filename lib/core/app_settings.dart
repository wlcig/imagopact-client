import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import 'image_cache.dart';
import 'media_disk_cache.dart';

/// 设备方向筛选模式：自动 = 跟随设备旋转（需求：根据设备方向自动筛选横向 / 竖向图片）。
enum OrientationMode {
  auto('auto', '自动跟随设备'),
  landscape('landscape', '固定横图'),
  portrait('portrait', '固定竖图');

  const OrientationMode(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static OrientationMode fromStorage(String? raw) =>
      OrientationMode.values.firstWhere(
        (m) => m.storageKey == raw,
        orElse: () => OrientationMode.auto,
      );
}

/// 翻页（轮播）动画：浏览页图与图之间的切换效果，设置里可改。
enum TransitionEffect {
  slide('slide', '滑动'),
  fade('fade', '淡入淡出'),
  zoom('zoom', '缩放'),
  cube('cube', '立方体'),
  parallax('parallax', '景深');

  const TransitionEffect(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static TransitionEffect fromStorage(String? raw) =>
      TransitionEffect.values.firstWhere(
        (e) => e.storageKey == raw,
        orElse: () => TransitionEffect.fade,
      );
}

/// 浏览页（全屏轮播）取哪一档缩略图。
///
/// 后端只生成三档（`/api/images/:id/thumb?size=200|800|1600`），
/// 档位越高越清晰、单张解码占的内存越多。`auto` 不落具体像素：
/// 按屏幕物理宽度选，小屏 800、大屏 1600（见 `core/thumb_size.dart`）。
enum BrowseThumbLevel {
  auto('auto', '自动', 0),
  high('high', '高清', 1600),
  standard('standard', '标准', 800),
  low('low', '省内存', 200);

  const BrowseThumbLevel(this.storageKey, this.label, this.pixels);

  final String storageKey;
  final String label;

  /// 对应的后端档位像素；0 表示「按屏幕自动选」。
  final int pixels;

  static BrowseThumbLevel fromStorage(String? raw) =>
      BrowseThumbLevel.values.firstWhere(
        (l) => l.storageKey == raw,
        orElse: () => BrowseThumbLevel.auto,
      );
}

/// 端侧配置。对应前端需求文档 3.2 的 `settings` box：
/// 服务地址、设备令牌、配对信息（SPKI pin / 实例身份）、默认方向、
/// 播放间隔、缓存容量上限、是否缓存原图。
@immutable
class AppSettings {
  const AppSettings({
    this.baseUrl = kDefaultBaseUrl,
    this.token = '',
    this.tokenHint = '',
    this.tokenExpiresAt,
    this.instanceId = '',
    this.instanceName = '',
    this.apiVersion = '',
    this.spkiPin = '',
    this.deviceName = defaultDeviceName,
    this.orientationMode = OrientationMode.auto,
    this.deviceId = '',
    this.playbackIntervalMs = defaultPlaybackIntervalMs,
    this.prefetchCount = defaultPrefetchCount,
    this.transitionEffect = TransitionEffect.fade,
    this.browseThumbLevel = BrowseThumbLevel.auto,
    this.cacheLimitBytes = defaultCacheLimitBytes,
    this.cacheOriginalFile = false,
    this.imageCacheLimitMb = kImageCacheDefaultMb,
    this.mediaDiskCacheLimitMb = MediaDiskCache.kDefaultLimitMb,
    this.mediaDiskCacheOriginals = true,
  });

  /// 构建期可覆盖：`--dart-define=IMAGOPACT_BASE_URL=... --dart-define=IMAGOPACT_TOKEN=...`
  ///
  /// v1.72 起服务端只有 TLS 8443、无明文端口，默认值随之改为 https。
  /// `IMAGOPACT_TOKEN` 现在只能是**设备令牌**（`ipt_` 开头）：
  /// 静态 Token 认证已移除，构建期注入仅用于开发联调。
  static const String kDefaultBaseUrl = String.fromEnvironment(
    'IMAGOPACT_BASE_URL',
    defaultValue: 'https://192.168.2.11:8443',
  );
  static const String kDefaultToken = String.fromEnvironment('IMAGOPACT_TOKEN');

  /// 设备列表里展示的名字，登录时可改。
  static const String defaultDeviceName = 'Flutter 客户端';

  /// 图集播放 / 自动轮换默认间隔（需求 2：间隔可配）。默认 10 秒，避免换图太频繁。
  static const int defaultPlaybackIntervalMs = 10000;

  /// 默认向后预取 3 张，切换时不必等大图落盘。
  static const int defaultPrefetchCount = 3;

  /// 离线缓存容量上限默认 2GB（需求 4. 离线缓存）。
  static const int defaultCacheLimitBytes = 2 * 1024 * 1024 * 1024;

  final String baseUrl;

  /// 设备令牌（`ipt_` 前缀，30 天 TTL）。存 flutter_secure_storage。
  final String token;

  /// 令牌末 4 位（服务端只存这些），设备列表展示用。
  final String tokenHint;

  /// 令牌过期时间（RFC3339）；过期后任何业务接口 401 `token_expired`。
  final DateTime? tokenExpiresAt;

  /// 已配对实例的 instance_id（mDNS TXT / discover 的匹配依据）。
  final String instanceId;

  /// 实例显示名（discover / mDNS TXT 的 name）。
  final String instanceName;

  /// 实例业务 API 版本（如 1.72.2）。
  final String apiVersion;

  /// 已确认的证书 SPKI 指纹（**64 字十六进制**，SHA-256；与服务端日志
  /// `spki=` 行同格式）。空 = 尚未配对，首次连接必须在配对页经用户核对后写入。
  /// 旧安装里可能是 base64，比对时两种都认（见 `SpkiFingerprint.matchesPin`）。
  final String spkiPin;

  /// 本机在设备列表里的名字。
  final String deviceName;

  final OrientationMode orientationMode;

  /// 出图滑动窗口按设备隔离（后端 `image_view_log.device_id`）。
  final String deviceId;

  final int playbackIntervalMs;

  /// 向后预取的张数（设置里可调）。
  final int prefetchCount;

  /// 图与图之间的切换动画（设置里可改）。
  final TransitionEffect transitionEffect;

  /// 浏览页取哪一档缩略图（设置里可改）。只影响全屏轮播，
  /// 网格 / 详情页各有自己的档位。
  final BrowseThumbLevel browseThumbLevel;

  final int cacheLimitBytes;
  final bool cacheOriginalFile;

  /// 浏览缓存上限（MB）：浏览 / 详情解码后的图进 Flutter 全局 ImageCache，
  /// 这里是它的字节上限。与 [cacheLimitBytes]（离线图集磁盘缓存）无关。
  final int imageCacheLimitMb;

  /// **图片字节的磁盘缓存**上限（MB，0 = 关闭）。
  ///
  /// 与 [imageCacheLimitMb] 的分工：那个管「内存里解码结果留几张」，退出即失效；
  /// 这个管「原始字节留多少在磁盘」，重启后仍然命中，不再走网络。
  final int mediaDiskCacheLimitMb;

  /// 磁盘缓存是否连**原图**一起存（默认是）。关掉后只存缩略图。
  final bool mediaDiskCacheOriginals;

  /// 地址与设备令牌都就绪才算已配置。旧版语义（地址 + 静态 Token）不变，
  /// 只是 Token 的来源从「手输」变成「密码登录换发」。
  bool get isConfigured => baseUrl.trim().isNotEmpty && token.trim().isNotEmpty;

  /// 已完成指纹配对（pin 已落盘）。
  bool get isPinned => spkiPin.trim().isNotEmpty;

  /// 令牌是否已过期（本地时钟判定；服务端 401 才是最终权威）。
  bool get tokenExpired {
    final expires = tokenExpiresAt;
    if (expires == null) return false;
    return DateTime.now().toUtc().isAfter(expires.toUtc());
  }

  double get cacheLimitGb => cacheLimitBytes / (1024 * 1024 * 1024);

  AppSettings copyWith({
    String? baseUrl,
    String? token,
    String? tokenHint,
    DateTime? tokenExpiresAt,
    String? instanceId,
    String? instanceName,
    String? apiVersion,
    String? spkiPin,
    String? deviceName,
    OrientationMode? orientationMode,
    String? deviceId,
    int? playbackIntervalMs,
    int? prefetchCount,
    TransitionEffect? transitionEffect,
    BrowseThumbLevel? browseThumbLevel,
    int? cacheLimitBytes,
    bool? cacheOriginalFile,
    int? imageCacheLimitMb,
    int? mediaDiskCacheLimitMb,
    bool? mediaDiskCacheOriginals,
  }) => AppSettings(
    baseUrl: baseUrl ?? this.baseUrl,
    token: token ?? this.token,
    tokenHint: tokenHint ?? this.tokenHint,
    tokenExpiresAt: tokenExpiresAt ?? this.tokenExpiresAt,
    instanceId: instanceId ?? this.instanceId,
    instanceName: instanceName ?? this.instanceName,
    apiVersion: apiVersion ?? this.apiVersion,
    spkiPin: spkiPin ?? this.spkiPin,
    deviceName: deviceName ?? this.deviceName,
    orientationMode: orientationMode ?? this.orientationMode,
    deviceId: deviceId ?? this.deviceId,
    playbackIntervalMs: playbackIntervalMs ?? this.playbackIntervalMs,
    prefetchCount: prefetchCount ?? this.prefetchCount,
    transitionEffect: transitionEffect ?? this.transitionEffect,
    browseThumbLevel: browseThumbLevel ?? this.browseThumbLevel,
    cacheLimitBytes: cacheLimitBytes ?? this.cacheLimitBytes,
    cacheOriginalFile: cacheOriginalFile ?? this.cacheOriginalFile,
    imageCacheLimitMb: imageCacheLimitMb ?? this.imageCacheLimitMb,
    mediaDiskCacheLimitMb:
        mediaDiskCacheLimitMb ?? this.mediaDiskCacheLimitMb,
    mediaDiskCacheOriginals:
        mediaDiskCacheOriginals ?? this.mediaDiskCacheOriginals,
  );

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.baseUrl == baseUrl &&
      other.token == token &&
      other.tokenHint == tokenHint &&
      other.tokenExpiresAt == tokenExpiresAt &&
      other.instanceId == instanceId &&
      other.instanceName == instanceName &&
      other.apiVersion == apiVersion &&
      other.spkiPin == spkiPin &&
      other.deviceName == deviceName &&
      other.orientationMode == orientationMode &&
      other.deviceId == deviceId &&
      other.playbackIntervalMs == playbackIntervalMs &&
      other.prefetchCount == prefetchCount &&
      other.transitionEffect == transitionEffect &&
      other.browseThumbLevel == browseThumbLevel &&
      other.cacheLimitBytes == cacheLimitBytes &&
      other.cacheOriginalFile == cacheOriginalFile &&
      other.imageCacheLimitMb == imageCacheLimitMb &&
      other.mediaDiskCacheLimitMb == mediaDiskCacheLimitMb &&
      other.mediaDiskCacheOriginals == mediaDiskCacheOriginals;

  @override
  int get hashCode => Object.hash(
    baseUrl,
    token,
    tokenHint,
    tokenExpiresAt,
    instanceId,
    instanceName,
    apiVersion,
    spkiPin,
    deviceName,
    orientationMode,
    deviceId,
    playbackIntervalMs,
    prefetchCount,
    transitionEffect,
    browseThumbLevel,
    cacheLimitBytes,
    cacheOriginalFile,
    imageCacheLimitMb,
    mediaDiskCacheLimitMb,
    mediaDiskCacheOriginals,
  );
}

abstract class SettingsStore extends ChangeNotifier {
  AppSettings get settings;

  Future<void> save(AppSettings next);
}

/// hive_ce 持久化实现。Token 优先存 flutter_secure_storage，
/// 安全存储不可用时退回 hive box（保证内网设备上仍能保存）。
class HiveSettingsStore extends SettingsStore {
  HiveSettingsStore._(this._box, this._secure, this._settings);

  static const boxName = 'settings';
  static const _kBaseUrl = 'base_url';
  static const _kToken = 'token';
  static const _kTokenHint = 'token_hint';
  static const _kTokenExpiresAt = 'token_expires_at';
  static const _kInstanceId = 'instance_id';
  static const _kInstanceName = 'instance_name';
  static const _kApiVersion = 'api_version';
  static const _kSpkiPin = 'spki_pin';
  static const _kDeviceName = 'device_name';
  static const _kOrientationMode = 'orientation_mode';
  static const _kDeviceId = 'device_id';
  static const _kPlaybackIntervalMs = 'playback_interval_ms';
  static const _kPrefetchCount = 'prefetch_count';
  static const _kTransitionEffect = 'transition_effect';
  static const _kBrowseThumbLevel = 'browse_thumb_level';
  static const _kSettingsVersion = 'settings_version';
  static const _kCacheLimitBytes = 'cache_limit_bytes';
  static const _kCacheOriginalFile = 'cache_original_file';
  static const _kImageCacheLimitMb = 'image_cache_limit_mb';
  static const _kMediaDiskCacheLimitMb = 'media_disk_cache_limit_mb';
  static const _kMediaDiskCacheOriginals = 'media_disk_cache_originals';
  static const _secureTokenKey = 'imagopact_token';

  final Box<dynamic> _box;
  final FlutterSecureStorage _secure;
  AppSettings _settings;

  @override
  AppSettings get settings => _settings;

  /// [initHive] 为 false 时假定调用方已经 `Hive.initFlutter()` 过 ——
  /// 启动期把两个 box 的打开并行化时用得到（重复 init 会互相打架）。
  static Future<HiveSettingsStore> open({bool initHive = true}) async {
    if (initHive) await Hive.initFlutter();
    final box = await Hive.openBox(boxName);
    const secure = FlutterSecureStorage();

    String? token;
    try {
      token = await secure.read(key: _secureTokenKey);
    } on Exception {
      token = null;
    }
    final legacyToken = box.get(_kToken) as String?;
    if (token == null || token.isEmpty) token = legacyToken;

    // v3 迁移：后端 v1.72 起**只认设备令牌**（`ipt_` 前缀），静态 Token
    // 认证已移除。旧安装里躺着的静态令牌此时全是死凭据，若不当场清掉，
    // 首屏会带着它进主页、然后每个接口 401，用户完全看不出哪里错了。
    // 清掉后 isConfigured 为 false，直接进配对页重新登录。
    if (token != null && token.isNotEmpty && !token.startsWith('ipt_')) {
      token = null;
      try {
        await secure.delete(key: _secureTokenKey);
      } on Exception {
        // 安全存储异常时至少清掉 box 副本，重启不会把死令牌读回来。
      }
      await box.delete(_kToken);
    }

    // 迁移并销毁 Hive 里的明文副本。
    // 之前只读不删：早期版本写进去的明文 token 会永久躺在**未加密**的
    // settings.hive 里（`strings` 就能捞出来），Keystore 异常时 save() 还会
    // 主动再写一份明文回去。这台设备的运行前提是已 root，所以「要 root
    // 才能读到」这个门槛等于不存在。
    if (legacyToken != null && legacyToken.isNotEmpty) {
      try {
        await secure.write(key: _secureTokenKey, value: legacyToken);
        await box.delete(_kToken);
      } on Exception {
        // 安全存储不可用：保留副本，否则重启就丢 token（比泄露更影响可用性）。
      }
    }

    var deviceId = (box.get(_kDeviceId) as String?) ?? '';
    if (deviceId.isEmpty) {
      deviceId = _newDeviceId();
      await box.put(_kDeviceId, deviceId);
    }

    // v2：轮播默认动画从「滑动」改成「淡入淡出」。老版本把当时的默认值显式
    // 写进了 box，只改代码里的默认值对已装机的设备不起作用，这里迁移一次。
    const currentVersion = 3;
    final storedVersion = (box.get(_kSettingsVersion) as int?) ?? 1;
    var transition = TransitionEffect.fromStorage(
      box.get(_kTransitionEffect) as String?,
    );
    if (storedVersion < currentVersion) {
      if (storedVersion < 2 && transition == TransitionEffect.slide) {
        transition = TransitionEffect.fade;
        await box.put(_kTransitionEffect, transition.storageKey);
      }
      if (storedVersion < 3) {
        // v3：设备令牌替代静态 Token，token_hint / expires_at / 配对信息
        // 全部重来；旧实例身份字段没有对应值，保持为空即可。
        await box.delete(_kTokenHint);
        await box.delete(_kTokenExpiresAt);
        await box.delete(_kInstanceId);
        await box.delete(_kInstanceName);
        await box.delete(_kApiVersion);
        await box.delete(_kSpkiPin);
      }
      await box.put(_kSettingsVersion, currentVersion);
    }

    return HiveSettingsStore._(
      box,
      secure,
      AppSettings(
        baseUrl: (box.get(_kBaseUrl) as String?) ?? AppSettings.kDefaultBaseUrl,
        token: token ?? AppSettings.kDefaultToken,
        tokenHint: (box.get(_kTokenHint) as String?) ?? '',
        tokenExpiresAt: DateTime.tryParse(
          (box.get(_kTokenExpiresAt) as String?) ?? '',
        ),
        instanceId: (box.get(_kInstanceId) as String?) ?? '',
        instanceName: (box.get(_kInstanceName) as String?) ?? '',
        apiVersion: (box.get(_kApiVersion) as String?) ?? '',
        spkiPin: (box.get(_kSpkiPin) as String?) ?? '',
        deviceName:
            (box.get(_kDeviceName) as String?) ?? AppSettings.defaultDeviceName,
        orientationMode: OrientationMode.fromStorage(
          box.get(_kOrientationMode) as String?,
        ),
        deviceId: deviceId,
        playbackIntervalMs:
            (box.get(_kPlaybackIntervalMs) as int?) ??
            AppSettings.defaultPlaybackIntervalMs,
        prefetchCount:
            (box.get(_kPrefetchCount) as int?) ??
            AppSettings.defaultPrefetchCount,
        transitionEffect: transition,
        browseThumbLevel: BrowseThumbLevel.fromStorage(
          box.get(_kBrowseThumbLevel) as String?,
        ),
        cacheLimitBytes:
            (box.get(_kCacheLimitBytes) as int?) ??
            AppSettings.defaultCacheLimitBytes,
        cacheOriginalFile: (box.get(_kCacheOriginalFile) as bool?) ?? false,
        imageCacheLimitMb:
            (box.get(_kImageCacheLimitMb) as int?) ?? kImageCacheDefaultMb,
        // 旧版本允许 0（关闭）与 256/512MB，现按 1–5GB 夹紧：
        // 存盘值越界时直接落到最近的合法档，不会拿一个档位里没有的上限跑。
        mediaDiskCacheLimitMb: MediaDiskCache.clampLimitMb(
          (box.get(_kMediaDiskCacheLimitMb) as int?) ??
              MediaDiskCache.kDefaultLimitMb,
        ),
        mediaDiskCacheOriginals:
            (box.get(_kMediaDiskCacheOriginals) as bool?) ?? true,
      ),
    );
  }

  @override
  Future<void> save(AppSettings next) async {
    final withDevice = next.deviceId.isEmpty
        ? next.copyWith(deviceId: _newDeviceId())
        : next;
    await _box.put(_kBaseUrl, withDevice.baseUrl);
    await _box.put(_kTokenHint, withDevice.tokenHint);
    await _box.put(
      _kTokenExpiresAt,
      withDevice.tokenExpiresAt?.toUtc().toIso8601String() ?? '',
    );
    await _box.put(_kInstanceId, withDevice.instanceId);
    await _box.put(_kInstanceName, withDevice.instanceName);
    await _box.put(_kApiVersion, withDevice.apiVersion);
    await _box.put(_kSpkiPin, withDevice.spkiPin);
    await _box.put(_kDeviceName, withDevice.deviceName);
    await _box.put(_kOrientationMode, withDevice.orientationMode.storageKey);
    await _box.put(_kDeviceId, withDevice.deviceId);
    await _box.put(_kPlaybackIntervalMs, withDevice.playbackIntervalMs);
    await _box.put(_kPrefetchCount, withDevice.prefetchCount);
    await _box.put(_kTransitionEffect, withDevice.transitionEffect.storageKey);
    await _box.put(_kBrowseThumbLevel, withDevice.browseThumbLevel.storageKey);
    await _box.put(_kSettingsVersion, 3);
    await _box.put(_kCacheLimitBytes, withDevice.cacheLimitBytes);
    await _box.put(_kCacheOriginalFile, withDevice.cacheOriginalFile);
    await _box.put(_kImageCacheLimitMb, withDevice.imageCacheLimitMb);
    await _box.put(
      _kMediaDiskCacheLimitMb,
      withDevice.mediaDiskCacheLimitMb,
    );
    await _box.put(
      _kMediaDiskCacheOriginals,
      withDevice.mediaDiskCacheOriginals,
    );
    try {
      if (withDevice.token.isEmpty) {
        // 退出登录：令牌从安全存储里一并清掉，只清 box 会留下死凭据。
        await _secure.delete(key: _secureTokenKey);
        await _box.delete(_kToken);
      } else {
        await _secure.write(key: _secureTokenKey, value: withDevice.token);
        await _box.delete(_kToken);
      }
    } on Exception {
      // 安全存储不可用时退回 box，避免「设置了但重启丢失」。
      if (withDevice.token.isEmpty) {
        await _box.delete(_kToken);
      } else {
        await _box.put(_kToken, withDevice.token);
      }
    }
    _settings = withDevice;
    notifyListeners();
  }

  static String _newDeviceId() {
    final rand = Random();
    final buffer = StringBuffer('flutter-');
    for (var i = 0; i < 4; i++) {
      buffer.write(rand.nextInt(0x10000).toRadixString(16).padLeft(4, '0'));
    }
    return buffer.toString();
  }
}

/// 测试用内存实现。
class MemorySettingsStore extends SettingsStore {
  MemorySettingsStore([
    AppSettings initial = const AppSettings(deviceId: 'test-device'),
  ]) : _settings = initial;

  AppSettings _settings;

  @override
  AppSettings get settings => _settings;

  @override
  Future<void> save(AppSettings next) async {
    _settings = next;
    notifyListeners();
  }
}
