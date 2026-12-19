# uPic

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <img src="Brand/Promo/hero-showcase-zh-Hans.png" alt="uPic — 面向 Mac、iPhone 与 iPad 的原生文件上传工具" width="100%">
</p>

<p align="center">
  <a href="https://upic.svend.cc/">官方网站</a> ·
  <a href="https://upic.svend.cc/support/">使用与支持</a> ·
  <a href="https://upic.svend.cc/privacy/">隐私政策</a> ·
  <a href="PluginSDK/README.md">插件 SDK</a> ·
  <a href="https://github.com/gee1k/uPic-Plugins">社区插件库</a> ·
  <a href="https://github.com/gee1k/uPic-Integrations">生态集成</a>
</p>

面向 **macOS、iOS 与 iPadOS**（OS 26+）的原生图片与文件上传工具。支持从菜单栏、访达、系统分享、小组件、快捷指令及常用写作工具直接上传到你的云存储。

> 如需查阅早期 1.x macOS 源码，请切换至 [`v1`](https://github.com/gee1k/uPic/tree/v1) 分支（标签 [`v1.4.9`](https://github.com/gee1k/uPic/tree/v1.4.9)）。

## 核心特性

- **直传自有存储**：内置 10 个官方插件（S3 兼容：Cloudflare R2 / Amazon S3 / MinIO、阿里云 OSS、腾讯云 COS、七牛云 Kodo、GitHub、Imgur、兰空图床 Lsky Pro、S.EE、WebDAV、自定义 HTTP），并支持通过 **[gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)** 安装第三方 `.upicplugin` 插件；其中 7 个支持可选删除远端文件。
- **全平台原生体验**：
  - **macOS**：菜单栏拖拽上传与实时进度、最近上传缩略图（按住 `⌥ Option` 复制备用格式）、内置截图及 CleanShot X / Shottr / Longshot / ScreenFloat 2 接入、访达右键上传、系统分享、全局快捷键，以及 **Typora** 与 **[官方生态集成（Obsidian 插件 / Raycast 扩展 / Alfred 工作流）](https://github.com/gee1k/uPic-Integrations)**（[生态集成指南](docs/integrations/README-cn.md)）。
  - **iOS / iPadOS**：相册、文件、剪贴板、拖拽、网络链接转存、系统分享、小组件、控制中心、实时活动与 Apple 快捷指令。
- **历史画廊与批量操作**：宫格/表格切换，按名称、目标与类型筛选，支持批量复制/分享、跨目标转存、可选同步删除远端文件及大图预览。
- **图片处理与链接模板**：按目标独立设置目录与命名规则（`{shortid}`、`{timestamp}`、`{md5}`）、WebP / AVIF / JPEG / PNG 转换压缩、去除位置与拍摄信息、URL 编码、CDN 后缀与自定义链接格式。
- **iCloud 同步**：在 Mac、iPhone 与 iPad 之间自动同步上传目标、设置与历史记录；待传文件留在本地。
- **中英文双语**：应用、系统扩展与内置插件均完整支持简体中文与英文。

## 仓库结构

| 目录 / 文件 | 内容 |
| --- | --- |
| `Apps/`、`Extensions/` | macOS / iOS 主应用、菜单栏、Finder Sync、系统分享、iOS 小组件 / 控制中心 / 实时活动与快捷指令 |
| `Packages/UPicKit/` | 共享 Swift Package：`UPicDomain`、`UPicPlugins`（QuickJS）、`UPicData`、`UPicEngine`、`UPicUI`、`UPicLocalization` |
| `PluginSDK/` | `@upic/plugin-sdk`：ESM 通用工具、严格 TypeScript/JSDoc 类型、构建打包与更新元数据 CLI |
| `OfficialPlugins/` | 十个内置官方插件源码与中英文语言资源 |
| `Brand/` | 品牌源文件（`Sources/`）、图标母版、菜单栏矢量路径及宣传视觉图（`Promo/`），见 [Brand/README.md](Brand/README.md) |
| `Config/`、`project.yml` | XcodeGen 工程声明、Info.plist、隐私清单与沙盒权限 |
| `Scripts/`、`Tests/` | 工程/图标/本地化校验脚本、`upic-upload.sh` 命令行辅助脚本、本机测试服务与自动化测试集 |
| `docs/` | 开发、集成、发行指南、架构决策（ADR）与工程状态 |

## 本地开发与验证

需要 **macOS 26+**、**Xcode 26+ / Swift 6.2+**、**XcodeGen**、**Node.js 22+**（CI 使用 Node 24）与 **Python 3**。

```sh
brew install xcodegen
npm --prefix PluginSDK ci
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
python3 PluginSDK/tests/reference-vectors.py
swift Scripts/generate-icons.swift
./Scripts/generate-project.sh
python3 Scripts/check-localization.py
swift test --package-path Packages/UPicKit
open uPic.xcodeproj
```

在 Xcode 中选择 `uPic-macOS` 或 `uPic-iOS` scheme 即可构建运行。

## 文档索引

- **指南与发行**：[生态集成指南](docs/integrations/README-cn.md) · [开发指南](docs/development.md) · [macOS 访达扩展](docs/development/finder-extension.md) · [工程与发行状态](docs/STATUS.md) · [App Store Connect 配置](docs/release/app-store-connect.md) · [应用与插件发布手册](docs/release/app-and-plugins.md)
- **插件开发**：[Plugin SDK](PluginSDK/README.md) · [官方插件](OfficialPlugins/README.md) · [协议参考](PluginSDK/docs/PROTOCOLS.md) · [文件保存能力](PluginSDK/docs/FILE-SAVING.md) · [远端删除能力](PluginSDK/docs/OBJECT-DELETE.md) · [多语言文案](PluginSDK/docs/LOCALIZATION.md)
- **架构与品牌**：[领域词汇表](GLOSSARY.md) · [架构决策 ADR](docs/adr/) · [品牌视觉](Brand/README.md) · [第三方服务图标声明](Packages/UPicKit/BrandAssets/NOTICE.md)

## 商业化与开源协议

- **App Store**：免费下载，提供 **7 天免费试用**（不自动续费），按平台一次性买断永久 Pro；已有配置与历史随时可查看与导出。
- **开源协议**：源码采用 [Apache License 2.0](LICENSE)。内嵌 QuickJS 采用 [MIT 许可证](Packages/UPicKit/Vendor/CQuickJS/LICENSE)（[UPSTREAM.md](Packages/UPicKit/Vendor/CQuickJS/UPSTREAM.md)）。品牌图标与第三方服务标识不适用源码许可证。
