# App Store Connect 配置与商业化验收

当前构建与上线记录见[工程与发行状态](../STATUS.md)。内置插件、在线更新、目录和 SDK 的触发条件与验收顺序见[应用与插件发布手册](app-and-plugins.md)。

本文对应 uPic 2.0 的 **7 天 Apple 免费试用 + 非消耗型永久 Pro** 商业化配置方案（不创建订阅，不自动续费）。以下商品 ID、Bundle ID、App Group 与 CloudKit 容器记录均已与 App Store Connect 实际配置核对，供正式提审前复核。

| 实际商品 | 当前配置 |
| --- | --- |
| iOS `com.svend.uPic.ios.trial7` | 非消耗型，全地区零价格，中英文 7 天体验名称，无家庭共享 |
| macOS `com.svend.uPic.macos.trial7` | 非消耗型，全地区零价格，中英文 7 天体验名称，无家庭共享 |
| iOS `com.svend.uPic.ios.pro` | 非消耗型，美区 US$4.99／中国大陆 ¥28（国区定向定价），无家庭共享 |
| macOS `com.svend.uPic.macos.pro` | 非消耗型，美区 US$7.99／中国大陆 ¥48（国区定向定价），无家庭共享 |

四个内购商品的双语元数据、价格计划、审核备注与未裁剪购买页截图均已随 2.0.0 通过审核并正式上线（macOS / iOS 2.0.0 均已 `可分发`）。

## 1. 核对工程对应的 App 身份

| 项目 | macOS | iOS / iPadOS |
| --- | --- | --- |
| 主 App Bundle ID | `com.svend.uPic.macos` | `com.svend.uPic.ios` |
| 分享扩展 Bundle ID | `com.svend.uPic.macos.uPicShareExtension` | `com.svend.uPic.ios.share` |
| Finder Sync 扩展 / 小组件扩展 | `com.svend.uPic.macos.FinderExtension` | `com.svend.uPic.ios.widgets` |
| 永久 Pro 商品 ID | `com.svend.uPic.macos.pro` | `com.svend.uPic.ios.pro` |
| 新增免费试用商品 ID | `com.svend.uPic.macos.trial7` | `com.svend.uPic.ios.trial7` |
| 市场版本 / Build | 以归档和 macOS 提交记录为准 | 以归档和 iOS 提交记录为准 |
| 最低系统 | macOS 26 | iOS / iPadOS 26 |

项目团队为 `W863J6W8DZ`，两端共享 App Group `group.svend.uPic` 和 CloudKit 容器 `iCloud.com.svend.uPic.ios`。现有 Keychain access group 使用 `$(AppIdentifierPrefix)com.svend.uPic.shared`；发行 profile 中的实际 App ID Prefix 以开发者后台为准，不能只把 Team ID 拼进去。

在 App Store Connect → **Apps** 核对分别绑定这两个主 Bundle ID 的记录；已有则沿用，没有则用已注册的对应 Bundle ID 创建 App 记录。不能只凭 Developer portal 有 App ID 认定商店记录已存在。两个平台的记录和商品相互独立：iOS Pro 覆盖 iPhone / iPad，macOS Pro 覆盖 Mac；当前方案不承诺跨平台买一次通用，iCloud 同步配置也不是购买证明。

本次按用户确认的“开发版无已发行用户”处理，不迁移或保留开发期14天计时，也不把旧用户迁移作为本次发行前提。代码仍识别同一商品的有效永久交易，以及已验证的 Mac 生产环境原始 `1.x` 获取权益；只有明确将2.0作为已发行 App 的升级时，才按真实记录验证这条兼容路径。原项目记录和 Apple sandbox 的 `originalAppVersion` 固定值不证明本次存在旧付费用户。相关机制见[原有商业化调查](../research/monetization-study.md)和[Apple 的商业模式变更方案](https://developer.apple.com/documentation/storekit/supporting-business-model-changes-by-using-the-app-transaction)。

## 2. 创建两个免费试用商品

对每个 App：**Apps → 对应 App → Monetization → In-App Purchases → ＋**。类型选 **Non-Consumable / 非消耗型**，不要选 Consumable、Non-Renewing Subscription 或 Auto-Renewable Subscription。

| 字段 | macOS | iOS / iPadOS |
| --- | --- | --- |
| Reference Name / 参考名称 | `uPic macOS - 7-day Trial` | `uPic iOS - 7-day Trial` |
| Product ID / 商品 ID | `com.svend.uPic.macos.trial7` | `com.svend.uPic.ios.trial7` |
| Type / 类型 | Non-Consumable | Non-Consumable |
| Price / 价格 | 免费，Price Tier 0 | 免费，Price Tier 0 |
| Family Sharing / 家庭共享 | 不开启 | 不开启 |
| Availability / 可用地区 | 与对应 App 的发行地区一致 | 与对应 App 的发行地区一致 |

添加 English (U.S.) 和简体中文本地化：

| 字段 | English (U.S.) | 简体中文 |
| --- | --- | --- |
| Display Name | `7-day Trial` | `7 天试用` |
| Description | `Try uploads for 7 days. No auto-renewal.` | `完整体验上传 7 天，无自动续费或扣费。` |

英文名称遵守 Apple 的 `XX-day Trial` 命名，中文采用对应翻译，应用内也必须明确显示 7 天、到期限制及永久解锁实际价格。参考名称不是用户看到的名称。以上显示名均不超过 30 字符，描述不超过 45 字符。[创建非消耗型商品](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/create-consumable-or-non-consumable-in-app-purchases/)、[字段与本地化限制](https://developer.apple.com/help/app-store-connect/reference/in-app-purchases-and-subscriptions/in-app-purchase-information)

打开商品的 **Price Schedule → Add Pricing**，选择基准地区及 **0 / 免费** 的价格点；如果菜单只显示常见档位，展开 **See Additional Prices**。最终复核所有开放地区均为零价格，不设后续收费调价。永久 Pro 是另一个商品，绝不能给试用商品设置第 8 天开始收费的计划。[设置内购价格](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/set-a-price-for-an-in-app-purchase/)

Apple 的非订阅限时试用使用零价格非消耗型商品。非消耗型交易本身没有 7 天自动到期字段；应用依据已验证的原始获取时间计算 7 × 24 小时，到期限制新上传。恢复交易、重装或另一台同平台设备使用时，不能重新计时。该商品不自动产生永久 Pro，也不会自动转为付费。[App Review 3.1.1](https://developer.apple.com/app-store/review/guidelines/#in-app-purchase)

商品 ID 和商品类型创建后不可改。若后台已有相同 ID，先核对类型与价格，直接补全该记录；若类型错误，不要删除后假定能够复用原 ID，先解决商店记录与代码合同的不一致。[查看和编辑内购信息](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/view-and-edit-in-app-purchase-information)

## 3. 核实永久 Pro 商品

| 字段 | macOS | iOS / iPadOS |
| --- | --- | --- |
| Product ID | `com.svend.uPic.macos.pro` | **沿用** `com.svend.uPic.ios.pro` |
| Type | Non-Consumable | Non-Consumable |
| Reference Name（建议） | `uPic Mac - Permanent Pro` | `uPic iOS - Permanent Pro` |
| English Display Name | `uPic Pro` | `uPic Pro` |
| English Description | `Permanent upload access on Mac.` | `Permanent upload access on iPhone and iPad.` |
| 简体中文 Display Name | `uPic Pro` | `uPic Pro` |
| 简体中文 Description | `永久解锁 Mac 上传功能，不自动续费。` | `永久解锁 iPhone 和 iPad 上传功能。` |

已实际核对 iOS 现有 Pro 为非消耗型、已获批，2.0 调整为美区 US$4.99（iOS 主 App 当前上架除中国大陆外的 174 个地区）；新 Mac Pro 配置为美区 US$7.99／中国大陆 ¥48（macOS 主 App 上架全部 175 个地区）。**本地 fixture 的 `0.01` 是测试哨兵价格，不是实际商品价格。** 应用从 StoreKit 获取本地化价格，不硬编码金额；正式发布前若再次调整商业定价，须另行更新后台及验收截图。

新建商品默认不主动开启家庭共享；若旧 Pro 已开启，保留其承诺并验收共享与撤销，Apple 不允许开启后再关闭。[家庭共享](https://developer.apple.com/documentation/storekit/supporting-family-sharing-in-your-app)

两端 App 下载价格按新方案设置为免费；若实际更新的是已发行的付费 Mac App，将价格变更与2.0正式发布协调。不要为了沙盒测试改变与本次发行无关的线上 App 下载价格。

## 4. 协议、截图和审核资料

1. Account Holder 在 **Business → Agreements** 核对 Paid Apps Agreement 已生效，完成必要银行和税务资料。内购商品的创建、定价、提交分别需要相应后台角色；设置价格及提交可使用 Account Holder / Admin / App Manager。免费 App 不意味着有付费内购时可以跳过该协议。[定价前提](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/set-a-price-for-an-in-app-purchase/)
2. 每个新商品上传 **App Review Screenshot**：使用最终发布构建的 Pro 面板截图，清楚展示 7 天、不自动扣费、到期仅限制新上传、永久 Pro 的真实本地化价格和恢复购买入口。截图按对应 App 支持的截图规格制作；不要用旧 14 天界面或 fixture 价格。
3. 商品 **Review Notes** 可填写下方文字。新 Mac 非消耗型商品与 2.0 App 版本一起提交；iOS 也建议把新试用与 2.0 同一审核提交。Apple 要求某一内购类型的首个商品随新 App 版本送审；已有获批同类型商品时，可单独提交后续商品。[提交内购审核](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase/)
4. 对应 App 版本也填写 **App Review Information** 的联系人及审核说明。上传服务需要外部账号时，提供仅用于审核、权限受限且可正常使用的测试存储配置，并在审核期间保持服务可用。秘密只填在后台审核资料，不提交到源码或截图。不要让审核者必须自费购买存储服务才能完成验收。
5. 新版双语官网、支持页与隐私政策已通过独立仓库 `uPic-Website` 部署至 `https://upic.svend.cc/`（中文：`/`、`/support/`、`/privacy/`；英文：`/en/`、`/en/support/`、`/en/privacy/`），并同步到应用内入口与 App Store Connect 的 Marketing / Support / Privacy Policy URL。应用隐私申报与加密出口合规在提交前按最终构建再核实一次。

支持 HTTP 上传地址的版本在两端 App Review Information 中附上 [ATS 例外说明](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowsarbitraryloads)。

```text
uPic and its share extension upload files to storage endpoints chosen by the user.
Self-hosted services such as MinIO and WebDAV may use HTTP with hostnames unknown at build time.
The user enters the endpoint, including the scheme. HTTP requests must match the configured
scheme, host and port. Uploads do not follow redirects. Plugin updates require HTTPS.
```

试用商品 Review Notes（两端替换对应商品 ID）：

```text
This is a zero-price non-consumable 7-day Trial under App Review Guideline 3.1.1.
The app starts the trial only after the user explicitly obtains this product.
The 7-day period is calculated from the verified original purchase date.
Restoring the product does not restart the trial. There is no automatic renewal
or automatic charge. After expiry, starting new uploads requires the separate
uPic Pro non-consumable product. Existing configuration and history remain
available, and uploads already admitted are not interrupted by trial expiry.
The Pro screen displays the localized permanent-unlock price before acquisition.
```

永久 Pro 商品 Review Notes：

```text
uPic Pro is a one-time non-consumable purchase, not a subscription. It permanently
enables new uploads on this app's platform. Users may purchase Pro directly
without first obtaining the free trial. Restore Purchases is available in the
Pro screen. Files upload directly to the user's configured storage service;
uPic does not provide file hosting or a paid storage quota.
```

只有本次明确升级已发行 App 时，才在审核说明中补充实际适用的旧购买兼容路径；新发行无需虚构旧用户或迁移场景。说明不能代替真实交易验收。

## 5. 开发者后台能力与发行签名

这部分位于 Apple Developer 的 Certificates, Identifiers & Profiles 和 CloudKit Console，不在内购商品页面设置。

| 身份 / 配置 | 发行前需核对的能力 |
| --- | --- |
| 两端主 App | 对应 Explicit App ID；App Groups、iCloud / CloudKit、Keychain Sharing、所需 Push Notifications；各自永久与试用商品属于正确的 App 记录 |
| 两端 Share Extension | 各自 Explicit App ID；相同 App Group、CloudKit 容器与合法 Keychain access group；发行 profile 授权与最终签名一致 |
| macOS Finder Sync Extension | 自己的 Explicit App ID、相同 App Group；独立 App Sandbox；仅用户选择文件的读取与 bookmark 权限 |
| iOS 小组件扩展 | 独立 App ID、相同 App Group 和 WidgetKit 扩展标识。通过共享快照读取数据，无需 CloudKit、共享钥匙串或推送权限。 |
| macOS App 与 Share Extension | App Sandbox 开启；必要文件授权及网络客户端 entitlement；没有测试专用 sandbox exception |
| iOS 主 App / Share Extension | 使用系统 iOS sandbox；保留 App Group 交接、后台传输能力及其 profile 授权；不能把 macOS entitlement 生搬到 iOS |

Mac 的 FinderSync 和 Share Extension 都随主 App 内嵌，不能另建 App Store 产品提交。分享由系统 `NSExtensionContext` / item providers 接收授权的文件表示并在回调有效期内复制；Finder Sync 读取当次原生选区的文件元数据，通过 App Group 单次收据唤起主 App 后台交接，主 App 在缺少授权时使用原生 Powerbox 并保存只读 security-scoped bookmark。Finder 不直接取得凭据或上传，也不是 File Provider 虚拟云盘。系统分享和 Finder Sync 是独立入口，都必须在**发行签名且 sandbox 开启**的构建中实测，不能只凭扩展出现在菜单中认定上传完成。

本地 Release 归档和 App Store 自动导出使用 Xcode `-allowProvisioningUpdates` 对现有 App 身份自动匹配发行签名，Mac / iOS 均可导出正式 `.pkg` / `.ipa`，并核验主 App 与所有扩展的严格签名、共享 App Group、App Sandbox、CloudKit Production 环境及无测试配置夹带。每次正式构建发布前须对当次导出包重新核验，当前状态见 [工程与发行状态](../STATUS.md)。

需要注意两项 macOS 扩展发行约束：
- 三个 macOS 产品目标需开启 `REGISTER_APP_GROUPS=YES`，确保自动注册 `group.svend.uPic` 授权到 provisioning profile。
- Finder Sync Extension 的 `Info.plist` 必须包含 `LSUIElement = true`，否则会被 App Store Connect 拒收；`verify_distribution.py` 已将该项纳入自动检查。

当前 `Scripts/package-macos-local.sh` 明确产出 Apple Development 签名的本机 DMG，不是 Mac App Store 归档。正式发行使用主 scheme 的 **Release Archive → Distribute App → App Store Connect**，核验主 App 和每个 appex 的 profile、签名、版本与 build number。保留源码 App Sandbox 设置，由正确的分发 profile 生成生产 entitlement；检查最终签名中的 APNs / CloudKit 环境，不能仅凭配置文件写着 `development` 或将 XML 文字改为 `production` 判定发行正确。Mac App Store 路径与官网 Developer ID 公证分发是不同渠道。

导出后使用仓库内的[发行核验脚本](../../Scripts/Validation/verify_distribution.py)，它只解包／核对，不安装、不上传，也不输出完整 profile：

```sh
python3 -B Scripts/Validation/verify_distribution.py \
  --mac-package /path/to/uPic.pkg --ios-package /path/to/uPic.ipa \
  --expected-build <BUILD_NUMBER> --output artifacts/distribution.json
```

仅检查一个平台时省略另一个 package 参数，报告会明确 `completeTwoPlatformDistribution: false`；单平台通过不代表两端完成。脚本要求有效签名和 profile 明确授权，而不是只看到 signed Sandbox / App Group 字样。

`iCloud.com.svend.uPic.ios` 的新版 SwiftData schema（`CD_NativeDestination`、`CD_NativeRecord`、`CD_NativePreferences` 及加密凭据字段）已部署至 CloudKit Production 环境，同时保留既有实体结构以维持向后兼容。[部署 CloudKit schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)

## 6. 真正接上商店的验收

先完成 Xcode 本地 StoreKit 试用、购买、恢复、撤销和期限边界测试，再使用 **没有选择 `.storekit` fixture** 的开发签名构建验证真实 sandbox 商品。商品至少补齐 ID、参考名、本地化名称和价格；元数据变更可能需要约 1 小时才进入 sandbox，未查到商品时先核对后台与环境，不改代码做本机免费兜底。[Apple sandbox 测试](https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox)

在 **Users and Access → Sandbox → ＋** 创建独立测试账号，邮箱不得是已有 Apple Account 或已购买商店内容的邮箱。开发签名 iOS 构建首次尝试购买后，在 **Settings → Developer → Sandbox Apple Account** 登录；macOS 在首次内购后按 **App Store → Settings** 的 Sandbox 登录入口使用测试账号，不退出整台设备的 iCloud 账号。[创建 Sandbox Apple Account](https://developer.apple.com/help/app-store-connect/test-in-app-purchases/create-a-sandbox-apple-account/)

两端各自记录以下结果；本地 fixture 通过与真实 sandbox 通过分别保存证据，不混为一个结果：

| 场景 | 需要观察到的实际结果 |
| --- | --- |
| 未取得任何商品 | 配置和历史可查看，试用未开始，上传不被本机旧计时解锁 |
| 首次取得 Trial | 系统商店确认免费商品；核验正确商品和 verified transaction；上传开放，期限源自原始交易日期 |
| 取消 / pending / 验证失败 | 不开始试用、不解锁；重复操作能继续，不吞掉错误或卡住 busy 状态 |
| 已有 Trial 的恢复 / 重装 / 同平台另一设备 | 恢复同一原始获取时间；不能重新获得 7 天；过期交易不解锁上传 |
| 不先试用，直接购买 Pro | 系统显示真实本地化价格；有效非消耗型交易永久解锁，没有到期时间 |
| 更换“媒体与购买项目”账户后查不到原交易 | 在同一台设备上，已验证的本人永久购买从上次验证起最多保留 30 天。检查主应用与分享扩展，重新启动或空恢复均不能延期。使用原购买账户恢复后应取消期限提示 |
| 明确退款或撤销 | 收到撤销或在交易历史中查到退款后，主应用和分享扩展均停止使用该购买的缓冲。另有有效试用时按原期限处理 |
| 暂时无法取得签名的应用信息 | 本机保留原验证时间。主应用和分享扩展暂停该笔购买的授权，下次进入前台或检查上传权限时重试。仅在验证通过、环境相同且仍在 30 天内时恢复 |
| 分享时购买缓存到期 | 即使共享快照刚刷新，也应提示打开 uPic 更新购买状态。主应用先自动查询，找不到原交易时再提示用原账户恢复购买。未购买和试用已结束各自显示对应的操作 |
| Pro 恢复 / 重装 / 同平台另一设备 | 相同商店账号恢复有效购买；没有购买时明确提示，无本机布尔值兜底 |
| Trial 或 Pro 撤销 | 对应资格取消；另一个有效商品仍按自己的资格生效 |
| 到期 / 前后台切换 / 分享和 Finder 启动 | 主 App、Share Extension、Finder 后台交接对资格有一致判断；已入队任务不中断，新的任务被正确拦截 |
| 实际升级已发行 App 时的旧购买（条件项） | 真实旧生产记录保留权益；沙盒固定原始版本不是旧 Mac 资格证据；本次无旧用户时不作为独立发行门槛 |

Apple sandbox 的订阅加速设置不适用于这个非消耗型试用。7 天是应用从交易日期计算的期限；期限到达、时钟异常等边界用本地测试覆盖，真实 sandbox 验证实际交易与恢复路径，不把“订阅 1 月等于 5 分钟”套到 trial 上。

2.1.3 Build 145 起，本机钥匙串分别记录最近一次本人永久购买验证时间和共享快照更新时间。试用、家庭共享、Mac 旧版资格、旧快照和其他 StoreKit 环境的交易不能开启缓冲。升级前已经切换账户且查不到交易的用户，需要先在“媒体与购买项目”登录购买时的 Apple 账户并恢复购买。无需更改 iCloud 账户。缓冲跟随本机，期间换用其他购买账户仍能使用。若原账户的退款尚未送达，缓冲最迟在上次验证后 30 天结束。

反复验收新用户路径时只在 **Sandbox** 清理指定测试账号的 Purchase History，或使用新的测试账号。清除本机 App 数据、钥匙串或 iCloud 配置不应重置真实试用；不能为测试去修改客户生产交易。[管理 Sandbox 购买历史](https://developer.apple.com/help/app-store-connect/test-in-app-purchases/manage-sandbox-apple-account-settings/)

最后上传发行 Archive，等处理完成后从 **TestFlight 实际安装**并重复主要商业化、分享、Finder 和生产 CloudKit 场景。TestFlight 内购属于 sandbox、不产生真实扣款；下载包上传成功不等于已处理、已分发或正式上架。若需控制 TestFlight 的 sandbox 购买账号，按 Apple 文档在专用测试设备操作 Media & Purchases，避免影响日常设备的商店内容。若明确升级已发行 Mac App，TestFlight不能证明旧生产获取身份，该条件项需单独证据。

## 7. 正式发行前检查项

1. 从 TestFlight 实测最新版构建，验收免费试用获取、永久购买、恢复购买、取消、系统分享扩展、Finder 扩展及生产 CloudKit 同步。
2. 核对每个内购商品的 App Review Screenshot 与实时价格、文案完全一致，并随 2.0 正式版本一并关联提交审核。
3. 正式发布前核对付费协议、银行／税务以及最终销售价格；协调 macOS 从付费下载切换为免费下载的发布时机。
4. 核对 App Privacy 申报、加密出口合规与私有审核测试存储配置可用性（凭据仅填写在 App Store Connect 私有审核备注中，绝不入库源码）。
5. 正式审核通过后按计划手动发布。

对当前未核实的后台项目不宣称已经接通。工程侧在商品不可用时应明确说明并允许重试、恢复购买；不能绕过 Apple 交易发放免费试用，也不能用测试开关将不完整后台伪装为正式可用。
