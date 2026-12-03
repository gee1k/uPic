# 开发指南

本文工程命令更新至 2026-12-02。当前实现与验证状态见 [工程与发行状态](STATUS.md)，产品约定见 [产品规格](design/product-spec.md)。

## 工具与工程生成

使用 macOS 26+、Xcode 26+（Swift 6.2+，macOS/iOS SDK 26+）、XcodeGen、Node.js 22.13+（22 LTS）或 24+ 和 Python 3。Swift Package 使用 Swift 6 语言模式；部署目标为 macOS 26、iOS/iPadOS 26。`project.yml` 是工程配置来源，重新生成可能覆盖 `.xcodeproj` 的手工配置。

```sh
xcodebuild -version
xcrun swift --version
xcrun --sdk macosx --show-sdk-version
xcrun --sdk iphoneos --show-sdk-version
xcrun --sdk iphonesimulator --show-sdk-version
brew install xcodegen
./Scripts/generate-project.sh
```

App scheme 为 `uPic-macOS` 和 `uPic-iOS`。Bundle ID 分别为 `com.svend.uPic.macos` 和 `com.svend.uPic.ios`；两端分享扩展使用各自的子 Bundle ID。新开发者账号需要调整签名团队及相应标识，不能只修改 entitlements 文件就获得这些权限。

主 App 与四个扩展（两端分享扩展、macOS Finder Sync 扩展、iOS 小组件扩展）的 Info.plist 必须引用 `$(MARKETING_VERSION)` 与 `$(CURRENT_PROJECT_VERSION)`；市场版本为 `2.0.0`，发行 build number 以当前工程／归档为准，不能硬编码示例的 `100`。不能使用 XcodeGen 默认的 `1.0`，否则既会产生错误发行版本，也会影响 Mac 原始购买版本的权益判断。局域网访问用途仅用于用户配置的本地图床；官方插件目前要求 HTTPS Endpoint。

## 本地检查

```sh
npm --prefix PluginSDK ci
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
python3 PluginSDK/tests/reference-vectors.py
swift test --package-path Packages/UPicKit
```

SDK 检查先执行严格 JSDoc 类型检查，再检测生成脚本是否落后于源码，最后执行 Node 协议、构建与发行工具测试。Python 使用独立的 `hashlib`/`hmac` 校验 S3、OSS、COS 签名向量。Swift 测试覆盖领域、数据、插件宿主和上传引擎；引擎集成测试在 `127.0.0.1` 临时端口启动 [mock-upload-server.py](../Scripts/mock-upload-server.py)，经真实 QuickJS 与 URLSession 传输后核对服务端哈希及本地历史，不访问生产图床。

只重跑上传、文件处理、恢复和输出格式回归：

```sh
swift test --package-path Packages/UPicKit \
  --filter 'UploadIntegrationTests|UploadFilesTests|UploadCheckpointTests|OutputFormatTests'
```

在仓库根目录执行两端未签名构建：

```sh
xcodebuild -project uPic.xcodeproj -scheme uPic-macOS \
  -destination 'generic/platform=macOS' -derivedDataPath build/macOS \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build
xcodebuild -project uPic.xcodeproj -scheme uPic-iOS \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/iOS \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build
```

未签名构建用于编译和资源检查，不能验证 CloudKit、共享 Keychain、App Groups、推送或 App Store 购买。运行模拟器使用 ad-hoc 签名以保留 entitlements；不要把上面的完全未签名产物直接安装运行。

```sh
xcrun simctl list devices available
xcodebuild -project uPic.xcodeproj -scheme uPic-iOS \
  -destination 'platform=iOS Simulator,id=<已安装模拟器的 UUID>' \
  -derivedDataPath .build/Xcode-iOS -resultBundlePath .build/TestResults/iOS-UI.xcresult \
  CODE_SIGN_IDENTITY=- test
```

UI 测试为每次用例生成独立的 Debug 资料库和本机 Keychain service，关闭该测试实例的 CloudKit；不读取旧 uPic 数据。它验证原生导航、配置表单、凭据持久化、试用重启恢复以及插件停用与重新启用，不验证两端 iCloud 或真实购买。`UPIC_TEST_STORAGE_NAME` / `UPIC_TEST_DATA_DIR` 只在 Debug 启用，Release 忽略。macOS UI 自动化还要求测试 runner 获得系统自动化权限；手动操作或构建通过不能替代系统入口验收。

### 测试构建的包配置隔离

Mac UI 和分享测试使用 `Debug-UITesting` / `Debug-ShareTesting`。保留 `Debug` 前缀：本机实际日志已证明，旧 `UITesting` / `ShareTesting` 名称即使在 XcodeGen 标成 debug，App 与 Swift Package 依赖的配置也可能不同。UPicUI 包会以 `-O` 且没有 `-DDEBUG` 编译，导致包内快捷键、登录项的测试隔离分支及 `AppModel.start()` 的 live-test 启动抑制分支不会生效。App 已传入的独立资料库目录仍由 `AppModel` 正常使用；不能把包内缺少 `DEBUG` 等同于该目录参数失效。只查看 App 的设置或测试环境变量不足以证明这些测试专用分支已编入。

每次更改 scheme、构建配置或 Swift Package 接线后，用新的 DerivedData 目录保存原始 `xcodebuild` 输出，构建结束后执行：

```sh
python3 Scripts/Validation/check_test_build_isolation.py /path/to/mac-test-build.log
python3 -B -m unittest discover -s Scripts/Validation/tests -p 'test_*.py'
```

校验器逐条检查 UPicUI 的 SwiftDriver / Compilation 编译命令，要求真正的 Swift `-DDEBUG` 和 `-Onone`，以及 Debug 包路径、`AppModel.swift` 实际编译记录与构建成功标记。Clang 的 `-Xcc -DDEBUG` 不算 Swift 条件编译。Release、缺失编译命令、未完成构建及没有重新编译 AppModel 的增量日志均被拒绝；失败只输出计数、行号或固定原因，不回显原始命令、路径或日志内容。它检查构建证据，不替代运行时的隔离和界面验收，也不会为 Release 启用测试环境开关。

2026-10-03 的旧 Round31 Mac 日志被该检查拒绝；修正后的完整 Round32 Mac 日志通过。Round35 的增量日志没有 AppModel 编译记录，不能单独作为这一项证据。原轮次的构建、UI 成败仍按原始记录保留。CI 复用已有 macOS Debug 编译日志执行同一检查，并运行廉价解析器回归，不额外增加 GUI 或自定义配置构建矩阵；本机两种自定义配置仍需各自留存完整编译证据。

## 本地资料库

SwiftData 管理 `NativeLibraries/<分区 UUID>/Library.sqlite` 与 `Local.sqlite`，数据库文件、模型迁移、持久化历史和云端传输均由 Apple 框架负责。Library 配置只保存完整上传目标、可移植偏好与历史；Local 配置保存任务与迁移标记。上传任务防重复仍由业务层的任务锁与条件写入保证，不能归功于框架本身。

App 与分享扩展在同一个 App Group 中访问数据。每次操作使用新的 ModelContext；跨进程文件锁串行化任务状态比较和写入。主 App 负责初始化迁移并启用系统镜像，分享扩展仅读写共享本地存储。

旧 `Next/library.sqlite` 通过只读连接解析；现有 Keychain 凭据读入完整配置。旧库、旧云区和旧钥匙串项均不删除，也不再双写。新框架使用自己的云端 schema，不能把原自定义 CKRecord 当成自动镜像记录。迁移可重复执行，已有业务 UUID 与删除标记不会被旧数据覆盖。

任务完成先在 Local 存储原子保存成功状态及结果收据，再幂等发布历史。中断后由收据恢复；不假设两个存储之间存在原子提交。账户切换隔离本机分区并更新 generation，旧回调无法修改新账户。退出或关闭 iCloud 时 Apple 可能清除本地镜像（包括尚未导出的修改），不能将系统镜像描述为永久离线备份；原迁移源保留供恢复。

## StoreKit 本地交易测试

`uPic-iOS-StoreKit` / `uPic-macOS-StoreKit` 是独立 hosted test schemes；试用 UI 使用 `uPic-iOS-TrialUITests`。这些专用 schemes 的 Run action 选用本地 fixture，普通两端主 App Run schemes 不绑定测试商品或测试价格。两端各 15 项测试覆盖生产 `Entitlements` 的 7 天免费非消耗型试用、永久购买、恢复、退款、pending、共享 reader 和多订阅者生命周期。必须先通过严格 fixture 校验，失败即停止，不回退到真实购买；详情与重跑命令见 [StoreKit 测试说明](../Tests/StoreKit/README.md)，整体进度见 [工程与发行状态](STATUS.md)。Swift Package 的版本/试用/永久权益逻辑测试不依赖 StoreKitTest 服务。

## 上传生命周期

两端使用可拒绝重定向的普通 URLSession 文件上传。iOS 主 App 由用户操作触发 `BGContinuedProcessingTask`；分享扩展提示保持窗口打开。系统可能收回后台运行时间，不能承诺强制退出后继续上传。任务队列、确切请求 checkpoint、响应收据与“结果待确认”状态负责恢复，参见 [传输 ADR](adr/0003-native-transfer-lifecycle.md)。

App 和分享扩展使用 Xcode Copy Files 阶段，只复制十个官方插件的 `manifest.json`、`plugin.js` 与 `locales/*.json` 目录，不复制源码、测试和发行 ZIP。六个发行目标（两端主 App、两端分享扩展、macOS Finder Sync 扩展与 iOS 小组件扩展）均包含 [PrivacyInfo.xcprivacy](../Config/PrivacyInfo.xcprivacy)：文件 API 限于用户选择文件及本 App/App Group 文件，UserDefaults 仅存本应用试用时钟记录。用途代码依据 [Apple Required Reason API 文档](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons?language=objc)。商店隐私问卷仍需按最终发行版及图床数据流填写。

## App 图标

```sh
swift Scripts/generate-icons.swift
```

脚本仅使用 Apple 原生绘图和 PNG 编码 API，生成 `Apps/Shared/Assets.xcassets/AppIcon.appiconset`。包含一个不透明 iOS 1024 × 1024 图标，以及 macOS 16、32、128、256、512 点的 1x/2x 图标；macOS 图标保留外围透明边距。品牌形状与渐变来自仓库内的 `Brand/AppIcon-Master.png`，脚本只生成平台尺寸、macOS 遮罩与阴影，不重绘品牌、不访问网络。母版沿用旧版蓝色云朵与曲线箭头，来源和设计说明见 [品牌素材](../Brand/README.md)。同一环境重复生成应得到相同文件；不同系统图形框架的 PNG 编码可能变化。

## 插件开发与独立发行产物

维护 `OfficialPlugins/<插件>/plugin.mjs`、插件自己的协议模块和 `manifest.json`。厂商签名与响应解释属于对应插件；SDK 只提供通用加密、编码和校验工具。使用 ESM import/export 编写源码，构建时将实际引用的代码打包为独立 `plugin.js`；宿主仍执行 ABI 1 的两个同步 hook，不加载外部模块。首次安装或更新工具锁文件后先运行 `npm --prefix PluginSDK ci`，然后执行：

```sh
npm --prefix PluginSDK run build
npm --prefix PluginSDK run check
python3 PluginSDK/tests/reference-vectors.py
npm --prefix PluginSDK run package
```

生成目录是被 Git 忽略的 `OfficialPlugins/dist/`。每个 `.upicplugin` 是根目录直接包含 `manifest.json`、`plugin.js` 及声明的 `locales/*.json` 的 ZIP；`catalog.json` 记录各包版本和 ZIP SHA-256。固定 ZIP 时间戳和条目顺序保证相同输入可重复打包。版本来自各自 manifest，与 App 版本独立。

插件生命周期控制保存在本机。手动选择已安装且可信的版本会固定新任务版本并关闭自动更新；显式重新开启自动更新会解除固定。停用阻止新任务，并保留目标配置、安装包及已排队任务的固定版本；重新启用不会自动打开更新。这里没有物理删除插件包，旧版本仍用于完成和恢复既有任务。停用与撤销执行信任分开：撤销信任后，即使已有 prepared checkpoint，也不能发起新的网络传输或执行该版本。撤销更新来源只撤销未来更新的发布者授权。App 常驻运行时每 24 小时再次检查自动更新，不申请额外后台调度。

[插件产物工作流](../.github/workflows/plugin-artifacts.yml) 支持手动选择单个或全部官方插件：在测试通过后打包 `.upicplugin`，通过 `PluginSDK/scripts/update-metadata.mjs` 生成并校验明文 `{ id, version, packageURL, sha256 }` 更新 JSON 与 `updates/catalog.json`，上传为可下载的 Actions artifact；当显式勾选 `publish_to_r2=true` 时，按先 `.upicplugin` 后 `updates/<id>.json` 的顺序发布到 Cloudflare R2（默认关闭，不自动推送仓库或 npm）。

宿主的更新协议采用轻量的明文 **HTTPS + SHA-256** 机制（类似 Bob 插件工作流，无需 Ed25519 密钥对）：`manifest.json` 中可选的 `updateURL` 指向一个 HTTPS JSON 文件，直接返回 `{ "id": "…", "version": "…", "packageURL": "https://…", "sha256": "…" }`。`packageURL` 支持 **GitHub Releases**（宿主下载器安全跟随 HTTPS→HTTPS 重定向并阻断 `http://` 降级、凭据与私网地址）或 Cloudflare R2 / CDN 静态直链。十个官方插件（`1.0.0`）使用 `https://plugins.upic.svend.cc/updates/<id>.json` 与 `https://plugins.upic.svend.cc/updates/packages/<id>-<version>.upicplugin`。社区作者只需 `npm i -D @upic/plugin-sdk`、`upic-plugin-build`、`upic-plugin-package`，将 `.upicplugin` 上传至 GitHub Releases，并可选运行 `upic-plugin-update generate` 发布更新 JSON。首次本机信任时绑定 HTTPS `updateURL`；每次更新仍严格核对 SHA-256、包内 `id`/`version`/`updateURL`、协议兼容性与权限变更审查。运行契约与发布步骤见 [PluginSDK](../PluginSDK/README.md) 与 [更新发布](../PluginSDK/docs/UPDATES.md)。

正式发行的 Apple 签名凭据、App Store Connect 密钥和 Cloudflare R2 访问凭据须保存在受保护的发行环境或密钥服务中，不能进入仓库、测试 fixture、日志或下载产物；`@upic/plugin-sdk` 的 npm 发布工作流采用 GitHub OIDC Trusted Publishing，不需要长期保存的 npm Token。PR 检查与正式发行权限应分开。

## 签名和 iCloud 联调

权限声明共用 `iCloud.com.svend.uPic.ios` CloudKit 容器、`group.svend.uPic` App Group 和 `$(AppIdentifierPrefix)com.svend.uPic.shared` Keychain 组。需在 Apple Developer 账号内为 App 与扩展注册并授权能力，再生成匹配证书和 provisioning profile。Mac 与 iOS 使用不同 Bundle ID 可以共用容器，实际授权须以门户及设备运行结果为准。

Mac 自动签名及 SwiftData 的 Mac 与 iPhone 双向配置、凭据、历史与缩略图交付已实测验证。当前状态见 [工程与发行状态](STATUS.md)。

## CI

[持续集成工作流](../.github/workflows/ci.yml) 执行插件协议检查、Python 向量、全套 Swift 测试和两端未签名构建，并保留构建日志。它不安装签名证书、不发布 App，也不运行真实云账号测试。

截至 2026-10-02，[GitHub 官方 runner 清单](https://github.com/actions/runner-images)提供 `macos-26` arm64 runner，其[镜像说明](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md)列出 Xcode 26.6。工作流明确选择两者，并检查 Swift 6.2+、macOS/iOS/Simulator SDK 26+；缺少工具链会失败，不会跳过 Apple 构建。Node 固定为 24，使用 `npm ci` 安装锁定的开发工具；Apple 测试前也生成插件 ZIP，供真实 QuickJS 安装与执行测试使用。镜像更新后若移除固定 Xcode，应核查官方镜像再修改配置。工作流已在 GitHub Actions 远端持续运行并验证通过。

## 真实 iCloud 自动同步验证

使用 `uPic-macOS-CloudVerification` 和 `uPic-iOS-CloudVerification` 的明确用例（详见 [工程与发行状态](STATUS.md)）。这些测试仅在 `UPIC_LIVE_ICLOUD_TEST=1` 时运行，会使用当前登录的开发环境。每轮通过 `UPIC_LIVE_PROBE_ID` 指定一个新的共享 UUID，创建合成验证目标与历史，再用正常业务删除操作清理。R2 验收用例会上传一张极小 PNG 并保留成功历史；不购买商品、不输出真实密钥。必须按阶段顺序选择单个方法执行。

先在 Mac 运行迁移和自动导出用例，再在两台 iPhone 运行全新临时资料库接收用例。接收库没有旧 SQLite，也不读取 Keychain，完整配置只能从框架镜像到达。保存、改名、重启和删除测试分别验收；观察一次导出不等同于另一设备已收到。Debug 开关会关闭宿主自动恢复上传任务和 StoreKit 查询，Release 忽略。

正式发行前需要部署框架生成的 CloudKit schema，并验证生产 entitlement/profile。不要继续部署已废弃的 `credentialEnvelopeV1` 字段来代替新模型，也不要删除旧云区作为升级步骤。
