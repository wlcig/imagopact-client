import '../models/image_brief.dart';
import '../models/image_detail.dart';
import 'api_client.dart';

/// 一条媒体请求：地址 + 请求头 + **稳定缓存键**。
///
/// - **签名 URL**（v1.72）：brief / detail 下发的 `thumbnail_url` / `file_url`，
///   凭据在 query 里（`?exp&did&sig`，5 分钟绑设备），请求头为空；
/// - **回退路径**：老后端 / 免鉴权模式下两字段为空，用 Authorization 头
///   直取 `/api/images/{id}/thumb|file`。
///
/// [cacheKey] 与 exp/sig **无关**（形如 `thumb:200:123` / `file:123`）：
/// 签名 URL 每 3.5 分钟轮换一次，若用完整 URL 做 ImageCache 键，
/// 整库缓存会随之失效、全部重新下载解码。 provider 只认 cacheKey，
/// URL 轮换不影响缓存命中（见 widgets/signed_media_image.dart）。
class MediaRef {
  const MediaRef(this.cacheKey, this.uri, this.headers);

  final String cacheKey;
  final Uri uri;
  final Map<String, String> headers;

  /// 是否走签名 URL（无请求头即签名）。
  bool get isSigned => headers.isEmpty;

  static String thumbKey(int id, int size) => 'thumb:$size:$id';
  static String fileKey(int id) => 'file:$id';
}

/// 媒体取址（前端需求 §2.3「媒体签名 URL」+ §7.8 后端契约）。
///
/// v1.72 起媒体 GET **只认签名参数**（后端文档：不再接受 Authorization），
/// 所以签名 URL 是唯一可靠路径；`Authorization` 回退只为兼容老后端保留。
///
/// 失效处理分两层：
/// 1. **主动刷新**：签名 5 分钟有效，列表页持有 briefs 超过约 4 分钟时
///    重新批量拉一次元数据换新 URL（见 `MediaEpoch`）；
/// 2. **被动重试**：加载中撞上 401（`signature_expired` / `invalid_signature`），
///    由展示组件回调重新拉取该项后重试（见 [MediaUrls.isSignatureError]）。
class MediaUrls {
  const MediaUrls._();

  /// 把后端下发的媒体地址归一到**当前服务地址**。
  ///
  /// v1.72.2 实测：后端下发的 `thumbnail_url` / `file_url` 是**相对路径**
  /// （`/api/images/123/thumb?exp=..&did=..&sig=..`），不是文档 §8.1 写的
  /// `https://` 绝对 URL。直接 `Uri.parse` 会得到一个**没有 host 的 Uri**，
  /// 丢给 `HttpClient.getUrl` 直接抛「无 host」——请求根本没发出去，
  /// 表现为**每一张图都是「缩略图加载失败」**（JSON 接口却完全正常，
  /// 因为它走的是客户端自己的 baseUrl）。
  ///
  /// 归一规则：只把 **origin** 换成当前服务地址的 scheme/host/port，
  /// **path 与 query 原样保留**（连原始的 percent-encoding 一起保留，
  /// 不做二次转义——签名覆盖的正是 `path + exp + did`）。
  ///
  /// 绝对 URL 也一并归一：它可能带 mDNS 主机名（平板未必解析得了），
  /// 且客户端的 SPKI pin 是对**当前配对实例**生效的——媒体理应走同一条
  /// 已验证的连接。改 origin 不影响后端的签名校验。
  ///
  /// [size] 是缩略图档位（200 / 800 / 1600）。后端签发 `thumbnail_url` 时
  /// 不带档位，服务端会按**默认 200** 生成——浏览页要的是 1600 档，
  /// 不补这个参数就是一张 200px 的糊图铺满 1920px 的屏。
  /// 档位参数**不参与签名**（签名只覆盖 `path + exp + did`），补它安全。
  static Uri resolveMediaUrl(String raw, ApiClient client, {int? size}) {
    final trimmed = raw.trim();
    final base = Uri.parse(client.baseUrl);
    if (!base.hasScheme || !base.hasAuthority) return Uri.parse(trimmed);

    // 只保留 path?query（原始字符串，保留 percent-encoding）。
    var pathAndQuery = trimmed;
    final schemeIdx = trimmed.indexOf('://');
    if (schemeIdx >= 0) {
      final afterScheme = trimmed.substring(schemeIdx + 3);
      final slash = afterScheme.indexOf('/');
      pathAndQuery = slash >= 0 ? afterScheme.substring(slash) : '/';
    }
    if (pathAndQuery.isEmpty) pathAndQuery = '/';

    if (size != null && size > 0) {
      pathAndQuery = _withQueryParam(pathAndQuery, 'size', '$size');
    }

    final origin = '${base.scheme}://${base.host}'
        '${base.hasPort ? ':${base.port}' : ''}';
    return Uri.parse('$origin$pathAndQuery');
  }

  /// 给 `path?query` 追加（或覆盖）一个查询参数，保持原始编码不被二次转义。
  static String _withQueryParam(String pathAndQuery, String key, String value) {
    final qIdx = pathAndQuery.indexOf('?');
    final path = qIdx >= 0 ? pathAndQuery.substring(0, qIdx) : pathAndQuery;
    final query = qIdx >= 0 ? pathAndQuery.substring(qIdx + 1) : '';
    final kept = query
        .split('&')
        .where((pair) => pair.isNotEmpty && !pair.startsWith('$key='))
        .toList();
    kept.add('$key=$value');
    return '$path?${kept.join('&')}';
  }

  /// 列表 / 网格缩略图：优先签名 `thumbnail_url`。
  static MediaRef thumbOf(ImageBrief brief, ApiClient client, {int size = 200}) {
    final signed = brief.thumbnailUrl?.trim();
    if (signed != null && signed.isNotEmpty) {
      return MediaRef(
        MediaRef.thumbKey(brief.id, size),
        resolveMediaUrl(signed, client, size: size),
        const {},
      );
    }
    return MediaRef(
      MediaRef.thumbKey(brief.id, size),
      client.thumbUri(brief.id, size: size),
      client.imageHeaders,
    );
  }

  /// 原图（动图完整数据）：优先签名 `file_url`。
  static MediaRef fileOf(ImageBrief brief, ApiClient client) {
    final signed = brief.fileUrl?.trim();
    if (signed != null && signed.isNotEmpty) {
      return MediaRef(
        MediaRef.fileKey(brief.id),
        resolveMediaUrl(signed, client),
        const {},
      );
    }
    return MediaRef(
      MediaRef.fileKey(brief.id),
      client.fileUri(brief.id),
      client.imageHeaders,
    );
  }

  /// 详情页缩略图 / 原图：同样优先签名字段。
  static MediaRef thumbOfDetail(ImageDetail detail, ApiClient client, {int size = 200}) {
    final signed = detail.thumbnailUrl?.trim();
    if (signed != null && signed.isNotEmpty) {
      return MediaRef(
        MediaRef.thumbKey(detail.id, size),
        resolveMediaUrl(signed, client, size: size),
        const {},
      );
    }
    return MediaRef(
      MediaRef.thumbKey(detail.id, size),
      client.thumbUri(detail.id, size: size),
      client.imageHeaders,
    );
  }

  static MediaRef fileOfDetail(ImageDetail detail, ApiClient client) {
    final signed = detail.fileUrl?.trim();
    if (signed != null && signed.isNotEmpty) {
      return MediaRef(
        MediaRef.fileKey(detail.id),
        resolveMediaUrl(signed, client),
        const {},
      );
    }
    return MediaRef(
      MediaRef.fileKey(detail.id),
      client.fileUri(detail.id),
      client.imageHeaders,
    );
  }

  /// 只有 id 的上下文（封面 / 模糊底图）：没有 brief 就没有签名 URL，
  /// 只能头直取。**v1.72 后端的媒体 GET 只认签名参数**，这里的直取会被
  /// 401 `invalid_signature` 拒掉；调用方应尽量传 brief（拿签名 URL）。
  static MediaRef thumbById(int id, ApiClient client, {int size = 200}) => MediaRef(
    MediaRef.thumbKey(id, size),
    client.thumbUri(id, size: size),
    client.imageHeaders,
  );

  /// 同 [thumbById]：没有 brief 就没有签名 URL，v1.72 后端会 401。
  static MediaRef fileById(int id, ApiClient client) => MediaRef(
    MediaRef.fileKey(id),
    client.fileUri(id),
    client.imageHeaders,
  );

  /// 识别「签名失效」：`Image.network` 的 HTTP 失败是
  /// `NetworkImageLoadException`（带 `statusCode`）。
  ///
  /// 用鸭子类型而不是 import Flutter 类型：core 层保持纯 Dart 可测，
  /// 也兼容底层把异常再包一层的场景。401 = `signature_expired` /
  /// `invalid_signature` / `device_revoked`，一律「刷新后重试」。
  ///
  /// 普通异常（SocketException / 自抛的 Exception）没有 statusCode，
  /// dynamic 访问会抛 NoSuchMethodError——这里兜住，一律算「非签名问题」。
  static bool isSignatureError(Object? error) {
    if (error == null) return false;
    try {
      final code = (error as dynamic).statusCode;
      return code is int && code == 401;
    } on Object {
      return false;
    }
  }
}
