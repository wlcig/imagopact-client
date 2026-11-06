import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/api_client.dart';
import '../../core/layout.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../models/merge.dart';
import '../../widgets/pager_bar.dart';

/// 合并任务列表与进度。
///
/// 执行是异步的：几百张 GB 级文件不可能在一次 HTTP 请求内拷完。
/// 进度靠轮询 `GET /api/images/merge/jobs/{id}` 拿（服务端每 500ms 落一次库）。
///
/// 取消是**请求位**：置位后状态仍是 running，协程在下一个文件边界才收尾，
/// 所以这里要继续轮询到 status 变成 cancelled 才显示「已取消」。
class MergeJobsPage extends ConsumerStatefulWidget {
  const MergeJobsPage({super.key});

  @override
  ConsumerState<MergeJobsPage> createState() => _MergeJobsPageState();
}

class _MergeJobsPageState extends ConsumerState<MergeJobsPage> {
  static const _pageSize = 20;

  MergeJobPage? _page;
  bool _loading = true;
  String? _error;
  int _offset = 0;

  /// 轮询定时器：有 running 任务时才活着。
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final page = await ref
          .read(apiClientProvider)
          .mergeJobs(limit: _pageSize, offset: _offset);
      if (!mounted) return;
      setState(() {
        _page = page;
        _loading = false;
        _error = null;
      });
      _syncPolling(page);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.display;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = toApiException(e).display;
        _loading = false;
      });
    }
  }

  /// 有任务在跑就开轮询，跑完就停。
  void _syncPolling(MergeJobPage page) {
    final running = page.items.any((job) => job.running);
    if (running && _poll == null) {
      _poll = Timer.periodic(
        const Duration(seconds: 3),
        (_) => _load(quiet: true),
      );
    } else if (!running && _poll != null) {
      _poll?.cancel();
      _poll = null;
    }
  }

  Future<void> _cancel(MergeJob job) async {
    try {
      await ref.read(apiClientProvider).cancelMergeJob(job.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已请求取消，正在收尾…')),
      );
      await _load(quiet: true);
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.display)),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(toApiException(e).display)),
      );
    }
  }

  Future<void> _delete(MergeJob job) async {
    try {
      await ref.read(apiClientProvider).deleteMergeJob(job.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已删除任务记录（产物目录保留）')),
      );
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.display)),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(toApiException(e).display)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;

    return Scaffold(
      appBar: AppBar(
        title: const Text('合并任务'),
        actions: [
          IconButton(
            onPressed: _loading ? null : () => _load(),
            icon: const Icon(LucideIcons.refreshCw, size: 20),
            tooltip: '刷新',
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inset = centeredInset(constraints.maxWidth, 860);
            return ListView(
              padding: EdgeInsets.fromLTRB(20 + inset, 12, 20 + inset, 48),
              children: [
                const Text(
                  '合并只复制、不删源图：产物落在服务端的合并目录，'
                  '落选副本请按产物目录里的对照表自行核对后删除。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 48),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_error != null)
                  _ErrorBox(message: _error!, onRetry: _load)
                else if (page == null || page.items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 48),
                    child: Center(
                      child: Text(
                        '还没有合并任务',
                        style: TextStyle(
                          fontSize: 14,
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ),
                  )
                else ...[
                  for (final job in page.items)
                    _JobCard(
                      job: job,
                      onCancel: () => _cancel(job),
                      onDelete: () => _delete(job),
                    ),
                  if (page.total > _pageSize) _pager(page),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _pager(MergeJobPage page) {
    final hasPrev = _offset > 0;
    final hasNext = page.hasMore;
    final pages = page.total > 0 ? (page.total / _pageSize).ceil() : null;
    return Column(
      children: [
        PagerBar(
          page: _offset ~/ _pageSize + 1,
          pageCount: pages,
          total: page.total > 0 ? page.total : null,
          pageSize: _pageSize,
          loading: _loading,
          dense: true,
          onPrev: hasPrev
              ? () {
                  setState(
                    () => _offset = (_offset - _pageSize).clamp(0, 1 << 30),
                  );
                  _load();
                }
              : null,
          onNext: hasNext
              ? () {
                  setState(() => _offset += _pageSize);
                  _load();
                }
              : null,
        ),
        const SizedBox(height: 4),
        Text(
          '共 ${page.total} 条',
          style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
        ),
      ],
    );
  }
}

class _JobCard extends StatelessWidget {
  const _JobCard({
    required this.job,
    required this.onCancel,
    required this.onDelete,
  });

  final MergeJob job;
  final VoidCallback onCancel;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final progress = job.progress.clamp(0.0, 1.0);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '#${job.id} · ${job.outputName.isEmpty ? '（未命名）' : job.outputName}',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              _badge(
                job.statusLabel,
                job.running
                    ? AppColors.accent
                    : job.status == 'success'
                    ? AppColors.ok
                    : job.status == 'cancelled'
                    ? AppColors.textTertiary
                    : AppColors.danger,
              ),
              if (job.partial) ...[
                const SizedBox(width: 6),
                _badge('部分成功', AppColors.danger),
              ],
              const Spacer(),
              if (job.running)
                TextButton.icon(
                  onPressed: onCancel,
                  icon: const Icon(LucideIcons.square, size: 15),
                  label: const Text('取消'),
                )
              else
                TextButton.icon(
                  onPressed: onDelete,
                  style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                  icon: const Icon(LucideIcons.trash2, size: 15),
                  label: const Text('删除记录'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: AppColors.outline,
              valueColor: AlwaysStoppedAnimation(
                job.running ? AppColors.accent : AppColors.ok,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '已复制 ${job.copiedFiles} / ${job.totalFiles} 张 · '
            '${_formatBytes(job.copiedBytes)}'
            '${job.failedFiles > 0 ? ' · 失败 ${job.failedFiles} 张' : ''}',
            style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
          ),
          if (job.outputDir.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              job.outputDir,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10.5, color: AppColors.textTertiary),
            ),
          ],
          if (job.errorMessage.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              job.errorMessage,
              style: const TextStyle(fontSize: 11.5, color: AppColors.danger),
            ),
          ],
          if (job.failures.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final failure in job.failures.take(5))
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '· ${failure.source}：${failure.error}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    height: 1.4,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.danger),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            message,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: AppColors.danger,
            ),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(LucideIcons.refreshCw, size: 15),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

Widget _badge(String text, Color color) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w600,
        color: color,
      ),
    ),
  );
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = value >= 100 || unit == 0 ? 0 : 1;
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}
