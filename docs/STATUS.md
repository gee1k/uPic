# uPic 工程与发行状态

更新日期：2026-12-03。本页汇总当前代码库实现进度与自动化验证门禁。

## 平台与核心能力

| 模块 | 状态 | 说明 |
| --- | --- | --- |
| 原生主应用（macOS / iOS / iPadOS 26+） | 已完成 | 共享 `UPicKit` 业务核心与原生界面；macOS 采用统一 Liquid Glass 标题栏导航，iOS / iPadOS 采用原生底部/顶部悬浮标签栏与自适应布局 |
| 品牌图标与视觉体系 | 已完成 | 全平台统一沿用经典蓝云图标母版（`Brand/Sources/uPic-Cloud-Original.png` + `Brand/Sources/uPic.sketch`），覆盖 `AppIcon.icon`、macOS 顶部菜单栏矢量图标、Finder 右键彩色蓝云及应用内标识 |
| 上传流水线、图片处理与历史画廊 | 已完成 | 原生网络直传、暂存恢复、按目标配置目录与命名模板（支持 `{shortid}` / `{timestamp}` / `{md5}`）、WebP / AVIF / JPEG / PNG 转换压缩与省流统计、公开网络 URL 转存、URL 路径编码 / 按目标 CDN 后缀 / 自定义输出模板预设、可选远端文件删除；历史宫格/表格双视图、多选批量复制/分享、按文件类型筛选、跨目标重新上传、macOS 方向键与回车预览及公开链接高清原图预览 |
| 系统入口与生态集成 | 已完成 | macOS 菜单栏云朵图标拖拽上传与实时进度、最近上传本机缩略图与 `⌥ Option` 备用格式复制、内置自由框选/窗口截图及第三方截图工具接入（CleanShot X / Shottr / Longshot / ScreenFloat 2 / 自定义 URL 与快捷指令）、Finder 右键扩展（一次性 App Group 回执 + 文件夹只读授权）、系统分享（含上传前快捷重命名与一键压缩开关）、全局快捷键、沙盒安全 `upic://` 自动化路由及 `Scripts/upic-upload.sh`（覆盖 Typora / Obsidian / Raycast / Alfred，见 [`docs/integrations/README-cn.md`](integrations/README-cn.md) / [`README.md`](integrations/README.md)）；iOS / iPadOS 支持照片/文件/剪贴板/拖拽/URL 转存、系统分享、主屏幕小组件（一键复制）、控制中心快捷触发、灵动岛与锁屏实时活动（Live Activity）及扩展版 Apple 快捷指令 |
| SwiftData + CloudKit 自动同步 | 已完成 | 上传目标配置（含凭据字段云端加密选项）、偏好与历史记录跨设备自动同步；原文件、上传队列与恢复凭据留在本机 |
| 插件运行时与 10 个官方插件 | 已完成 | 沙盒 QuickJS 插件宿主与无运行时依赖 `PluginSDK`（支持 `upload.naming`、`object.delete`、`metadata.localization`、`json-base64` 与 WebDAV `MKCOL` 预检），内置 S3 兼容（R2 / S3 / MinIO）、阿里云 OSS、腾讯云 COS、七牛云 Kodo、S.EE、Imgur、GitHub、兰空图床 Lsky Pro、WebDAV、自定义 HTTP 十个官方插件（其中 7 个支持远端删除），支持本地目录或 `.upicplugin` 安装与版本管理 |
| 中英文完整本地化 | 已完成 | 宿主界面、全部系统入口/小组件扩展与 10 个官方插件均提供完整简体中文与英文资源，由 `Scripts/check-localization.py` 自动化校验 |
| StoreKit 商业化实现 | 已完成 | 7 天主动领取免费体验（零价格非消耗型，不自动续费）+ 本平台一次性永久 Pro 解锁；macOS 1.x 买断老用户通过 `AppTransaction`（含 `refresh()` 兜底）无缝继承永久 Pro；到期保留历史查看、复制与导出 |
| 官网与品牌视觉 | 已完成 | 5 张跨平台宣传视觉图归档于 `Brand/Promo/`；独立双语官网、支持页与隐私政策发布于 [upic.svend.cc](https://upic.svend.cc/) |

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

## App Store 发行检查项

发行与商业化契约详见 [`docs/release/app-store-connect.md`](release/app-store-connect.md)：

- [x] 完成双语商店元数据、截图、内购配置与年龄分级准备。
- [x] 上线双语官网、支持页与隐私政策（`https://upic.svend.cc/`、`/support/`、`/privacy/` 及 `/en/` 对应路由）并接入应用内入口。
- [x] 完成 TestFlight 公开测试构建上传与分发准备。
- [ ] 核对 App Privacy 声明并提交 2.0.0 正式版与关联内购项目审核。
