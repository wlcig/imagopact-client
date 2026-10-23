import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/gallery_api.dart';
import '../../core/library_api.dart';
import '../../core/theme.dart';
import '../../models/image_detail.dart';
import '../../models/tag.dart';
import '../common/text_prompt_dialog.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 图片标签面板（前端需求 2 · 标签）：查看自动 / 手动标签、添加标签、
/// 删除标签（删自动标签会写抑制记录，可撤销）、零样本候选确认。
/// 自己拉 `GET /api/images/:id/tags`，改动后就地刷新，不依赖详情页重建。
class ImageTagsPanel extends StatefulWidget {
  const ImageTagsPanel({super.key, required this.api, required this.imageId});

  final GalleryApi api;
  final int imageId;

  @override
  State<ImageTagsPanel> createState() => _ImageTagsPanelState();
}

class _ImageTagsPanelState extends State<ImageTagsPanel> {
  List<ImageTag> _tags = const [];
  List<String> _suppressed = const [];
  bool _loading = true;
  bool _busy = false;
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(covariant ImageTagsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageId != widget.imageId ||
        !identical(oldWidget.api, widget.api)) {
      _reload();
    }
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.api.imageTags(widget.imageId);
      if (!mounted) return;
      setState(() {
        _tags = result.tags;
        _suppressed = result.suppressed;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _addTags(List<String> tags) async {
    if (tags.isEmpty) return;
    setState(() => _busy = true);
    try {
      final added = await widget.api.addImageTags(widget.imageId, tags);
      if (!mounted) return;
      setState(() => _busy = false);
      await _reload();
      if (!mounted) return;
      _snack(added > 0 ? '已添加 $added 个标签' : '这些标签已经存在');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('添加失败：${e.message}', error: true);
    }
  }

  Future<void> _remove(ImageTag tag) async {
    setState(() => _busy = true);
    try {
      final result = await widget.api.removeImageTag(widget.imageId, tag.tag);
      if (!mounted) return;
      setState(() => _busy = false);
      await _reload();
      if (!mounted) return;
      _snack(
        result.suppressed ? '已删除「${tag.tag}」，自动打标不会再把它加回来' : '已删除「${tag.tag}」',
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('删除失败：${e.message}', error: true);
    }
  }

  Future<void> _restore(String tag) async {
    setState(() => _busy = true);
    try {
      await widget.api.restoreImageTag(widget.imageId, tag);
      if (!mounted) return;
      setState(() => _busy = false);
      await _reload();
      if (!mounted) return;
      _snack('「$tag」已恢复为候补，下次打标可能重新出现');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('恢复失败：${e.message}', error: true);
    }
  }

  Future<void> _addManually() async {
    final raw = await TextPromptDialog.show(
      context,
      title: '添加标签',
      hintText: '多个标签用逗号分隔，例如 海边, 日落',
      confirmLabel: '添加',
    );
    if (!mounted || raw == null) return;
    final tags = _splitTags(raw);
    if (tags.isEmpty) return;
    await _addTags(tags);
  }

  static List<String> _splitTags(String raw) => raw
      .split(RegExp(r'[,，、\s]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  Future<void> _showSuggestions() async {
    setState(() => _busy = true);
    List<TagSuggestion> suggestions;
    try {
      suggestions = await LibraryApi(widget.api.client)
          .tagSuggestions(widget.imageId, topK: 12);
      if (!mounted) return;
      setState(() => _busy = false);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('候选获取失败：${e.message}', error: true);
      return;
    }
    // 已有标签不再作为候选展示。
    final existing = {for (final tag in _tags) tag.tag};
    final pending = [
      for (final item in suggestions)
        if (!existing.contains(item.tag)) item,
    ];
    if (!mounted) return;
    if (pending.isEmpty) {
      _snack('没有新的候选标签（后端相似度都不够）');
      return;
    }

    final picked = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('零样本候选'),
        content: SizedBox(
          width: 380,
          child: ListView(
            shrinkWrap: true,
            children: [
              const Text(
                'SigLIP 按候选集打分排在前面、当前图片还没有的标签，点 + 确认写入。',
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textTertiary,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 10),
              for (final item in pending) _SuggestionRow(item: item),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    await _addTags(picked);
  }

  void _snack(String text, {bool error = false}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? AppColors.danger : null,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '标签',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                ),
              ),
            ),
            if (_loading)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Text(
                '${_tags.length} 个',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textTertiary,
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (error != null)
          Row(
            children: [
              Icon(
                error.isNetworkIssue
                    ? LucideIcons.cloudOff
                    : LucideIcons.alertCircle,
                size: 16,
                color: AppColors.danger,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  error.message,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.danger,
                  ),
                ),
              ),
              TextButton(onPressed: _reload, child: const Text('重试')),
            ],
          )
        else if (_tags.isEmpty && !_loading)
          const Text(
            '还没有标签：可以手动添加，或在索引完成后用零样本候选确认。',
            style: TextStyle(fontSize: 12.5, color: AppColors.textTertiary),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final tag in _tags)
                _TagChip(tag: tag, onDelete: _busy ? null : () => _remove(tag)),
            ],
          ),
        if (_suppressed.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text(
            '已抑制的自动标签（点右侧撤销恢复候补）',
            style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final tag in _suppressed)
                InputChip(
                  label: Text(tag),
                  avatar: const Icon(LucideIcons.ban, size: 14),
                  deleteIcon: const Icon(LucideIcons.undo, size: 14),
                  onDeleted: _busy ? null : () => _restore(tag),
                  deleteButtonTooltipMessage: '撤销抑制',
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _addManually,
              icon: const Icon(LucideIcons.plus, size: 18),
              label: const Text('添加标签'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _showSuggestions,
              icon: const Icon(LucideIcons.sparkles, size: 18),
              label: const Text('零样本候选'),
            ),
          ],
        ),
      ],
    );
  }
}

/// 候选行：点 + 直接把该标签带回给调用方（想加多个就多点几次）。
class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({required this.item});

  final TagSuggestion item;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(item.tag, style: const TextStyle(fontSize: 14)),
      subtitle: Text(
        '相似度 ${item.score.toStringAsFixed(2)}',
        style: const TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
      ),
      trailing: IconButton(
        tooltip: '添加',
        onPressed: () => Navigator.of(context).pop([item.tag]),
        icon: const Icon(LucideIcons.plusCircle, color: AppColors.accent),
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({required this.tag, this.onDelete});

  final ImageTag tag;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final color = tag.isAuto ? AppColors.accent : AppColors.pink;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tag.isAuto && tag.score > 0
                ? '${tag.tag} ${tag.score.toStringAsFixed(2)}'
                : tag.tag,
            style: const TextStyle(color: AppColors.textPrimary, fontSize: 12),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Icon(
              tag.isAuto ? LucideIcons.sparkles : LucideIcons.user,
              size: 12,
              color: AppColors.textTertiary,
            ),
          ),
          if (onDelete != null)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: InkWell(
                onTap: onDelete,
                child: const Icon(
                  LucideIcons.x,
                  size: 12,
                  color: AppColors.textTertiary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
