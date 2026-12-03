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
  <a href="PluginSDK/README.md">插件 SDK</a>
</p>

面向 **macOS、iOS 与 iPadOS**（系统版本 26+）的原生图片与文件上传客户端。单一 Xcode 工程统一构建全端 App、macOS 菜单栏/访达扩展、系统分享扩展与 iOS 小组件 / 控制中心 / 实时活动扩展；核心上传引擎、QuickJS 沙盒插件运行时、SwiftData / CloudKit 持久化与 SwiftUI 界面位于本地 Swift Package `UPicKit`，两端保留各自的 App Store 身份。

> 如需查阅早期 1.x macOS 源码，请切换至 [`v1`](https://github.com/gee1k/uPic/tree/v1) 分支（标签 [`v1.4.9`](https://github.com/gee1k/uPic/tree/v1.4.9)）。

## 核心特性

- **文件直传自有存储**：内置 10 个官方插件（S3 兼容：Cloudflare R2 / Amazon S3 / MinIO、阿里云 OSS、腾讯云 COS、七牛云 Kodo、S.EE、Imgur、GitHub、兰空图床 Lsky Pro、WebDAV、自定义 HTTP），支持安装第三方 `.upicplugin` 插件；文件直接上传到你自己的存储，无中转服务器，其中 7 个官方插件支持可选的远端文件删除（`object.delete`）。
- **深度融入原生系统工作流与生态集成**：macOS 提供统一 Liquid Glass 标题栏导航、顶部菜单栏云朵图标拖拽上传与实时进度、菜单栏「最近上传」本机缩略图与按住 `⌥ Option` 复制备用格式、内置自由框选/窗口截图及第三方截图工具接入（CleanShot X / Shottr / Longshot / ScreenFloat 2 / 自定义 URL 与快捷指令）、访达右键菜单（一次性安全回执 + 文件夹只读授权）、系统分享（支持上传前快捷重命名与一键压缩开关）、全局快捷键，以及符合沙盒规范的 `upic://` 自动化路由与 `Scripts/upic-upload.sh`，无缝接入 **Typora、Obsidian、Raycast 与 Alfred**（详见[生态集成指南](docs/integrations/README-cn.md)）；iOS / iPadOS 支持照片/文件选择、拖拽导入、剪贴板粘贴、网络 URL 转存、系统分享、主屏幕**小组件**（一键复制）、**控制中心**快捷入口、灵动岛与锁屏**实时活动（Live Activity）**及扩展版 **Apple 快捷指令**（支持自定义输出格式的文件上传、剪贴板上传、最新截图上传与网络链接转存）。
- **历史画廊、批量操作与跨目标转存**：支持宫格/表格双视图与按文件名、上传目标及文件类型（图片 / 视频 / 文件）筛选，支持多选批量复制或分享链接、将历史记录一键重新上传到其他图床，并在插件支持时选择仅删本地记录或同步删除远端文件；macOS 支持方向键切换选中与回车预览，点击缩略图先呈本机缓存再拉取公开链接高清原图并支持缩放。
- **现代图片处理、命名规则与链接格式控制**：按上传目标独立配置保存目录、命名模板（支持 `{shortid}`、`{timestamp}`、`{md5}` 等变量与实时路径预览），可选转换或压缩为 **WebP / AVIF / JPEG / PNG**（含尺寸限制、HEIC 转 JPEG 与位置/描述元数据移除）并直观展示**压缩省流比例**；支持从公开 HTTP/HTTPS 网址直接下载转存到自有存储；提供 **URL 路径编码**、按目标配置 **CDN / 图片处理后缀**与可保存的**自定义输出模板预设**。
- **SwiftData + CloudKit 自动同步**：完整上传目标配置（含凭据云端加密选项）、偏好设置与上传历史在登录同一 Apple 账户的设备间自动同步；原文件、上传队列与恢复凭据仅保留在本机。
- **完整中英文双语**：宿主应用、系统扩展与全部十个官方插件均提供完整简体中文与英文体验，跟随系统语言自动切换；插件本地化规范见 [插件语言资源](PluginSDK/docs/LOCALIZATION.md)。

## 仓库结构

| 目录 / 文件 | 内容 |
| --- | --- |
| `Apps/`、`Extensions/` | macOS / iOS 主应用、菜单栏状态项、Finder Sync 扩展、系统分享扩展、iOS 小组件 / 控制中心 / 实时活动扩展与快捷指令入口 |
| `Packages/UPicKit/` | 共享 Swift Package：`UPicDomain`、`UPicPlugins`（QuickJS）、`UPicData`（SwiftData / CloudKit）、`UPicEngine`、`UPicUI`、`UPicLocalization` |
| `PluginSDK/` | 零 Node 运行时依赖的插件 JavaScript ABI（`upload.naming`、`object.delete`、`metadata.localization`）、加密与编码工具、ESM 构建及打包工具 |
| `OfficialPlugins/` | S3 兼容、阿里云 OSS、腾讯云 COS、七牛云 Kodo、S.EE、Imgur、GitHub、兰空图床 Lsky Pro、WebDAV、自定义 HTTP 十个官方插件源码与多语言资源 |
| `Brand/` | 品牌设计源文件（`Sources/`）、全平台图标母版、macOS 菜单栏矢量路径及 5 张跨平台宣传视觉图（`Promo/`），详见 [品牌资产说明](Brand/README.md) |
| `Config/`、`project.yml` | XcodeGen 工程声明、Info.plist、本地化配置、隐私清单与沙盒权限 |
| `Scripts/`、`Tests/` | 工程/图标/本地化检查脚本、`upic-upload.sh` 命令行辅助脚本、本机测试服务、StoreKit / Finder / Share / UI 与商店截图采集测试 |
| `docs/` | 架构决策（ADR）、产品与界面设计文档、生态集成与开发指南、发行配置与当前工程状态 |

## 本地开发与验证

需要 **macOS 26+**、**Xcode 26+ / Swift 6.2+**、**XcodeGen**、**Node.js 22+**（CI 使用 Node.js 24）与 **Python 3**。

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

在 Xcode 中选择 `uPic-macOS` 或 `uPic-iOS` scheme 即可运行。完整构建、签名权限配置、测试命令与访达扩展联调见 [开发指南](docs/development.md) 与 [macOS 访达扩展说明](docs/development/finder-extension.md)。

插件协议、开发规范与官方插件说明见 [PluginSDK](PluginSDK/README.md)、[协议与测试向量](PluginSDK/docs/PROTOCOLS.md)、[文件保存与命名合同](PluginSDK/docs/FILE-SAVING.md)、[远端删除能力](PluginSDK/docs/OBJECT-DELETE.md) 与 [官方插件](OfficialPlugins/README.md)。

## 文档索引

- **当前状态、生态集成与发行**：[工程与发行状态](docs/STATUS.md) · [生态集成指南（Typora / Obsidian / Raycast / Alfred / 快捷指令）](docs/integrations/README-cn.md) · [App Store Connect 配置](docs/release/app-store-connect.md) · [官方网站](https://upic.svend.cc/)
- **品牌与视觉**：[品牌设计源与宣传视觉图](Brand/README.md) · [第三方云服务图标声明](Packages/UPicKit/BrandAssets/NOTICE.md)
- **架构与设计**：[领域词汇表](GLOSSARY.md) · [产品规格](docs/design/product-spec.md) · [文件保存规则](docs/design/file-saving-rules.md) · [脚本插件 ADR](docs/adr/0001-portable-script-plugins.md) · [宿主/插件职责 ADR](docs/adr/0002-host-capabilities-plugin-protocols.md) · [原生持久化与自动同步 ADR](docs/adr/0005-native-persistence-and-automatic-sync.md)
- **前期调研**：[旧项目调查](docs/research/legacy-audit.md) · [Bob 与插件职责参考](docs/research/bob-and-plugin-responsibilities.md) · [Magpie 插件研究](docs/research/magpie-plugin-study.md) · [收费模式研究](docs/research/monetization-study.md)

## 商业化与许可证

- **商业化模式**：App Store 免费下载，支持主动领取的 **7 天完整免费体验**（非消耗型零价格商品，绝不自动续费或扣费），随后可按平台一次性买断永久 Pro；到期后仍可查看、复制与导出历史记录。
- **开源协议**：源码采用 [Apache License 2.0](LICENSE)。内嵌 QuickJS 遵循 [MIT 许可证](Packages/UPicKit/Vendor/CQuickJS/LICENSE)（版本与上游信息见 [UPSTREAM.md](Packages/UPicKit/Vendor/CQuickJS/UPSTREAM.md)）。品牌图标与第三方服务标识不统一适用源码许可证。
