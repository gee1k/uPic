# 开发指南

当前工程状态见 [工程与发行状态](STATUS.md)，产品约定见 [产品规格](design/product-spec.md)。

## 环境与工程生成

需要 **macOS 26+**、**Xcode 26+（Swift 6.2+）**、**XcodeGen**、**Node.js 22.13+ / 24+** 与 **Python 3**。`project.yml` 是工程配置唯一来源，重新生成会覆盖 `.xcodeproj` 的手工改动。

```sh
brew install xcodegen
./Scripts/generate-project.sh
```

- 主 App Scheme：`uPic-macOS`（`com.svend.uPic.macos`）与 `uPic-iOS`（`com.svend.uPic.ios`）。
- 主 App 与四个扩展（两端分享扩展、macOS Finder Sync 扩展、iOS 小组件扩展）的 `Info.plist` 均引用 `$(MARKETING_VERSION)` 与 `$(CURRENT_PROJECT_VERSION)`；市场版本为 `2.0.0`，禁止回退到 XcodeGen 默认的 `1.0`（会影响 Mac 历史买断版本权益判断）。

## 本地检查与构建

```sh
npm --prefix PluginSDK ci
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
python3 PluginSDK/tests/reference-vectors.py
python3 Scripts/check-localization.py
swift test --package-path Packages/UPicKit
```

仅重跑上传与输出格式回归：

```sh
swift test --package-path Packages/UPicKit \
  --filter 'UploadIntegrationTests|UploadFilesTests|UploadCheckpointTests|OutputFormatTests'
```

两端未签名编译检查：

```sh
xcodebuild -project uPic.xcodeproj -scheme uPic-macOS \
  -destination 'generic/platform=macOS' -derivedDataPath build/macOS \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build

xcodebuild -project uPic.xcodeproj -scheme uPic-iOS \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/iOS \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build
```

> 运行模拟器或 UI 测试请使用 ad-hoc 签名（`CODE_SIGN_IDENTITY=-`）以保留 entitlements；未签名构建仅用于编译与资源检查。

### 测试构建的包配置隔离

macOS UI 与分享测试使用 `Debug-UITesting` / `Debug-ShareTesting`（必须保留 `Debug` 前缀，确保 Xcode 以 `-DDEBUG -Onone` 编译 Swift Package 依赖，启用测试隔离分支）。调整 scheme 或构建配置后，保存完整 `xcodebuild` 日志并运行校验：

```sh
python3 Scripts/Validation/check_test_build_isolation.py /path/to/mac-test-build.log
python3 -B -m unittest discover -s Scripts/Validation/tests -p 'test_*.py'
```

## 本地资料库与同步

- SwiftData 管理 `NativeLibraries/<分区 UUID>/Library.sqlite`（上传目标、偏好、历史，通过 CloudKit 私有库自动镜像）与 `Local.sqlite`（本机上传队列、checkpoint、迁移标记）。
- App 与分享扩展通过共享 App Group（`group.svend.uPic`）与跨进程文件锁协同读写；主 App 负责初始化迁移与云同步。
- 首次从旧版升级时只读解析历史数据并转存凭据，不删除原旧库或钥匙串项。

## StoreKit 本地交易测试

`uPic-iOS-StoreKit` / `uPic-macOS-StoreKit`（以及 `uPic-iOS-TrialUITests`）绑定本地 StoreKit fixture，覆盖 7 天免费试用、永久 Pro、恢复、退款、pending 与多订阅者状态。主 App Run scheme 不绑定测试商品。详情见 [Tests/StoreKit/README.md](../Tests/StoreKit/README.md)。

## 打包资源与图标

- 主 App 与分享扩展通过 Copy Files 阶段仅打包十个官方插件的 `manifest.json`、`plugin.js` 与 `locales/*.json`。
- 六个发行目标（两端主 App、两端分享扩展、macOS Finder Sync 扩展、iOS 小组件扩展）均包含 [Config/PrivacyInfo.xcprivacy](../Config/PrivacyInfo.xcprivacy)。
- 图标产物由 `Brand/Sources/uPic-Cloud-Original.png` 确定性生成（详见 [Brand/README.md](../Brand/README.md)）：

```sh
swift Scripts/generate-icons.swift
```

## 插件构建与发布

维护 `OfficialPlugins/<插件>/plugin.mjs`、协议模块、`manifest.json` 与 `locales/*.json`：

```sh
npm --prefix PluginSDK run build
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
```

- 打包产物位于被 Git 忽略的 `OfficialPlugins/dist/`，每个 `.upicplugin` 包含根目录 `manifest.json`、`plugin.js` 与声明的 `locales/*.json`。
- 每个新包用 `version` 标识插件版本，用 `minHostVersion` 指定最低 uPic 版本。`requiredCapabilities` 列出实际用到的原生功能。
- 打包后运行 `node --test Scripts/Validation/plugin-release.test.mjs` 验证发布逻辑。获准后从 main 手动运行一次 [Publish Plugins](../.github/workflows/plugin-artifacts.yml)，自动同步包、[更新索引](../PluginSDK/docs/UPDATES.md) 和两份目录。插件可以早于新版应用上架。详见[发布手册](release/app-and-plugins.md)。
- `@upic/plugin-sdk` 通过 [publish-sdk.yml](../.github/workflows/publish-sdk.yml) 独立发布。推送匹配版本的 `sdk-v*` 标签或手动关闭 `dry_run` 会发布至 npm。

## 签名、CI 与真实 iCloud 验证

- 权限共用 CloudKit 容器 `iCloud.com.svend.uPic.ios`、App Group `group.svend.uPic` 与 Keychain 组 `$(AppIdentifierPrefix)com.svend.uPic.shared`。
- [ci.yml](../.github/workflows/ci.yml) 在 GitHub Actions `macos-26` runner（Xcode 26.6 / Node 24）持续运行插件校验、Python 向量、Swift 全量测试与两端未签名构建。
- 真实 iCloud 双向同步验收通过 `uPic-macOS-CloudVerification` / `uPic-iOS-CloudVerification`（设置 `UPIC_LIVE_ICLOUD_TEST=1` 与共享 `UPIC_LIVE_PROBE_ID`）执行；正式发布前须确保 CloudKit Production schema 与生产 profile 已就绪。
