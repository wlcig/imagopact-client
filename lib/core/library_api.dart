import '../models/collection.dart';
import '../models/filter_condition.dart';
import '../models/tag.dart';
import 'api_client.dart';

/// 标签 / 图集 / 主题 / 标签候选集（组织与配置类接口）。
class LibraryApi {
  const LibraryApi(this.client);

  final ApiClient client;

  // ---------------- 标签 ----------------

  Future<List<TagCount>> tags({bool withCount = true}) async {
    final data = await client.getData(
      '/api/tags',
      query: {'with_count': withCount},
    );
    final list = ((data as Map)['tags'] as List?) ?? const [];
    return [
      for (final raw in list)
        TagCount.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  /// 标签名（含中文）走 query 参数编码，不拼进 path。
  ///
  /// 返回整页（含 `page` / `page_size` / `total_pages`），供标签图片浏览做
  /// 上一页 / 下一页 / 页码跳页。
  Future<TagImagePage> tagImages(
    String tag, {
    int limit = 60,
    int? page,
    String? cursor,
  }) async {
    final data = await client.getData(
      '/api/tags/${Uri.encodeComponent(tag)}/images',
      query: {
        'limit': limit,
        'page': ?page,
        'cursor': ?cursor,
      },
    );
    return TagImagePage.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<void> renameTag(String from, String to) =>
      client.postData('/api/tags/rename', body: {'from': from, 'to': to});

  /// 合并标签：后端字段名是 `sources` / `target`（源标签会被删除）。
  Future<void> mergeTags(List<String> from, String to) =>
      client.postData('/api/tags/merge', body: {'sources': from, 'target': to});

  Future<void> deleteTag(String tag) =>
      client.deleteData('/api/tags/${Uri.encodeComponent(tag)}');

  Future<List<TagSuggestion>> tagSuggestions(
    int imageId, {
    int topK = 8,
  }) async {
    final data = await client.getData(
      '/api/tags/suggestions',
      query: {'image_id': imageId, 'top_k': topK},
    );
    final list = ((data as Map)['suggestions'] as List?) ?? const [];
    return [
      for (final raw in list)
        TagSuggestion.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  // ---------------- 图集 ----------------

  Future<List<CollectionBrief>> collections({
    String? q,
    String? group,
    bool? archived,
    int limit = 60,
    String? cursor,
  }) async {
    final data = await client.getData(
      '/api/collections',
      query: {
        'limit': limit,
        'q': ?q,
        'group': ?group,
        'archived': ?archived,
        'cursor': ?cursor,
      },
    );
    final list = ((data as Map)['items'] as List?) ?? const [];
    return [
      for (final raw in list)
        CollectionBrief.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  Future<CollectionDetail> collection(int id) async {
    final data = await client.getData('/api/collections/$id');
    return CollectionDetail.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<CollectionDetail> createCollection({
    required String name,
    String type = 'manual',
    FilterCondition? smartFilter,
    List<int>? imageIds,
  }) async {
    final data = await client.postData(
      '/api/collections',
      body: {
        'name': name,
        'collection_type': type,
        if (smartFilter != null) 'smart_filter': smartFilter.toJson(),
        if (imageIds != null && imageIds.isNotEmpty) 'image_ids': imageIds,
      },
    );
    return CollectionDetail.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<void> patchCollection(
    int id, {
    String? name,
    bool? pinned,
    bool? archived,
    String? group,
    bool clearGroup = false,
    int? coverImageId,
    String? playMode,
    int? playInterval,
    int? sortOrder,
  }) => client.patchData(
    '/api/collections/$id',
    body: {
      'name': ?name,
      'pinned': ?pinned,
      'archived': ?archived,
      if (clearGroup) 'group_name': null else 'group_name': ?group,
      'cover_image_id': ?coverImageId,
      'play_mode': ?playMode,
      'play_interval': ?playInterval,
      'sort_order': ?sortOrder,
    },
  );

  Future<void> deleteCollection(int id) =>
      client.deleteData('/api/collections/$id');

  Future<void> recomputeCollection(int id) =>
      client.postData('/api/collections/$id/recompute');

  /// 成员 id 列表（后端按加入顺序返回，分页）。
  ///
  /// [page] 页码跳页（与 [cursor] 互斥），响应附带
  /// `page` / `page_size` / `total_pages`。
  Future<CollectionPage> collectionImages(
    int id, {
    int limit = 200,
    String? cursor,
    int? page,
  }) async {
    final data = await client.getData(
      '/api/collections/$id/images',
      query: {'limit': limit, 'cursor': ?cursor, 'page': ?page},
    );
    final map = (data as Map).cast<String, dynamic>();
    return CollectionPage(
      ids: [
        for (final e in (map['ids'] as List?) ?? const []) (e as num).toInt(),
      ],
      cursor: map['cursor'] as String?,
      total: (map['total'] as num?)?.toInt() ?? 0,
      manifestVersion: (map['manifest_version'] as num?)?.toInt() ?? 0,
      page: (map['page'] as num?)?.toInt() ?? 0,
      pageSize: (map['page_size'] as num?)?.toInt() ?? 0,
      totalPages: (map['total_pages'] as num?)?.toInt() ?? 0,
    );
  }

  /// 添加成员接口单次最多 200 个 id（openapi `addCollectionImagesRequest`）。
  static const int addImagesLimit = 200;

  /// 加入图集。id 超过 [addImagesLimit] 时按原顺序分片追加，
  /// 避免「添加成员」里粘贴大批 id 时被后端 400 顶回来。
  Future<void> addCollectionImages(int id, List<int> imageIds) async {
    if (imageIds.isEmpty) return;
    for (var start = 0; start < imageIds.length; start += addImagesLimit) {
      final end = start + addImagesLimit < imageIds.length
          ? start + addImagesLimit
          : imageIds.length;
      await client.postData(
        '/api/collections/$id/images',
        body: {'ids': imageIds.sublist(start, end)},
      );
    }
  }

  Future<void> removeCollectionImage(int id, int imageId) =>
      client.deleteData('/api/collections/$id/images/$imageId');

  /// 智能图集被移除的成员（可撤销）。
  ///
  /// v1.74.2 起该接口分页（默认每页 50），`total` 是全量条数——
  /// 只取一页会把「排除项」静默截断，这里必须翻完整个游标。
  Future<List<int>> collectionExclusions(int id) async {
    final ids = <int>[];
    final seen = <String>{};
    String? cursor;
    var pages = 0;
    do {
      if (pages++ >= 500) {
        throw ApiException(
          'pagination_loop',
          '排除项过多，已加载前 500 页（${ids.length} 项）',
        );
      }
      final data = await client.getData(
        '/api/collections/$id/exclusions',
        query: {'limit': 200, 'cursor': ?cursor},
      );
      final map = (data as Map).cast<String, dynamic>();
      ids.addAll([
        for (final e in (map['ids'] as List?) ?? const []) (e as num).toInt(),
      ]);
      final next = map['cursor'] as String?;
      // 游标不前进（或重复）说明分页实现有问题，停下别死循环。
      if (next == null || next.isEmpty || !seen.add(next)) break;
      cursor = next;
    } while (true);
    return ids;
  }

  Future<void> undoCollectionExclusion(int id, int imageId) =>
      client.deleteData('/api/collections/$id/exclusions/$imageId');

  // ---------------- 标签候选集 ----------------

  Future<List<VocabularyItem>> vocabulary({bool? enabled}) async {
    final data = await client.getData(
      '/api/settings/tag-vocabulary',
      query: {'enabled': ?enabled},
    );
    final list = ((data as Map)['items'] as List?) ?? const [];
    return [
      for (final raw in list)
        VocabularyItem.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  /// 新增标签候选 —— 也就是「新建标签」。
  ///
  /// 后端新增后把候选**绑定**到全库合格图片（v1.64 起毫秒到秒级），
  /// 回执里 `tag_job` 说明去向。v1.74.1 起 [promptTemplate] / [minScore]
  /// 不传时取**当时的全局值**写入本行作为快照，此后改全局默认不再影响这个候选。
  ///
  /// [embeddingText] 是参与 `{label}` 渲染的编码文本（v1.66）：
  /// 不传 / 空 = 就用 [tag] 本身。
  Future<TagCandidateCreated> addVocabulary(
    String tag, {
    String promptTemplate = '',
    String embeddingText = '',
    double? minScore,
  }) async {
    final data = await client.postData(
      '/api/settings/tag-vocabulary',
      body: {
        'tag': tag,
        'prompt_template': promptTemplate,
        'embedding_text': embeddingText,
        'min_score': ?minScore,
      },
    );
    final map = data is Map
        ? data.cast<String, dynamic>()
        : const <String, dynamic>{};
    return TagCandidateCreated.fromJson(map);
  }

  /// 修改候选。[embeddingText] 传空串是**清除别名、回退展示名**（不是「不改」），
  /// 所以这里用可空参数区分「不传」与「传空」。
  ///
  /// v1.74.1：显式改 [embeddingText] / [promptTemplate] / [minScore] 且生效值
  /// 真的变了时，后端只重算这一个标签（响应 `tag_job=rebind`），返回值是
  /// `tag_job` 字段——空串表示本次没有触发重算（只改了展示名 / 开关等）。
  ///
  /// v1.74.11：[inheritMinScore] / [inheritPromptTemplate] 传 true = 行级值
  /// 置 NULL、恢复继承全局默认（与 [minScore] / [promptTemplate] 互斥）。
  Future<String> updateVocabulary(
    int id, {
    String? tag,
    bool? enabled,
    String? promptTemplate,
    String? embeddingText,
    double? minScore,
    int? sortOrder,
    bool? inheritMinScore,
    bool? inheritPromptTemplate,
  }) async {
    final data = await client.patchData(
      '/api/settings/tag-vocabulary/$id',
      body: {
        'tag': ?tag,
        'enabled': ?enabled,
        'prompt_template': ?promptTemplate,
        'embedding_text': ?embeddingText,
        'min_score': ?minScore,
        'sort_order': ?sortOrder,
        'inherit_min_score': ?inheritMinScore,
        'inherit_prompt_template': ?inheritPromptTemplate,
      },
    );
    return data is Map ? '${data['tag_job'] ?? ''}' : '';
  }

  /// 单标签重绑进度（v1.74.14）：`running` 是正在跑的（集合 SQL 无百分比，
  /// 只有已进行时长），`last` 是每个标签最近一次结局。纯内存态，重启清空。
  Future<TagRebindStatus> tagRebindStatus() async {
    final data = await client.getData('/api/settings/tag-rebind/status');
    return TagRebindStatus.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 阈值试算（v1.74.14，只读）：按 [minScore]（或 [inheritMinScore] 按全局
  /// 默认）返回预计绑定数、与当前的差值、分数直方图与分位阈值。全表扫一次，
  /// 数秒级，不要在拖动过程中高频调用。
  Future<TagThresholdPreview> thresholdPreview(
    int id, {
    double? minScore,
    bool? inheritMinScore,
  }) async {
    final data = await client.postData(
      '/api/settings/tag-vocabulary/$id/threshold-preview',
      body: {
        'min_score': ?minScore,
        'inherit_min_score': ?inheritMinScore,
      },
    );
    return TagThresholdPreview.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<void> deleteVocabulary(int id) =>
      client.deleteData('/api/settings/tag-vocabulary/$id');

  /// 重建标签向量缓存（换模型 / 改全局模板后用）。
  ///
  /// 单条标签改 `embedding_text` / `prompt_template` 后的向量重建与绑定重算
  /// 由后端在 PATCH 里负责，客户端不再补调这个接口。
  Future<void> reembedVocabulary() =>
      client.postData('/api/settings/tag-vocabulary/reembed');

  // ---------------- 主题 ----------------

  Future<List<ColorTheme>> themes() async {
    final data = await client.getData('/api/themes');
    final list = ((data as Map)['themes'] as List?) ?? const [];
    return [
      for (final raw in list)
        ColorTheme.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  Future<void> createTheme({
    required String name,
    String type = 'fixed',
    bool enabled = true,
    List<String> categories = const [],
    String? holidayName,
    String? activeFrom,
    String? activeTo,
  }) => client.postData(
    '/api/themes',
    body: {
      'name': name,
      'theme_type': type,
      'enabled': enabled,
      if (categories.isNotEmpty) 'include': {'categories': categories},
      'holiday_name': ?holidayName,
      'active_from': ?activeFrom,
      'active_to': ?activeTo,
    },
  );

  Future<void> deleteTheme(int id) => client.deleteData('/api/themes/$id');

  Future<void> patchTheme(int id, {String? name, bool? enabled}) => client
      .patchData('/api/themes/$id', body: {'name': ?name, 'enabled': ?enabled});
}

/// 图集成员分页（比 `SuggestionPage` 多一个 `manifest_version`）。
class CollectionPage {
  const CollectionPage({
    required this.ids,
    this.cursor,
    this.total = 0,
    this.manifestVersion = 0,
    this.page = 0,
    this.pageSize = 0,
    this.totalPages = 0,
  });

  final List<int> ids;
  final String? cursor;
  final int total;
  final int manifestVersion;

  /// 当前页码（从 1 起）与分页尺寸 / 总页数。
  final int page;
  final int pageSize;
  final int totalPages;
}
