import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/api_client.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/feedback.dart';
import 'package:imagopact/core/gallery_api.dart';
import 'package:imagopact/core/providers.dart';

import '../support/fake_backend.dart';

/// 共享反馈状态（收藏 / 不喜欢）：浏览页、全部图片、详情页、图集详情读写同一份，
/// 任何一处改了别处立刻能看到。
///
/// 这是「在图集里更新了不喜欢，回到浏览页角标还是旧的」的根治办法——
/// 以前每个页面各存一份 Map，谁也看不到谁的改动。
void main() {
  ProviderContainer containerFor(FakeBackend backend) {
    final container = ProviderContainer(
      overrides: [
        apiClientProvider.overrideWithValue(
          ApiClient(
            baseUrl: 'http://nas:8082',
            token: 't',
            httpClient: backend.client,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('收藏 / 取消收藏：本地状态与请求都跟着走', () async {
    final backend = FakeBackend(pages: [
      [5],
    ]);
    final container = containerFor(backend);
    final notifier = container.read(feedbackProvider.notifier);

    await notifier.toggleLike(5);
    expect(container.read(feedbackProvider)[5], FeedbackType.like);
    expect(jsonDecode(backend.feedbackCalls.single['body'] as String), {
      'image_id': 5,
      'type': 'like',
    });

    await notifier.toggleLike(5);
    expect(container.read(feedbackProvider)[5], isNull);
    expect(backend.feedbackCalls, hasLength(2));
  });

  test('收藏与不喜欢互斥：后写的覆盖先写的', () async {
    final container = containerFor(FakeBackend(pages: []));
    final notifier = container.read(feedbackProvider.notifier);

    await notifier.toggleLike(5);
    await notifier.toggleDislike(5);

    expect(container.read(feedbackProvider)[5], FeedbackType.dislike);
  });

  test('请求失败回滚到操作前的状态', () async {
    final container = containerFor(
      FakeBackend(pages: [], feedbackStatus: 400),
    );
    final notifier = container.read(feedbackProvider.notifier);

    await expectLater(notifier.toggleLike(5), throwsA(isA<ApiException>()));
    expect(container.read(feedbackProvider).containsKey(5), isFalse);
  });

  test('详情页 seed：本地已改过就不被服务端旧值覆盖', () async {
    final container = containerFor(FakeBackend(pages: []));
    final notifier = container.read(feedbackProvider.notifier);

    await notifier.toggleDislike(5);
    notifier.seed(5, FeedbackType.like);
    expect(container.read(feedbackProvider)[5], FeedbackType.dislike);

    // 本会话没碰过的图，采纳服务端的值。
    notifier.seed(6, FeedbackType.like);
    expect(container.read(feedbackProvider)[6], FeedbackType.like);
  });

  test('换后端（服务地址 / Token 变化）会清空旧标记', () async {
    final store = _FakeStore(
      const AppSettings(baseUrl: 'http://nas:8082', token: 't'),
    );
    final container = ProviderContainer(
      overrides: [settingsStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    // seed 只写本地状态，不发请求。
    container.read(feedbackProvider.notifier).seed(5, FeedbackType.like);
    expect(container.read(feedbackProvider)[5], FeedbackType.like);

    await store.save(
      const AppSettings(baseUrl: 'http://other-nas:8082', token: 't'),
    );

    expect(container.read(feedbackProvider), isEmpty);
  });
}

class _FakeStore extends SettingsStore {
  _FakeStore(this._settings);

  AppSettings _settings;

  @override
  AppSettings get settings => _settings;

  @override
  Future<void> save(AppSettings next) async {
    _settings = next;
    notifyListeners();
  }
}
