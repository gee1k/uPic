# uPic 2.0 工程与发行状态

更新日期：2026-12-02。本页汇总当前代码库实现进度、自动化验证门禁与正式 App Store 发布前待落实项，替代早期开发阶段的逐轮临时记录。

## 平台与核心能力

| 模块 | 状态 | 说明 |
| --- | --- | --- |
| 原生主应用（macOS / iOS / iPadOS 26+） | 已完成 | 共享 `UPicKit` 业务核心与原生界面；macOS 采用统一 Liquid Glass 标题栏导航，iOS / iPadOS 采用原生底部/顶部悬浮标签栏与自适应布局 |
| 品牌图标与视觉体系 | 已完成 | 全平台统一沿用经典蓝云图标母版（`Brand/Sources/uPic-Cloud-Original.png` + `Brand/Sources/uPic.sketch`），覆盖 `AppIcon.icon`、macOS 顶部菜单栏矢量图标、Finder 右键彩色蓝云及应用内标识 |
| 上传流水线与历史画廊 | 已完成 | 原生网络直传、暂存恢复、按目标配置目录/命名与图片处理、历史宫格/表格视图、macOS 方向键与回车预览导航、公开链接高清原图预览 |
| 系统入口集成 | 已完成 | macOS 菜单栏云朵图标拖拽上传与实时进度、内置自由框选/窗口截图及第三方截图工具接入（CleanShot X / Shottr / Longshot / ScreenFloat 2 / 自定义 URL 与快捷指令）、Finder 右键扩展（一次性 App Group 回执 + 文件夹只读授权）、系统分享扩展、全局快捷键；iOS / iPadOS 照片/文件选择、拖拽导入、剪贴板粘贴、系统分享与快捷指令 |
| SwiftData + CloudKit 自动同步 | 已完成 | 上传目标配置（含凭据字段云端加密选项）、偏好与历史记录跨设备自动同步；原文件、上传队列与恢复凭据留在本机 |
| 插件运行时与 6 个官方插件 | 已完成 | 沙盒 QuickJS 插件宿主与无运行时依赖 `PluginSDK`，内置 S3 兼容（R2 / S3 / MinIO）、阿里云 OSS、腾讯云 COS、七牛云 Kodo、S.EE、Imgur，支持本地目录或 `.upicplugin` 安装与版本管理 |
| 中英文完整本地化 | 已完成 | 宿主界面、系统入口与 6 个官方插件均提供完整简体中文与英文资源，由 `Scripts/check-localization.py` 自动化校验 |
| StoreKit 商业化实现 | 已完成 | 7 天主动领取免费体验（零价格非消耗型，不自动续费）+ 本平台一次性永久 Pro 解锁；macOS 1.x 买断老用户通过 `AppTransaction`（含 `refresh()` 兜底）无缝继承永久 Pro；到期保留历史查看、复制与导出 |
| 商店素材与品牌宣传视觉 | 已完成 | `Store/2.0.0/` 包含 2026-12-02 最新采集渲染的 48 张 App Store 纯 RGB 截图、4 张内购审核图、5 张跨平台宣传图（同步归档于 `Brand/Promo/`）、本地预览画廊与完整校验脚本；独立官网、支持页与隐私政策迁至独立仓库 `uPic-Website` 维护 |

## 自动化验证门禁

仓库 CI（`.github/workflows/ci.yml`）与本地发布前检查覆盖以下确定性门禁：

- `npm --prefix PluginSDK run check && npm --prefix PluginSDK run package`
- `python3 PluginSDK/tests/reference-vectors.py`
- `python3 -B -m unittest discover -s Scripts/Validation/tests -p 'test_*.py'`
- `python3 -B Scripts/check-localization.py`
- `swift Scripts/generate-icons.swift`
- `./Scripts/generate-project.sh`
- `swift test --package-path Packages/UPicKit`
- `xcodebuild` 构建 `uPic-macOS`、`uPic-iOS` 及运行 `uPic-macOS-ShareTests`、`uPic-macOS-FinderTests`
- `node Store/2.0.0/sources/verify_gallery.cjs` 与 `python3 Store/2.0.0/sources/validate_package.py`

## 正式提交 App Store 前待办

详细核对清单见 [`Store/2.0.0/review/release-checklist.md`](../Store/2.0.0/review/release-checklist.md) 与 [`docs/release/app-store-connect.md`](release/app-store-connect.md)：

- [x] 将 2026-12-02 最新渲染的 48 张商店截图、4 张内购审核截图、双语文案与 2026 年龄分级同步至 App Store Connect（未提交审核，macOS 维持原买断定价）。
- [x] 在独立仓库 `uPic-Website` 完成并上线双语官网、支持页与隐私政策（`https://upic.svend.cc/`、`/support/`、`/privacy/` 及对应 `/en/` 路由），并同步至应用内入口与 App Store Connect。
- [ ] 核实购买通知服务的数据保留策略并最终确认 App Privacy 声明。
- [x] 已创建独立隔离的审核专用 Cloudflare R2 存储桶（单桶最小权限 + 7 天自动过期清理），实测上传与公开访问通过，并将凭据写入 App Store Connect 私有审核备注（未入库 Git）。
- [ ] 使用正式发行签名归档并上传新的 App Store 候选构建，关联四个内购商品后提交审核。
