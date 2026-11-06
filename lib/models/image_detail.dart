import 'dart:ui' show Color;

/// 调色板单色（`palette_json.colors[]`）。
class PaletteColor {
  const PaletteColor({
    required this.hex,
    this.ratio = 0,
    this.h = 0,
    this.s = 0,
    this.l = 0,
  });

  final String hex;
  final double ratio;
  final double h;
  final double s;
  final double l;

  factory PaletteColor.fromJson(Map<String, dynamic> json) => PaletteColor(
    hex: (json['hex'] as String?) ?? '',
    ratio: (json['ratio'] as num?)?.toDouble() ?? 0,
    h: (json['h'] as num?)?.toDouble() ?? 0,
    s: (json['s'] as num?)?.toDouble() ?? 0,
    l: (json['l'] as num?)?.toDouble() ?? 0,
  );

  Color get color => parseHexColor(hex) ?? const Color(0xFF888888);

  int get percent => (ratio * 100).round();
}

/// 图片标签（`image_tags`）。
class ImageTag {
  const ImageTag({required this.tag, this.source = 'manual', this.score = 0});

  final String tag;

  /// `zeroshot` / `manual` / `llm`（后端文档 5.1）
  final String source;
  final double score;

  bool get isAuto => source != 'manual';

  factory ImageTag.fromJson(Map<String, dynamic> json) => ImageTag(
    tag: (json['tag'] as String?) ?? '',
    source: (json['source'] as String?) ?? 'manual',
    score: (json['score'] as num?)?.toDouble() ?? 0,
  );
}

/// 图片标签列表 + 被抑制的自动标签（`GET /api/images/:id/tags`）。
class ImageTagsResult {
  const ImageTagsResult({this.tags = const [], this.suppressed = const []});

  final List<ImageTag> tags;

  /// 被抑制的自动标签：从该图删除过，不会自动回来，可撤销。
  final List<String> suppressed;

  factory ImageTagsResult.fromJson(Map<String, dynamic> json) =>
      ImageTagsResult(
        tags: ((json['tags'] as List?) ?? const [])
            .map((e) => ImageTag.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        suppressed: [
          for (final e in (json['suppressed'] as List?) ?? const []) '$e',
        ],
      );
}

/// 图片详情（`GET /api/images/:id`）。
class ImageDetail {
  const ImageDetail({
    required this.id,
    this.filePath = '',
    this.ext = '',
    this.rootId,
    this.width = 0,
    this.height = 0,
    this.orientation = '',
    this.isAnimated = false,
    this.isWide = false,
    this.isPanorama = false,
    this.isMissing = false,
    this.fileSize = 0,
    this.dominantHex = '',
    this.colorCategory = '',
    this.colorTemperature = '',
    this.colorVibrancy = 0,
    this.takenAt,
    this.fileMtime,
    this.createdAt,
    this.updatedAt,
    this.gpsLat,
    this.gpsLon,
    this.gpsAltitude,
    this.feedback,
    this.colorStatus = 0,
    this.embeddingStatus = 0,
    this.tagStatus = 0,
    this.metadataStatus = 0,
    this.lastError,
    this.palette = const [],
    this.tags = const [],
    this.thumbnailUrl,
    this.fileUrl,
  });

  final int id;
  final String filePath;
  final String ext;
  final int? rootId;
  final int width;
  final int height;
  final String orientation;
  final bool isAnimated;
  final bool isWide;
  final bool isPanorama;
  final bool isMissing;
  final int fileSize;
  final String dominantHex;
  final String colorCategory;
  final String colorTemperature;
  final double colorVibrancy;
  final DateTime? takenAt;
  final DateTime? fileMtime;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final double? gpsLat;
  final double? gpsLon;
  final double? gpsAltitude;

  /// `like` / `dislike` / null
  final String? feedback;
  final int colorStatus;
  final int embeddingStatus;
  final int tagStatus;
  final int metadataStatus;
  final String? lastError;
  final List<PaletteColor> palette;
  final List<ImageTag> tags;

  /// v1.72 签名缩略图 URL（5 分钟绑设备）；老后端 / 免鉴权为 null。
  final String? thumbnailUrl;

  /// v1.72 签名原图 URL；老后端 / 免鉴权为 null。
  final String? fileUrl;

  double get aspectRatio => height == 0 ? 1 : width / height;

  String get dimensionLabel => '$width × $height';

  String get fileSizeLabel {
    if (fileSize <= 0) return '-';
    const units = ['B', 'KB', 'MB', 'GB'];
    var value = fileSize.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(value >= 100 || unit == 0 ? 0 : 1)} ${units[unit]}';
  }

  bool get hasGps => gpsLat != null && gpsLon != null;

  String get gpsLabel {
    if (!hasGps) return '无';
    final altitude = gpsAltitude == null
        ? ''
        : '（海拔 ${gpsAltitude!.round()} m）';
    return '${gpsLat!.toStringAsFixed(5)}, ${gpsLon!.toStringAsFixed(5)}$altitude';
  }

  ImageDetail copyWith({
    String? feedback,
    bool clearFeedback = false,
    List<ImageTag>? tags,
  }) => ImageDetail(
    id: id,
    filePath: filePath,
    ext: ext,
    rootId: rootId,
    width: width,
    height: height,
    orientation: orientation,
    isAnimated: isAnimated,
    isWide: isWide,
    isPanorama: isPanorama,
    isMissing: isMissing,
    fileSize: fileSize,
    dominantHex: dominantHex,
    colorCategory: colorCategory,
    colorTemperature: colorTemperature,
    colorVibrancy: colorVibrancy,
    takenAt: takenAt,
    fileMtime: fileMtime,
    createdAt: createdAt,
    updatedAt: updatedAt,
    gpsLat: gpsLat,
    gpsLon: gpsLon,
    gpsAltitude: gpsAltitude,
    feedback: clearFeedback ? null : (feedback ?? this.feedback),
    colorStatus: colorStatus,
    embeddingStatus: embeddingStatus,
    tagStatus: tagStatus,
    metadataStatus: metadataStatus,
    lastError: lastError,
    palette: palette,
    tags: tags ?? this.tags,
    thumbnailUrl: thumbnailUrl,
    fileUrl: fileUrl,
  );

  factory ImageDetail.fromJson(Map<String, dynamic> json) {
    final palette = json['palette_json'];
    return ImageDetail(
      id: (json['id'] as num).toInt(),
      filePath: (json['file_path'] as String?) ?? '',
      ext: (json['ext'] as String?) ?? '',
      rootId: (json['root_id'] as num?)?.toInt(),
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
      orientation: (json['orientation'] as String?) ?? '',
      isAnimated: (json['is_animated'] as bool?) ?? false,
      isWide: (json['is_wide'] as bool?) ?? false,
      isPanorama: (json['is_panorama'] as bool?) ?? false,
      isMissing: (json['is_missing'] as bool?) ?? false,
      fileSize: (json['file_size'] as num?)?.toInt() ?? 0,
      dominantHex: (json['dominant_hex'] as String?) ?? '',
      colorCategory: (json['color_category'] as String?) ?? '',
      colorTemperature: (json['color_temperature'] as String?) ?? '',
      colorVibrancy: (json['color_vibrancy'] as num?)?.toDouble() ?? 0,
      takenAt: _parseTime(json['taken_at']),
      fileMtime: _parseTime(json['file_mtime']),
      createdAt: _parseTime(json['created_at']),
      updatedAt: _parseTime(json['updated_at']),
      gpsLat: (json['gps_lat'] as num?)?.toDouble(),
      gpsLon: (json['gps_lon'] as num?)?.toDouble(),
      gpsAltitude: (json['gps_altitude'] as num?)?.toDouble(),
      feedback: json['feedback'] as String?,
      colorStatus: (json['color_status'] as num?)?.toInt() ?? 0,
      embeddingStatus: (json['embedding_status'] as num?)?.toInt() ?? 0,
      tagStatus: (json['tag_status'] as num?)?.toInt() ?? 0,
      metadataStatus: (json['metadata_status'] as num?)?.toInt() ?? 0,
      lastError: json['last_error'] as String?,
      palette: palette is Map
          ? ((palette['colors'] as List?) ?? const [])
                .map(
                  (e) =>
                      PaletteColor.fromJson((e as Map).cast<String, dynamic>()),
                )
                .toList()
          : const [],
      tags: ((json['tags'] as List?) ?? const [])
          .map((e) => ImageTag.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
      thumbnailUrl: (json['thumbnail_url'] as String?)?.trim(),
      fileUrl: (json['file_url'] as String?)?.trim(),
    );
  }

  static DateTime? _parseTime(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    // 时间戳为 0 或明显无效时不展示。
    if (parsed.year < 1900) return null;
    return parsed.toLocal();
  }
}

/// `#RRGGBB` → Color；解析失败返回 null。
Color? parseHexColor(String hex) {
  var value = hex.trim();
  if (value.startsWith('#')) value = value.substring(1);
  if (value.length == 6) value = 'FF$value';
  if (value.length != 8) return null;
  final parsed = int.tryParse(value, radix: 16);
  return parsed == null ? null : Color(parsed);
}
