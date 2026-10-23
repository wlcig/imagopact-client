/// 筛选条件 JSON（后端文档 5.1）：`include` / `exclude` 共用同一个结构。
/// 字段内「或」、字段间「与」；exclude 命中即排除。
class ColorCondition {
  const ColorCondition({
    this.categories = const [],
    this.hueRanges = const [],
    this.temperature = const [],
    this.vibrancyMin,
    this.vibrancyMax,
    this.lightnessMin,
    this.lightnessMax,
  });

  /// red / orange / … / black。
  final List<String> categories;

  /// 色相区间，例如 `[[0, 20], [340, 360]]`。
  final List<List<int>> hueRanges;

  /// warm / neutral / cool。
  final List<String> temperature;
  final double? vibrancyMin;
  final double? vibrancyMax;
  final double? lightnessMin;
  final double? lightnessMax;

  bool get isEmpty =>
      categories.isEmpty &&
      hueRanges.isEmpty &&
      temperature.isEmpty &&
      vibrancyMin == null &&
      vibrancyMax == null &&
      lightnessMin == null &&
      lightnessMax == null;

  Map<String, dynamic> toJson() => {
    if (categories.isNotEmpty) 'categories': categories,
    if (hueRanges.isNotEmpty) 'hue_ranges': hueRanges,
    if (temperature.isNotEmpty) 'temperature': temperature,
    if (vibrancyMin != null) 'vibrancy_min': vibrancyMin,
    if (vibrancyMax != null) 'vibrancy_max': vibrancyMax,
    if (lightnessMin != null) 'lightness_min': lightnessMin,
    if (lightnessMax != null) 'lightness_max': lightnessMax,
  };

  factory ColorCondition.fromJson(Map<String, dynamic> json) => ColorCondition(
    categories: _strings(json['categories']),
    hueRanges: [
      for (final raw in (json['hue_ranges'] as List?) ?? const [])
        if (raw is List && raw.length >= 2)
          [(raw[0] as num).toInt(), (raw[1] as num).toInt()],
    ],
    temperature: _strings(json['temperature']),
    vibrancyMin: (json['vibrancy_min'] as num?)?.toDouble(),
    vibrancyMax: (json['vibrancy_max'] as num?)?.toDouble(),
    lightnessMin: (json['lightness_min'] as num?)?.toDouble(),
    lightnessMax: (json['lightness_max'] as num?)?.toDouble(),
  );
}

List<String> _strings(Object? raw) => [
  for (final e in (raw as List?) ?? const []) '$e',
];

class FilterCondition {
  const FilterCondition({
    this.tags = const [],
    this.colors,
    this.orientation = const [],
    this.isWide,
    this.isPanorama,
    this.isAnimated,
    this.dateFrom,
    this.dateTo,
    this.roots = const [],
    this.formats = const [],
    this.pathContains,
  });

  /// 标签（AND）。
  final List<String> tags;
  final ColorCondition? colors;

  /// landscape / portrait / square / wide / panorama。
  final List<String> orientation;
  final bool? isWide;
  final bool? isPanorama;
  final bool? isAnimated;
  final DateTime? dateFrom;
  final DateTime? dateTo;

  /// 来源根目录 id。
  final List<int> roots;

  /// 扩展名（不含点）。
  final List<String> formats;
  final String? pathContains;

  static const empty = FilterCondition();

  bool get isEmpty => activeCount == 0;

  int get activeCount {
    var n = 0;
    if (tags.isNotEmpty) n++;
    if (colors != null && !colors!.isEmpty) n++;
    if (orientation.isNotEmpty) n++;
    if (isWide != null) n++;
    if (isPanorama != null) n++;
    if (isAnimated != null) n++;
    if (dateFrom != null || dateTo != null) n++;
    if (roots.isNotEmpty) n++;
    if (formats.isNotEmpty) n++;
    if (pathContains != null && pathContains!.trim().isNotEmpty) n++;
    return n;
  }

  Map<String, dynamic> toJson() => {
    if (tags.isNotEmpty) 'tags': tags,
    if (colors != null && !colors!.isEmpty) 'colors': colors!.toJson(),
    if (orientation.isNotEmpty) 'orientation': orientation,
    if (isWide != null) 'is_wide': isWide,
    if (isPanorama != null) 'is_panorama': isPanorama,
    if (isAnimated != null) 'is_animated': isAnimated,
    if (dateFrom != null || dateTo != null)
      'date_range': {
        if (dateFrom != null) 'from': _date(dateFrom!),
        if (dateTo != null) 'to': _date(dateTo!),
      },
    if (roots.isNotEmpty) 'roots': roots,
    if (formats.isNotEmpty) 'formats': formats,
    if (pathContains != null && pathContains!.trim().isNotEmpty)
      'path_contains': pathContains!.trim(),
  };

  factory FilterCondition.fromJson(Map<String, dynamic> json) {
    final range = json['date_range'];
    DateTime? from;
    DateTime? to;
    if (range is Map) {
      from = DateTime.tryParse('${range['from']}');
      to = DateTime.tryParse('${range['to']}');
    }
    final colors = json['colors'];
    return FilterCondition(
      tags: _strings(json['tags']),
      colors: colors is Map
          ? ColorCondition.fromJson(colors.cast<String, dynamic>())
          : null,
      orientation: _strings(json['orientation']),
      isWide: json['is_wide'] as bool?,
      isPanorama: json['is_panorama'] as bool?,
      isAnimated: json['is_animated'] as bool?,
      dateFrom: from,
      dateTo: to,
      roots: [
        for (final e in (json['roots'] as List?) ?? const [])
          (e as num).toInt(),
      ],
      formats: _strings(json['formats']),
      pathContains: json['path_contains'] as String?,
    );
  }

  /// 页面顶部展示的一句话摘要。
  String get summary {
    final parts = <String>[
      if (tags.isNotEmpty) '标签 ${tags.join('、')}',
      if (orientation.isNotEmpty) orientation.join('/'),
      if (isAnimated == true) '仅动图',
      if (isWide == true) '仅宽幅',
      if (formats.isNotEmpty) formats.join('/').toUpperCase(),
      if (roots.isNotEmpty) '根目录 ${roots.join('、')}',
      if (pathContains != null && pathContains!.trim().isNotEmpty)
        '路径含「${pathContains!.trim()}」',
      if (dateFrom != null || dateTo != null)
        '日期 ${dateFrom == null ? '' : _date(dateFrom!)}~'
            '${dateTo == null ? '' : _date(dateTo!)}',
      if (colors != null && !colors!.isEmpty) '色彩条件',
    ];
    return parts.isEmpty ? '未设置筛选条件' : parts.join(' · ');
  }

  FilterCondition copyWith({
    List<String>? tags,
    ColorCondition? colors,
    bool clearColors = false,
    List<String>? orientation,
    bool? isWide,
    bool clearIsWide = false,
    bool? isPanorama,
    bool clearIsPanorama = false,
    bool? isAnimated,
    bool clearIsAnimated = false,
    DateTime? dateFrom,
    DateTime? dateTo,
    bool clearDates = false,
    List<int>? roots,
    List<String>? formats,
    String? pathContains,
  }) => FilterCondition(
    tags: tags ?? this.tags,
    colors: clearColors ? null : (colors ?? this.colors),
    orientation: orientation ?? this.orientation,
    isWide: clearIsWide ? null : (isWide ?? this.isWide),
    isPanorama: clearIsPanorama ? null : (isPanorama ?? this.isPanorama),
    isAnimated: clearIsAnimated ? null : (isAnimated ?? this.isAnimated),
    dateFrom: clearDates ? null : (dateFrom ?? this.dateFrom),
    dateTo: clearDates ? null : (dateTo ?? this.dateTo),
    roots: roots ?? this.roots,
    formats: formats ?? this.formats,
    pathContains: pathContains ?? this.pathContains,
  );

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// 后端支持的色彩分类（筛选与屏蔽共用）。
const List<String> colorCategories = [
  'red',
  'orange',
  'yellow',
  'green',
  'cyan',
  'blue',
  'purple',
  'pink',
  'brown',
  'white',
  'gray',
  'black',
];

const Map<String, String> colorCategoryLabels = {
  'red': '红',
  'orange': '橙',
  'yellow': '黄',
  'green': '绿',
  'cyan': '青',
  'blue': '蓝',
  'purple': '紫',
  'pink': '粉',
  'brown': '棕',
  'white': '白',
  'gray': '灰',
  'black': '黑',
};

const Map<String, String> temperatureLabels = {
  'warm': '暖',
  'neutral': '中性',
  'cool': '冷',
};
