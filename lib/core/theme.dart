import 'package:flutter/material.dart';

/// 亮色主题配色：淡粉 + 淡紫。深色只保留在「看图底」——照片按 cover 铺满整屏，
/// 底scrim 只在加载/失败时露出来，用浅色会在出图瞬间闪白。
class AppColors {
  const AppColors._();

  /// 看图底：照片铺满时基本看不到，仅用于加载与失败态。
  static const viewer = Color(0xFF221D2B);

  static const background = Color(0xFFFBF7FF);
  static const surface = Color(0xFFFFFFFF);
  static const surfaceHigh = Color(0xFFF6EFFC);
  static const outline = Color(0xFFEDE1F7);

  /// 主色：淡紫；[accentSoft] 用于选中态填充。
  static const accent = Color(0xFF9B7BD4);
  static const accentSoft = Color(0xFFEDE4FB);

  /// 副色：淡粉；[pinkSoft] 用于收藏等粉色填充。
  static const pink = Color(0xFFE9A8CB);
  static const pinkSoft = Color(0xFFFDECF4);

  static const textPrimary = Color(0xFF392F45);
  static const textSecondary = Color(0xFF75688A);
  static const textTertiary = Color(0xFFA79CB8);

  /// 收藏 / 不喜欢等语义色，深浅两套界面通用。
  static const like = Color(0xFFE8699B);
  static const dislike = Color(0xFF8E86A0);
  static const ok = Color(0xFF2FA36B);
  static const danger = Color(0xFFD7566E);
}

/// 平板优先的亮色主题：淡粉底部 + 淡紫主色，无渐变装饰，靠描边与留白分层。
ThemeData buildAppTheme() {
  const scheme = ColorScheme.light(
    primary: AppColors.accent,
    onPrimary: Colors.white,
    secondary: AppColors.pink,
    onSecondary: AppColors.textPrimary,
    surface: AppColors.background,
    onSurface: AppColors.textPrimary,
    surfaceContainerHighest: AppColors.surfaceHigh,
    outline: AppColors.outline,
    error: AppColors.danger,
  );

  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.background,
    canvasColor: AppColors.background,
    splashFactory: InkRipple.splashFactory,
  );

  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: AppColors.textPrimary,
      displayColor: AppColors.textPrimary,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.background,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      foregroundColor: AppColors.textPrimary,
      titleTextStyle: TextStyle(
        color: AppColors.textPrimary,
        fontSize: 17,
        fontWeight: FontWeight.w600,
      ),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: AppColors.textSecondary,
      textColor: AppColors.textPrimary,
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.outline,
      thickness: 1,
      space: 1,
    ),
    iconTheme: const IconThemeData(color: AppColors.textSecondary),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.white,
        minimumSize: const Size(88, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.textPrimary,
        backgroundColor: AppColors.surface,
        minimumSize: const Size(88, 48),
        side: const BorderSide(color: AppColors.outline),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: _border(AppColors.outline),
      enabledBorder: _border(AppColors.outline),
      focusedBorder: _border(AppColors.accent, width: 1.6),
      labelStyle: const TextStyle(color: AppColors.textSecondary),
      hintStyle: const TextStyle(color: AppColors.textTertiary),
      prefixIconColor: AppColors.textTertiary,
      suffixIconColor: AppColors.textTertiary,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        backgroundColor: AppColors.surface,
        selectedBackgroundColor: AppColors.accentSoft,
        selectedForegroundColor: AppColors.textPrimary,
        foregroundColor: AppColors.textSecondary,
        side: const BorderSide(color: AppColors.outline),
        minimumSize: const Size(0, 46),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AppColors.surface,
      selectedColor: AppColors.accentSoft,
      checkmarkColor: AppColors.accent,
      side: const BorderSide(color: AppColors.outline),
      labelStyle: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
      secondaryLabelStyle: const TextStyle(
        color: AppColors.textPrimary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      showCheckmark: false,
    ),
    // 滑块只认「拖动」，不认「点一下」。
    //
    // 默认的 tapAndSlide 会在手指按下的地方直接跳值：设置页一屏好几个滑块，
    // 上下滚动时手指擦过去就把权重改了，还以为是自己手抖。滑动本身仍然可用，
    // 只是必须真的划一下。
    sliderTheme: const SliderThemeData(
      allowedInteraction: SliderInteraction.slideOnly,
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.surfaceHigh,
      contentTextStyle: TextStyle(color: AppColors.textPrimary),
      behavior: SnackBarBehavior.floating,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.accent
            : Colors.white,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.accentSoft
            : AppColors.surfaceHigh,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(AppColors.outline),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.accent,
    ),
  );
}

OutlineInputBorder _border(Color color, {double width = 1}) =>
    OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );

/// 设置项分组容器：标题 + 内容，靠描边与留白分层而不是阴影。
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    this.description,
    required this.children,
  });

  final String title;
  final String? description;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (description != null) ...[
            const SizedBox(height: 6),
            Text(
              description!,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12.5,
                height: 1.5,
              ),
            ),
          ],
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }
}
