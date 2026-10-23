import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'gallery_api.dart';
import 'providers.dart';

/// 图片反馈（收藏 / 不喜欢）的**唯一来源**。
///
/// 浏览页、全部图片、详情页、图集详情都读写这一份状态，任何一处改了别处立刻能看到。
/// 后端只做持久化，本地不再各自存一份 Map（以前每页各存一份，别处改了看不到，
/// 典型症状：在图集里取消不喜欢，回到浏览页角标还是「不喜欢」）。
///
/// map 里「有 key」= 已知该图的反馈（value 为 null 表示明确无标记）；
/// 「没有 key」= 还不知道（详情页从服务端读到后 [seed] 进来）。
class FeedbackNotifier extends Notifier<Map<int, FeedbackType?>> {
  late GalleryApi _api;

  @override
  Map<int, FeedbackType?> build() {
    // 换服务地址 / Token 时跟着重建：旧的标记属于旧后端。
    _api = GalleryApi(ref.watch(apiClientProvider));
    return const {};
  }

  FeedbackType? of(int imageId) => state[imageId];

  /// 是否已经知道这张图的反馈（不知道就别覆盖服务端新鲜数据）。
  bool knows(int imageId) => state.containsKey(imageId);

  /// 详情页从服务端读到反馈后灌进本地；本地已有记录就不覆盖。
  void seed(int imageId, FeedbackType? type) {
    if (state.containsKey(imageId)) return;
    _apply(imageId, type);
  }

  /// `type == null` 表示清除标记。失败回滚到操作前的状态。
  Future<void> setFeedback(int imageId, FeedbackType? type) async {
    final had = state.containsKey(imageId);
    final previous = state[imageId];
    _apply(imageId, type);
    try {
      if (type == null) {
        await _api.clearFeedback(imageId);
      } else {
        await _api.setFeedback(imageId, type);
      }
    } on Object {
      had ? _apply(imageId, previous) : _forget(imageId);
      rethrow;
    }
  }

  Future<void> toggleLike(int imageId) => of(imageId) == FeedbackType.like
      ? setFeedback(imageId, null)
      : setFeedback(imageId, FeedbackType.like);

  Future<void> toggleDislike(int imageId) => of(imageId) == FeedbackType.dislike
      ? setFeedback(imageId, null)
      : setFeedback(imageId, FeedbackType.dislike);

  void _apply(int imageId, FeedbackType? type) {
    state = {...state, imageId: type};
  }

  void _forget(int imageId) {
    state = {...state}..remove(imageId);
  }
}

final feedbackProvider =
    NotifierProvider<FeedbackNotifier, Map<int, FeedbackType?>>(
      FeedbackNotifier.new,
    );
