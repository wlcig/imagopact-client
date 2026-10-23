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
/// 后端是 limit/offset 分页并带 `total`，所以标签图片浏览可以按页翻，
/// 不会像以前那样被默认 limit 截断成「只有 60 张」。
class TagImagePage {
  const TagImagePage({
    required this.ids,
    required this.total,
    required this.limit,
    required this.offset,
  });

  final List<int> ids;
  final int total;
  final int limit;
  final int offset;

  /// 首页是否还有更早的一页。
  bool get hasPrev => offset > 0;

  /// 下一页是否还有内容（按 total 判断，不依赖「本页是否满」）。
  bool get hasNext => offset + ids.length < total;

  factory TagImagePage.fromJson(Map<String, dynamic> json) {
    final ids = [
      for (final e in (json['ids'] as List?) ?? const []) (e as num).toInt(),
    ];
    final limit = (json['limit'] as num?)?.toInt() ?? ids.length;
    final offset = (json['offset'] as num?)?.toInt() ?? 0;
    return TagImagePage(
      ids: ids,
      // total 缺省时退化成「到目前这一页为止」，至少不会把翻页按钮判死。
      total: (json['total'] as num?)?.toInt() ?? offset + ids.length,
      limit: limit,
      offset: offset,
    );
  }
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
  );

  VocabularyItem copyWith({
    String? tag,
    bool? enabled,
    String? promptTemplate,
    String? embeddingText,
  }) => VocabularyItem(
    id: id,
    tag: tag ?? this.tag,
    enabled: enabled ?? this.enabled,
    promptTemplate: promptTemplate ?? this.promptTemplate,
    embeddingText: embeddingText ?? this.embeddingText,
    embeddingPrompt: embeddingPrompt,
    embeddedAt: embeddedAt,
    sortOrder: sortOrder,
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

  /// `applied` / `scheduled` / `skipped`；老后端没有这个字段时为空串。
  final String tagJob;

  /// `tagJob == applied` 时绑定到的图片数。
  final int? bound;

  /// 老契约里的打标任务 id（仅 `scheduled` 且后端给时才用）。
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
