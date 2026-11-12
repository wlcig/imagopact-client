import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/theme.dart';
import '../browse/browse_page.dart';
import '../collections/collections_page.dart';
import '../indexing/indexing_page.dart';
import '../library/all_images_page.dart';
import '../schedule/schedule_page.dart';
import '../search/search_page.dart';
import '../settings/settings_page.dart';
import '../tags/tags_page.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 前端需求 2「功能页面」的导航结构。所有页面都已按需求接入；
/// [summary] / [api] 保留给导航提示与占位说明使用。
///
/// 与文档的差异：文档里的「推荐 Feed」（复用 `/api/images/suggestion` 的分页流）
/// 按需求方要求去掉，同一份数据改用「全部图片」（`/api/images` 顺序分页）承载。
enum AppSection {
  browse(
    group: '图库',
    label: '浏览',
    icon: LucideIcons.wallpaper,
    summary: '全屏沉浸式；方向匹配；左右切换、双击收藏、点按显隐界面；走推荐算法出图。',
    api: '/api/images/suggestion · /batch · /thumb · /file',
  ),
  allImages(
    group: '图库',
    label: '全部图片',
    icon: LucideIcons.layoutGrid,
    summary: '整库顺序浏览：按入库时间分页，可按方向 / 动图 / 路径片段筛选，网格 → 详情。',
    api: '/api/images · /batch',
  ),
  search(
    group: '图库',
    label: '搜索',
    icon: LucideIcons.search,
    summary: '四个 Tab：路径 / 语义 / 混合 / 图搜图；结果网格 → 详情。',
    api: '/api/search/*',
  ),
  collections(
    group: '组织',
    label: '图集',
    icon: LucideIcons.album,
    summary: '播放：顺序 / 随机、间隔可配、切换动画；管理：新建（手动 / 智能）、增删成员、置顶 / 归档 / 分组 / 设封面、智能图集移除后可撤销、缓存开关与进度。',
    api: '/api/collections/*',
  ),
  tags(
    group: '组织',
    label: '标签',
    icon: LucideIcons.tag,
    summary: '查看自动 / 手动标签、取消自动标签、添加标签、重命名 / 合并 / 全局删除、零样本候选确认。',
    api: '/api/tags/*',
  ),
  indexing(
    group: '系统',
    label: '索引与进度',
    icon: LucideIcons.refreshCw,
    summary: '分阶段进度（扫描 → 色彩 → 向量 → 打标 → 图集重算）、手动触发扫描（全量或单目录）、扫描根目录与任务列表、取消任务。',
    api: '/api/scan/trigger · /status · /cancel · /jobs · /roots',
  ),
  schedule(
    group: '系统',
    label: '休眠调度',
    icon: LucideIcons.moon,
    summary:
        '端侧休眠调度：开关 + 可增删改的规则（休眠 / 亮屏 / 保持亮屏 / 亮度）、优先级、节假日判定；靠 root 命令执行，后端不参与。',
    api: '无（端侧 root 命令，节假日取 /api/holidays）',
  ),
  settings(
    group: '系统',
    label: '设置',
    icon: LucideIcons.settings,
    summary: '服务地址、Token、缓存容量、端侧 LLM、语音开关、格式白名单、标签候选集、打标参数、运行参数。',
    api: '/api/settings/* · /api/health',
  );

  const AppSection({
    required this.group,
    required this.label,
    required this.icon,
    required this.summary,
    required this.api,
  });

  final String group;
  final String label;
  final IconData icon;
  final String summary;
  final String api;

  /// 所有页面都已接入，保留该标记便于以后新增未完成的导航项时打灰点。
  bool get implemented => true;
}

/// 平板主壳：左侧分组导航 + 右侧内容区，支持「沉浸模式」隐藏导航。
///
/// 只保留「导航到哪一页 / 界面是否沉浸 / 哪些页已经打开过」这类外壳状态，
/// 其余（设置、后端客户端、调度控制器）都从 provider 取。
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  AppSection _section = AppSection.browse;

  /// 打开即沉浸：界面与系统栏都隐藏，只留铺满的出图。
  bool _immersive = true;

  /// 只构建访问过的页面，让浏览页的位置与已加载图片在切换后保留。
  final Set<AppSection> _visited = {AppSection.browse};

  @override
  void initState() {
    super.initState();
    _applySystemUi();
    // 首帧后再设一次：冷启动时过早调用可能被系统忽略，导致沉浸失效。
    WidgetsBinding.instance.addPostFrameCallback((_) => _applySystemUi());
    // 重启后自动验证一次 root 授权。固定在启动后做，用户能预期系统弹授权框；
    // 放在进入调度页或自动 tick 时会出现「滚动看图突然弹提示」的问题。
    // 稍微延后，避免和冷启动抢 CPU / 影响首屏。
    unawaited(_verifyRootOnLaunch());
  }

  Future<void> _verifyRootOnLaunch() async {
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (!mounted) return;
    await ref.read(scheduleControllerProvider).autoVerifyOnLaunch();
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _applySystemUi() {
    // 平板看图常驻全屏：状态栏与底部导航条都不显示，
    // 「显示界面」只显示应用自己的界面（侧边导航 / 浏览操作）。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _setImmersive(bool value) {
    if (value == _immersive) return;
    setState(() => _immersive = value);
    _applySystemUi();
  }

  void _go(AppSection section) {
    setState(() {
      _section = section;
      _visited.add(section);
      _immersive = false;
    });
    // 切页后系统栏也要保持隐藏（进入设置等页面时系统不会自动帮你藏）。
    _applySystemUi();
  }

  @override
  Widget build(BuildContext context) {
    // 只用来给页面配 key：换 client（地址 / Token 变了）整页重建，
    // 免得更新的页面还抱着旧的连接与旧数据；页面自己从 provider 取客户端。
    final client = ref.watch(apiClientProvider);
    // 外壳启动即 watch，调度控制器因此一直活着（不用打开调度页也按规则执行）。
    ref.watch(scheduleControllerProvider);
    final visited = AppSection.values.where(_visited.contains).toList();
    final index = visited.indexOf(_section).clamp(0, visited.length - 1);

    return Scaffold(
      body: Row(
        children: [
          if (!_immersive) ...[
            _SideNav(current: _section, onSelect: _go),
            const VerticalDivider(width: 1),
          ],
          Expanded(
            child: IndexedStack(
              index: index,
              children: [
                for (final section in visited)
                  KeyedSubtree(
                    key: ValueKey(
                      '${section.name}-${identityHashCode(client)}',
                    ),
                    // IndexedStack 只 paint 当前页，但**所有**访问过的页面都还
                    // 在树里：隐藏页里的进度条、轮播、闪烁动画默认继续跑
                    // （每帧都在占 raster）。TickerMode 把非当前页的 ticker
                    // 停掉，切回来时恢复。
                    child: TickerMode(
                      enabled: section == _section,
                      child: _buildPage(section),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPage(AppSection section) {
    switch (section) {
      case AppSection.browse:
        return BrowsePage(
          active: _section == AppSection.browse,
          immersive: _immersive,
          onSetImmersive: _setImmersive,
          onOpenSettings: () => _go(AppSection.settings),
        );
      case AppSection.allImages:
        return AllImagesPage(active: _section == AppSection.allImages);
      case AppSection.search:
        return SearchPage(active: _section == AppSection.search);
      case AppSection.collections:
        return const CollectionsPage();
      case AppSection.tags:
        return const TagsPage();
      case AppSection.indexing:
        return IndexingPage(active: _section == AppSection.indexing);
      case AppSection.schedule:
        return SchedulePage(controller: ref.watch(scheduleControllerProvider));
      case AppSection.settings:
        return const SettingsPage();
    }
  }
}

class _SideNav extends StatelessWidget {
  const _SideNav({required this.current, required this.onSelect});

  final AppSection current;
  final ValueChanged<AppSection> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 208,
      color: AppColors.background,
      child: SafeArea(
        right: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 22, 20, 18),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.layoutGrid,
                    size: 20,
                    color: AppColors.accent,
                  ),
                  SizedBox(width: 10),
                  Text(
                    'imagopact',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.3,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  for (final group in const ['图库', '组织', '系统']) ...[
                    if (group != '图库')
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                        child: Text(
                          group,
                          style: TextStyle(
                            fontSize: 11,
                            letterSpacing: 1.2,
                            color: AppColors.textTertiary,
                          ),
                        ),
                      ),
                    for (final section in AppSection.values)
                      if (section.group == group)
                        _SideNavItem(
                          section: section,
                          selected: section == current,
                          onTap: () => onSelect(section),
                        ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SideNavItem extends StatelessWidget {
  const _SideNavItem({
    required this.section,
    required this.selected,
    required this.onTap,
  });

  final AppSection section;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.accent : AppColors.textSecondary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Material(
        color: selected ? AppColors.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Icon(section.icon, size: 19, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    section.label,
                    style: TextStyle(
                      color: selected ? AppColors.textPrimary : color,
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                if (!section.implemented)
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: AppColors.textTertiary,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
