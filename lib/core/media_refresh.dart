import 'api_client.dart';
import 'gallery_api.dart';
import 'media_url.dart';

/// 列表页统一的「签名过期」补救入口。
///
/// 背景：v1.72 起媒体 GET 只认签名参数（**5 分钟 TTL**）。列表页持有的
/// briefs 一旦过期，页面上每张图都会拿到 401；而 `SignedMediaImage` 失败后
/// 会把键移出 `ImageCache`，于是**每次重建都重发一次请求**——用户看到的就是
/// 「一滑动，后台就一堆请求」，且图片始终是破的。
///
/// 这里按图片 id 重拉一次精简元数据（`POST /api/images/batch`）换新签名。
/// 返回的 [MediaRef] 与旧 ref 的**缓存键完全相同**（`thumb:<size>:<id>`），
/// provider 会在同一个键内重试，用户无感、缓存也不分裂。
///
/// 用 [batchBriefs] 而不是 `GET /api/images/:id`：前者一次请求就能覆盖
/// 多个 id（列表页可能同时有几十张图过期），且返回的就是列表页在用的
/// `ImageBrief` 结构。
Future<MediaRef?> refreshSignedThumb({
  required ApiClient client,
  required GalleryApi api,
  required int imageId,
  required int size,
}) async {
  try {
    final briefs = await api.batchBriefs([imageId]);
    if (briefs.isEmpty) return null;
    return MediaUrls.thumbOf(briefs.first, client, size: size);
  } on Object {
    // 刷新失败不外抛：让 provider 走失败路径，由冷却表接管重试节奏。
    return null;
  }
}

/// 同上，但换的是**原图**签名（详情页 / 长按预览用）。
Future<MediaRef?> refreshSignedFile({
  required ApiClient client,
  required GalleryApi api,
  required int imageId,
}) async {
  try {
    final briefs = await api.batchBriefs([imageId]);
    if (briefs.isEmpty) return null;
    return MediaUrls.fileOf(briefs.first, client);
  } on Object {
    return null;
  }
}
