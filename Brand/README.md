# Brand 品牌视觉

归档 uPic 的品牌源文件、全平台图标母版、macOS 菜单栏矢量路径与跨平台宣传视觉图。全平台统一沿用经典 uPic 蓝云图标。

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `Brand/Sources/uPic-Cloud-Original.png` | 1024 × 1024 透明背景蓝云母版 |
| `Brand/Sources/uPic.sketch` | 菜单栏单色云朵矢量源稿 |
| `Brand/AppIcon-Master.png` | 由 `Scripts/generate-icons.swift` 生成的 1024 × 1024 白底母版 |
| `Brand/MacUploadGlyph.swift` | 提取自 `uPic.sketch` 的菜单栏模板图与上传进度环矢量路径 |
| `Brand/Promo/` | 跨平台品牌宣传视觉图 |

## 平台图标产物

运行 `swift Scripts/generate-icons.swift` 同步所有导出图标：

- `Apps/Shared/AppIcon.icon`：全平台共用原生 Icon Composer 图标（支持 Liquid Glass、深浅色与色调适配）。
- `Apps/Shared/Assets.xcassets/AppIcon.appiconset/`：全尺寸回退图标集。
- `Extensions/macOSFinder/Assets.xcassets/FinderMenuIcon.imageset/`：macOS 访达右键菜单蓝云图标（16pt @1x/@2x/@3x）。
- `Packages/UPicKit/Sources/UPicUI/Resources/UPicBrandCloud.png`：应用内欢迎页、Pro、分享面板与设置页品牌标识。

## 宣传视觉图（`Brand/Promo/`）

| 文件 | 尺寸 | 用途 |
| --- | --- | --- |
| `Brand/Promo/hero-showcase-zh-Hans.png` | 2400 × 1350 | Mac + iPad + iPhone 主视觉图（简体中文） |
| `Brand/Promo/hero-showcase-en-US.png` | 2400 × 1350 | Cross-Platform Hero Showcase（English） |
| `Brand/Promo/editorial-feature-zh-Hans.png` | 1920 × 1080 | 暗色产品特性拼贴海报（简体中文） |
| `Brand/Promo/editorial-feature-en-US.png` | 1920 × 1080 | Dark Editorial Feature Collage（English） |
| `Brand/Promo/social-preview.png` | 1280 × 640 | GitHub Social Preview / OpenGraph 封面图 |

> 第三方云存储服务标识（Cloudflare、AWS、MinIO、阿里云、腾讯云、七牛云、S.EE、Imgur）归各自权利人所有，声明见 [`Packages/UPicKit/BrandAssets/NOTICE.md`](../Packages/UPicKit/BrandAssets/NOTICE.md)；GitHub、Lsky Pro、WebDAV 与自定义 HTTP 的内置标识及 SF Symbol 回退徽章离线内嵌于 `StorageBrandAssets.swift`，未知第三方插件统一回退至 SF Symbol。
