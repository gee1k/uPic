# uPic

<p align="center">
  <strong>English</strong> · <a href="README-cn.md">简体中文</a>
</p>

<p align="center">
  <img src="Brand/Promo/hero-showcase-en-US.png" alt="uPic — Native file & image uploader for Mac, iPhone, and iPad" width="100%">
</p>

<p align="center">
  <a href="https://upic.svend.cc/en/">Website</a> ·
  <a href="https://upic.svend.cc/en/support/">Support</a> ·
  <a href="https://upic.svend.cc/en/privacy/">Privacy Policy</a> ·
  <a href="PluginSDK/README.md">Plugin SDK</a> ·
  <a href="https://github.com/gee1k/uPic-Plugins">Community Plugins</a> ·
  <a href="https://github.com/gee1k/uPic-Integrations">Integrations</a>
</p>

A native image and file uploader for **macOS, iOS, and iPadOS** (OS 26+). Upload directly to your own cloud storage from the menu bar, Finder, Share sheet, Widgets, Shortcuts, or your favorite Markdown editors.

> Looking for the legacy 1.x macOS codebase? See the [`v1`](https://github.com/gee1k/uPic/tree/v1) branch (tagged [`v1.4.9`](https://github.com/gee1k/uPic/tree/v1.4.9)).

## Highlights

- **Direct to Your Storage**: Ten built-in plugins — S3-compatible (Cloudflare R2, Amazon S3, MinIO), Alibaba Cloud OSS, Tencent Cloud COS, Qiniu Kodo, GitHub, Imgur, Lsky Pro, S.EE, WebDAV, and Custom HTTP — plus third-party `.upicplugin` plugins via **[gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)**. Seven built-in plugins support optional remote file deletion.
- **Native Everywhere**:
  - **macOS**: Menu bar drag-and-drop with live progress, recent uploads with thumbnails (`⌥ Option` copies the alternate format), built-in area/window screenshots, CleanShot X / Shottr / Longshot / ScreenFloat 2 support, Finder right-click upload, Share sheet, global hotkeys, **Typora**, and **[official integrations (Obsidian plugin, Raycast extension, Alfred workflow)](https://github.com/gee1k/uPic-Integrations)** ([Integrations Guide](docs/integrations/README.md)).
  - **iOS & iPadOS**: Photos, Files, clipboard, drag-and-drop, remote URL re-hosting, Share sheet, Widgets, Control Center, Live Activities, and Apple Shortcuts.
- **History Gallery & Batch Actions**: Grid and table views, search and filtering, batch copy/share, re-upload to another destination, optional remote deletion, and full-resolution image preview.
- **Image Processing & Flexible Links**: Per-destination folder and filename templates (`{shortid}`, `{timestamp}`, `{md5}`), WebP / AVIF / JPEG / PNG conversion and compression, EXIF stripping, URL path encoding, CDN suffixes, and custom link templates.
- **iCloud Sync**: Sync destinations, preferences, and history across Mac, iPhone, and iPad via iCloud. Local files stay on device.
- **Bilingual UI**: English and Simplified Chinese across apps, extensions, and all built-in plugins.

## Repository Structure

| Path | Description |
| --- | --- |
| `Apps/`, `Extensions/` | macOS & iOS apps, menu bar item, Finder Sync, Share extensions, iOS Widgets / Control Center / Live Activities, and App Intents |
| `Packages/UPicKit/` | Shared Swift package: `UPicDomain`, `UPicPlugins` (QuickJS), `UPicData` (SwiftData / CloudKit), `UPicEngine`, `UPicUI`, `UPicLocalization` |
| `PluginSDK/` | `@upic/plugin-sdk`: ESM helpers, strict TypeScript/JSDoc types, bundler, packager, and update metadata CLI |
| `OfficialPlugins/` | Source code and bilingual resources for the ten built-in storage plugins |
| `Brand/` | Brand master artwork (`Sources/`), icon master, macOS menu bar glyph, and promo visuals (`Promo/`) — see [Brand/README.md](Brand/README.md) |
| `Config/`, `project.yml` | XcodeGen spec, Info.plist templates, privacy manifests, and sandbox entitlements |
| `Scripts/`, `Tests/` | Build/icon/localization scripts, `upic-upload.sh` CLI helper, mock server, and automated test suites |
| `docs/` | Development, integration, release guides, ADRs, and project status |

## Local Development

Requires **macOS 26+**, **Xcode 26+ / Swift 6.2+**, **XcodeGen**, **Node.js 22+** (CI uses Node 24), and **Python 3**.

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

Select the `uPic-macOS` or `uPic-iOS` scheme in Xcode to build and run.

## Documentation

- **Guides**: [Ecosystem Integrations](docs/integrations/README.md) · [Development Guide](docs/development.md) · [macOS Finder Extension](docs/development/finder-extension.md) · [Project Status](docs/STATUS.md) · [App Store Connect](docs/release/app-store-connect.md) · [App and Plugin Releases](docs/release/app-and-plugins.md)
- **Plugins**: [Plugin SDK](PluginSDK/README.md) · [Official Plugins](OfficialPlugins/README.md) · [Protocols](PluginSDK/docs/PROTOCOLS.md) · [File Saving](PluginSDK/docs/FILE-SAVING.md) · [Remote Delete](PluginSDK/docs/OBJECT-DELETE.md) · [Localization](PluginSDK/docs/LOCALIZATION.md)
- **Architecture & Brand**: [Glossary](GLOSSARY.md) · [ADRs](docs/adr/) · [Brand Assets](Brand/README.md) · [Third-Party Icon Notices](Packages/UPicKit/BrandAssets/NOTICE.md)

## Pricing & License

- **App Store**: Free download with a **7-day free trial** (no subscription or auto-renewal) and an optional **one-time Pro unlock** per platform. Existing settings and history stay accessible anytime.
- **License**: Source code is under the [Apache License 2.0](LICENSE). Embedded QuickJS is under the [MIT License](Packages/UPicKit/Vendor/CQuickJS/LICENSE) ([UPSTREAM.md](Packages/UPicKit/Vendor/CQuickJS/UPSTREAM.md)). Brand icons and third-party service marks are excluded from the source license.
