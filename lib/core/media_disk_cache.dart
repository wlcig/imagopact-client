import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 浏览 / 详情用过的**图片字节**的磁盘缓存（LRU，按字节上限淘汰）。
///
/// 解决的痛点：原先客户端只把解码结果放进 Flutter 的 ImageCache（纯内存），
/// 退出应用即清空——每次冷启动翻第一屏都要把缩略图从头下载一遍，在 NAS
/// 上「翻页很慢」的观感有一半来自这里。现在把**服务端返回的原始字节**
/// 落到应用私有目录，重启后直接命中磁盘，不再发请求。
///
/// 与另外两份缓存的分工：
/// - `ImageCache`（内存，见 `core/image_cache.dart`）：解码后的位图，管
///   「同一进程内翻回去要不要重新解码」，上限几十 MB；
/// - 本类（磁盘）：原始编码字节（JPEG/WebP/PNG…），管「重启 / 隔天回来
///   要不要重新下载」，上限 GB 级；
/// - 「离线缓存」（图集下载）：用户显式下载的图集包，另一个模块，未接入。
///
/// 键的构成由调用方给出：`'<baseUrl>|<cacheKey>'`（如
/// `https://192.168.2.11:8443|thumb:1600:123`）。带 baseUrl 是必要的——
/// 换 NAS / 重新配对到另一台实例后，同一个 `thumb:1600:123` 是**另一张图**，
/// 只按 id 做键会拿到上一台实例的画面。
///
/// 淘汰策略：文件名是键的 SHA-1（不可逆，不泄露图片 id 之外的任何东西），
/// 按文件 mtime 当「最后一次使用时间」做 LRU。命中时若 mtime 超过 1 小时
/// 才刷新一次，避免每次读都写一次元数据（对闪存不友好）。
class MediaDiskCache {
  MediaDiskCache({
    required this.dir,
    required this.limitBytes,
    this.cacheOriginals = true,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// 全局实例：由 `main()` 启动时装配；为 null 表示磁盘缓存不可用
  /// （初始化失败 / 测试环境），此时 [SignedMediaImage] 退回纯网络路径。
  static MediaDiskCache? instance;

  /// 磁盘缓存的字节上限选项（MB）：下限 1GB、上限 5GB，默认 2GB。
  ///
  /// 不提供「关闭」档：缩略图几百 KB 一张，1GB 已经能留几千张历史，
  /// 真不想要这块占用可以「清空磁盘缓存」，但没必要把冷启动退回全量下载。
  static const List<int> kLimitOptionsMb = [1024, 1536, 2048, 3072, 4096, 5120];

  /// 档位下限 / 上限（MB），读取存盘值时按此夹紧。
  static const int kMinLimitMb = 1024;
  static const int kMaxLimitMb = 5120;

  /// 默认上限 2GB：按 1600 档缩略图 200–400KB 计，约能留 5000–8000 张的
  /// 浏览历史；再算上详情页看过的原图（单张 5–20MB）也够用。
  static const int kDefaultLimitMb = 2048;

  /// 把任意存盘值收进 [kMinLimitMb]–[kMaxLimitMb]。
  static int clampLimitMb(int mb) =>
      mb <= kMinLimitMb ? kMinLimitMb : (mb >= kMaxLimitMb ? kMaxLimitMb : mb);

  /// **单条**上限的下限（8MB）。注意它约束的是「单条上限」这个数，不是
  /// 「单张图的大小」——真正的单条上限是 `max(8MB, 总上限 / 4)`：
  /// 1GB → 256MB、2GB → 512MB、5GB → 1.25GB。8MB 只是兜底，防止总上限
  /// 被设得极小时（< 32MB）连一张缩略图都存不下。
  ///
  /// 所以 30–40MB 的原图在现有档位下都能正常落盘；这条限制只挡「占掉总
  /// 容量四分之一以上的单个文件」——那种一旦写入就会把几十张缩略图挤出去，
  /// 命中一次却只省一次下载，不划算。
  static const int kEntryCapFloorBytes = 8 * 1024 * 1024;

  /// 按总上限算出的单条上限（字节）。
  static int entryCapBytes(int limitBytes) =>
      math.max(kEntryCapFloorBytes, limitBytes ~/ 4);

  /// 命中后刷新 mtime 的最小间隔。
  static const int kTouchIntervalMs = 60 * 60 * 1000;

  /// 磁盘缓存键：`<baseUrl>|<cacheKey>`（形如
  /// `https://192.168.2.8:8443|file:123`）。
  ///
  /// 统一在这里拼，是因为除了 [SignedMediaImage] 取图，详情页「设为壁纸」
  /// 也要拿**同一张原图**的字节。两边各拼一份字符串，早晚会有一边改了拼法，
  /// 结果就是"明明看过这张图，设壁纸却又重下一遍"。
  static String keyFor(String baseUrl, String cacheKey) => '$baseUrl|$cacheKey';

  final Directory dir;
  final DateTime Function() _now;

  /// 是否缓存**原图**（`file:` 键）。默认开：详情页看过的原图重开即秒出。
  /// 关掉后只缓存缩略图，适合存储紧张的设备。
  bool cacheOriginals;

  /// 字节上限，0 = 关闭。改它请走 [configure]（会顺带触发淘汰）。
  int limitBytes;
  int _totalBytes = 0;
  bool _ready = false;
  Future<void>? _initFuture;
  bool _trimming = false;
  bool _trimAgain = false;

  /// 相对路径（`ab/<sha1>.img`）→ 体积与最后使用时间。
  final Map<String, _Entry> _index = {};

  /// 同一键的并发写入去重。
  final Set<String> _inflight = {};

  bool get enabled => limitBytes > 0;
  bool get ready => _ready;
  String get path => dir.path;

  /// 建目录并扫描已有文件（重建索引）。可重复调用，只真正执行一次。
  ///
  /// 扫描放在后台：启动流程不 await 它，首屏不必等上万次 stat。扫描完成前
  /// 读写仍可用（只是 [stats] 的占用数暂时偏小，淘汰推迟到扫描结束）。
  Future<void> init() => _initFuture ??= _doInit();

  Future<void> _doInit() async {
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final name = entity.path;
        if (name.endsWith('.tmp')) {
          // 上次写到一半被杀掉留下的残片。
          try {
            await entity.delete();
          } on FileSystemException {
            // 删不掉就留着，下次启动再试。
          }
          continue;
        }
        if (!name.endsWith('.img')) continue;
        try {
          final stat = await entity.stat();
          _index[_relativeOfAbsolute(name)] = _Entry(
            stat.size,
            stat.modified.millisecondsSinceEpoch,
          );
        } on FileSystemException {
          // 单个文件读不到（被删 / 权限）：跳过，不影响其它条目。
        }
      }
    } on FileSystemException {
      // 目录不可用：当成空缓存，读写各自会失败并静默，不影响看图。
    }
    _totalBytes = _index.values.fold(0, (sum, e) => sum + e.bytes);
    _ready = true;
    await trim();
  }

  /// 改上限 / 是否缓存原图。改小会立刻触发一次淘汰（可 await 落定）。
  Future<void> configure({int? limitBytes, bool? cacheOriginals}) async {
    if (limitBytes != null) this.limitBytes = limitBytes;
    if (cacheOriginals != null) this.cacheOriginals = cacheOriginals;
    if (!enabled) {
      await clear();
    } else {
      await trim();
    }
  }

  /// 读磁盘缓存；未命中返回 null。
  Future<Uint8List?> read(String key) async {
    if (!enabled) return null;
    final rel = _relativeOfKey(key);
    final file = File(_absoluteOf(rel));
    try {
      if (!await file.exists()) {
        // 索引里有、文件没了（外部清理 / 半删）：顺手把账抹平。
        final stale = _index.remove(rel);
        if (stale != null) _totalBytes -= stale.bytes;
        return null;
      }
      final bytes = await file.readAsBytes();
      final now = _now().millisecondsSinceEpoch;
      final entry = _index[rel];
      if (entry == null) {
        _index[rel] = _Entry(bytes.length, now);
        _totalBytes += bytes.length;
      } else if (now - entry.lastUsed > kTouchIntervalMs) {
        entry.lastUsed = now;
        unawaited(_touch(file, now));
      }
      return bytes;
    } on FileSystemException {
      return null;
    }
  }

  /// 写入缓存。
  ///
  /// 展示层用 `unawaited(cache.put(...))` 调用——存缓存不该拖慢出图；
  /// 测试里可以 await 它拿到确定的落盘结果。
  Future<void> put(String key, Uint8List bytes, {bool original = false}) async {
    if (!enabled || bytes.isEmpty) return;
    if (original && !cacheOriginals) return;
    final cap = entryCapBytes(limitBytes);
    if (bytes.length > cap) return;
    if (!_inflight.add(key)) return;
    try {
      await _put(key, bytes);
    } finally {
      _inflight.remove(key);
    }
  }

  Future<void> _put(String key, Uint8List bytes) async {
    final rel = _relativeOfKey(key);
    final file = File(_absoluteOf(rel));
    try {
      final existing = _index[rel];
      final now = _now().millisecondsSinceEpoch;
      if (existing != null && existing.bytes == bytes.length) {
        // 同一张图重复写入（预取 + 正式显示）：只更新使用时间。
        if (now - existing.lastUsed > kTouchIntervalMs) {
          existing.lastUsed = now;
          await _touch(file, now);
        }
        return;
      }
      await file.parent.create(recursive: true);
      // 先写临时文件再 rename：进程被杀不会留下半张图被当成命中。
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: false);
      await tmp.rename(file.path);
      final previous = _index[rel]?.bytes ?? 0;
      _index[rel] = _Entry(bytes.length, now);
      _totalBytes += bytes.length - previous;
      await trim();
    } on FileSystemException {
      // 磁盘满 / 无权限：缓存是尽力而为，失败只影响下次要不要重下。
    }
  }

  /// 清空磁盘缓存（删掉所有字节），上限与开关保持不变。
  Future<void> clear() async {
    _index.clear();
    _totalBytes = 0;
    try {
      if (!await dir.exists()) return;
      await for (final entity in dir.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } on FileSystemException {
          // 单个文件删不掉：留着，下次淘汰会再处理。
        }
      }
    } on FileSystemException {
      // 目录都读不到：无事可做。
    }
  }

  /// 超限时按 LRU 删到上限的 90%（留 10% 余量，避免每写一张就淘汰一次）。
  Future<void> trim() async {
    if (!enabled || !_ready) return;
    if (_trimming) {
      _trimAgain = true;
      return;
    }
    if (_totalBytes <= limitBytes) return;
    _trimming = true;
    try {
      final target = (limitBytes * 0.9).round();
      final ordered = _index.entries.toList()
        ..sort((a, b) => a.value.lastUsed.compareTo(b.value.lastUsed));
      for (final item in ordered) {
        if (_totalBytes <= target) break;
        try {
          await File(_absoluteOf(item.key)).delete();
        } on FileSystemException {
          // 已经不在了：账照减，否则占用永远降不下来。
        }
        _index.remove(item.key);
        _totalBytes -= item.value.bytes;
      }
      if (_totalBytes < 0) _totalBytes = 0;
    } finally {
      _trimming = false;
    }
    if (_trimAgain) {
      _trimAgain = false;
      await trim();
    }
  }

  MediaDiskStats stats() => MediaDiskStats(
    bytes: _totalBytes,
    entries: _index.length,
    limitBytes: limitBytes,
    ready: _ready,
    path: dir.path,
  );

  Future<void> _touch(File file, int nowMs) async {
    try {
      await file.setLastModified(DateTime.fromMillisecondsSinceEpoch(nowMs));
    } on FileSystemException {
      // 不支持改时间戳：LRU 精度下降，不影响正确性。
    }
  }

  String _relativeOfKey(String key) {
    final digest = sha1.convert(utf8.encode(key)).toString();
    return '${digest.substring(0, 2)}/$digest.img';
  }

  String _absoluteOf(String relative) => '${dir.path}/$relative';

  String _relativeOfAbsolute(String absolute) {
    final prefix = '${dir.path}/';
    return absolute.startsWith(prefix)
        ? absolute.substring(prefix.length).replaceAll(r'\', '/')
        : absolute;
  }
}

class _Entry {
  _Entry(this.bytes, this.lastUsed);

  final int bytes;
  int lastUsed;
}

/// 磁盘缓存的只读快照（设置页展示用）。
class MediaDiskStats {
  const MediaDiskStats({
    required this.bytes,
    required this.entries,
    required this.limitBytes,
    required this.ready,
    required this.path,
  });

  /// 已占用字节数。
  final int bytes;

  /// 缓存条目数（缩略图 + 原图各算一条）。
  final int entries;

  /// 上限字节数（0 = 关闭）。
  final int limitBytes;

  /// 启动期扫描是否已完成；未完成时 [bytes] 可能偏小。
  final bool ready;

  final String path;

  bool get enabled => limitBytes > 0;

  double get usageRatio =>
      limitBytes <= 0 ? 0 : (bytes / limitBytes).clamp(0.0, 1.0);
}
