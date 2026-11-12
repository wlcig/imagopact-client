import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/keyboard.dart';
import '../../core/theme.dart';

/// 文本输入对话框（单行或多行）。
///
/// 必须由对话框自己持有 `TextEditingController`：常见的
/// `await showDialog(...)` 之后立刻 `controller.dispose()` 写法会在关闭动画
/// 期间继续重建对话框，踩到「controller used after disposed」，
/// 这里把它收成一个可复用的对话框，调用方只管拿返回值。
class TextPromptDialog extends StatefulWidget {
  const TextPromptDialog({
    super.key,
    required this.title,
    this.description,
    this.initialText = '',
    this.labelText,
    this.hintText,
    this.confirmLabel = '保存',
    this.maxLines = 1,
    this.keyboardType,
    this.inputFormatters,
  });

  final String title;

  /// 标题下方的说明文字（可为空）。
  final String? description;
  final String initialText;
  final String? labelText;
  final String? hintText;
  final String confirmLabel;
  final int maxLines;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;

  /// 便捷入口：返回用户输入的原文（未做 trim，取消返回 null）。
  static Future<String?> show(
    BuildContext context, {
    required String title,
    String? description,
    String initialText = '',
    String? labelText,
    String? hintText,
    String confirmLabel = '保存',
    int maxLines = 1,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
  }) => showDialog<String>(
    context: context,
    builder: (_) => TextPromptDialog(
      title: title,
      description: description,
      initialText: initialText,
      labelText: labelText,
      hintText: hintText,
      confirmLabel: confirmLabel,
      maxLines: maxLines,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
    ),
  );

  @override
  State<TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<TextPromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.description != null) ...[
            Text(
              widget.description!,
              style: const TextStyle(
                fontSize: 13,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            onTapOutside: dismissKeyboardOnTapOutside,
            controller: _controller,
            autofocus: true,
            maxLines: widget.maxLines,
            keyboardType: widget.keyboardType,
            inputFormatters: widget.inputFormatters,
            decoration: InputDecoration(
              labelText: widget.labelText,
              hintText: widget.hintText,
            ),
            onSubmitted: widget.maxLines == 1 ? (_) => _submit() : null,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}
