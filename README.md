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
  <a href="PluginSDK/README.md">Plugin SDK</a>
</p>

A native image and file uploader built for **macOS, iOS, and iPadOS** (OS 26+). A single Xcode project builds the Mac, iPhone, and iPad apps alongside the macOS menu bar item, Finder Sync extension, and system Share extensions. Core upload logic, the sandboxed QuickJS plugin runtime, SwiftData/CloudKit persistence, and SwiftUI interfaces live in the shared local Swift package `UPicKit`.

> Looking for the legacy 1.x macOS codebase? See the [`v1`](https://github.com/gee1k/uPic/tree/v1) branch (tagged [`v1.4.9`](https://github.com/gee1k/uPic/tree/v1.4.9)).

## Highlights

- **Direct to Your Own Storage**: Six built-in official plugins — S3-compatible (Cloudflare R2, Amazon S3, MinIO), Alibaba Cloud OSS, Tencent Cloud COS, Qiniu Kodo, S.EE, and Imgur — plus support for third-party `.upicplugin` packages. Files go straight from your device to your storage with zero relay servers.
- **Native System Workflows**: On macOS, uPic integrates a unified Liquid Glass titlebar navigation, menu bar cloud-icon drag-and-drop with live progress, built-in freeform area/window screenshots, third-party screenshot integrations (CleanShot X, Shottr, Longshot, ScreenFloat 2, Custom URL / Shortcuts), Finder contextual uploads (one-time App Group receipts + read-only folder bookmarks), Share extension, and global shortcuts. On iOS & iPadOS, upload from Photos, Files, clipboard, drag-and-drop, Share sheet, and Shortcuts.
- **Visual History & High-Res Preview**: Switch between grid and table views, filter by filename or destination, navigate with arrow keys and Return on macOS, and zoom into full-resolution previews fetched from public links without attaching storage credentials.
- **Per-Destination Saving Rules & Image Processing**: Configure directory paths, filename templates with live preview, optional image resizing, JPEG compression, HEIC-to-JPEG conversion, and metadata stripping independently for each storage destination.
- **Automatic iCloud Sync**: Destinations (with encrypted cloud credential storage), preferences, and upload history stay in sync across Apple devices via SwiftData + CloudKit private database. Original files, active queues, and staging files remain local.
- **Full Bilingual Support**: Complete English and Simplified Chinese interfaces across host apps, system extensions, and all six official plugins (see [Plugin Localization](PluginSDK/docs/LOCALIZATION.md)).

## Repository Structure

| Path | Description |
| --- | --- |
| `Apps/`, `Extensions/` | macOS & iOS apps, macOS menu bar status item, Finder Sync extension, Share extensions, and Shortcuts |
| `Packages/UPicKit/` | Shared Swift package: `UPicDomain`, `UPicPlugins` (QuickJS), `UPicData` (SwiftData / CloudKit), `UPicEngine`, `UPicUI`, `UPicLocalization` |
| `PluginSDK/` | Zero-runtime-dependency JavaScript plugin ABI, signing/encoding helpers, ESM bundler, and packager |
| `OfficialPlugins/` | Source code and bilingual resources for the six official storage plugins |
| `Brand/` | Master brand artwork (`Sources/`), cross-platform icon master, macOS menu bar glyph, and promotional visuals (`Promo/`). See [Brand Assets](Brand/README.md) |
| `Config/`, `project.yml` | XcodeGen project definition, `Info.plist`, localization config, privacy manifests, and sandbox entitlements |
| `Scripts/`, `Tests/` | Project/icon/localization scripts, local test servers, and StoreKit / Finder / Share / UI test suites |
| `docs/` | Architecture Decision Records (ADRs), design specs, development guides, release docs, and project status |

## Local Development & Verification

Requires **macOS 26+**, **Xcode 26+ / Swift 6.2+**, **XcodeGen**, **Node.js 22+** (CI uses Node.js 24), and **Python 3**.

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

Select the `uPic-macOS` or `uPic-iOS` scheme in Xcode to build and run. See the [Development Guide](docs/development.md) and [macOS Finder Extension Guide](docs/development/finder-extension.md) for signing, permissions, and testing workflows.

For plugin authoring, see [PluginSDK](PluginSDK/README.md), [Protocols & Test Vectors](PluginSDK/docs/PROTOCOLS.md), [File Saving Contract](PluginSDK/docs/FILE-SAVING.md), and [Official Plugins](OfficialPlugins/README.md).

## Documentation

- **Status & Release**: [Project Status](docs/STATUS.md) · [App Store Connect Configuration](docs/release/app-store-connect.md) · [Official Website](https://upic.svend.cc/en/)
- **Brand & Assets**: [Brand Sources & Promo Visuals](Brand/README.md) · [Third-Party Cloud Icon Notices](Packages/UPicKit/BrandAssets/NOTICE.md)
- **Architecture & Design**: [Domain Glossary](GLOSSARY.md) · [Product Spec](docs/design/product-spec.md) · [File Saving Rules](docs/design/file-saving-rules.md) · [Portable Script Plugins ADR](docs/adr/0001-portable-script-plugins.md) · [Host & Plugin Responsibilities ADR](docs/adr/0002-host-capabilities-plugin-protocols.md) · [Native Persistence & Sync ADR](docs/adr/0005-native-persistence-and-automatic-sync.md)
- **Research Notes**: [Legacy Audit](docs/research/legacy-audit.md) · [Bob & Plugin Responsibilities](docs/research/bob-and-plugin-responsibilities.md) · [Magpie Plugin Study](docs/research/magpie-plugin-study.md) · [Monetization Study](docs/research/monetization-study.md)

## Pricing Model & License

- **App Store Distribution**: Free to download with an explicit, zero-price non-consumable **7-day free trial** (no subscription, never auto-renews or auto-charges), followed by an optional **one-time permanent Pro unlock** per platform. After trial expiry, existing settings and history remain viewable, copyable, and exportable.
- **License**: Source code is licensed under the [Apache License 2.0](LICENSE). Embedded QuickJS is licensed under the [MIT License](Packages/UPicKit/Vendor/CQuickJS/LICENSE) (see [UPSTREAM.md](Packages/UPicKit/Vendor/CQuickJS/UPSTREAM.md)). Brand icons and third-party service marks are not covered by the source code license.
