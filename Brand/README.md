# Brand 品牌设计与宣传视觉

本目录归档 uPic 2.0 的全部品牌视觉源文件、全平台图标生成母版、macOS 菜单栏单色矢量路径与跨平台宣传视觉图。全平台统一沿用经典 uPic 蓝云图标（四瓣分层通透蓝云与白色曲线上传箭头）。

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `Brand/Sources/uPic-Cloud-Original.png` | 1024 × 1024 透明背景蓝云原始母版（源自原版 `uPic.icon/Assets/Frame 2.png`） |
| `Brand/Sources/uPic.sketch` | 原版 Sketch 矢量设计稿，作为菜单栏单色云朵矢量路径的权威设计源 |
| `Brand/AppIcon-Master.png` | 由 `Scripts/generate-icons.swift` 基于原始母版确定性生成的 1024 × 1024 纯白底母版 |
| `Brand/MacUploadGlyph.swift` | 直接提取自 `Brand/Sources/uPic.sketch` `statusIcon` 的矢量贝塞尔路径，供 macOS 顶部菜单栏模板图与上传进度环渲染 |
| `Brand/Promo/` | 跨平台品牌宣传视觉图（与 `Store/2.0.0/promo/` 同步） |

## 平台图标产物

运行 `swift Scripts/generate-icons.swift` 基于 `Brand/Sources/uPic-Cloud-Original.png` 确定性同步所有导出资产：

- `Apps/Shared/AppIcon.icon`：iOS 26+、iPadOS 26+ 与 macOS 26+ 共用的原生 Icon Composer 图标（支持 Liquid Glass、深浅色与色调适配），同时用于 `uPic-macOS`、`uPic-iOS`、`uPic-macOS-Share` 与 `uPic-macOS-Finder`。
- `Apps/Shared/Assets.xcassets/AppIcon.appiconset/`：全尺寸回退应用图标集。
- `Extensions/macOSFinder/Assets.xcassets/FinderMenuIcon.imageset/`：macOS 访达右键菜单彩色蓝云图标（16pt @1x/@2x/@3x）。
- `Packages/UPicKit/Sources/UPicUI/Resources/UPicBrandCloud.png`：应用内欢迎页、uPic Pro、分享面板与设置页品牌标识。
- `Store/2.0.0/assets/app-icon-1024.png` 与 `Store/2.0.0/website/app-icon.png`：App Store 材料与官网展示用 1024 × 1024 纯 RGB 图标。

## 品牌宣传视觉图（`Brand/Promo/`）

由 `Store/2.0.0/sources/render_promo.cjs` 基于最新原生截图采用 2× 超采样 Lanczos3 渲染生成：

| 文件 | 尺寸 | 用途 |
| --- | --- | --- |
| `Brand/Promo/hero-showcase-zh-Hans.png` | 2400 × 1350 | Mac + iPad + iPhone 跨平台主视觉宣传图（简体中文，用于 README 与中文官网） |
| `Brand/Promo/hero-showcase-en-US.png` | 2400 × 1350 | Cross-Platform Hero Showcase（英文官网与国际发布页） |
| `Brand/Promo/editorial-feature-zh-Hans.png` | 1920 × 1080 | 暗色高级质感产品特性拼贴海报（简体中文） |
| `Brand/Promo/editorial-feature-en-US.png` | 1920 × 1080 | Dark Editorial Feature Collage Poster（英文） |
| `Brand/Promo/social-preview.png` | 1280 × 640 | GitHub Repository Social Preview / OpenGraph 分享封面图 |

> 第三方云存储服务标识（Cloudflare、AWS、MinIO、阿里云、腾讯云、七牛云、S.EE、Imgur）归各自权利人所有，溯源与声明见 [`Packages/UPicKit/BrandAssets/NOTICE.md`](../Packages/UPicKit/BrandAssets/NOTICE.md)。
