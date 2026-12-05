# imagopact

私人图库浏览 App（Flutter · Android 平板），通过内网访问 imagopact 后端服务。

> **编写说明**：本程序由 AI 编写，人工负责需求定义、方案决策与验收。

---

## 目录

- [项目定位](#项目定位)
- [功能清单](#功能清单)
- [技术栈](#技术栈)
- [目录结构](#目录结构)
- [快速开始](#快速开始)
- [连接与认证](#连接与认证)
- [缓存与离线](#缓存与离线)
- [测试](#测试)
- [安全说明](#安全说明)
- [相关文档](#相关文档)

---

## 项目定位

本仓库是 imagopact 系统的 **Flutter 客户端**。后端（Go 服务 + PostgreSQL/pgvector + SigLIP 2 模型）部署在家庭内网的 NAS 上，本 App 运行在 Android 平板上，通过内网访问后端提供的 REST API。

核心场景：一台常驻运行的电子相框 / 平板，全屏沉浸式随机出图，支持收藏反馈驱动推荐、按图集播放、多方式搜索，并在 NAS 短暂不可用时仍能浏览已缓存图片。

- **目标平台**：Android 平板（Flutter 3.50 / Dart 3.14+）
- **后端要求**：imagopact 后端 v1.72.12+（见 `docs/openapi.json`）
- **网络**：局域网内 HTTP（明文，仅内网）或 HTTPS（自签证书 + SPKI 固定）

---

## 功能清单

导航结构定义于 `lib/features/home/app_shell.dart`，共 8 个功能区：

### 图库

| 功能 | 页面 | 说明 |
|---|---|---|
| 浏览 | `features/browse` | 全屏沉浸式出图，走推荐算法 `GET /api/images/suggestion`；方向匹配（横屏 landscape+wide / 竖屏 portrait）；左右滑动切换、上滑收藏、下滑不喜欢、点按显隐界面；翻页预取与触底续刷。 |
| 全部图片 | `features/library` | 整库按入库时间顺序分页，支持方向 / 动图 / 路径片段筛选，网格 → 详情。 |
| 搜索 | `features/search` | 四个 Tab：路径模糊（pg_trgm）、语义向量、混合（RRF 重排）、图搜图；支持按目录浏览图片（`folder_images_page.dart`）。 |
| 图片详情 | `features/detail` | 原图 / 缩略图签名 URL 取图、标签面板、收藏与不喜欢反馈。 |

### 组织

| 功能 | 页面 | 说明 |
|---|---|---|
| 图集 | `features/collections` | 手动 / 智能图集；顺序 / 随机播放、间隔可配、切换动画；置顶 / 归档 / 分组 / 封面；智能图集移除后可撤销；缓存开关。 |
| 标签 | `features/tags` | 查看自动 / 手动标签、取消自动标签、添加标签、重命名 / 合并 / 全局删除、零样本候选确认。 |
| 重复图片 | `features/duplicates` | pHash 汉明分组 + content_hash 精确组，保留建议与可回收字节统计，人工排除 / 撤销。 |
| 目录合并 | `features/merge` | 目录双射配对、N 路合并预览（plan_hash 冻结）、异步合并任务。 |

### 系统

| 功能 | 页面 | 说明 |
|---|---|---|
| 索引与进度 | `features/indexing` | 分阶段进度（扫描 → 色彩 → 向量 → 打标 → 图集重算），手动触发扫描（全量 / 单目录），任务列表与取消。 |
| 休眠调度 | `features/schedule` | 端侧规则（休眠 / 亮屏 / 保持亮屏 / 亮度）、优先级、节假日判定；通过 root 命令执行，后端不参与。 |
| 设置 | `features/settings` | 连接、密码、设备、缓存、播放、过滤、标签、服务端运行参数等 15+ 设置页。 |

### 后台能力（`lib/core/`）

- **自动发现**：mDNS / DNS-SD 浏览 `_imagopact._tcp.local.`，UDP 48899 兜底，五态状态机；SPKI 指纹校验（自签证书 pinning）。
- **连接与鉴权**：密码登录换取 `ipt_` 设备令牌（30 天 TTL），`Authorization: Bearer` 请求头；**令牌不进 URL**，媒体走 5 分钟签名 URL。
- **Token 自动续期**：剩余有效期不足 7 天时提前调用 `POST /api/auth/renew` 滑动续期（不换令牌、不踢其他设备），适配常驻设备长期在线。
- **自动重连**：断网 / 服务重启后自动探测并恢复连接。
- **失败冷却**：按状态码分档的失败缓存，避免签名过期导致的图片请求风暴。
- **磁盘缓存**：图片字节落应用私有目录，按 `<baseUrl>|<cacheKey>` 分键，换实例不串图。
- **端侧能力**：可注入时钟（`clock` 包）、唤醒锁、键盘导航、壁纸设置、横竖屏适配。

---

## 技术栈

| 类别 | 技术 |
|---|---|
| 框架 | Flutter 3.50 / Dart 3.14+ |
| 状态管理 | flutter_riverpod 3.4 |
| UI | material_ui 1.11（Flutter 3.50 配套设计层）、lucide_icons_flutter |
| 网络 | http 1.6 |
| 本地存储 | hive_ce（配置）/ flutter_secure_storage（Token）/ path_provider（图片缓存） |
| 服务发现 | multicast_dns（mDNS / DNS-SD） |
| 安全 | crypto（SPKI SHA-256 指纹计算） |
| 动效 | lottie（dotLottie 占位动画） |
| 测试 | flutter_test、flutter_lints |

---

## 目录结构

```text
lib/
├── main.dart                    # 入口
├── app.dart                     # MaterialApp / Riverpod 容器
├── core/                        # 无 UI 的后台能力
│   ├── api_client.dart          # HTTP 客户端：鉴权头、登录、续期、错误处理
│   ├── app_settings.dart        # 配置模型与持久化（Hive + SecureStorage）
│   ├── discovery.dart           # mDNS 自动发现与探测
│   ├── tls_pin.dart             # SPKI 指纹固定
│   ├── token_renewal.dart       # 令牌滑动续期
│   ├── auto_reconnect.dart      # 断线自动重连
│   ├── media_url.dart           # 签名 URL 构造
│   ├── media_disk_cache.dart    # 图片磁盘缓存
│   ├── media_failure_cache.dart # 失败冷却
│   ├── providers.dart           # Riverpod Provider 定义
│   └── ...                      # 图标、缓存、调度、反馈、墙纸等工具
├── models/                      # 数据模型（auth / image / collection / tag / task ...）
├── features/                    # 按功能划分的页面与控制器
│   ├── home/                    # 导航外壳
│   ├── browse/                  # 沉浸式浏览
│   ├── library/                 # 全部图片
│   ├── search/                  # 四类搜索
│   ├── detail/                  # 图片详情
│   ├── collections/             # 图集
│   ├── tags/                    # 标签
│   ├── duplicates/              # 重复图片
│   ├── merge/                   # 目录合并
│   ├── indexing/                # 索引进度
│   ├── schedule/                # 休眠调度
│   └── settings/                # 设置页组
└── widgets/                     # 通用组件（缩略图、分页条、Toast、加载动画 ...）
```

---

## 快速开始

### 环境要求

- Flutter SDK 3.50+（Dart 3.14+）
- Android SDK / 一台 Android 平板（或模拟器）
- 可访问的 imagopact 后端服务（v1.72.12+）

### 安装与运行

```bash
flutter pub get

# 设备（默认服务地址可在设置页修改）
flutter run -d <device-id>

# 构建期注入默认值（可选）
flutter run -d <device-id> \
  --dart-define=IMAGOPACT_BASE_URL=https://<nas-ip>:8443 \
  --dart-define=IMAGOPACT_TOKEN=<设备令牌>
```

未传 Token 时 App 会停在配对页：输入服务地址与管理员密码登录，核对证书指纹后即可使用。首次登录后后端签发设备令牌，后续自动续期。

### 打包

```bash
flutter build apk --release
# 或
flutter build apk --release --obfuscate --split-debug-info=build/symbols
```

---

## 连接与认证

1. **首次配对**：App 通过 mDNS 自动发现局域网内的后端实例；也可手动输入地址。自签证书场景需核对 SPKI 指纹后确认。
2. **登录**：用管理员密码调用 `POST /api/auth/login`，换取 `ipt_` 前缀的设备令牌（30 天有效）。令牌存入 `flutter_secure_storage`，不进数据库明文、不进日志、不进 URL。
3. **请求鉴权**：普通 API 走 `Authorization: Bearer <token>`；媒体请求走后端下发的 5 分钟签名 URL。
4. **令牌续期**：剩余有效期 ≤ 7 天时自动调用 `POST /api/auth/renew`，同一令牌延长 30 天。
5. **失效处理**：令牌过期 / 设备被撤销时，App 自动返回配对页要求重新登录。
6. **修改密码**：改密会撤销全部设备令牌，所有客户端需重新登录。

---

## 缓存与离线

| 缓存类型 | 位置 | 说明 |
|---|---|---|
| 配置 | hive_ce `settings` box | 服务地址、播放设置、过滤条件等 |
| 设备令牌 | flutter_secure_storage | Keychain / Keystore |
| 图片字节 | 应用私有目录 | 按 `<baseUrl>|<cacheKey>` 分键，容量可在设置页配置 |
| 失败冷却 | 内存 | 按状态码分档，避免重复请求失效图片 |

NAS 短暂不可用时，已缓存图片仍可浏览；网络恢复后自动重连并刷新。

---

## 测试

```bash
flutter analyze          # 静态分析
flutter test             # 全部单元测试与 Widget 测试
flutter test --coverage  # 覆盖率
```

`test/support/fake_backend.dart` 按后端契约（统一响应格式、列表只回 ids）提供 Mock，覆盖方向匹配、分页去重、反馈回滚、旋转重新取图、Token 续期、自动重连等逻辑。

---

## 安全说明

- 设备令牌仅在登录响应中出现一次，客户端存于系统安全存储；不写入日志、崩溃上报或 URL。
- 自签证书通过 SPKI 指纹固定（`core/tls_pin.dart`），配对时需人工核对。
- 媒体 URL 为短时效签名（5 分钟、绑定设备），长期凭据不进 URL。
- 修改密码会撤销全部设备令牌。
- 本仓库不含任何真实凭据。配置通过构建期 `dart-define` 或运行时配对输入提供。

---

## 相关文档

需求与接口文档位于 `docs/`：

| 文档 | 内容 |
|---|---|
| `需求文档.md` | 项目总览、架构、技术选型、分期 |
| `后端需求文档.md` | 后端数据模型、API、搜索实现 |
| `前端需求文档.md` | 客户端页面、本地存储、缓存 |
| `局域网发现与设备配对需求文档.md` | 发现协议、认证、SPKI pinning |
| `目录对聚合与文件夹合并需求文档.md` | 目录配对与合并流程 |
| `部署文档.md` | 服务端镜像构建与 NAS 部署 |
| `openapi.json` | 后端 API 契约静态副本（v1.72.12） |
