import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/theme.dart';

/// 通用分页条：上一页 / 页码（可点跳转）/ 下一页。
///
/// 页码胶囊里除「第 x / y 页」外还会显示**还剩多少页**——用户翻到深处时
/// 最想知道的是「还有多远」，而不是已经看了几页。
///
/// 给了 [onJump] 时胶囊可点，弹出数字输入框直达目标页；[onJump] 为 null
/// 则退化成纯展示。后端 v1.73.3 / v1.74.2 起支持 `page` 页码跳页，
/// 图片列表 / 图集成员 / 标签图片等已接线；搜索等仍只有游标入口的
/// 页面继续传 null。
class PagerBar extends StatelessWidget {
  const PagerBar({
    super.key,
    required this.page,
    this.pageCount,
    this.total,
    this.pageSize,
    this.loading = false,
    this.onPrev,
    this.onNext,
    this.onJump,
    this.jumpHint,
    this.dense = false,
    this.showRemaining = true,
    this.prevKey,
    this.nextKey,
  });

  /// 当前页，1 起。
  final int page;

  /// 总页数；null 时尝试用 [total] / [pageSize] 推。
  final int? pageCount;

  /// 总条目数（可选，用于补全页数与「共 N 条」）。
  final int? total;

  /// 每页条数（可选）。
  final int? pageSize;

  /// 本页正在加载：按钮置灰，页码显示「加载中…」。
  final bool loading;

  final VoidCallback? onPrev;
  final VoidCallback? onNext;

  /// 跳到指定页（1 起）。null = 页码不可点。
  final Future<void> Function(int page)? onJump;

  /// 不可跳转时的说明（tooltip）。
  final String? jumpHint;

  /// 紧凑模式：job 列表那种一行里塞三块的地方用。
  final bool dense;

  /// 是否显示「还剩 N 页」。
  final bool showRemaining;

  /// 上一页 / 下一页按钮的 key（页面测试按 key 点按钮）。
  final Key? prevKey;
  final Key? nextKey;

  int? get _pages {
    final given = pageCount;
    if (given != null) return given > 0 ? given : null;
    final t = total;
    final s = pageSize;
    if (t == null || s == null || s <= 0) return null;
    final n = (t / s).ceil();
    return n > 0 ? n : null;
  }

  int? get _remaining {
    final pages = _pages;
    if (pages == null) return null;
    final left = pages - page;
    return left < 0 ? 0 : left;
  }

  @override
  Widget build(BuildContext context) {
    final pages = _pages;
    final label = StringBuffer('第 $page 页');
    if (pages != null) label.write(' / 共 $pages 页');
    if (showRemaining) {
      final left = _remaining;
      if (left != null) {
        label.write(left == 0 ? ' · 最后一页' : ' · 还剩 $left 页');
      }
    }

    final iconSize = dense ? 16.0 : 18.0;
    final prev = dense
        ? TextButton.icon(
            key: prevKey,
            onPressed: loading ? null : onPrev,
            icon: Icon(LucideIcons.chevronLeft, size: iconSize),
            label: const Text('上一页'),
          )
        : OutlinedButton.icon(
            key: prevKey,
            onPressed: loading ? null : onPrev,
            icon: Icon(LucideIcons.chevronLeft, size: iconSize),
            label: const Text('上一页'),
          );
    final next = dense
        ? FilledButton.tonalIcon(
            key: nextKey,
            onPressed: loading ? null : onNext,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 40),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            icon: Icon(LucideIcons.chevronRight, size: iconSize),
            label: const Text('下一页'),
          )
        : FilledButton.tonalIcon(
            key: nextKey,
            onPressed: loading ? null : onNext,
            icon: Icon(LucideIcons.chevronRight, size: iconSize),
            label: const Text('下一页'),
          );

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        prev,
        SizedBox(width: dense ? 8 : 14),
        Flexible(child: _pill(context, label.toString(), pages)),
        SizedBox(width: dense ? 8 : 14),
        next,
      ],
    );
  }

  Widget _pill(BuildContext context, String label, int? pages) {
    final jump = onJump;
    final canJump = jump != null && pages != null && pages > 1 && !loading;
    final text = Text(
      loading ? '$label · 加载中…' : label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: dense ? 12 : 12.5,
        color: canJump ? AppColors.accent : AppColors.textSecondary,
        fontWeight: canJump ? FontWeight.w600 : FontWeight.w400,
      ),
    );
    final body = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: text),
        if (canJump) ...[
          const SizedBox(width: 4),
          const Icon(LucideIcons.chevronsUpDown, size: 13, color: AppColors.accent),
        ],
      ],
    );
    final pill = Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 10 : 14,
        vertical: dense ? 6 : 8,
      ),
      decoration: BoxDecoration(
        color: canJump ? AppColors.accentSoft : AppColors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: canJump ? AppColors.accent : AppColors.outline),
      ),
      child: body,
    );

    final hint = canJump
        ? '点击输入页码直接跳转'
        : (jumpHint ?? (pages == null ? '总页数未知，只能顺序翻页' : null));
    if (!canJump) {
      // 没有跳转能力时不留空 tooltip（长按弹空气泡很怪）。
      if (hint == null || hint.isEmpty) return pill;
      return Tooltip(message: hint, child: pill);
    }
    return Semantics(
      button: true,
      label: '跳转到指定页',
      child: Tooltip(
        message: hint!,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () => _openJumpDialog(context, pages),
          child: pill,
        ),
      ),
    );
  }

  Future<void> _openJumpDialog(BuildContext context, int pages) async {
    final target = await showDialog<int>(
      context: context,
      builder: (_) => _JumpDialog(page: page, pages: pages),
    );
    if (target == null || target == page) return;
    await onJump!(target);
  }
}

/// 页码输入框：只收数字，越界给红字提示而不是默默夹紧。
class _JumpDialog extends StatefulWidget {
  const _JumpDialog({required this.page, required this.pages});

  final int page;
  final int pages;

  @override
  State<_JumpDialog> createState() => _JumpDialogState();
}

class _JumpDialogState extends State<_JumpDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final raw = _controller.text.trim();
    final value = int.tryParse(raw);
    if (value == null || value < 1 || value > widget.pages) {
      setState(() => _error = '请输入 1 – ${widget.pages} 之间的页码');
      return;
    }
    Navigator.of(context).pop(value);
  }

  void _jumpTo(int page) => Navigator.of(context).pop(page);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('跳转到指定页'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '当前第 ${widget.page} 页，共 ${widget.pages} 页',
            style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              labelText: '页码',
              hintText: '1 – ${widget.pages}',
              errorText: _error,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              TextButton(
                onPressed: widget.page == 1 ? null : () => _jumpTo(1),
                child: const Text('首页'),
              ),
              TextButton(
                onPressed: widget.page == widget.pages
                    ? null
                    : () => _jumpTo(widget.pages),
                child: const Text('末页'),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('跳转')),
      ],
    );
  }
}
