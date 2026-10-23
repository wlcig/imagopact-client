import 'package:flutter/material.dart';

import '../../../core/api_client.dart';
import '../../../core/keyboard.dart';
import '../../../core/library_api.dart';
import '../../../core/theme.dart';
import '../../../models/collection.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 选出要加入的图集（返回图集名，取消返回 null）。
///
/// 只列**未归档**的图集：已归档的是「先收起来」的东西，往里塞图没意义。
/// 智能图集按条件自动收纳、反馈图集由喜欢 / 不喜欢维护，都不允许手动添加，
/// 列表里灰着一行说明原因，免得点半天没反应。
Future<String?> showAddToCollectionDialog(
  BuildContext context, {
  required LibraryApi api,
  required int imageId,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _AddToCollectionDialog(api: api, imageId: imageId),
  );
}

class _AddToCollectionDialog extends StatefulWidget {
  const _AddToCollectionDialog({required this.api, required this.imageId});

  final LibraryApi api;
  final int imageId;

  @override
  State<_AddToCollectionDialog> createState() => _AddToCollectionDialogState();
}

class _AddToCollectionDialogState extends State<_AddToCollectionDialog> {
  final TextEditingController _search = TextEditingController();
  final TextEditingController _newName = TextEditingController();

  List<CollectionBrief> _items = const [];
  bool _loading = true;

  /// 正在加入 / 正在新建：禁掉重复点按，避免连点塞进好几个图集。
  bool _busy = false;
  ApiException? _error;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _newName.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await widget.api.collections(archived: false, limit: 200);
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e);
        _loading = false;
      });
    }
  }

  /// 能不能往里塞图：只有手动图集可以。
  bool _canAdd(CollectionBrief item) => !item.isSmart && !item.isFeedback;

  List<CollectionBrief> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _items;
    return [
      for (final item in _items)
        if (item.name.toLowerCase().contains(q)) item,
    ];
  }

  Future<void> _add(CollectionBrief item) async {
    if (_busy || !_canAdd(item)) return;
    setState(() => _busy = true);
    try {
      await widget.api.addCollectionImages(item.id, [widget.imageId]);
      if (!mounted) return;
      Navigator.of(context).pop(item.name);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('加入失败：${toApiException(e).display}', error: true);
    }
  }

  /// 就地新建一个手动图集，同时把这张图放进去（后端一次请求完成）。
  Future<void> _create() async {
    final name = _newName.text.trim();
    if (name.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final created = await widget.api.createCollection(
        name: name,
        imageIds: [widget.imageId],
      );
      if (!mounted) return;
      Navigator.of(context).pop(created.name);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('新建失败：${e.message}', error: true);
    }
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
    return AlertDialog(
      title: const Text('添加到图集'),
      contentPadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    onTapOutside: dismissKeyboardOnTapOutside,
                    controller: _newName,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '新建图集（顺手把这张图放进去）',
                      prefixIcon: Icon(LucideIcons.folderPlus, size: 18),
                    ),
                    onSubmitted: (_) => _create(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy ? null : _create,
                  child: const Text('新建'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_items.length > 8) ...[
              TextField(
                onTapOutside: dismissKeyboardOnTapOutside,
                controller: _search,
                onChanged: (value) => setState(() => _query = value),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '筛选图集',
                  prefixIcon: Icon(LucideIcons.search, size: 18),
                ),
              ),
              const SizedBox(height: 8),
            ],
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: _buildList(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }

  Widget _buildList() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final error = _error;
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              error.isNetworkIssue ? '服务未连接' : '加载失败（${error.code}）',
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(LucideIcons.refreshCw, size: 16),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final items = _filtered;
    if (items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 22),
        child: Center(
          child: Text(
            '没有匹配的图集，上面输入名称可以新建一个',
            style: TextStyle(color: AppColors.textTertiary, fontSize: 13),
          ),
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      itemCount: items.length,
      itemBuilder: (context, index) => _tile(items[index]),
    );
  }

  Widget _tile(CollectionBrief item) {
    final canAdd = _canAdd(item);
    final subtitle = canAdd
        ? '${item.imageCount} 张 · ${item.typeLabel}'
        : '${item.imageCount} 张 · ${item.typeLabel}，不能手动加入';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      enabled: canAdd && !_busy,
      onTap: canAdd ? () => _add(item) : null,
      leading: Icon(
        switch (item.type) {
          'smart' => LucideIcons.sparkles,
          'feedback' =>
            item.feedbackKind == 'dislike'
                ? LucideIcons.thumbsDown
                : LucideIcons.thumbsUp,
          _ => LucideIcons.folder,
        },
        size: 20,
        color: canAdd ? AppColors.accent : AppColors.textTertiary,
      ),
      title: Text(
        item.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14),
      ),
      subtitle: Text(
        subtitle,
        style: const TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
      ),
      trailing: canAdd
          ? const Icon(
              LucideIcons.plus,
              size: 18,
              color: AppColors.textTertiary,
            )
          : null,
    );
  }
}
