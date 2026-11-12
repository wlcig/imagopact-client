import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/theme.dart';

/// 启动页与「首次取图」共用的等待版式。
///
/// 两段等待画面必须长得一样：读本地配置（启动页）之后紧接着就是拉第一批图，
/// 如果后者是浏览页的深色 viewer 底，用户就会看到「白 → 黑一段 → 图」的闪断。
/// 统一成同一张浅色版式后，视觉上只是文案从「读取本地配置」换成「正在取图」。
class BrandLoading extends StatelessWidget {
  const BrandLoading({super.key, required this.message});

  /// 下方的说明文案，例如「正在读取本地配置…」「正在取图…」。
  final String message;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.background,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: AppColors.accentSoft,
                borderRadius: BorderRadius.circular(18),
              ),
              child: const Icon(
                LucideIcons.images,
                size: 30,
                color: AppColors.accent,
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              'imagopact',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.textTertiary,
              ),
            ),
            const SizedBox(height: 22),
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
