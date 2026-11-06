/// 媒体加载的**失败冷却表**（负缓存）。
///
/// 解决的坑：图片加载失败时，`SignedMediaImage` 必须把缓存键从 `ImageCache`
/// 里移除——否则同一个键永远绑着那个失败的 completer，之后重试也加载不回来。
/// 但「移除」意味着**下一次重建就会重发请求**：列表页滚回去、任一 setState、
/// 签名刷新都会重建卡片。于是：
///
/// - 文件已被删除的图（**404**）会被反复请求；
/// - 签名过期的图（**401**）会被反复请求，而且没接刷新回调时永远失败。
///
/// 表现就是用户看到的「在搜索页一滑，后台就一堆请求」。
///
/// 这里给失败加一个**按状态码分档的冷却窗口**：冷却期内直接失败返回，
/// 不发网络请求；冷却结束后允许重试（文件可能已被扫描补齐、签名可能已刷新）。
///
/// 键与磁盘缓存一致（`<baseUrl>|<cacheKey>`），换 NAS 不会串。
class MediaFailureCache {
  MediaFailureCache._();

  /// 失败记录表。Dart 的默认 Map 字面量就是 LinkedHashMap，保持插入顺序，
  /// 便于「超上限丢最旧的一条」。
  static final Map<String, _Record> _records = <String, _Record>{};

  /// 记录条数上限。超了丢最旧的一条——失败记录只用于「短期别再试」，
  /// 丢了最坏结果是多做一次请求，不会出错。
  static const int maxRecords = 512;

  /// 404：文件已经不在磁盘上，等下一次扫描补齐再说。
  static const Duration _cooldownNotFound = Duration(minutes: 3);

  /// 401 / 403：签名过期或设备被撤销。刷新回调拿到新 URL 就能恢复，
  /// 窗口不宜太长，但也不能没有——否则退化成「每次重建都重试」。
  static const Duration _cooldownUnauthorized = Duration(seconds: 15);

  /// 5xx / 429 / 超时 / socket 错误：服务端或链路抖动，等一会儿再试。
  static const Duration _cooldownTransient = Duration(seconds: 20);

  /// 其它 4xx：多半是配置或权限问题，短一点。
  static const Duration _cooldownOther = Duration(seconds: 60);

  /// 状态码 → 冷却时长。
  static Duration cooldownFor(int? statusCode) {
    if (statusCode == null) return _cooldownTransient;
    if (statusCode == 404) return _cooldownNotFound;
    if (statusCode == 401 || statusCode == 403) return _cooldownUnauthorized;
    if (statusCode >= 500) return _cooldownTransient;
    if (statusCode == 408 || statusCode == 429) return _cooldownTransient;
    return _cooldownOther;
  }

  /// 冷却期内返回 true——应当直接失败返回，**不要发请求**。
  static bool isCoolingDown(String key, {DateTime? now}) {
    final record = _records[key];
    if (record == null) return false;
    final at = now ?? DateTime.now();
    if (at.difference(record.at) >= record.cooldown) {
      _records.remove(key);
      return false;
    }
    return true;
  }

  /// 记一次失败（冷却窗口从此刻起算）。
  static void record(String key, int? statusCode, {DateTime? now}) {
    final at = now ?? DateTime.now();
    _records.remove(key);
    _records[key] = _Record(at: at, cooldown: cooldownFor(statusCode));
    while (_records.length > maxRecords) {
      _records.remove(_records.keys.first);
    }
  }

  /// 加载成功（或文件已回到磁盘）后清掉记录。
  static void clear(String key) => _records.remove(key);

  /// 清空全部（用户手动清图片缓存时一并清掉）。
  static int clearAll() {
    final n = _records.length;
    _records.clear();
    return n;
  }

  /// 当前记录数（设置页展示用）。
  static int get length => _records.length;

  /// 冷却中的记录数（设置页展示用）。
  static int get coolingCount => _records.length;
}

class _Record {
  _Record({required this.at, required this.cooldown});

  final DateTime at;
  final Duration cooldown;
}
