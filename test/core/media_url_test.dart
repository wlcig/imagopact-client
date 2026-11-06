import 'package:flutter/painting.dart' show NetworkImageLoadException;
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/media_url.dart';
import 'package:imagopact/models/image_brief.dart';
import 'package:imagopact/models/image_detail.dart';

/// 媒体取址层（v1.72 签名 URL）：缓存键必须与 exp/sig 无关——
/// 签名每 3.5 分钟轮换一次，若缓存键跟着 URL 变，整库缩略图缓存
/// 会周期性整体失效、全部重新下载解码。
void main() {
  ApiClient client({String token = 'secret'}) =>
      ApiClient(baseUrl: 'http://nas:8082', token: token);

  ImageBrief signedBrief({
    int id = 7,
    String thumb = 'https://nas:8443/api/images/7/thumb?size=200&exp=1000&sig=aaa',
    String? file = 'https://nas:8443/api/images/7/file?exp=1000&sig=bbb',
  }) => ImageBrief(
    id: id,
    width: 480,
    height: 480,
    thumbnailUrl: thumb,
    fileUrl: file,
  );

  group('MediaRef 稳定缓存键', () {
    test('thumbKey / fileKey 与签名参数无关', () {
      expect(MediaRef.thumbKey(7, 200), 'thumb:200:7');
      expect(MediaRef.fileKey(7), 'file:7');
      // 同一张图、不同档位 → 不同键（解码尺寸不同，理应分开缓存）。
      expect(MediaRef.thumbKey(7, 200) != MediaRef.thumbKey(7, 800), isTrue);
    });

    test('签名 URL → 无请求头；回退路径 → 带 Authorization', () {
      final signed = MediaUrls.thumbOf(signedBrief(), client());
      expect(signed.isSigned, isTrue);
      expect(signed.headers, isEmpty);

      final fallback = MediaUrls.thumbOf(
        const ImageBrief(id: 7),
        client(),
      );
      expect(fallback.isSigned, isFalse);
      expect(fallback.headers['Authorization'], 'Bearer secret');
    });

    test('签名 URL 轮换（exp/sig 变）→ 缓存键不变', () {
      final before = MediaUrls.thumbOf(
        signedBrief(
          thumb: 'https://nas:8443/api/images/7/thumb?size=200&exp=1000&sig=aaa',
        ),
        client(),
      );
      final after = MediaUrls.thumbOf(
        signedBrief(
          thumb: 'https://nas:8443/api/images/7/thumb?size=200&exp=2000&sig=zzz',
        ),
        client(),
      );
      expect(after.cacheKey, before.cacheKey);
      expect(after.uri, isNot(before.uri));
    });

    test('签名 URL 带首尾空白也能识别', () {
      final ref = MediaUrls.thumbOf(
        signedBrief(thumb: '  https://nas:8443/api/images/7/thumb?exp=1&sig=a  '),
        client(),
      );
      expect(ref.isSigned, isTrue);
      // origin 归一到 baseUrl（见下面「签名 URL 归一化」一组）。
      expect(ref.uri.toString(), startsWith('http://nas:8082/api/images/7/thumb'));
    });
  });

  group('签名 URL 归一化（resolveMediaUrl）', () {
    test('origin 换成 baseUrl 的 origin：后端下发的地址不可信', () {
      // 后端拼签名 URL 时用的是它自己知道的地址（可能是容器内地址或
      // mDNS 名），与客户端配对的 baseUrl 不一定一致。不一致时
      // SPKI pinning 会拒绝对端握手——表现为「取得到图、但图加载失败」。
      // 归一化只保留 path?query，origin 一律用 baseUrl。
      final ref = MediaUrls.thumbOf(
        signedBrief(thumb: 'https://imagopact.local:8443/api/images/7/thumb?exp=1&sig=a'),
        client(),
      );
      expect(ref.uri.scheme, 'http');
      expect(ref.uri.host, 'nas');
      expect(ref.uri.port, 8082);
      expect(ref.uri.path, '/api/images/7/thumb');
    });

    test('签名参数原样保留（exp / sig 不动）', () {
      final ref = MediaUrls.thumbOf(
        signedBrief(thumb: 'https://nas:8443/api/images/7/thumb?exp=1000&sig=aaa'),
        client(),
      );
      expect(ref.uri.queryParameters['exp'], '1000');
      expect(ref.uri.queryParameters['sig'], 'aaa');
    });

    test('size 按客户端档位覆盖：签名只覆盖 path，size 在 query 里', () {
      final ref = MediaUrls.thumbOf(
        signedBrief(thumb: 'https://nas:8443/api/images/7/thumb?size=200&exp=1&sig=a'),
        client(),
        size: 1600,
      );
      expect(ref.uri.queryParameters['size'], '1600');
      // 不重复出现两个 size。
      expect('size='.allMatches(ref.uri.query).length, 1);
    });

    test('file 路径不注入 size', () {
      final ref = MediaUrls.fileOf(signedBrief(), client());
      expect(ref.uri.queryParameters.containsKey('size'), isFalse);
      expect(ref.uri.path, '/api/images/7/file');
    });
  });

  group('MediaUrls 取址', () {
    test('thumbOf：签名优先，回退才拼 thumbUri', () {
      final signed = MediaUrls.thumbOf(signedBrief(), client(), size: 200);
      expect(signed.uri.toString(), contains('sig=aaa'));

      final fallback = MediaUrls.thumbOf(const ImageBrief(id: 7), client(), size: 800);
      expect(fallback.uri.toString(), 'http://nas:8082/api/images/7/thumb?size=800');
      expect(fallback.cacheKey, 'thumb:800:7');
    });

    test('fileOf：签名优先，回退才拼 fileUri', () {
      final signed = MediaUrls.fileOf(signedBrief(), client());
      expect(signed.uri.toString(), contains('/file?exp='));

      final fallback = MediaUrls.fileOf(const ImageBrief(id: 7), client());
      expect(fallback.uri.toString(), 'http://nas:8082/api/images/7/file');
      expect(fallback.cacheKey, 'file:7');
    });

    test('brief 只有 thumbnail_url（老后端 / 免鉴权）时原图走回退', () {
      final ref = MediaUrls.fileOf(signedBrief(file: null), client());
      expect(ref.isSigned, isFalse);
      expect(ref.headers['Authorization'], 'Bearer secret');
    });

    test('detail 同样签名优先', () {
      final detail = ImageDetail.fromJson(const {
        'id': 7,
        'thumbnail_url': 'https://nas:8443/api/images/7/thumb?exp=1&sig=a',
        'file_url': 'https://nas:8443/api/images/7/file?exp=1&sig=b',
      });
      expect(MediaUrls.thumbOfDetail(detail, client()).isSigned, isTrue);
      expect(MediaUrls.fileOfDetail(detail, client()).isSigned, isTrue);

      final plain = ImageDetail.fromJson(const {'id': 7});
      expect(MediaUrls.thumbOfDetail(plain, client()).uri.toString(),
          'http://nas:8082/api/images/7/thumb?size=200');
      expect(MediaUrls.fileOfDetail(plain, client()).uri.toString(),
          'http://nas:8082/api/images/7/file');
    });

    test('thumbById / fileById：只有 id 时头直取（老后端可用）', () {
      final ref = MediaUrls.thumbById(7, client(), size: 200);
      expect(ref.uri.toString(), 'http://nas:8082/api/images/7/thumb?size=200');
      expect(ref.headers['Authorization'], 'Bearer secret');
      expect(MediaUrls.fileById(7, client()).cacheKey, 'file:7');
    });

    test('token 为空 → 回退路径也不发 Authorization', () {
      final ref = MediaUrls.thumbOf(const ImageBrief(id: 7), client(token: ''));
      expect(ref.headers.containsKey('Authorization'), isFalse);
    });
  });

  group('isSignatureError', () {
    test('401 → true；其他状态码 / 非 HTTP 异常 → false', () {
      final uri = Uri.parse('https://nas:8443/api/images/7/thumb');
      expect(MediaUrls.isSignatureError(NetworkImageLoadException(statusCode: 401, uri: uri)), isTrue);
      expect(MediaUrls.isSignatureError(NetworkImageLoadException(statusCode: 404, uri: uri)), isFalse);
      expect(MediaUrls.isSignatureError(NetworkImageLoadException(statusCode: 500, uri: uri)), isFalse);
      expect(MediaUrls.isSignatureError(Exception('boom')), isFalse);
      expect(MediaUrls.isSignatureError(null), isFalse);
    });
  });
}
