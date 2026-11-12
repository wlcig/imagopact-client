import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/layout.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../features/discovery/discovery_page.dart';
import '../../features/duplicates/duplicates_page.dart';
import '../../features/merge/folder_groups_page.dart';
import '../../features/merge/merge_jobs_page.dart';
import 'pages/browse_cache_page.dart';
import 'pages/cache_settings_page.dart';
import 'pages/connection_settings_page.dart';
import 'pages/device_settings_page.dart';
import 'pages/devices_page.dart';
import 'pages/exclude_settings_page.dart';
import 'pages/factors_settings_page.dart';
import 'pages/playback_settings_page.dart';
import 'pages/runtime_settings_page.dart';
import 'pages/server_status_page.dart';
import 'pages/tagging_settings_page.dart';
import 'pages/thumb_cache_page.dart';
import 'settings_common.dart';

/// 设置（前端需求 2 · 设置）。
///
/// **只做入口**：每一项都是一个独立子页，进去才请求那一块的设置。
/// 以前把服务端设置（运行参数 / 打标 / 候选标签 / 缩略图缓存）全塞在一个长列表里，
/// 一进页面就并发拉四五个接口，滑动明显卡顿——拆页后首页零请求。
///
/// 本地设置（地址 / 播放 / 缓存 / 设备）改动即时保存，不再需要点「保存」；
/// 浏览页 watch 同一份设置，切换动画改完立刻生效。
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key, this.firstRun = false});

  /// 首次启动：还没配置后端地址，直接落在连接页。
  final bool firstRun;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final configured = ref.watch(
      appSettingsProvider.select((settings) => settings.isConfigured),
    );

    if (firstRun || !configured) {
      // 未配置时落点是「局域网发现 / 配对页」：启动即自动探测，
      // 网格选节点 → 核对指纹 → 输密码。与 app.dart 的会话门控一致。
      return const DiscoveryPage();
    }

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: SafeArea(
        // 限宽折进 padding：滚动视图铺满整宽，两侧空白也能划动。
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inset = centeredInset(constraints.maxWidth, 760);
            return ListView(
              padding: EdgeInsets.fromLTRB(20 + inset, 8, 20 + inset, 40),
              children: [
                const SettingsGroupLabel('连接与服务'),
                _tile(
                  context,
                  icon: LucideIcons.server,
                  title: '后端服务',
                  subtitle: '服务地址、Token、连接测试',
                  page: const ConnectionSettingsPage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.radar,
                  title: '局域网发现',
                  subtitle: '重新搜索 NAS、核对指纹并重新登录',
                  page: const DiscoveryPage(immersive: false),
                ),
                _tile(
                  context,
                  icon: LucideIcons.smartphone,
                  title: '设备管理',
                  subtitle: '已登录设备、下线或退出登录',
                  page: const DevicesPage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.activity,
                  title: '服务状态',
                  subtitle: '版本、图库规模、模型与后台负载',
                  page: const ServerStatusPage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.cpu,
                  title: '运行参数',
                  subtitle: '扫描计划、缩略图上限、检索与模型参数',
                  page: const RuntimeSettingsPage(),
                ),
                const SettingsGroupLabel('浏览与推荐'),
                _tile(
                  context,
                  icon: LucideIcons.playCircle,
                  title: '浏览与播放',
                  subtitle: '默认方向、停留时间、预取张数、切换动画（改完立即生效）',
                  page: const PlaybackSettingsPage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.filter,
                  title: '全局排除',
                  subtitle: '命中的图片不出现在任何出图流里',
                  page: const ExcludeSettingsPage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.slidersHorizontal,
                  title: '推荐因子',
                  subtitle: 'α–η 权重、不喜欢硬排除线、出图窗口',
                  page: const FactorsSettingsPage(),
                ),
                const SettingsGroupLabel('图库维护'),
                _tile(
                  context,
                  icon: LucideIcons.images,
                  title: '重复图片',
                  subtitle: '感知哈希分组、保留建议与「不是重复」排除',
                  page: const DuplicatesPage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.folderSync,
                  title: '目录聚合与合并',
                  subtitle: '查出同一套图集的几份拷贝，预览后合成一份',
                  page: const MergeFolderGroupsPage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.listChecks,
                  title: '合并任务',
                  subtitle: '合并执行进度、取消与失败清单',
                  page: const MergeJobsPage(),
                ),
                const SettingsGroupLabel('标签与索引'),
                _tile(
                  context,
                  icon: LucideIcons.tag,
                  title: '打标与候选集',
                  subtitle: '添加候选标签、提示模板、打标开关与相似度下限',
                  page: const TaggingSettingsPage(),
                ),
                const SettingsGroupLabel('存储与设备'),
                _tile(
                  context,
                  icon: LucideIcons.hardDrive,
                  title: '离线缓存',
                  subtitle: '容量上限、是否缓存原图',
                  page: const CacheSettingsPage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.memoryStick,
                  title: '浏览缓存',
                  subtitle: '磁盘留存（重启仍命中）、内存占用、上限与清理',
                  page: const BrowseCachePage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.database,
                  title: '缩略图缓存',
                  subtitle: '后端磁盘占用与清理',
                  page: const ThumbCachePage(),
                ),
                _tile(
                  context,
                  icon: LucideIcons.tablet,
                  title: '设备信息',
                  subtitle: '出图滑动窗口的设备标识',
                  page: const DeviceSettingsPage(),
                ),
                const SizedBox(height: 18),
                const Text(
                  '服务端设置（运行参数 / 打标 / 候选标签 / 缩略图缓存）在 NAS 上生效，所有设备共用；'
                  '本地设置在改动的当下即保存。',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textTertiary,
                    height: 1.5,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _tile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget page,
  }) {
    return SettingsEntryTile(
      icon: icon,
      title: title,
      subtitle: subtitle,
      onTap: () =>
          Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => page)),
    );
  }
}
