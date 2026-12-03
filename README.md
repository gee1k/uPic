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

A native image and file uploader built for **macOS, iOS, and iPadOS** (OS 26+). A single Xcode project builds the Mac, iPhone, and iPad apps alongside the macOS menu bar item, Finder Sync extension, system Share extensions, and iOS Widgets / Control Center / Live Activity extension. Core upload logic, the sandboxed QuickJS plugin runtime, SwiftData/CloudKit persistence, and SwiftUI interfaces live in the shared local Swift package `UPicKit`.

> Looking for the legacy 1.x macOS codebase? See the [`v1`](https://github.com/gee1k/uPic/tree/v1) branch (tagged [`v1.4.9`](https://github.com/gee1k/uPic/tree/v1.4.9)).

## Highlights

- **Direct to Your Own Storage**: Ten built-in official plugins — S3-compatible (Cloudflare R2, Amazon S3, MinIO), Alibaba Cloud OSS, Tencent Cloud COS, Qiniu Kodo, S.EE, Imgur, GitHub, Lsky Pro, WebDAV, and Custom HTTP — plus support for third-party `.upicplugin` packages. Files go straight from your device to your storage with zero relay servers, and 7 official plugins support optional remote file deletion (`object.delete`) alongside local history removal.
- **Native System Workflows & Ecosystem Integrations**: On macOS, uPic integrates unified Liquid Glass titlebar navigation, menu bar cloud-icon drag-and-drop with live progress, recent uploads with local cached thumbnails & `⌥ Option` alternate-format copy, built-in freeform area/window screenshots, third-party screenshot integrations (CleanShot X, Shottr, Longshot, ScreenFloat 2, Custom URL / Shortcuts), Finder contextual uploads (one-time App Group receipts + read-only folder bookmarks), Share extension (with optional pre-upload rename & quick compression toggle), global shortcuts, and sandbox-safe `upic://` automation + `Scripts/upic-upload.sh` for **Typora, Obsidian, Raycast, and Alfred** (see [Ecosystem Integrations](docs/integrations/README.md)). On iOS & iPadOS, upload from Photos, Files, clipboard, drag-and-drop, remote URLs, Share sheet, Home Screen **Widgets** (with tap-to-copy), **Control Center** triggers, Dynamic Island & Lock Screen **Live Activities**, and expanded **Apple Shortcuts** (Upload Files with format selector, Upload Clipboard, Upload Latest Screenshot, and Re-host URL).
- **Visual History, Batch Actions & Re-Upload**: Switch between grid and table views, filter by filename, destination, or file type (Images / Videos / Files), multi-select records for batch link copy or sharing, re-upload any record to another destination, optionally delete the remote file when supported, navigate with arrow keys and Return on macOS, and zoom into full-resolution previews fetched from public links without attaching storage credentials.
- **Modern Image Processing, Naming Rules & Link Formatting**: Configure per-destination directory paths and filename templates with `{shortid}`, `{timestamp}`, and `{md5}` tokens and live path preview; convert or compress images to **WebP, AVIF, JPEG, or PNG** (plus resizing, HEIC-to-JPEG conversion, and metadata stripping) with real-time **compression savings** indicators; re-host public HTTP/HTTPS remote URLs directly to your own storage; and customize link output with **URL path encoding**, per-destination **CDN/processing URL suffixes**, and named **output template presets**.
- **Automatic iCloud Sync**: Destinations (with encrypted cloud credential storage), preferences, and upload history stay in sync across Apple devices via SwiftData + CloudKit private database. Original files, active queues, and staging files remain local.
- **Full Bilingual Support**: Complete English and Simplified Chinese interfaces across host apps, system extensions, and all ten official plugins (see [Plugin Localization](PluginSDK/docs/LOCALIZATION.md)).

## Repository Structure

| Path | Description |
| --- | --- |
| `Apps/`, `Extensions/` | macOS & iOS apps, macOS menu bar status item, Finder Sync extension, Share extensions, iOS Widgets / Control Center / Live Activity extension, and App Intents / Shortcuts |
| `Packages/UPicKit/` | Shared Swift package: `UPicDomain`, `UPicPlugins` (QuickJS), `UPicData` (SwiftData / CloudKit), `UPicEngine`, `UPicUI`, `UPicLocalization` |
| `PluginSDK/` | Zero-runtime-dependency JavaScript plugin ABI (`upload.naming`, `object.delete`, `metadata.localization`), signing/encoding helpers, ESM bundler, and packager |
| `OfficialPlugins/` | Source code and bilingual resources for the ten official storage plugins (S3, OSS, COS, Qiniu, S.EE, Imgur, GitHub, Lsky Pro, WebDAV, Custom HTTP) |
| `Brand/` | Master brand artwork (`Sources/`), cross-platform icon master, macOS menu bar glyph, and promotional visuals (`Promo/`). See [Brand Assets](Brand/README.md) |
| `Config/`, `project.yml` | XcodeGen project definition, `Info.plist`, localization config, privacy manifests, and sandbox entitlements |
| `Scripts/`, `Tests/` | Project/icon/localization scripts, `upic-upload.sh` CLI helper, local test servers, and StoreKit / Finder / Share / UI test suites |
| `docs/` | Architecture Decision Records (ADRs), design specs, integration & development guides, release docs, and project status |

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

For plugin authoring, see [PluginSDK](PluginSDK/README.md), [Protocols & Test Vectors](PluginSDK/docs/PROTOCOLS.md), [File Saving Contract](PluginSDK/docs/FILE-SAVING.md), [Remote Object Delete](PluginSDK/docs/OBJECT-DELETE.md), and [Official Plugins](OfficialPlugins/README.md).

## Documentation

- **Status, Integrations & Release**: [Project Status](docs/STATUS.md) · [Ecosystem Integrations (Typora / Obsidian / Raycast / Alfred / Shortcuts)](docs/integrations/README.md) · [App Store Connect Configuration](docs/release/app-store-connect.md) · [Official Website](https://upic.svend.cc/en/)
- **Brand & Assets**: [Brand Sources & Promo Visuals](Brand/README.md) · [Third-Party Cloud Icon Notices](Packages/UPicKit/BrandAssets/NOTICE.md)
- **Architecture & Design**: [Domain Glossary](GLOSSARY.md) · [Product Spec](docs/design/product-spec.md) · [File Saving Rules](docs/design/file-saving-rules.md) · [Portable Script Plugins ADR](docs/adr/0001-portable-script-plugins.md) · [Host & Plugin Responsibilities ADR](docs/adr/0002-host-capabilities-plugin-protocols.md) · [Native Persistence & Sync ADR](docs/adr/0005-native-persistence-and-automatic-sync.md)
- **Research Notes**: [Legacy Audit](docs/research/legacy-audit.md) · [Bob & Plugin Responsibilities](docs/research/bob-and-plugin-responsibilities.md) · [Magpie Plugin Study](docs/research/magpie-plugin-study.md) · [Monetization Study](docs/research/monetization-study.md)

## Pricing Model & License

- **App Store Distribution**: Free to download with an explicit, zero-price non-consumable **7-day free trial** (no subscription, never auto-renews or auto-charges), followed by an optional **one-time permanent Pro unlock** per platform. After trial expiry, existing settings and history remain viewable, copyable, and exportable.
- **License**: Source code is licensed under the [Apache License 2.0](LICENSE). Embedded QuickJS is licensed under the [MIT License](Packages/UPicKit/Vendor/CQuickJS/LICENSE) (see [UPSTREAM.md](Packages/UPicKit/Vendor/CQuickJS/UPSTREAM.md)). Brand icons and third-party service marks are not covered by the source code license.
