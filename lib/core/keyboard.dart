import 'package:flutter/widgets.dart';

/// 点击输入框外部时收起键盘。
///
/// Flutter 的 [TextField.onTapOutside] 默认只在桌面端失焦，Android / iOS 上
/// 点空白处键盘不会收起（页面上除了键盘自带的返回键，没有别的地方能收）。
/// 所有输入框统一挂这个回调：点空白、点卡片、点按钮、点对话框遮罩都会失焦。
///
/// 同组的其它输入框被点中时不会触发（焦点自然转移），滚动列表会触发
/// （标准行为：滑动列表就收起键盘）。
void dismissKeyboardOnTapOutside(PointerDownEvent event) {
  FocusManager.instance.primaryFocus?.unfocus();
}
