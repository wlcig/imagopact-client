# imagopact

私人图库浏览 App（Flutter · Android 平板），通过内网访问 imagopact 后端。

> **编写说明**：本程序由 AI 编写，人工负责需求定义、方案决策与验收。

需求与接口见 `docs/`：总览 `需求文档.md`、后端 `后端需求文档.md`、前端 `前端需求文档.md`。
`reference/web/index.html` 是后端自带的演示页，本 App 的交互与视觉以其为参考。

## 已实现（阶段二 · 第一切片）

**推荐浏览**：全屏沉浸式出图，走唯一出图接口 `GET /api/images/suggestion`
（只回 ids）→ `POST /api/images/batch` 取精简元数据 → 按 id 拼缩略图 URL。

- **方向匹配**：横屏只出 `landscape` + `wide`，竖屏只出 `portrait`
  （`panorama` 后端口径含超长竖图，不自动纳入）；设备旋转即重新取图。
  可在设置里改为「固定横图 / 固定竖图」。
- **手势**：左右滑动切换、上滑收藏（`POST /api/feedback`）、下滑不喜欢、
  点按隐藏 / 显示界面；滑动进度用图标反馈，误触阈值 72px 或 700px/s。
- **体验**：低清 200 缩略图模糊铺底 + 1600 缩略图淡入；翻页前预取后两张；
  触底自动续刷（带上游标，后端一轮刷完自动换新一轮）。
- **鉴权**：静态 Token 走 `Authorization: Bearer`；Token 存
  `flutter_secure_storage`，其余配置存 hive_ce `settings` box。

## 运行

```bash
flutter pub get

# 设备（默认服务地址 http://192.168.2.11:8082，可在设置页改）
flutter run -d <device-id> --dart-define=IMAGOPACT_TOKEN=<静态 Token>

# 也可用 dart-define 覆盖默认服务地址
flutter run -d <device-id> \
  --dart-define=IMAGOPACT_BASE_URL=http://<nas-ip>:8082 \
  --dart-define=IMAGOPACT_TOKEN=<静态 Token>
```

未传 Token 时 App 会停在设置页，手动填地址与 Token 即可（明文 HTTP 内网访问，
`AndroidManifest` 已开 `usesCleartextTraffic`）。

## 测试

```bash
flutter analyze
flutter test
```

`test/support/fake_backend.dart` 按后端契约（统一响应格式、列表只回 ids）做 Mock，
覆盖方向匹配规则、分页去重、反馈回滚与旋转时的重新取图。
