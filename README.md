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
  <a href="https://github.com/gee1k/uPic-Plugins">Community Plugins</a>
</p>

A native image and file uploader for **macOS, iOS, and iPadOS** (OS 26+). One Xcode project builds the Mac, iPhone, and iPad apps along with the macOS menu bar item, Finder Sync extension, system Share extensions, and iOS Widgets / Control Center / Live Activity extension. Core upload logic, the sandboxed QuickJS plugin runtime, SwiftData/CloudKit sync, and SwiftUI views live in the shared local package `UPicKit`.

> Looking for the legacy 1.x macOS codebase? See the [`v1`](https://github.com/gee1k/uPic/tree/v1) branch (tagged [`v1.4.9`](https://github.com/gee1k/uPic/tree/v1.4.9)).

## Highlights

- **Direct to Your Storage**: Ten built-in plugins — S3-compatible (Cloudflare R2, Amazon S3, MinIO), Alibaba Cloud OSS, Tencent Cloud COS, Qiniu Kodo, GitHub, Imgur, Lsky Pro, S.EE, WebDAV, and Custom HTTP — plus installable third-party `.upicplugin` packages via **[gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)**. Files go straight from your device to your storage with zero relay servers, and 7 built-in plugins support optional remote file deletion.
- **Native System Integration**:
  - **macOS**: Menu bar cloud-icon drag-and-drop with live progress, recent uploads with cached thumbnails & `⌥ Option` alternate-format copy, built-in area/window screenshots, CleanShot X / Shottr / Longshot / ScreenFloat 2 support, Finder right-click upload, Share sheet, global hotkeys, and sandbox-safe automation for **Typora, Obsidian, Raycast, and Alfred** ([Integrations Guide](docs/integrations/README.md)).
  - **iOS & iPadOS**: Photos, Files, clipboard, drag-and-drop, remote URL re-hosting, Share sheet, Home Screen Widgets, Control Center actions, Live Activities, and Apple Shortcuts.
- **History Gallery & Batch Actions**: Switch between grid and table views, filter by name, destination, or file type, batch copy/share links, re-upload any item to another destination, optionally delete remote files, and preview full-resolution images with keyboard navigation on macOS.
- **Image Processing & Flexible Links**: Per-destination folder and filename templates (`{shortid}`, `{timestamp}`, `{md5}`), WebP / AVIF / JPEG / PNG conversion and compression with savings stats, EXIF stripping, URL path encoding, per-destination CDN suffixes, and custom output template presets.
- **Automatic iCloud Sync**: Destinations (stored using Apple's CloudKit encryption option), preferences, and history sync via SwiftData + CloudKit private database. Local files and active upload queues stay on device.
- **Bilingual UI**: Full English and Simplified Chinese interfaces across apps, extensions, and all ten built-in plugins.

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

- **Guides**: [Ecosystem Integrations](docs/integrations/README.md) · [Development Guide](docs/development.md) · [macOS Finder Extension](docs/development/finder-extension.md) · [Project Status](docs/STATUS.md) · [App Store Connect](docs/release/app-store-connect.md)
- **Plugins**: [Plugin SDK](PluginSDK/README.md) · [Official Plugins](OfficialPlugins/README.md) · [Protocols](PluginSDK/docs/PROTOCOLS.md) · [File Saving](PluginSDK/docs/FILE-SAVING.md) · [Remote Delete](PluginSDK/docs/OBJECT-DELETE.md) · [Localization](PluginSDK/docs/LOCALIZATION.md)
- **Architecture & Brand**: [Glossary](GLOSSARY.md) · [ADRs](docs/adr/) · [Brand Assets](Brand/README.md) · [Third-Party Icon Notices](Packages/UPicKit/BrandAssets/NOTICE.md)

## Pricing & License

- **App Store**: Free download with an opt-in, zero-price **7-day free trial** (non-consumable — no subscription, never auto-renews), followed by an optional **one-time permanent Pro unlock** per platform. Existing settings and history remain viewable, copyable, and exportable after trial expiry.
- **License**: Source code is under the [Apache License 2.0](LICENSE). Embedded QuickJS is under the [MIT License](Packages/UPicKit/Vendor/CQuickJS/LICENSE) ([UPSTREAM.md](Packages/UPicKit/Vendor/CQuickJS/UPSTREAM.md)). Brand icons and third-party service marks are excluded from the source license.
