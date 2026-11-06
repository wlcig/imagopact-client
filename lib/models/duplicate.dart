// v1.71–v1.72 重复图片检测模型（前端需求 §2.4）。

/// `GET /api/images/duplicates` 的一页分组结果。
class DuplicatePage {
  const DuplicatePage({
    this.items = const [],
    this.groupTotal = 0,
    this.imageTotal = 0,
    this.reclaimableBytes = 0,
    this.phashTotal = 0,
    this.phashMissing = 0,
    this.excludedPairs = 0,
    this.threshold = 1,
    this.updatedAt,
    this.limit = 50,
    this.offset = 0,
  });

  final List<DuplicateGroup> items;

  /// 满足条件的分组总数（分页前）。
  final int groupTotal;

  /// 参与分组的图片总数（分页前）。
  final int imageTotal;

  /// 所有分组「除建议保留项外」的文件大小之和。
  final int reclaimableBytes;

  /// 参与比对的图片数。
  final int phashTotal;

  /// 尚未算出 pHash 的有效图数；非 0 表示结果不完整，
  /// 可靠 `POST /api/process-jobs {"type":"phash"}` 补齐。
  final int phashMissing;

  /// 本次比对生效的人工排除对数。
  final int excludedPairs;

  /// 本次生效的汉明距离阈值（请求值被钳制后的结果）。
  final int threshold;

  /// 统计生成时间（结果带 60 秒缓存）。
  final DateTime? updatedAt;

  final int limit;
  final int offset;

  bool get hasMore => offset + items.length < groupTotal;

  factory DuplicatePage.fromJson(Map<String, dynamic> json) => DuplicatePage(
    items: [
      for (final raw in (json['items'] as List?) ?? const [])
        DuplicateGroup.fromJson((raw as Map).cast<String, dynamic>()),
    ],
    groupTotal: (json['group_total'] as num?)?.toInt() ?? 0,
    imageTotal: (json['image_total'] as num?)?.toInt() ?? 0,
    reclaimableBytes: (json['reclaimable_bytes'] as num?)?.toInt() ?? 0,
    phashTotal: (json['phash_total'] as num?)?.toInt() ?? 0,
    phashMissing: (json['phash_missing'] as num?)?.toInt() ?? 0,
    excludedPairs: (json['excluded_pairs'] as num?)?.toInt() ?? 0,
    threshold: (json['threshold'] as num?)?.toInt() ?? 1,
    updatedAt: _parseTime(json['updated_at']),
    limit: (json['limit'] as num?)?.toInt() ?? 50,
    offset: (json['offset'] as num?)?.toInt() ?? 0,
  );
}

/// 一组「看起来是同一张」的图片。
class DuplicateGroup {
  const DuplicateGroup({
    this.index = 0,
    this.count = 0,
    this.exact = false,
    this.maxDistance = 0,
    this.reclaimableBytes = 0,
    this.skippedPairs = 0,
    this.dir = '',
    this.images = const [],
  });

  /// 组在本次返回页内的序号（从 1 开始）。
  final int index;
  final int count;

  /// 组内 content_hash 全非空且相同——字节级复制，不是「看起来像」。
  final bool exact;

  /// 组内任意两张的最大 pHash 汉明距离；exact 组恒为 0。
  final int maxDistance;

  /// 除建议保留项外的文件大小之和。
  final int reclaimableBytes;

  /// 组内已被人工标记「不是重复」、但因传递路径仍连通的对数。
  /// 非 0 说明这组是「串」而不是「两两都像」。
  final int skippedPairs;

  /// 组内图片的**主导父目录**：出现次数最多的那个目录，并列时取字典序最小。
  ///
  /// 组内图片已按 (父目录, 文件名) 排好序，所以同目录的副本总是相邻；
  /// `sort=path` 用它把同一目录的多个组也排在一起，便于整目录清理。
  final String dir;

  final List<DuplicateImage> images;

  /// 建议保留的那张（服务端 keep 规则：分辨率乘积最大，其次文件最大）。
  DuplicateImage? get keepImage {
    for (final image in images) {
      if (image.keep) return image;
    }
    return null;
  }

  /// 除 keep 外的可清理项。
  List<DuplicateImage> get cleanupImages =>
      images.where((image) => !image.keep).toList();

  factory DuplicateGroup.fromJson(Map<String, dynamic> json) => DuplicateGroup(
    index: (json['index'] as num?)?.toInt() ?? 0,
    count: (json['count'] as num?)?.toInt() ?? 0,
    exact: json['exact'] as bool? ?? false,
    maxDistance: (json['max_distance'] as num?)?.toInt() ?? 0,
    reclaimableBytes: (json['reclaimable_bytes'] as num?)?.toInt() ?? 0,
    skippedPairs: (json['skipped_pairs'] as num?)?.toInt() ?? 0,
    dir: (json['dir'] as String?) ?? '',
    images: [
      for (final raw in (json['images'] as List?) ?? const [])
        DuplicateImage.fromJson((raw as Map).cast<String, dynamic>()),
    ],
  );
}

/// 组内一张图片。
class DuplicateImage {
  const DuplicateImage({
    required this.id,
    this.filePath = '',
    this.fileSize = 0,
    this.width = 0,
    this.height = 0,
    this.contentHash = '',
    this.phash = '',
    this.distance = 0,
    this.keep = false,
    this.isMissing = false,
  });

  final int id;
  final String filePath;
  final int fileSize;
  final int width;
  final int height;

  /// 非空即字节级一致。
  final String contentHash;

  /// 16 位十六进制（高位补 0）。
  final String phash;

  /// 与组内「建议保留」那张的汉明距离（保留项自身为 0）。
  final int distance;

  /// 建议保留项。
  final bool keep;

  /// 文件已缺失。
  final bool isMissing;

  String get dimensionLabel => '$width × $height';

  factory DuplicateImage.fromJson(Map<String, dynamic> json) => DuplicateImage(
    id: (json['id'] as num?)?.toInt() ?? 0,
    filePath: (json['file_path'] as String?) ?? '',
    fileSize: (json['file_size'] as num?)?.toInt() ?? 0,
    width: (json['width'] as num?)?.toInt() ?? 0,
    height: (json['height'] as num?)?.toInt() ?? 0,
    contentHash: (json['content_hash'] as String?) ?? '',
    phash: (json['phash'] as String?) ?? '',
    distance: (json['distance'] as num?)?.toInt() ?? 0,
    keep: json['keep'] as bool? ?? false,
    isMissing: json['is_missing'] as bool? ?? false,
  );
}

/// 「已忽略」列表的一行（人工标记不是重复的对）。
class DuplicateExclusion {
  const DuplicateExclusion({
    required this.imageIdA,
    required this.imageIdB,
    this.filePathA = '',
    this.filePathB = '',
    this.createdAt,
  });

  final int imageIdA;
  final int imageIdB;

  /// 图片已被删除时为空。
  final String filePathA;
  final String filePathB;
  final DateTime? createdAt;

  factory DuplicateExclusion.fromJson(Map<String, dynamic> json) =>
      DuplicateExclusion(
        imageIdA: (json['image_id_a'] as num?)?.toInt() ?? 0,
        imageIdB: (json['image_id_b'] as num?)?.toInt() ?? 0,
        filePathA: (json['file_path_a'] as String?) ?? '',
        filePathB: (json['file_path_b'] as String?) ?? '',
        createdAt: _parseTime(json['created_at']),
      );
}

/// `GET /api/images/duplicates/exclusions` 的一页。
class DuplicateExclusionPage {
  const DuplicateExclusionPage({
    this.items = const [],
    this.total = 0,
    this.limit = 50,
    this.offset = 0,
  });

  final List<DuplicateExclusion> items;
  final int total;
  final int limit;
  final int offset;

  bool get hasMore => offset + items.length < total;

  factory DuplicateExclusionPage.fromJson(Map<String, dynamic> json) =>
      DuplicateExclusionPage(
        items: [
          for (final raw in (json['items'] as List?) ?? const [])
            DuplicateExclusion.fromJson((raw as Map).cast<String, dynamic>()),
        ],
        total: (json['total'] as num?)?.toInt() ?? 0,
        limit: (json['limit'] as num?)?.toInt() ?? 50,
        offset: (json['offset'] as num?)?.toInt() ?? 0,
      );
}

/// `POST/DELETE /api/images/duplicates/exclusions` 的写入结果。
class DuplicateExclusionResult {
  const DuplicateExclusionResult({
    this.requested = 0,
    this.added = 0,
    this.ignored = 0,
    this.deleted = 0,
  });

  /// 规范化去重后的对数。
  final int requested;

  /// 实际新增（POST）。
  final int added;

  /// 已存在或图片已不存在的对数（POST）。
  final int ignored;

  /// 实际删除条数（DELETE）。
  final int deleted;

  factory DuplicateExclusionResult.fromJson(Map<String, dynamic> json) =>
      DuplicateExclusionResult(
        requested: (json['requested'] as num?)?.toInt() ?? 0,
        added: (json['added'] as num?)?.toInt() ?? 0,
        ignored: (json['ignored'] as num?)?.toInt() ?? 0,
        deleted: (json['deleted'] as num?)?.toInt() ?? 0,
      );
}

/// 宽松解析 RFC3339；失败返回 null 而不是把异常抛到 UI 层。
DateTime? _parseTime(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  return DateTime.tryParse(raw);
}
