/// `POST /api/images/batch` 返回的精简元数据（后端文档 10.2）。
class ImageBrief {
  const ImageBrief({
    required this.id,
    this.width = 0,
    this.height = 0,
    this.orientation = '',
    this.isAnimated = false,
    this.dominantHex = '',
    this.fileSize = 0,
    this.ext = '',
  });

  final int id;
  final int width;
  final int height;

  /// portrait / landscape / square / wide / panorama
  final String orientation;
  final bool isAnimated;
  final String dominantHex;
  final int fileSize;
  final String ext;

  factory ImageBrief.fromJson(Map<String, dynamic> json) => ImageBrief(
    id: (json['id'] as num).toInt(),
    width: (json['width'] as num?)?.toInt() ?? 0,
    height: (json['height'] as num?)?.toInt() ?? 0,
    orientation: (json['orientation'] as String?) ?? '',
    isAnimated: (json['is_animated'] as bool?) ?? false,
    dominantHex: (json['dominant_hex'] as String?) ?? '',
    fileSize: (json['file_size'] as num?)?.toInt() ?? 0,
    ext: (json['ext'] as String?) ?? '',
  );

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
}
