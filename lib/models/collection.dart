import 'filter_condition.dart';

/// 图集简介（`GET /api/collections`）。
class CollectionBrief {
  const CollectionBrief({
    required this.id,
    required this.name,
    this.type = 'manual',
    this.feedbackKind,
    this.coverImageId,
    this.groupName,
    this.pinned = false,
    this.archived = false,
    this.imageCount = 0,
    this.manifestVersion = 0,
  });

  final int id;
  final String name;

  /// manual / smart / feedback（内置喜欢、不喜欢）。
  final String type;

  /// feedback 图集的类型：like / dislike。
  final String? feedbackKind;
  final int? coverImageId;
  final String? groupName;
  final bool pinned;
  final bool archived;
  final int imageCount;
  final int manifestVersion;

  bool get isFeedback => type == 'feedback';
  bool get isSmart => type == 'smart';

  String get typeLabel => switch (type) {
    'smart' => '智能',
    'feedback' => feedbackKind == 'dislike' ? '不喜欢' : '喜欢',
    _ => '手动',
  };

  factory CollectionBrief.fromJson(Map<String, dynamic> json) =>
      CollectionBrief(
        id: (json['id'] as num).toInt(),
        name: '${json['name'] ?? ''}',
        type: '${json['collection_type'] ?? 'manual'}',
        feedbackKind: json['feedback_kind'] as String?,
        coverImageId: (json['cover_image_id'] as num?)?.toInt(),
        groupName: json['group_name'] as String?,
        pinned: json['pinned'] as bool? ?? false,
        archived: json['archived'] as bool? ?? false,
        imageCount: (json['image_count'] as num?)?.toInt() ?? 0,
        manifestVersion: (json['manifest_version'] as num?)?.toInt() ?? 0,
      );
}

/// 图集详情（`GET /api/collections/:id`）。
class CollectionDetail {
  const CollectionDetail({
    required this.id,
    required this.name,
    this.type = 'manual',
    this.feedbackKind,
    this.coverImageId,
    this.groupName,
    this.pinned = false,
    this.archived = false,
    this.imageCount = 0,
    this.manifestVersion = 0,
    this.playInterval = 5,
    this.playMode = 'sequence',
    this.smartFilter,
    this.sortOrder = 0,
    this.createdAt,
    this.updatedAt,
  });

  final int id;
  final String name;
  final String type;
  final String? feedbackKind;
  final int? coverImageId;
  final String? groupName;
  final bool pinned;
  final bool archived;
  final int imageCount;
  final int manifestVersion;

  /// 自动播放间隔（秒）。
  final int playInterval;

  /// sequence / random。
  final String playMode;
  final Map<String, dynamic>? smartFilter;
  final int sortOrder;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isFeedback => type == 'feedback';
  bool get isSmart => type == 'smart';

  String get playModeLabel => playMode == 'random' ? '随机' : '顺序';

  factory CollectionDetail.fromJson(Map<String, dynamic> json) =>
      CollectionDetail(
        id: (json['id'] as num).toInt(),
        name: '${json['name'] ?? ''}',
        type: '${json['collection_type'] ?? 'manual'}',
        feedbackKind: json['feedback_kind'] as String?,
        coverImageId: (json['cover_image_id'] as num?)?.toInt(),
        groupName: json['group_name'] as String?,
        pinned: json['pinned'] as bool? ?? false,
        archived: json['archived'] as bool? ?? false,
        imageCount: (json['image_count'] as num?)?.toInt() ?? 0,
        manifestVersion: (json['manifest_version'] as num?)?.toInt() ?? 0,
        playInterval: (json['play_interval'] as num?)?.toInt() ?? 5,
        playMode: '${json['play_mode'] ?? 'sequence'}',
        smartFilter: (json['smart_filter'] as Map?)?.cast<String, dynamic>(),
        sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse('${json['created_at']}'),
        updatedAt: DateTime.tryParse('${json['updated_at']}'),
      );
}

/// 推荐公式七因子（`/api/settings/browse`）。
///
/// 默认值与含义以接口文档 `imagopact_internal_model.Factors` 为准
/// （v1.68：α 1.3 / β 1.0 / γ 0.5 / δ 0.3 / ε 0.2 / ζ 0.8 / η 1.0）。
class BrowseFactors {
  const BrowseFactors({
    this.alpha = 1.3,
    this.beta = 1,
    this.gamma = 0.5,
    this.delta = 0.3,
    this.epsilon = 0.2,
    this.zeta = 0.8,
    this.eta = 1,
  });

  final double alpha;
  final double beta;
  final double gamma;
  final double delta;
  final double epsilon;
  final double zeta;
  final double eta;

  /// 因子 → (字母, 中文说明)。
  ///
  /// 名字必须和接口文档里的 `Factors` 字段描述一致：之前这几项是照文档 v1.5x
  /// 的旧公式猜的（把 γ 当成新鲜度、把 ε 当成重复惩罚），改权重时等于照着
  /// 错的说明拧旋钮——调了没效果还找不到原因。
  static const Map<String, (String, String)> labels = {
    'alpha': ('α', '收藏相似度'),
    'beta': ('β', '不喜欢相似度惩罚'),
    'gamma': ('γ', '主色调匹配'),
    'delta': ('δ', '方向匹配'),
    'epsilon': ('ε', '新鲜度'),
    'zeta': ('ζ', '重复惩罚'),
    'eta': ('η', '负向筛选命中惩罚'),
  };

  /// 因子 → 调参提示（来自接口文档的 description，去掉换行后取主句）。
  static const Map<String, String> hints = {
    'alpha':
        '候选与「喜欢向量」的余弦相似度。觉得出的图越来越不合约口味就调高；'
        '反馈样本少于 ~20 张时先别动，噪声太大。',
    'beta':
        '与「不喜欢向量」的相似度，越高越靠后。还总冒出类似点踩过的图就调高（1.5–2）；'
        '惩罚过重、其实不错的图出不来就降到 0.5 上下。',
    'gamma':
        '候选主色与近期收藏主色的分布匹配度。想强化冷暖色倾向就调高（0.8–1.2）；'
        '觉得色彩太单一就降到 0.2。',
    'delta':
        '候选方向与近期浏览主导方向的匹配。平板 / 竖屏相框固定摆放时调高（0.5–0.8），'
        '少裁切浪费；方向混排无所谓就保持 0.3 或更低。',
    'epsilon':
        '按拍摄时间指数衰减（180 天半衰期），新图得分高。想看没看过的新图就调大'
        '（0.6–1.0）；总觉得在推新图、老照片见不到就调小（0.05–0.15）。'
        '没有反馈数据时它是唯一生效的因子。',
    'zeta':
        '按保留期内展示次数惩罚，10 次饱和。同一张短时间反复出现就调高（1.2–1.5）；'
        '想提高熟图复现率就降到 0.3。窗口大小超过保留期总展示量一半时本因子失效。',
    'eta':
        '候选命中「被点踩≥2 次且无人收藏」标签的占比。某类题材（截图、模糊图）反复冒头就调高'
        '（1.5–2）；更直接的办法是把这类图加进「全局排除」。',
  };

  /// 后端给的默认值：设置页「恢复默认」按这个来。
  static const BrowseFactors defaults = BrowseFactors();

  Map<String, double> toMap() => {
    'alpha': alpha,
    'beta': beta,
    'gamma': gamma,
    'delta': delta,
    'epsilon': epsilon,
    'zeta': zeta,
    'eta': eta,
  };

  BrowseFactors withValue(String key, double value) {
    double g(double cur) => key == 'alpha' ? value : cur;
    return BrowseFactors(
      alpha: g(alpha),
      beta: key == 'beta' ? value : beta,
      gamma: key == 'gamma' ? value : gamma,
      delta: key == 'delta' ? value : delta,
      epsilon: key == 'epsilon' ? value : epsilon,
      zeta: key == 'zeta' ? value : zeta,
      eta: key == 'eta' ? value : eta,
    );
  }

  factory BrowseFactors.fromJson(Map<String, dynamic> json) {
    double d(String k, double fallback) =>
        (json[k] as num?)?.toDouble() ?? fallback;
    const f = BrowseFactors.defaults;
    return BrowseFactors(
      alpha: d('alpha', f.alpha),
      beta: d('beta', f.beta),
      gamma: d('gamma', f.gamma),
      delta: d('delta', f.delta),
      epsilon: d('epsilon', f.epsilon),
      zeta: d('zeta', f.zeta),
      eta: d('eta', f.eta),
    );
  }
}

/// 浏览设置（`GET /api/settings/browse`）：全局排除 + 推荐因子 + 窗口。
class BrowseSettings {
  const BrowseSettings({
    this.factors = const BrowseFactors(),
    this.dislikeThreshold = 0.85,
    this.windowSize = 0,
    this.exclude = FilterCondition.empty,
    this.updatedAt,
  });

  final BrowseFactors factors;

  /// 不喜欢相似度硬排除线。
  final double dislikeThreshold;

  /// 出图窗口大小（0 = 自动按图库推算）。
  final int windowSize;
  final FilterCondition exclude;
  final DateTime? updatedAt;

  factory BrowseSettings.fromJson(Map<String, dynamic> json) => BrowseSettings(
    factors: BrowseFactors.fromJson(
      (json['factors'] as Map?)?.cast<String, dynamic>() ?? const {},
    ),
    dislikeThreshold: (json['dislike_threshold'] as num?)?.toDouble() ?? 0.85,
    windowSize: (json['window_size'] as num?)?.toInt() ?? 0,
    exclude: json['exclude'] is Map
        ? FilterCondition.fromJson(
            (json['exclude'] as Map).cast<String, dynamic>(),
          )
        : FilterCondition.empty,
    updatedAt: DateTime.tryParse('${json['updated_at']}'),
  );
}

/// 色彩主题（`/api/themes`）。
class ColorTheme {
  const ColorTheme({
    required this.id,
    required this.name,
    this.type = 'fixed',
    this.enabled = true,
    this.activeFrom,
    this.activeTo,
    this.holidayName,
  });

  final int id;
  final String name;

  /// fixed / holiday。
  final String type;
  final bool enabled;
  final String? activeFrom;
  final String? activeTo;
  final String? holidayName;

  String get typeLabel => type == 'holiday' ? '节假日' : '固定';

  factory ColorTheme.fromJson(Map<String, dynamic> json) => ColorTheme(
    id: (json['id'] as num).toInt(),
    name: '${json['name'] ?? ''}',
    type: '${json['theme_type'] ?? 'fixed'}',
    enabled: json['enabled'] as bool? ?? true,
    activeFrom: json['active_from'] as String?,
    activeTo: json['active_to'] as String?,
    holidayName: json['holiday_name'] as String?,
  );
}
