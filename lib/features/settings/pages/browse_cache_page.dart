import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../widgets/capsule_toast.dart';
import '../../../core/image_cache.dart';
import '../../../core/media_disk_cache.dart';
import '../../../core/media_failure_cache.dart';
import '../../../core/providers.dart';
import '../../../core/theme.dart';
import '../settings_common.dart';

/// 浏览缓存：解码内存 + 图片字节磁盘两层。
///
/// 分工必须讲清楚，否则用户会以为「清空浏览缓存」等于删图：
/// - **内存**（Flutter `ImageCache`）：解码后的位图，决定同一进程内翻回去
///   要不要重新解码，退出即释放；
/// - **磁盘**（[MediaDiskCache]）：服务端返回的原始字节，决定重启 / 隔天
///   回来要不要重新下载，持久占用；
/// - 「离线缓存」是第三份（图集下载包），另一个模块。
class BrowseCachePage extends ConsumerStatefulWidget {
  const BrowseCachePage({super.key});

  @override
  ConsumerState<BrowseCachePage> createState() => _BrowseCachePageState();
}

class _BrowseCachePageState extends ConsumerState<BrowseCachePage> {
  /// 缓存会被浏览页持续改写，进页面后按秒刷新一次数字即可（不做无谓高频刷新）。
  Timer? _ticker;
  late ImageCacheStats _stats = readImageCacheStats();
  MediaDiskStats? _diskStats;

  @override
  void initState() {
    super.initState();
    _diskStats = MediaDiskCache.instance?.stats();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _stats = readImageCacheStats();
        _diskStats = MediaDiskCache.instance?.stats();
      });
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final limitMb = settings.imageCacheLimitMb;
    final diskLimitMb = settings.mediaDiskCacheLimitMb;

    return SettingsSubPage(
      title: '浏览缓存',
      description: '分两层：解码后的图留在内存里（退出即释放），'
          '原始字节留在磁盘上（重启仍命中，不再下载）。'
          '两者都按最久未用淘汰，不会删除任何图片文件。',
      children: [
        SettingsSection(
          title: '磁盘缓存（重启后仍有效）',
          description: '浏览 / 详情 / 缩放看过的图，服务端返回的字节存在应用私有目录；'
              '下次打开直接从本地读，不再走网络。上限 1–5 GB（默认 2 GB），'
              '超出按最久未用淘汰。',
          children: [
            _diskCard(diskLimitMb),
            const SizedBox(height: 14),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: _diskStats == null ? null : _clearDisk,
                  icon: const Icon(LucideIcons.trash2, size: 18),
                  label: const Text('清空磁盘缓存'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const SettingsInfoRow(
              icon: LucideIcons.hardDrive,
              text: '只删缓存副本，NAS 上的原图不受影响；清空后首次浏览会重新下载一次。',
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final mb in MediaDiskCache.kLimitOptionsMb)
                  ChoiceChip(
                    label: Text(_formatDiskLimit(mb)),
                    selected: diskLimitMb == mb,
                    onSelected: (_) => _setDiskLimit(mb),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: settings.mediaDiskCacheOriginals,
              onChanged: (value) => _setDiskOriginals(value),
              title: const Text('缓存原图', style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                '关掉后只缓存缩略图；详情页看大图会重新下载。原图单张 5–20MB，'
                '存储紧张时可关。',
                style: TextStyle(fontSize: 12, height: 1.45),
              ),
            ),
          ],
        ),
        SettingsSection(
          title: '内存缓存（退出即释放）',
          description: '「可淘汰」是缓存实际占用的内存；「正在显示」仍被界面引用，'
              '不计入上限但同样占内存。',
          children: [
            _usageCard(_stats, limitMb),
            const SizedBox(height: 14),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: _clear,
                  icon: const Icon(LucideIcons.trash2, size: 18),
                  label: const Text('清空内存缓存'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const SettingsInfoRow(
              icon: LucideIcons.info,
              text: '清空只丢已解码的位图，不影响磁盘缓存与任何图片文件；'
                  '正在浏览的图会重新解码一次。',
            ),
          ],
        ),
        SettingsSection(
          title: '内存上限',
          description: '越大翻页越顺、内存占用越高。浏览页单张 1600 档解码约 7MB，'
              '64MB 大约能留住 9 张。',
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final mb in kImageCacheLimitOptionsMb)
                  ChoiceChip(
                    label: Text('$mb MB'),
                    selected: limitMb == mb,
                    onSelected: (_) => _setLimit(mb),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SettingsInfoRow(
              icon: LucideIcons.memoryStick,
              text: '当前上限 $limitMb MB（项数上限 $kImageCacheMaxEntries 项）。'
                  '改动立即生效：正在显示的图不受影响，只影响后续缓存与淘汰。',
            ),
          ],
        ),
      ],
    );
  }

  String _formatDiskLimit(int mb) =>
      mb >= 1024 ? '${(mb / 1024).toStringAsFixed(mb % 1024 == 0 ? 0 : 1)} GB' : '$mb MB';

  Widget _diskCard(int limitMb) {
    final disk = _diskStats;
    if (disk == null) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.outline),
        ),
        child: const Text(
          '磁盘缓存不可用（应用私有目录无法访问）。图片仍可正常浏览，'
          '只是每次都从 NAS 取。',
          style: TextStyle(fontSize: 12.5, height: 1.5, color: AppColors.danger),
        ),
      );
    }
    final ratio = disk.usageRatio;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatCacheBytes(disk.bytes),
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '/ ${_formatDiskLimit(limitMb)}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 6,
              backgroundColor: AppColors.outline,
              valueColor: AlwaysStoppedAnimation<Color>(
                ratio >= 0.9 ? AppColors.danger : AppColors.accent,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              _statChip(LucideIcons.fileImage, '条目', '${disk.entries} 个'),
              _statChip(
                LucideIcons.scanSearch,
                '索引',
                disk.ready ? '已就绪' : '生成中',
              ),
              // 让「为什么这张大图没缓存」可自查：单条上限是总上限的四分之一。
              _statChip(
                LucideIcons.ruler,
                '单条上限',
                formatCacheBytes(
                  MediaDiskCache.entryCapBytes(limitMb * 1024 * 1024),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SelectableText(
            '位置 ${disk.path}',
            style: const TextStyle(
              fontSize: 11,
              height: 1.4,
              fontFamily: 'monospace',
              color: AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _usageCard(ImageCacheStats stats, int limitMb) {
    final ratio = stats.usageRatio.clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatCacheBytes(stats.bytes),
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '/ $limitMb MB',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 6,
              backgroundColor: AppColors.outline,
              valueColor: AlwaysStoppedAnimation<Color>(
                ratio >= 0.9 ? AppColors.danger : AppColors.accent,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              _statChip(LucideIcons.images, '可淘汰', '${stats.entries} 张'),
              _statChip(
                LucideIcons.monitorSmartphone,
                '正在显示',
                '${stats.liveImages} 张',
              ),
              _statChip(LucideIcons.loader, '解码中', '${stats.pendingImages} 张'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statChip(IconData icon, String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: AppColors.textTertiary),
          const SizedBox(width: 6),
          Text(
            '$label $value',
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _setLimit(int mb) async {
    applyImageCacheLimit(mb);
    await ref
        .read(appSettingsProvider.notifier)
        .save(ref.read(appSettingsProvider).copyWith(imageCacheLimitMb: mb));
    if (!mounted) return;
    setState(() => _stats = readImageCacheStats());
    _snack('内存上限已设为 $mb MB');
  }

  Future<void> _setDiskLimit(int mb) async {
    // 先落设置，再改实例（改小会触发淘汰，删文件不该让按钮卡住）。
    await ref
        .read(appSettingsProvider.notifier)
        .save(ref.read(appSettingsProvider).copyWith(mediaDiskCacheLimitMb: mb));
    final cache = MediaDiskCache.instance;
    if (cache != null) unawaited(cache.configure(limitBytes: mb * 1024 * 1024));
    if (!mounted) return;
    setState(() => _diskStats = cache?.stats());
    _snack('磁盘上限已设为 ${_formatDiskLimit(mb)}，超出部分按最久未用淘汰');
  }

  Future<void> _setDiskOriginals(bool value) async {
    await ref.read(appSettingsProvider.notifier).save(
      ref.read(appSettingsProvider).copyWith(mediaDiskCacheOriginals: value),
    );
    final cache = MediaDiskCache.instance;
    if (cache != null) unawaited(cache.configure(cacheOriginals: value));
    if (!mounted) return;
    _snack(value ? '原图也会缓存' : '只缓存缩略图，原图不再落盘');
  }

  Future<void> _clear() async {
    final before = clearImageCache();
    if (!mounted) return;
    setState(() => _stats = readImageCacheStats());
    _snack(
      before.bytes == 0
          ? '内存缓存本来就是空的'
          : '已清空内存缓存，释放 ${formatCacheBytes(before.bytes)}',
      severity: before.bytes == 0 ? CapsuleSeverity.info : null,
    );
  }

  Future<void> _clearDisk() async {
    final cache = MediaDiskCache.instance;
    if (cache == null) return;
    final before = cache.stats();
    // clear() 先把账目归零再删文件，所以下面读到的占用已经是 0；
    // 删除过程放后台，不让按按钮的人等几百毫秒的 IO。
    final done = cache.clear();
    // 失败冷却一并清掉：用户主动清了缓存，就该让所有图重新尝试一次
    // （否则还在冷却期里的 404 图会继续显示破图，且不会被重试）。
    MediaFailureCache.clearAll();
    if (mounted) setState(() => _diskStats = cache.stats());
    _snack(
      before.bytes == 0
          ? '磁盘缓存本来就是空的'
          : '已清空磁盘缓存，释放 ${formatCacheBytes(before.bytes)}',
      severity: before.bytes == 0 ? CapsuleSeverity.info : null,
    );
    await done;
  }

  void _snack(String text, {CapsuleSeverity? severity}) {
    showCapsuleToast(context, text, severity: severity);
  }
}
