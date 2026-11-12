/// 全局标签列表项（`GET /api/tags?with_count=true`）。
class TagCount {
  const TagCount({required this.tag, this.count = 0, this.sources = const []});

  final String tag;
  final int count;

  /// 出现来源（zeroshot / manual / llm），后端有则带。
  final List<String> sources;

  bool get isManual => sources.contains('manual');

  factory TagCount.fromJson(Map<String, dynamic> json) => TagCount(
    tag: '${json['tag'] ?? ''}',
    count: (json['count'] as num?)?.toInt() ?? 0,
    sources: [for (final e in (json['sources'] as List?) ?? const []) '$e'],
  );
}

/// 某个标签下的一页图片 id（`GET /api/tags/:tag/images`）。
///
/// 分页两入口：`cursor`（顺序翻页）/ `page`（页码跳页）；响应统一附带
/// `page` / `page_size` / `total_pages`。
class TagImagePage {
  const TagImagePage({
    required this.ids,
    required this.total,
    required this.page,
    required this.pageSize,
    required this.totalPages,
    this.cursor,
  });

  final List<int> ids;
  final int total;

  /// 下一页游标，末页为 null。
  final String? cursor;

  /// 当前页码（从 1 起）。
  final int page;
  final int pageSize;
  final int totalPages;

  /// 是否还有更早的一页。
  bool get hasPrev => page > 1;

  /// 下一页是否还有内容（按总页数判断）。
  bool get hasNext => page < totalPages;

  factory TagImagePage.fromJson(Map<String, dynamic> json) => TagImagePage(
    ids: [
      for (final e in (json['ids'] as List?) ?? const []) (e as num).toInt(),
    ],
    total: (json['total'] as num?)?.toInt() ?? 0,
    cursor: json['cursor'] as String?,
    page: (json['page'] as num?)?.toInt() ?? 0,
    pageSize: (json['page_size'] as num?)?.toInt() ?? 0,
    totalPages: (json['total_pages'] as num?)?.toInt() ?? 0,
  );
}

/// 零样本候选（`GET /api/tags/suggestions`）与图片标签共用形状。
class TagSuggestion {
  const TagSuggestion({required this.tag, required this.score});

  final String tag;
  final double score;

  factory TagSuggestion.fromJson(Map<String, dynamic> json) => TagSuggestion(
    tag: '${json['tag'] ?? json['label'] ?? ''}',
    score: (json['score'] as num?)?.toDouble() ?? 0,
  );
}

/// 系统内置的打标提示模板（后端 `tagging_config.prompt_template` 的默认值）。
///
/// 候选自带的模板为空时就用它；前端在这里显式写出来，是为了让「留空」
/// 这件事有具体含义，而不是一个看不见的空白。
const systemTagPromptTemplate = '一张含有{label}的图片';

/// 标签候选集条目（`GET /api/settings/tag-vocabulary`）。
///
/// v1.66 起「展示名」与「编码文本」分离：
/// - [tag]：图片上显示、筛选与智能图集里用的标签名（如「黑丝」）
/// - [embeddingText]：填进提示模板 `{label}` 参与文本塔编码的文本（如「黑色的丝袜」），
///   空 = 与展示名相同。两者默认同值，需要让不同说法命中同一个展示名时才单独设。
///
/// v1.74.1 起 [promptTemplate] / [minScore] 是**行级快照**：建候选时取当时的
/// 全局值写入本行，之后改全局默认不再追溯；null = 存量数据回退用全局值。
class VocabularyItem {
  const VocabularyItem({
    required this.id,
    required this.tag,
    this.enabled = true,
    this.promptTemplate = '',
    this.embeddingText = '',
    this.embeddingPrompt = '',
    this.embeddedAt,
    this.sortOrder = 0,
    this.minScore,
    this.memberCount = 0,
    this.autoCount = 0,
    this.rebinding = false,
  });

  final int id;
  final String tag;
  final bool enabled;
  final String promptTemplate;

  /// 参与编码的文本（别名）；空 = 跟随 [tag]。
  final String embeddingText;
  final String embeddingPrompt;
  final DateTime? embeddedAt;
  final int sortOrder;

  /// 该候选自己的相似度下限（0–1）；null = 继承全局 `tagging_config.min_score`。
  final double? minScore;

  /// 该标签的图片总数（含手动 / LLM 标注，v1.74.14）。
  final int memberCount;

  /// 其中自动打标（zeroshot）的数量——单标签重绑只改这一部分。
  final int autoCount;

  /// 当前是否有单标签重绑在跑（进程内存态，重启即清空）。
  final bool rebinding;

  bool get embedded => embeddedAt != null;

  /// 实际参与编码的文本：设了别名用自己的，否则就是展示名。
  String get encodingLabel {
    final alias = embeddingText.trim();
    return alias.isEmpty ? tag : alias;
  }

  /// 是否单独设过编码文本（与展示名不同）。
  bool get hasAlias {
    final alias = embeddingText.trim();
    return alias.isNotEmpty && alias != tag;
  }

  factory VocabularyItem.fromJson(Map<String, dynamic> json) => VocabularyItem(
    id: (json['id'] as num).toInt(),
    tag: '${json['tag'] ?? ''}',
    enabled: json['enabled'] as bool? ?? true,
    promptTemplate: '${json['prompt_template'] ?? ''}',
    embeddingText: '${json['embedding_text'] ?? ''}',
    embeddingPrompt: '${json['embedding_prompt'] ?? ''}',
    embeddedAt: DateTime.tryParse('${json['embedded_at']}'),
    sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
    minScore: (json['min_score'] as num?)?.toDouble(),
    memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
    autoCount: (json['auto_count'] as num?)?.toInt() ?? 0,
    rebinding: json['rebinding'] as bool? ?? false,
  );

  VocabularyItem copyWith({
    String? tag,
    bool? enabled,
    String? promptTemplate,
    String? embeddingText,
    double? minScore,
  }) => VocabularyItem(
    id: id,
    tag: tag ?? this.tag,
    enabled: enabled ?? this.enabled,
    promptTemplate: promptTemplate ?? this.promptTemplate,
    embeddingText: embeddingText ?? this.embeddingText,
    embeddingPrompt: embeddingPrompt,
    embeddedAt: embeddedAt,
    sortOrder: sortOrder,
    minScore: minScore ?? this.minScore,
  );
}

/// 新增标签候选后的回执（`POST /api/settings/tag-vocabulary`）。
///
/// v1.64 起后端不再默认排全量重打：候选落库后按当前打标参数**一次性绑定**到
/// 全库合格图片，`tagJob` 说明走了哪条路：
/// - `applied`：已绑定，`bound` 是绑定到的图片数（不建任务）
/// - `scheduled`：tagger 未装配 / 绑定失败，回退成后台全量重打
/// - `skipped`：以停用状态创建，不参与打标、不建任务
class TagCandidateCreated {
  const TagCandidateCreated({
    this.id,
    this.tagJob = '',
    this.bound,
    this.tagJobId,
    this.note,
  });

  final int? id;

  /// `applied` / `scheduled` / `skipped`。
  final String tagJob;

  /// `tagJob == applied` 时绑定到的图片数。
  final int? bound;

  /// 打标任务 id（仅 `scheduled` 且后端给时才用）。
  final int? tagJobId;
  final String? note;

  factory TagCandidateCreated.fromJson(Map<String, dynamic> json) =>
      TagCandidateCreated(
        id: (json['id'] as num?)?.toInt(),
        tagJob: '${json['tag_job'] ?? ''}',
        bound: (json['bound'] as num?)?.toInt(),
        tagJobId: (json['tag_job_id'] as num?)?.toInt(),
        note: json['note'] as String?,
      );

  /// 给用户看的一句话结果（成功路径）。
  String summary(String tag) => switch (tagJob) {
    'applied' =>
      bound != null ? '已新建「$tag」，绑定到 $bound 张合格图片' : '已新建「$tag」，已按当前参数绑定到合格图片',
    'scheduled' => '已新建「$tag」，后台正在重打全库标签',
    'skipped' => '已新建「$tag」（停用状态，不参与打标）',
    _ =>
      note != null && note!.isNotEmpty
          ? '已新建「$tag」；$note'
          : tagJobId != null
          ? '已新建「$tag」，正在重打全库标签（任务 #$tagJobId）'
          : '已新建「$tag」',
  };
}

/// 打标参数（`GET /api/settings/tagging`）。
class TaggingSettings {
  const TaggingSettings({
    this.promptTemplate = '',
    this.topK = 5,
    this.minScore = 0.1,
    this.autoTagEnabled = true,
  });

  final String promptTemplate;
  final int topK;
  final double minScore;
  final bool autoTagEnabled;

  factory TaggingSettings.fromJson(Map<String, dynamic> json) =>
      TaggingSettings(
        promptTemplate: '${json['prompt_template'] ?? ''}',
        topK: (json['top_k'] as num?)?.toInt() ?? 5,
        minScore: (json['min_score'] as num?)?.toDouble() ?? 0.1,
        autoTagEnabled: json['auto_tag_enabled'] as bool? ?? true,
      );

  Map<String, dynamic> toJson() => {
    'prompt_template': promptTemplate,
    'top_k': topK,
    'min_score': minScore,
    'auto_tag_enabled': autoTagEnabled,
  };
}

/// 缩略图磁盘缓存状态（`GET /api/settings/thumb-cache`）。
class ThumbCacheInfo {
  const ThumbCacheInfo({
    this.entries = 0,
    this.usedBytes = 0,
    this.limitBytes = 0,
  });

  final int entries;
  final int usedBytes;

  /// 0 = 不限。
  final int limitBytes;

  factory ThumbCacheInfo.fromJson(Map<String, dynamic> json) => ThumbCacheInfo(
    entries: (json['entries'] as num?)?.toInt() ?? 0,
    usedBytes: (json['used_bytes'] as num?)?.toInt() ?? 0,
    limitBytes: (json['limit_bytes'] as num?)?.toInt() ?? 0,
  );
}

// ---------------- 单标签重绑状态（GET /api/settings/tag-rebind/status） ----------------

/// 正在跑的单标签重绑。重绑是一条集合 SQL，没有百分比，只有已进行时长。
class TagRebindRunning {
  const TagRebindRunning({
    required this.vocabId,
    required this.tag,
    required this.elapsedMs,
    this.startedAt,
  });

  final int vocabId;

  /// 展示名（后台还没读到候选行时为空串）。
  final String tag;
  final int elapsedMs;
  final DateTime? startedAt;

  factory TagRebindRunning.fromJson(Map<String, dynamic> json) =>
      TagRebindRunning(
        vocabId: (json['vocab_id'] as num?)?.toInt() ?? 0,
        tag: '${json['tag'] ?? ''}',
        elapsedMs: (json['elapsed_ms'] as num?)?.toInt() ?? 0,
        startedAt: DateTime.tryParse('${json['started_at']}'),
      );
}

/// 一个标签最近一次重绑结局。
class TagRebindResult {
  const TagRebindResult({
    required this.vocabId,
    required this.tag,
    required this.status,
    this.removed = 0,
    this.bound = 0,
    this.minScore,
    this.topK = 0,
    this.elapsedMs = 0,
    this.startedAt,
    this.finishedAt,
    this.error,
  });

  final int vocabId;
  final String tag;

  /// `succeeded` / `cancelled`（被同一候选的新一轮取消）/ `failed`。
  final String status;

  /// 解绑掉的旧 zeroshot 行数。
  final int removed;

  /// 按新向量重绑上的图片数。
  final int bound;
  final double? minScore;
  final int topK;
  final int elapsedMs;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  /// 失败原因（仅 status=failed 时非空）。
  final String? error;

  factory TagRebindResult.fromJson(Map<String, dynamic> json) =>
      TagRebindResult(
        vocabId: (json['vocab_id'] as num?)?.toInt() ?? 0,
        tag: '${json['tag'] ?? ''}',
        status: '${json['status'] ?? ''}',
        removed: (json['removed'] as num?)?.toInt() ?? 0,
        bound: (json['bound'] as num?)?.toInt() ?? 0,
        minScore: (json['min_score'] as num?)?.toDouble(),
        topK: (json['top_k'] as num?)?.toInt() ?? 0,
        elapsedMs: (json['elapsed_ms'] as num?)?.toInt() ?? 0,
        startedAt: DateTime.tryParse('${json['started_at']}'),
        finishedAt: DateTime.tryParse('${json['finished_at']}'),
        error: json['error'] as String?,
      );
}

/// 单标签重绑总状态（纯进程内存态：重启清空，无历史查询）。
class TagRebindStatus {
  const TagRebindStatus({
    this.running = const [],
    this.last = const [],
  });

  /// 正在跑的标签（按开始时间升序）。
  final List<TagRebindRunning> running;

  /// 每个标签最近一次结果（按结束时间降序，最多 50 条）。
  final List<TagRebindResult> last;

  bool get hasRunning => running.isNotEmpty;

  factory TagRebindStatus.fromJson(Map<String, dynamic> json) =>
      TagRebindStatus(
        running: [
          for (final e
              in (json['running'] as List?) ?? const <dynamic>[])
            TagRebindRunning.fromJson((e as Map).cast<String, dynamic>()),
        ],
        last: [
          for (final e in (json['last'] as List?) ?? const <dynamic>[])
            TagRebindResult.fromJson((e as Map).cast<String, dynamic>()),
        ],
      );
}

// ---------------- 阈值试算（POST /api/settings/tag-vocabulary/{id}/threshold-preview） ----------------

/// 分数直方图桶（桶宽 0.01，覆盖 0–0.5，空桶也返回）。
class TagScoreBucket {
  const TagScoreBucket({
    required this.from,
    required this.to,
    required this.count,
  });

  final double from;

  /// 桶上界（不含）。
  final double to;
  final int count;

  factory TagScoreBucket.fromJson(Map<String, dynamic> json) =>
      TagScoreBucket(
        from: (json['from'] as num?)?.toDouble() ?? 0,
        to: (json['to'] as num?)?.toDouble() ?? 0,
        count: (json['count'] as num?)?.toInt() ?? 0,
      );
}

/// 分位阈值：把该分位的分数填成 min_score = 只留比它高的部分。
class TagScoreQuantile {
  const TagScoreQuantile({required this.percent, required this.score});

  final int percent;
  final double score;

  factory TagScoreQuantile.fromJson(Map<String, dynamic> json) =>
      TagScoreQuantile(
        percent: (json['percent'] as num?)?.toInt() ?? 0,
        score: (json['score'] as num?)?.toDouble() ?? 0,
      );
}

/// 阈值试算结果（只读：不写标签、不触发重绑）。
///
/// 生产实测分数分布可能极窄（如全库 0.02–0.138：0.10 命中 1.3 万张、
/// 0.15 直接清零），没有试算就只能「改了再改回」。
class TagThresholdPreview {
  const TagThresholdPreview({
    required this.vocabId,
    required this.tag,
    required this.minScore,
    required this.inheritMinScore,
    required this.currentBound,
    required this.wouldBind,
    required this.delta,
    required this.totalImages,
    required this.observedMin,
    required this.observedMax,
    this.histogram = const [],
    this.quantiles = const [],
  });

  final int vocabId;
  final String tag;

  /// 试算所用的阈值。
  final double minScore;

  /// true = 该阈值来自全局默认（候选没有行级覆盖）。
  final bool inheritMinScore;

  /// 当前绑定数（zeroshot）。
  final int currentBound;

  /// 按该阈值重绑后的成员数上限（不扣抑制记录）。
  final int wouldBind;

  /// wouldBind − currentBound：正 = 会新增，负 = 会减少。
  final int delta;
  final int totalImages;
  final double observedMin;
  final double observedMax;
  final List<TagScoreBucket> histogram;
  final List<TagScoreQuantile> quantiles;

  factory TagThresholdPreview.fromJson(Map<String, dynamic> json) =>
      TagThresholdPreview(
        vocabId: (json['vocab_id'] as num?)?.toInt() ?? 0,
        tag: '${json['tag'] ?? ''}',
        minScore: (json['min_score'] as num?)?.toDouble() ?? 0,
        inheritMinScore: json['inherit_min_score'] as bool? ?? false,
        currentBound: (json['current_bound'] as num?)?.toInt() ?? 0,
        wouldBind: (json['would_bind'] as num?)?.toInt() ?? 0,
        delta: (json['delta'] as num?)?.toInt() ?? 0,
        totalImages: (json['total_images'] as num?)?.toInt() ?? 0,
        observedMin: (json['observed_min'] as num?)?.toDouble() ?? 0,
        observedMax: (json['observed_max'] as num?)?.toDouble() ?? 0,
        histogram: [
          for (final e in (json['histogram'] as List?) ?? const <dynamic>[])
            TagScoreBucket.fromJson((e as Map).cast<String, dynamic>()),
        ],
        quantiles: [
          for (final e in (json['quantiles'] as List?) ?? const <dynamic>[])
            TagScoreQuantile.fromJson((e as Map).cast<String, dynamic>()),
        ],
      );
}
