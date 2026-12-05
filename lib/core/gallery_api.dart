import 'dart:convert';

import '../models/filter_condition.dart';
import '../models/image_brief.dart';
import '_diag.dart';
import '../models/image_detail.dart';
import 'api_client.dart';

enum FeedbackType {
  like('like'),
  dislike('dislike');

  const FeedbackType(this.wireValue);

  final String wireValue;
}

/// 混合搜索的结果：ids + 融合信息（是否降级）。
class HybridSearchResult {
  const HybridSearchResult({
    required this.ids,
    this.cursor,
    this.total = 0,
    this.degraded = false,
    this.page = 0,
    this.pageSize = 0,
    this.totalPages = 0,
  });

  final List<int> ids;
  final String? cursor;
  final int total;

  /// 向量覆盖率不足时后端回退纯路径搜索。
  final bool degraded;

  /// v1.74.10 起响应附带（混合请求本身仍走 cursor 翻页）；没有时为 0。
  final int page;
  final int pageSize;
  final int totalPages;

  factory HybridSearchResult.fromJson(Map<String, dynamic> json) =>
      HybridSearchResult(
        ids: [
          for (final e in (json['ids'] as List?) ?? const [])
            (e as num).toInt(),
        ],
        cursor: json['cursor'] as String?,
        total: (json['total'] as num?)?.toInt() ?? 0,
        degraded: json['degraded'] as bool? ?? false,
        page: (json['page'] as num?)?.toInt() ?? 0,
        pageSize: (json['page_size'] as num?)?.toInt() ?? 0,
        totalPages: (json['total_pages'] as num?)?.toInt() ?? 0,
      );
}

/// 路径搜索「文件夹模式」的一行（后端需求 6.1，v1.68 语义）。
///
/// v1.68 起 `mode=folders` 返回的是**目录层级**而不是每个命中目录各一行：
/// 从根开始逐段扫描，第一次出现「单个目录段同时包含全部关键词」的那一级就是
/// 返回行，该级之下更深的子目录合并统计、不再逐个列出。所以同一批图片
/// 不会因为散在十几个子目录里而刷出十几行。
///
/// 用途仍是**下载前查重**（先看本地有没有这个图集、规模多大），
/// v1.68 额外给了 `cover_image_id`，列表可以直接取缩略图当封面。
class FolderHit {
  const FolderHit({
    required this.path,
    required this.imageCount,
    this.coverImageId = 0,
  });

  /// 命中层级的目录路径，反斜杠已由后端统一成 `/`。
  final String path;

  /// 该目录（**含更深层子目录**）下同时命中全部关键词的图片数（不含 `is_missing`）。
  final int imageCount;

  /// 封面图 id（v1.68）：该目录下按文件名升序的第一张有效图片。
  ///
  /// 老后端（< 1.68）不返回这个字段，此时为 0，界面退回文件夹图标。
  final int coverImageId;

  /// 末段目录名，卡片标题用。
  String get name {
    final segments = path.split('/')..removeWhere((s) => s.isEmpty);
    return segments.isEmpty ? path : segments.last;
  }

  factory FolderHit.fromJson(Map<String, dynamic> json) => FolderHit(
    path: '${json['path'] ?? ''}',
    imageCount: (json['image_count'] as num?)?.toInt() ?? 0,
    coverImageId: (json['cover_image_id'] as num?)?.toInt() ?? 0,
  );
}

/// 文件夹模式的一页结果：`GET /api/search/path?mode=folders`。
class FolderSearchPage {
  const FolderSearchPage({
    required this.folders,
    required this.cursor,
    required this.total,
    this.page = 0,
    this.pageSize = 0,
    this.totalPages = 0,
  });

  final List<FolderHit> folders;

  /// 下一页游标；null = 末页。
  final String? cursor;

  /// 去重后的**目录层级**总数（不是图片总数，也不是命中子目录数）。
  final int total;

  /// 当前页码（从 1 起）与分页尺寸 / 总页数（v1.74.3）。
  final int page;
  final int pageSize;
  final int totalPages;

  factory FolderSearchPage.fromJson(Map<String, dynamic> json) =>
      FolderSearchPage(
        folders: [
          for (final raw in (json['folders'] as List?) ?? const [])
            FolderHit.fromJson((raw as Map).cast<String, dynamic>()),
        ],
        cursor: json['cursor'] == null ? null : '${json['cursor']}',
        total: (json['total'] as num?)?.toInt() ?? 0,
        page: (json['page'] as num?)?.toInt() ?? 0,
        pageSize: (json['page_size'] as num?)?.toInt() ?? 0,
        totalPages: (json['total_pages'] as num?)?.toInt() ?? 0,
      );
}

/// 某个目录下的图片列表：`GET /api/search/folder`（后端 v1.74.18 新增）。
///
/// 与 [FolderSearchPage] 是配套的两步：先用 `mode=folders` 找到目录，
/// 再把 `folders[].path` **原样**传进来取该目录的图片 id。
/// 统计口径与 `folders[].image_count` 一致（[recursive] 默认 true，含子目录）。
class FolderImagesResult {
  const FolderImagesResult({
    required this.ids,
    required this.cursor,
    required this.total,
    required this.path,
    required this.recursive,
    this.page = 0,
    this.pageSize = 0,
    this.totalPages = 0,
  });

  /// 该目录下的图片 id（按 [sort] 排序，默认 file_path 升序）。
  final List<int> ids;

  /// 下一页游标；null = 末页。
  final String? cursor;

  /// 该目录下的图片总数（受 include / exclude 影响）。
  final int total;

  /// 归一化后的目录路径（回显：尾斜杠 / 反斜杠 / 重复斜杠已归一）。
  final String path;

  /// 是否包含子目录（回显）。
  final bool recursive;

  final int page;
  final int pageSize;
  final int totalPages;

  factory FolderImagesResult.fromJson(Map<String, dynamic> json) =>
      FolderImagesResult(
        ids: [
          for (final raw in (json['ids'] as List?) ?? const [])
            (raw as num).toInt(),
        ],
        cursor: json['cursor'] == null ? null : '${json['cursor']}',
        total: (json['total'] as num?)?.toInt() ?? 0,
        path: '${json['path'] ?? ''}',
        recursive: json['recursive'] as bool? ?? true,
        page: (json['page'] as num?)?.toInt() ?? 0,
        pageSize: (json['page_size'] as num?)?.toInt() ?? 0,
        totalPages: (json['total_pages'] as num?)?.toInt() ?? 0,
      );
}

/// 图片标签操作结果：是否真的删掉、是否写了抑制记录。
class ImageTagDeleteResult {
  const ImageTagDeleteResult({this.deleted = false, this.suppressed = false});

  final bool deleted;
  final bool suppressed;
}

/// 图片相关接口（出图 / 批量元数据 / 反馈 / 标签）。
class GalleryApi {
  const GalleryApi(this.client);

  final ApiClient client;

  /// 需要现场加载模型的接口（语义 / 混合 / 图搜图）用的超时。
  ///
  /// NAS 上 SigLIP 文本塔第一次推理要读权重进内存，冷启动可能要十几秒，
  /// 之后才是正常耗时；给足 60 秒，避免首次搜索直接报「请求超时」。
  static const modelTimeout = Duration(seconds: 60);

  /// 图搜图上传：图片本身要传完，再等模型推理，比纯文本更宽。
  static const uploadTimeout = Duration(seconds: 120);

  /// 唯一出图接口，始终走推荐算法；只回 ids + cursor + total。
  Future<SuggestionPage> suggestion({
    required int count,
    String? cursor,
    List<String> orientations = const [],
    String? deviceId,
  }) async {
    final include = orientations.isEmpty
        ? null
        : <String, dynamic>{'orientation': orientations};
    final data = await client.getData(
      '/api/images/suggestion',
      query: {
        'count': count,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        'include': ?include,
        if (deviceId != null && deviceId.isNotEmpty) 'device_id': deviceId,
      },
    );
    return SuggestionPage.fromJson(data as Map<String, dynamic>);
  }

  /// `/api/images/batch` 单次最多 200 个 id；超出会返回 400
  /// `invalid_param`「一次最多查询 200 个 id」（openapi 里写作「最多 200 个」）。
  static const int batchLimit = 200;

  /// 分片并发度。图集动辄几千张（200 一片就是几十个请求），
  /// 串行在 NAS 上会很慢；4 路足够快，又不至于把服务端连接池打满。
  static const int _batchConcurrency = 4;

  /// 批量精简元数据。后端按 id 升序返回且可能缺少已删除的 id，
  /// 这里按请求顺序重排，保证推荐顺序不被打乱。
  ///
  /// id 数超过 [batchLimit] 时自动分片（超过 200 张的图集以前会整包 400，
  /// 图集详情直接打不开）。
  Future<List<ImageBrief>> batchBriefs(List<int> ids) async {
    if (ids.isEmpty) return const [];
    final chunks = <List<int>>[
      for (var start = 0; start < ids.length; start += batchLimit)
        ids.sublist(
          start,
          start + batchLimit < ids.length ? start + batchLimit : ids.length,
        ),
    ];
    final byId = <int, ImageBrief>{};
    for (var i = 0; i < chunks.length; i += _batchConcurrency) {
      final group = chunks.skip(i).take(_batchConcurrency);
      final results = await Future.wait(group.map(_batchOnce));
      for (final briefs in results) {
        for (final brief in briefs) {
          byId[brief.id] = brief;
        }
      }
    }
    return [for (final id in ids) ?byId[id]];
  }

  Future<List<ImageBrief>> _batchOnce(List<int> chunk) async {
    final data = await client.postData(
      '/api/images/batch',
      body: {'ids': chunk},
    );
    final items =
        ((data as Map<String, dynamic>)['items'] as List?) ?? const [];
    if (items.isNotEmpty) {
      final first = (items.first as Map).cast<String, dynamic>();
      // 只看签名 URL 的 host/path（query 里的 sig 是凭据，不打印）。
      diag('batch.url', 'thumb=${diagUrl(Uri.tryParse(first['thumbnail_url']?.toString() ?? ''))} '
          'file=${diagUrl(Uri.tryParse(first['file_url']?.toString() ?? ''))}');
    }
    return [
      for (final raw in items)
        ImageBrief.fromJson((raw as Map).cast<String, dynamic>()),
    ];
  }

  /// 收藏 / 不喜欢（同一张图只有一条记录，写入即覆盖）。
  Future<void> setFeedback(int imageId, FeedbackType type) => client.postData(
    '/api/feedback',
    body: {'image_id': imageId, 'type': type.wireValue},
  );

  Future<void> clearFeedback(int imageId) =>
      client.deleteData('/api/feedback/$imageId');

  /// 图片详情（元数据、色彩、标签、GPS）。
  Future<ImageDetail> detail(int imageId) async {
    final data = await client.getData('/api/images/$imageId');
    return ImageDetail.fromJson((data as Map).cast<String, dynamic>());
  }

  // ---------------- 图片标签 ----------------

  /// 图片当前标签 + 被抑制的自动标签（`GET /api/images/:id/tags`）。
  Future<ImageTagsResult> imageTags(int imageId) async {
    final data = await client.getData('/api/images/$imageId/tags');
    return ImageTagsResult.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 手动添加标签（来源记为 manual，不受抑制影响）；返回真正新增的条数。
  Future<int> addImageTags(int imageId, List<String> tags) async {
    if (tags.isEmpty) return 0;
    final data = await client.postData(
      '/api/images/$imageId/tags',
      body: {'tags': tags},
    );
    return ((data as Map)['added'] as num?)?.toInt() ?? 0;
  }

  /// 删除标签：删自动标签会写入抑制记录（不会自动回来），可用 [restoreImageTag] 撤销。
  Future<ImageTagDeleteResult> removeImageTag(int imageId, String tag) async {
    final data = await client.deleteData(
      '/api/images/$imageId/tags/${Uri.encodeComponent(tag)}',
    );
    final map = (data as Map).cast<String, dynamic>();
    return ImageTagDeleteResult(
      deleted: map['deleted'] as bool? ?? false,
      suppressed: map['suppressed'] as bool? ?? false,
    );
  }

  /// 撤销「删除自动标签」的抑制记录。
  Future<void> restoreImageTag(int imageId, String tag) => client.postData(
    '/api/images/$imageId/tags/${Uri.encodeComponent(tag)}/restore',
  );

  /// 图搜图（以库内图片为基准）：`POST /api/search/image` + `{"image_id":…}`。
  /// 结果按相似度降序且不含查询图自身；该图没有向量时后端回 409。
  Future<SuggestionPage> searchByImageId(
    int imageId, {
    int limit = 48,
    int? page,
    String? cursor,
  }) async {
    final data = await client.postData(
      '/api/search/image',
      body: {
        'image_id': imageId,
        'limit': limit,
        'page': ?page,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      overrideTimeout: modelTimeout,
    );
    return SuggestionPage.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 图搜图（上传图片）：`multipart/form-data`，字段名 `file`。
  Future<SuggestionPage> searchByUpload(
    List<int> bytes,
    String filename, {
    int limit = 48,
    int? page,
    String? cursor,
    FilterCondition? include,
  }) async {
    final data = await client.postImage(
      '/api/search/image',
      bytes: bytes,
      filename: filename,
      uploadTimeout: uploadTimeout,
      fields: {
        'limit': '$limit',
        if (page != null) 'page': '$page',
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        if (include != null && !include.isEmpty)
          'include': jsonEncode(include.toJson()),
      },
    );
    return SuggestionPage.fromJson((data as Map).cast<String, dynamic>());
  }

  // ---------------- 全部图片（顺序浏览） ----------------

  static const Map<String, String> sortLabels = {
    'id_desc': '最新入库',
    'id_asc': '最早入库',
    'created_desc': '新增时间',
    'updated_desc': '更新时间',
  };

  /// 全量图片列表：与出图解耦的顺序浏览，`sort` 默认 `id_desc`。
  ///
  /// v1.73.3 起支持 [page] 页码跳页（与 [cursor] 互斥）；后端提示深页码
  /// 会退化成全表扫描（8.6 万图实测 60–90ms），顺序浏览仍走 cursor。
  Future<SuggestionPage> images({
    int limit = 60,
    String? cursor,
    int? page,
    String sort = 'id_desc',
    FilterCondition? include,
    FilterCondition? exclude,
  }) async {
    final data = await client.getData(
      '/api/images',
      query: {
        'limit': limit,
        'sort': sort,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        'page': ?page,
        if (include != null && !include.isEmpty) 'include': include.toJson(),
        if (exclude != null && !exclude.isEmpty) 'exclude': exclude.toJson(),
      },
    );
    return SuggestionPage.fromJson((data as Map).cast<String, dynamic>());
  }

  // ---------------- 搜索三路 ----------------

  /// 路径模糊搜索（pg_trgm，文件名 / 路径片段）。
  ///
  /// `mode=images`（默认）：逐 token **OR** 召回，命中越多排序越前。
  /// 分页两入口：[cursor]（顺序翻页）/ [page]（页码跳页，v1.74.3），
  /// 互斥下推；响应附带 `page` / `page_size` / `total_pages`。
  Future<SuggestionPage> searchPath(
    String query, {
    int limit = 48,
    int? page,
    String? cursor,
    FilterCondition? include,
  }) async {
    final data = await client.getData(
      '/api/search/path',
      query: {
        'q': query,
        'limit': limit,
        'mode': 'images',
        'page': ?page,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        if (include != null && !include.isEmpty) 'include': include.toJson(),
      },
    );
    return SuggestionPage.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 路径搜索的「文件夹模式」：逐 token **AND**，返回同时命中全部关键词的文件夹。
  ///
  /// 与 [searchPath] 的 OR 召回是两套语义，不能互相替代：
  /// 判断「这个图集下过没有」必须全部关键词都命中，否则会冒出大量只沾一个词的目录。
  /// `include / exclude` 在此模式下被后端忽略（文件夹没有宽高、方向等图片属性）。
  Future<FolderSearchPage> searchFolders(
    String query, {
    int limit = 50,
    int? page,
    String? cursor,
  }) async {
    final data = await client.getData(
      '/api/search/path',
      query: {
        'q': query,
        'limit': limit,
        'mode': 'folders',
        'page': ?page,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
    return FolderSearchPage.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 目录下的图片 id（文件夹搜索下钻，后端 v1.74.18 新增）。
  ///
  /// [path] 必须来自 `searchFolders` 返回的 `folders[].path`（或用户选定的
  /// 目录绝对路径）；后端会归一化尾斜杠 / 反斜杠 / 重复斜杠，不接受根目录。
  /// `recursive` 默认 true，与 `folders[].image_count` 的口径一致；传 false
  /// 只取直接位于该目录的图片。
  ///
  /// [page] 与 [cursor] 互斥（同时传后端回 400），与其它分页接口一致。
  Future<FolderImagesResult> folderImages({
    required String path,
    bool? recursive,
    int limit = 50,
    int? page,
    String? cursor,
    String sort = 'path_asc',
    FilterCondition? include,
    FilterCondition? exclude,
  }) async {
    final data = await client.getData(
      '/api/search/folder',
      query: {
        'path': path,
        'recursive': ?recursive,
        'limit': limit,
        'page': ?page,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        'sort': sort,
        if (include != null && !include.isEmpty) 'include': include.toJson(),
        if (exclude != null && !exclude.isEmpty) 'exclude': exclude.toJson(),
      },
    );
    return FolderImagesResult.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 语义搜索（自然语言描述）。
  ///
  /// v1.74.10 起支持 [page] 页码跳页（与 [cursor] 互斥），响应附带
  /// `page / page_size / total_pages`。
  Future<SuggestionPage> searchSemantic(
    String query, {
    int limit = 48,
    int? page,
    String? cursor,
  }) async {
    final data = await client.postData(
      '/api/search/semantic',
      body: {
        'query': query,
        'limit': limit,
        'page': ?page,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      overrideTimeout: modelTimeout,
    );
    return SuggestionPage.fromJson((data as Map).cast<String, dynamic>());
  }

  /// 混合搜索（路径 + 语义 RRF 融合）。
  Future<HybridSearchResult> searchHybrid(
    String query, {
    int limit = 48,
    String? cursor,
  }) async {
    final data = await client.postData(
      '/api/search/hybrid',
      body: {
        'query': query,
        'limit': limit,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      overrideTimeout: modelTimeout,
    );
    return HybridSearchResult.fromJson((data as Map).cast<String, dynamic>());
  }
}
