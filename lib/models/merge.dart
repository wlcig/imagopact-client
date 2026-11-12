// v1.72.10–v1.72.12 目录对聚合与文件夹合并模型。
//
// 对应后端文档《目录对聚合与文件夹合并需求文档.md》：
// - L1 `GET /api/images/duplicates/folders`  目录组（哪些目录是同一套图）
// - L2 `POST /api/images/merge/plan`          合并预览（锚定式 N 路一对一配对）
// - 执行 `POST/GET/DELETE /api/images/merge/jobs[...]`

/// `GET /api/images/duplicates/folders` 的一页目录组。
class MergeFolderPage {
  const MergeFolderPage({
    this.items = const [],
    this.total = 0,
    this.limit = 20,
    this.offset = 0,
    this.page = 0,
    this.pageSize = 0,
    this.totalPages = 0,
    this.threshold = 2,
    this.minShared = 3,
    this.minCoverage = 0.6,
    this.includeContainment = false,
    this.containMinShared = 1,
    this.containMinCoverage = 0.98,
    this.phashTotal = 0,
    this.phashMissing = 0,
    this.updatedAt,
  });

  final List<MergeFolderGroup> items;

  /// 目录组总数（分页前）。
  final int total;

  final int limit;
  final int offset;

  /// v1.74.5 起的统一分页回显；老响应没有时为 0。
  final int page;
  final int pageSize;
  final int totalPages;

  /// 本次生效的 pHash 汉明距离阈值。
  final int threshold;

  /// 两目录最少配对数（低于它不连边）。
  final int minShared;

  /// 两侧覆盖率下限（取两侧较小值）。
  final double minCoverage;

  /// 是否把「一侧被另一侧包含」也作为一组（v1.74.6，默认 false）。
  final bool includeContainment;

  /// 包含边的最少配对数。
  final int containMinShared;

  /// 被包含侧的覆盖率下限。
  final double containMinCoverage;

  /// 参与比对的图片数。
  final int phashTotal;

  /// 尚未算出 pHash 的图片数；非 0 表示目录组可能少判。
  final int phashMissing;

  /// 统计生成时间（服务端带 60 秒缓存）。
  final DateTime? updatedAt;

  bool get hasMore => offset + items.length < total;

  factory MergeFolderPage.fromJson(Map<String, dynamic> json) =>
      MergeFolderPage(
        items: [
          for (final raw in (json['items'] as List?) ?? const [])
            MergeFolderGroup.fromJson((raw as Map).cast<String, dynamic>()),
        ],
        total: (json['total'] as num?)?.toInt() ?? 0,
        limit: (json['limit'] as num?)?.toInt() ?? 20,
        offset: (json['offset'] as num?)?.toInt() ?? 0,
        page: (json['page'] as num?)?.toInt() ?? 0,
        pageSize: (json['page_size'] as num?)?.toInt() ?? 0,
        totalPages: (json['total_pages'] as num?)?.toInt() ?? 0,
        threshold: (json['threshold'] as num?)?.toInt() ?? 2,
        minShared: (json['min_shared'] as num?)?.toInt() ?? 3,
        minCoverage: (json['min_coverage'] as num?)?.toDouble() ?? 0.6,
        includeContainment:
            json['include_containment'] as bool? ?? false,
        containMinShared: (json['contain_min_shared'] as num?)?.toInt() ?? 1,
        containMinCoverage:
            (json['contain_min_coverage'] as num?)?.toDouble() ?? 0.98,
        phashTotal: (json['phash_total'] as num?)?.toInt() ?? 0,
        phashMissing: (json['phash_missing'] as num?)?.toInt() ?? 0,
        updatedAt: _parseTime(json['updated_at']),
      );
}

/// 一个目录组：一套图集的几份拷贝（2–16 个目录）。
class MergeFolderGroup {
  const MergeFolderGroup({
    this.index = 0,
    this.kind = 'duplicate',
    this.sets = const [],
    this.pairs = const [],
    this.sharedPairs = 0,
    this.totalFiles = 0,
    this.totalBytes = 0,
    this.outputFiles = 0,
    this.outputBytes = 0,
    this.reclaimableBytes = 0,
    this.duplicateFiles = 0,
    this.mergedClusters = 0,
    this.coverage = 0,
    this.degraded = false,
    this.warnings = const [],
  });

  /// 组在本次返回页内的序号（从 1 开始）。
  final int index;

  /// duplicate（互相成套）/ containment（一侧被另一侧包含，v1.74.6）。
  /// containment 组**不能**整组合并成一份——合并只会带走被包含的那几张。
  final String kind;

  /// 组内的图集目录。
  final List<MergeSetSummary> sets;

  /// 组内的目录边（两两配对关系）。
  final List<MergeSetPair> pairs;

  /// 是否 containment 组（有任一条包含边即为 containment）。
  bool get isContainment => kind == 'containment';

  /// 各边 shared 之和（会重复计入同时出现在多条边上的图）。
  final int sharedPairs;

  final int totalFiles;
  final int totalBytes;

  /// 合并后的产物文件数 / 字节数。
  final int outputFiles;
  final int outputBytes;

  /// 可回收字节数。
  final int reclaimableBytes;

  /// 合并后少掉的文件数。
  final int duplicateFiles;

  /// 真正跨目录配上的簇数。
  final int mergedClusters;

  /// 组内各边 min(covA, covB) 的最小值——最弱的边决定这组有多可信。
  final double coverage;

  /// true 表示某次配对规模超限、降级为贪心（非全局最优）。
  final bool degraded;

  final List<String> warnings;

  /// 目录组里的目录路径（合并的输入）。
  List<String> get dirs => [for (final set in sets) set.dir];

  factory MergeFolderGroup.fromJson(Map<String, dynamic> json) =>
      MergeFolderGroup(
        index: (json['index'] as num?)?.toInt() ?? 0,
        kind: (json['kind'] as String?) ?? 'duplicate',
        sets: [
          for (final raw in (json['sets'] as List?) ?? const [])
            MergeSetSummary.fromJson((raw as Map).cast<String, dynamic>()),
        ],
        pairs: [
          for (final raw in (json['pairs'] as List?) ?? const [])
            MergeSetPair.fromJson((raw as Map).cast<String, dynamic>()),
        ],
        sharedPairs: (json['shared_pairs'] as num?)?.toInt() ?? 0,
        totalFiles: (json['total_files'] as num?)?.toInt() ?? 0,
        totalBytes: (json['total_bytes'] as num?)?.toInt() ?? 0,
        outputFiles: (json['output_files'] as num?)?.toInt() ?? 0,
        outputBytes: (json['output_bytes'] as num?)?.toInt() ?? 0,
        reclaimableBytes: (json['reclaimable_bytes'] as num?)?.toInt() ?? 0,
        duplicateFiles: (json['duplicate_files'] as num?)?.toInt() ?? 0,
        mergedClusters: (json['merged_clusters'] as num?)?.toInt() ?? 0,
        coverage: (json['coverage'] as num?)?.toDouble() ?? 0,
        degraded: json['degraded'] as bool? ?? false,
        warnings: [
          for (final raw in (json['warnings'] as List?) ?? const [])
            '$raw',
        ],
      );
}

/// 一个图集目录的概况。
class MergeSetSummary {
  const MergeSetSummary({
    required this.dir,
    this.files = 0,
    this.bytes = 0,
    this.subdirs = 0,
    this.onlyFiles = 0,
  });

  /// 图集目录（扫描根下的第一层目录，含其下一层子目录里的图）。
  final String dir;

  /// 参与比对的有效图数（与覆盖率分子同源）。
  final int files;

  final int bytes;

  /// 该图集里出现过图片的子目录数。
  final int subdirs;

  /// 没有副本的图数（合并后原样带出去）。
  final int onlyFiles;

  /// 目录名的最后一段（用于生成产物名候选）。
  String get basename {
    final parts = dir.split('/').where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? dir : parts.last;
  }

  factory MergeSetSummary.fromJson(Map<String, dynamic> json) =>
      MergeSetSummary(
        dir: (json['dir'] as String?) ?? '',
        files: (json['files'] as num?)?.toInt() ?? 0,
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        subdirs: (json['subdirs'] as num?)?.toInt() ?? 0,
        onlyFiles: (json['only_files'] as num?)?.toInt() ?? 0,
      );
}

/// 两个图集之间的配对关系。
class MergeSetPair {
  const MergeSetPair({
    required this.a,
    required this.b,
    this.kind = 'duplicate',
    this.superset = '',
    this.shared = 0,
    this.coverageA = 0,
    this.coverageB = 0,
    this.maxDistance = 0,
  });

  final String a;
  final String b;

  /// duplicate（两侧互相成套）/ containment（一侧被另一侧包含，v1.74.6）。
  final String kind;

  /// 包含关系里的大侧目录；duplicate 时为空。
  final String superset;

  /// 双射配对数。
  final int shared;

  final double coverageA;
  final double coverageB;
  final int maxDistance;

  factory MergeSetPair.fromJson(Map<String, dynamic> json) => MergeSetPair(
    a: (json['a'] as String?) ?? '',
    b: (json['b'] as String?) ?? '',
    kind: (json['kind'] as String?) ?? 'duplicate',
    superset: (json['superset'] as String?) ?? '',
    shared: (json['shared'] as num?)?.toInt() ?? 0,
    coverageA: (json['coverage_a'] as num?)?.toDouble() ?? 0,
    coverageB: (json['coverage_b'] as num?)?.toDouble() ?? 0,
    maxDistance: (json['max_distance'] as num?)?.toInt() ?? 0,
  );
}

/// `POST /api/images/merge/plan` 的合并计划。
class MergePlan {
  const MergePlan({
    this.dirs = const [],
    this.primary = 0,
    this.threshold = 2,
    this.outputName = '',
    this.nameCandidates = const [],
    this.outputDir = '',
    this.planHash = '',
    this.keepApplied = 0,
    this.stats = const MergePlanStats(),
    this.clusters = const [],
    this.unmatched = const [],
    this.degraded = false,
    this.warnings = const [],
  });

  /// 参与合并的图集目录（顺序有语义：第一个通常是正本）。
  final List<String> dirs;

  /// 锚定目录下标。
  final int primary;

  final int threshold;

  /// 产物目录名。
  final String outputName;

  /// 产物目录名的候选（服务端按末段名去重生成）。
  final List<String> nameCandidates;

  /// 执行时会写入的目录（预览阶段就能看到）。
  final String outputDir;

  /// 计划哈希：创建任务时带上，服务端重算比对，不一致返回 409。
  final String planHash;

  /// 本次生效的保留项覆盖条数（0 = 全部沿用算法默认，v1.74.8）。
  final int keepApplied;

  final MergePlanStats stats;

  /// 簇：每簇至多每个目录一张。
  final List<MergePlanCluster> clusters;

  /// 没有配上的图（合并后原样带出去）。
  final List<MergePlanItem> unmatched;

  /// 配对降级为贪心（非全局最优）。
  final bool degraded;

  final List<String> warnings;

  factory MergePlan.fromJson(Map<String, dynamic> json) => MergePlan(
    dirs: [for (final raw in (json['dirs'] as List?) ?? const []) '$raw'],
    primary: (json['primary'] as num?)?.toInt() ?? 0,
    threshold: (json['threshold'] as num?)?.toInt() ?? 2,
    outputName: (json['output_name'] as String?) ?? '',
    nameCandidates: [
      for (final raw in (json['name_candidates'] as List?) ?? const []) '$raw',
    ],
    outputDir: (json['output_dir'] as String?) ?? '',
    planHash: (json['plan_hash'] as String?) ?? '',
    keepApplied: (json['keep_applied'] as num?)?.toInt() ?? 0,
    stats: MergePlanStats.fromJson(
      ((json['stats'] as Map?) ?? const {}).cast<String, dynamic>(),
    ),
    clusters: [
      for (final raw in (json['clusters'] as List?) ?? const [])
        MergePlanCluster.fromJson((raw as Map).cast<String, dynamic>()),
    ],
    unmatched: [
      for (final raw in (json['unmatched'] as List?) ?? const [])
        MergePlanItem.fromJson((raw as Map).cast<String, dynamic>()),
    ],
    degraded: json['degraded'] as bool? ?? false,
    warnings: [
      for (final raw in (json['warnings'] as List?) ?? const []) '$raw',
    ],
  );
}

/// 计划统计。
class MergePlanStats {
  const MergePlanStats({
    this.sourceFiles = 0,
    this.sourceBytes = 0,
    this.outputFiles = 0,
    this.outputBytes = 0,
    this.duplicateFiles = 0,
    this.reclaimableBytes = 0,
    this.clusterCount = 0,
    this.mergedClusters = 0,
  });

  final int sourceFiles;
  final int sourceBytes;
  final int outputFiles;
  final int outputBytes;

  /// 合并后少掉的文件数。
  final int duplicateFiles;

  final int reclaimableBytes;

  /// 簇总数。
  final int clusterCount;

  /// 真正跨目录配上的簇数。
  final int mergedClusters;

  factory MergePlanStats.fromJson(Map<String, dynamic> json) =>
      MergePlanStats(
        sourceFiles: (json['source_files'] as num?)?.toInt() ?? 0,
        sourceBytes: (json['source_bytes'] as num?)?.toInt() ?? 0,
        outputFiles: (json['output_files'] as num?)?.toInt() ?? 0,
        outputBytes: (json['output_bytes'] as num?)?.toInt() ?? 0,
        duplicateFiles: (json['duplicate_files'] as num?)?.toInt() ?? 0,
        reclaimableBytes: (json['reclaimable_bytes'] as num?)?.toInt() ?? 0,
        clusterCount: (json['cluster_count'] as num?)?.toInt() ?? 0,
        mergedClusters: (json['merged_clusters'] as num?)?.toInt() ?? 0,
      );
}

/// 一个簇：同一张图在各目录里的各份副本（每个目录至多一张）。
class MergePlanCluster {
  const MergePlanCluster({
    this.index = 0,
    this.winner = 0,
    this.maxDistance = 0,
    this.exact = false,
    this.keepId = 0,
    this.keepAll = false,
    this.userKeep = false,
    this.items = const [],
  });

  /// 组下标：保留项覆盖（`keep[].cluster`）回传时用它（v1.74.8）。
  final int index;

  /// 算法默认胜者在 [items] 里的下标。
  final int winner;

  final int maxDistance;

  /// 字节级副本（content_hash 相同）。
  final bool exact;

  /// 当前决策下保留的那张图的 id；[keepAll] 时是默认项、不生效。
  final int keepId;

  /// true = 这一组不合并，组内每张各输出一份（判错兜底，v1.74.8）。
  final bool keepAll;

  /// 保留项被前端覆盖过（回显「已手动指定」）。
  final bool userKeep;

  final List<MergePlanItem> items;

  /// 胜者条目。
  MergePlanItem? get winnerItem {
    if (items.isEmpty) return null;
    if (winner < 0 || winner >= items.length) return items.first;
    return items[winner];
  }

  factory MergePlanCluster.fromJson(Map<String, dynamic> json) =>
      MergePlanCluster(
        index: (json['index'] as num?)?.toInt() ?? 0,
        winner: (json['winner'] as num?)?.toInt() ?? 0,
        maxDistance: (json['max_distance'] as num?)?.toInt() ?? 0,
        exact: json['exact'] as bool? ?? false,
        keepId: (json['keep_id'] as num?)?.toInt() ?? 0,
        keepAll: json['keep_all'] as bool? ?? false,
        userKeep: json['user_keep'] as bool? ?? false,
        items: [
          for (final raw in (json['items'] as List?) ?? const [])
            MergePlanItem.fromJson((raw as Map).cast<String, dynamic>()),
        ],
      );
}

/// 计划里的一个文件条目。
class MergePlanItem {
  const MergePlanItem({
    required this.id,
    required this.set,
    this.relPath = '',
    this.dirIndex = 0,
    this.filePath = '',
    this.fileSize = 0,
    this.width = 0,
    this.height = 0,
    this.distance = 0,
    this.keep = false,
    this.thumbnailUrl,
  });

  final int id;

  /// 所属图集目录。
  final String set;

  /// 相对图集目录的路径。
  final String relPath;

  /// 源目录下标（与计划里的 dirs 对应）。
  final int dirIndex;

  final String filePath;
  final int fileSize;
  final int width;
  final int height;

  /// 相对胜者的汉明距离。
  final int distance;

  /// 当前决策下这张图是保留项（keep_all 组内全为 true，v1.74.8）。
  final bool keep;

  /// 可直接 GET 的签名缩略图地址（v1.74.8）；管理凭据 / 免鉴权模式为空，
  /// 此时按 id 走 Authorization 回退。
  final String? thumbnailUrl;

  factory MergePlanItem.fromJson(Map<String, dynamic> json) => MergePlanItem(
    id: (json['id'] as num?)?.toInt() ?? 0,
    set: (json['set'] as String?) ?? '',
    relPath: (json['rel_path'] as String?) ?? '',
    dirIndex: (json['dir_index'] as num?)?.toInt() ?? 0,
    filePath: (json['file_path'] as String?) ?? '',
    fileSize: (json['file_size'] as num?)?.toInt() ?? 0,
    width: (json['width'] as num?)?.toInt() ?? 0,
    height: (json['height'] as num?)?.toInt() ?? 0,
    distance: (json['distance'] as num?)?.toInt() ?? 0,
    keep: json['keep'] as bool? ?? false,
    thumbnailUrl: (json['thumbnail_url'] as String?)?.trim(),
  );
}

/// 保留项覆盖（v1.74.8）：前端对某一簇的保留决策。
///
/// **只传有改动的组**，没提到的组沿用算法默认胜者。预览与创建任务都接受它；
/// 改完必须重新预览——保留项进了 plan_hash，产物内容不同了。
class MergeKeepDecision {
  const MergeKeepDecision({
    required this.cluster,
    this.imageId,
    this.keepAll = false,
  });

  /// 预览响应里 `clusters[i].index`。
  final int cluster;

  /// 要保留的那张图的 id；[keepAll] 为 true 时忽略。
  final int? imageId;

  /// true = 该组不合并，组内每张各留一份（算法判错时的兜底）。
  final bool keepAll;

  Map<String, dynamic> toJson() => {
    'cluster': cluster,
    if (keepAll) 'keep_all': true else if (imageId != null) 'image_id': imageId,
  };
}

/// 一个合并任务（写盘执行）。
class MergeJob {
  const MergeJob({
    required this.id,
    this.status = '',
    this.outputName = '',
    this.outputDir = '',
    this.dirs = const [],
    this.primary = 0,
    this.threshold = 0,
    this.planHash = '',
    this.totalFiles = 0,
    this.totalBytes = 0,
    this.copiedFiles = 0,
    this.copiedBytes = 0,
    this.failedFiles = 0,
    this.cancelRequested = false,
    this.carriedMetaFiles = 0,
    this.errorMessage = '',
    this.failures = const [],
    this.createdAt = '',
    this.startedAt = '',
    this.finishedAt = '',
  });

  final int id;

  /// running / success / failed / cancelled。
  final String status;

  final String outputName;
  final String outputDir;
  final List<String> dirs;
  final int primary;
  final int threshold;
  final String planHash;

  final int totalFiles;
  final int totalBytes;
  final int copiedFiles;
  final int copiedBytes;
  final int failedFiles;

  /// 取消位：置位后状态仍是 running，协程在下一个文件边界收尾。
  final bool cancelRequested;

  /// 本次合并携带的源图用户元数据条数（v1.74.7）：产物入库并算出相同
  /// content_hash 时会被自动应用（收藏 / 标签 / 图集归属）。
  final int carriedMetaFiles;

  final String errorMessage;

  /// 逐文件失败清单。
  final List<MergeJobFailure> failures;

  final String createdAt;
  final String startedAt;
  final String finishedAt;

  bool get running => status == 'running';
  bool get finished => !running;

  /// 进度 0–1（按文件数）。
  double get progress => totalFiles <= 0 ? 0 : copiedFiles / totalFiles;

  /// 部分成功：有文件复制失败但整体跑完了。
  bool get partial => finished && failedFiles > 0 && status == 'success';

  String get statusLabel => switch (status) {
    'running' => cancelRequested ? '取消中' : '执行中',
    'success' => '已完成',
    'failed' => '失败',
    'cancelled' => '已取消',
    'pending' => '排队中',
    _ => status,
  };

  factory MergeJob.fromJson(Map<String, dynamic> json) => MergeJob(
    id: (json['id'] as num?)?.toInt() ?? 0,
    status: (json['status'] as String?) ?? '',
    outputName: (json['output_name'] as String?) ?? '',
    outputDir: (json['output_dir'] as String?) ?? '',
    dirs: [for (final raw in (json['dirs'] as List?) ?? const []) '$raw'],
    primary: (json['primary'] as num?)?.toInt() ?? 0,
    threshold: (json['threshold'] as num?)?.toInt() ?? 0,
    planHash: (json['plan_hash'] as String?) ?? '',
    totalFiles: (json['total_files'] as num?)?.toInt() ?? 0,
    totalBytes: (json['total_bytes'] as num?)?.toInt() ?? 0,
    copiedFiles: (json['copied_files'] as num?)?.toInt() ?? 0,
    copiedBytes: (json['copied_bytes'] as num?)?.toInt() ?? 0,
    failedFiles: (json['failed_files'] as num?)?.toInt() ?? 0,
    cancelRequested: json['cancel_requested'] as bool? ?? false,
    carriedMetaFiles: (json['carried_meta_files'] as num?)?.toInt() ?? 0,
    errorMessage: (json['error_message'] as String?) ?? '',
    failures: [
      for (final raw in (json['failures'] as List?) ?? const [])
        MergeJobFailure.fromJson((raw as Map).cast<String, dynamic>()),
    ],
    createdAt: (json['created_at'] as String?) ?? '',
    startedAt: (json['started_at'] as String?) ?? '',
    finishedAt: (json['finished_at'] as String?) ?? '',
  );
}

/// 任务列表的一页。
class MergeJobPage {
  const MergeJobPage({
    this.items = const [],
    this.total = 0,
    this.limit = 20,
    this.offset = 0,
  });

  final List<MergeJob> items;
  final int total;
  final int limit;
  final int offset;

  bool get hasMore => offset + items.length < total;

  factory MergeJobPage.fromJson(Map<String, dynamic> json) => MergeJobPage(
    items: [
      for (final raw in (json['items'] as List?) ?? const [])
        MergeJob.fromJson((raw as Map).cast<String, dynamic>()),
    ],
    total: (json['total'] as num?)?.toInt() ?? 0,
    limit: (json['limit'] as num?)?.toInt() ?? 20,
    offset: (json['offset'] as num?)?.toInt() ?? 0,
  );
}

/// 单个文件的复制失败记录。
class MergeJobFailure {
  const MergeJobFailure({
    this.source = '',
    this.output = '',
    this.error = '',
  });

  final String source;
  final String output;
  final String error;

  factory MergeJobFailure.fromJson(Map<String, dynamic> json) =>
      MergeJobFailure(
        source: (json['source'] as String?) ?? '',
        output: (json['output'] as String?) ?? '',
        error: (json['error'] as String?) ?? '',
      );
}

/// 宽松解析 RFC3339；失败返回 null 而不是把异常抛到 UI 层。
DateTime? _parseTime(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  return DateTime.tryParse(raw);
}
