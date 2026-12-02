# uPic 原生重写方案建议稿

> 历史方案稿：其中独立 Keychain、手工 CloudKit 引擎及存储候选讨论已被 [ADR 0005](../adr/0005-native-persistence-and-automatic-sync.md) 取代。当前采用 SwiftData 与官方自动镜像，不再实现这些候选方案。

本方案采用一个公开 GitHub 主仓库和一个 Xcode 工程承载两端产品，共享业务实现，保留两个旧 App 的发布身份。App、PluginSDK 与官方插件均开源并同仓库维护，各自独立发布。优先验证跨设备配置与凭据同步、图床插件和持久化上传，再展开完整界面。已确认的产品要求以[首版产品规格](product-spec.md)为准，本文件保留技术方案、候选与取舍依据；未验证的引擎和存储选择不视为已接受 ADR。

2026 年 10 月 2 日已确认产品范围：以快速上传、获取链接、历史和自动化为主；同步配置、凭据、历史链接、文件元数据与压缩缩略图，原文件继续留在图床；最低系统为 **iOS 26 / macOS 26**。插件采用脚本逻辑与原生配置表单，受控共同 SDK、两端同包和目录外安装已接受，具体接口继续设计。首版删除历史不删除图床源文件。

## 工程与发布身份

推荐两个 App target：macOS 保留 `com.svend.uPic.macos`，iOS 保留 `com.svend.uPic.ios`。各自保留旧分享扩展 ID，按需增加新的系统扩展。两个 target 引用相同本地 Swift Package，共享模型、上传、插件、同步和可复用 SwiftUI 视图。

这不要求两个独立项目。Xcode 也支持一个 multiplatform target 并按平台配置设置；这里推荐两个薄 target，是因为现有上架身份、权限、扩展和发布节奏有差异，能让签名配置更清楚，不是因为单 target 技术上做不到。[Apple 多平台工程](https://developer.apple.com/documentation/xcode/configuring-a-multiplatform-app-target)

Apple 不允许已上传构建的 App 随意更换 Bundle ID，两个已存在的商店记录也不能合并成一个 universal purchase 记录。因此共用代码与合并购买记录要分开处理；保留旧身份最利于原位升级。[Bundle ID 限制](https://developer.apple.com/documentation/xcode/changing-the-bundle-identifier)、[跨平台购买与现有记录](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-platforms)

建议目录如下。最初用一个本地 Package 内的少量 target 建立真实模块，不为每个概念创建独立仓库。

```text
uPic-Next/
  uPic.xcodeproj
  Apps/
    macOS/
    iOS/
  Extensions/
    macOSShare/
    iOSShare/
  Packages/
    UPicKit/
      Sources/
        UPicDomain/
        UPicEngine/
        UPicStorage/
        UPicPluginRuntime/
        UPicUI/
      Tests/
  Plugins/
    Official/
  PluginSDK/
    Schema/
    Examples/
  Tests/
    Integration/
  docs/
```

作者已确认源码开源，App、PluginSDK 和官方插件统一主仓库。SDK 和每个官方插件有独立包版本、发布工作流和下载目录，单独升级不要求拆成独立 Git 仓库；第三方开发者可以使用发布好的 SDK 与模板在自己的仓库开发插件。以后只有实际维护或协作需求要求时才重新评估拆仓。

先完成新应用的模型和核心流程，再评估旧数据导入的适配成本；简单部分尽量纳入首版，复杂部分后置。迁移模块及测试目录在实际开展时添加，不预先决定整项延期。

## 原生体验

共同使用 SwiftUI 标准导航、Form、List、系统工具栏、sheet、alert、SF Symbols、动态字体与无障碍语义。使用系统外观和材料适配当前系统，避免自绘一套固定的 Apple 外观。平台专属行为通过小范围 AppKit/UIKit 适配实现。

| 平台 | 建议的主要体验 |
| --- | --- |
| macOS | 菜单栏快速上传；Finder 文件右键上传与系统分享上传；历史和上传目标放在标准窗口；Settings 使用系统设置场景；保留拖放、键盘、剪贴板和自动化入口 |
| iPhone | 历史、任务、上传目标的紧凑导航；PhotosPicker、文件导入、分享扩展；设置通过系统风格表单 |
| iPad | 同一 iOS target，按空间采用分栏导航，支持拖放、键盘和多窗口能力的渐进增强 |

作者已确认首版入口：Mac 菜单栏、拖放、粘贴／文件选择、截图上传、全局快捷键、Finder 选中文件后的右键上传及 Mac 系统分享菜单上传；iPhone／iPad 系统照片与文件选择、分享扩展；两端快捷指令。Finder 右键和 Mac 分享均为首版必需项，分别覆盖单文件与多文件批次，并复用同一上传核心。独立 CLI 与 AppleScript 专用接口后置，不作为首版验收项。界面布局和键盘行为仍通过原生原型验证。

Finder 右键入口先以原生 `NSServices` 为实现候选，声明支持的文件类型并接收系统提供的文件 URL；具体菜单位置和首次启用体验由 macOS 26 原型验证。Mac 分享使用独立 Share Extension，接收分享宿主实际提供的内容。Finder Sync 面向受管理的同步目录，官方明确它不是通用的 Finder 界面修改工具，不为添加上传菜单而默认监控整个文件系统。[Services 文件输入](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/SysServices/Articles/properties.html)、[Share Extension](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Share.html)、[Finder Sync 适用范围](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Finder.html)

菜单栏图标接收拖放等能力若 SwiftUI 场景不足，允许使用 NSStatusItem。无需为了“全部 SwiftUI”牺牲真实 Mac 操作；也不建议把 iPad 界面通过 Catalyst 直接当成 Mac 产品。具体屏幕结构待产品范围确定后制作可运行原型。[macOS HIG](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos)、[iOS HIG](https://developer.apple.com/design/human-interface-guidelines/designing-for-ios)

## 模块如何协作

```mermaid
flowchart TD
  UI[macOS 与 iOS 原生界面] --> Engine[上传引擎]
  Input[分享 拖放 照片 文件 自动化] --> Engine
  Engine --> Runtime[插件运行时]
  Engine --> Store[本地任务与历史]
  Runtime --> Transport[受控请求 文件传输与签名]
  Runtime --> Vault[凭据存储]
  Config[上传目标与偏好] --> Store
  Store <--> Sync[iCloud 同步]
  Vault <--> Keychain[iCloud 钥匙串]
  Runtime --> Catalog[插件安装与版本管理]
```

上传引擎的 Interface 只要求调用方提交文件与目标、观察任务和取消任务；不要求 UI 管理 token、URLSession、数据库事务或重试。插件运行时统一解释图床能力；持久化和同步藏在存储模块内部。通过这些真实变化点建立 Seam，并针对 Interface 验证行为。

## iCloud 同步

两个 App 属于同一开发团队时可以选择同一个 CloudKit 容器；主 Bundle ID 不需要相同。容器名与权限需在真实开发者后台核验后确定，不在设计稿中捏造已注册容器。[Apple 共享容器](https://help.apple.com/xcode/mac/current/en.lproj/devcae40ccb9.html)

建议区分三类数据：

| 数据 | 建议机制 | 用户可见行为 |
| --- | --- | --- |
| 上传目标、默认目标、模板、图片处理偏好、插件选择 | CloudKit 私有数据库与本地持久化 | 离线可修改，恢复网络后同步，可查看状态 |
| 令牌、密钥、密码 | 同步 Keychain item 与双方共同的 keychain access group | 配置到了而凭据未到时显示等待凭据；不误判配置损坏 |
| 文件访问授权、快捷键、窗口状态、正在上传的本地文件 | 设备本地 | 文件权限与本地待上传任务不跨设备复制执行 |

历史链接、文件元数据与压缩缩略图已确定同步，原文件继续留在图床。作者已接受历史链接与元数据默认长期保留；云端缩略图设置可调整的容量预算，超限优先清理旧小图，保留链接。用户要求的“配置全部同步”包含能让目标可用的凭据，不能只同步不敏感字段后宣称完成。设备专属状态不属于可移植配置，应在产品定义中明确。

作者接受的缩略图生成与获取方向如下，具体实现通过原型验证：

- 上传设备从实际上传的本地派生文件生成小图，上传成功后关联到历史记录，以小型资产参与 iCloud 同步，不需要再次下载原图。图片处理后的预览应与上传内容一致；生成失败不应将已成功上传标记为失败。非图片或不可解码文件显示文件类型图标。
- 其他设备按需获取已同步的小图并本地缓存。小图是上传时的预览，不证明远端对象仍然存在，也不随远端同名对象变化自动改写历史。
- 插件可以声明远端缩略图能力，用于旧记录或缺图时按需补充；插件负责图床特定的 URL、处理参数和鉴权，宿主负责请求及缓存。临时签名 URL 不当作永久历史地址。没有远端小图时先显示占位图，不为填满列表批量下载原文件。
- “由链接获取小图”需要区分服务端缩图与客户端下载后缩图；后者仍可能传输大量原图数据。不得统一给所有上传链接附加同一套缩图参数，不引入 uPic 中转服务器。

目前的官方资料支持将远端小图视为可选能力：Cloudflare 的示例架构由 R2 存储原图、Cloudflare Images 执行变换，需要额外配置，不能由“S3 兼容”推导出缩图能力；S.EE 当前上传响应列出访问链接和尺寸，但未声明缩略图字段，这不等于整个服务不存在缩略图功能。[Cloudflare R2 与图片处理架构](https://developers.cloudflare.com/reference-architecture/diagrams/content-delivery/optimizing-image-delivery-with-cloudflare-image-resizing-and-r2/)、[S.EE 上传契约](https://s.ee/docs/api/UploadFile/)

默认缩略图尺寸和容量由样本验证确定。新设备按需下载与云端保留范围是两个不同选择：清理本机缓存不删除云端副本；按容量清理云端旧小图会影响其他设备重新获取小图，但不删除上传记录或图床文件。实现时保存可区分的保留状态，防止后台补图把已按预算清理的旧小图不断重新上传。

Apple 支持 `kSecAttrSynchronizable` 和共同 access group，但真实签名、App ID prefix、钥匙串开启状态和可访问性组合仍须两端验收。Keychain 与 CloudKit 是独立同步通道，没有跨通道事务。[Keychain 同步](https://developer.apple.com/documentation/security/ksecattrsynchronizable)、[跨 App 共享 Keychain](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)

建议每次凭据轮换创建新的凭据版本引用，配置 revision 指向对应版本。只有配置与它引用的凭据均到齐才启用该 revision；不能用新 endpoint 配旧 secret，也不能通过回滚插件恢复已撤销凭据。钥匙串关闭时保留配置，解释凭据尚不可用并允许用户自行补全；不得悄悄把 secret 放进普通配置记录作替代。

同步语义建议：

- 独立目标用独立稳定 UUID，不把全列表放进一个云端值。
- 目标的 endpoint、bucket、凭据引用作为一致的配置 revision；同一目标并发修改保留冲突副本供恢复，不静默拼接成不可用配置。互不关联目标的修改应并存。
- 删除需有可识别的删除状态和版本，离线旧设备回归不能复活数据；定义删除保留和旧客户端重新同步策略后再实现回收。
- 本地变更、待发送状态、云端记录版本和同步引擎状态持久化；成功是服务器确认或成功拉取，不是本地 save 返回。
- 明确无账户、账户切换、空间不足、限流、暂时离线、凭据待到达、插件未安装等状态。账户切换先隔离旧账户数据和待同步队列，不能把旧账户内容自动上传到新账户。
- 云同步不提供“几秒内必达”的承诺；普通上传在已具备本地配置时不依赖云在线。

技术候选比较：

| 候选 | 适合点 | 代价与限制 |
| --- | --- | --- |
| SwiftData 自动 CloudKit | 最少同步胶水，原生模型接入快 | schema 与自动同步约束；细粒度冲突和可解释状态需先验证 |
| Core Data 自动 CloudKit | 原生持久化、成熟迁移机制 | 自动镜像策略仍需按需求验证，不等于零同步设计 |
| 本地 Core Data 加 CKSyncEngine | 显式记录、冲突、删除和诊断适合本产品 | 应用负责映射、事务、状态持久化和冲突实现，代码更多 |

目前倾向第三种，用一份同步实现支撑两端；先以小型真机验证决定，不同时在同一份数据上运行自动镜像和 CKSyncEngine。SwiftData 使用 CloudKit 时有 unique 等 schema 限制；CKSyncEngine 负责调度传输，应用仍负责本地存储和冲突语义。[SwiftData 同步规则](https://developer.apple.com/documentation/swiftdata/syncing-model-data-across-a-persons-devices)、[CKSyncEngine](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5)、[Apple 同步示例](https://github.com/apple/sample-cloudkit-sync-engine)

## 插件的能力与更新

“所有图床走插件”定义为：官方和第三方接入相同的插件模型、版本管理、表单和调用 Interface，UI 不再按 provider enum 分派。作者接受脚本通过共同 SDK 使用授权能力，并允许官方目录与插件包／URL 手动安装并存，见[已接受决策](../adr/0001-portable-script-plugins.md)。参考包括 [Magpie 调查](../research/magpie-plugin-study.md)及 [Bob 与职责划分](../research/bob-and-plugin-responsibilities.md)。新接口按新的产品需求设计，不沿用旧 uPic 的模块边界。

首批官方插件确定为 S3 兼容（Cloudflare R2、Amazon S3、MinIO 等）、阿里云 OSS、腾讯 COS、七牛云、S.EE、Imgur（作者原文“ImageUr”，暂按 Imgur 理解）。S3 插件共用协议逻辑，并允许各服务所需的 endpoint、region、寻址方式与访问域名配置；不因此承诺各服务高级能力完全相同。自建服务或小众 API 通过插件接入，不再设独立“自定义图床”类型，也不要求用户在主 App 内编辑通用 HTTP 模板。所有插件仍可通过原生表单提供必要的服务配置。

App Review 2.5.2 限制下载执行改变功能的代码，4.7 为部分插件等软件提供有条件的路径，并对暴露原生能力、权限和软件目录提出要求。应以具体最小插件样例确认可发行路径。Magpie 的桌面插件不能证明相同方案已经符合 iOS App Store 要求，也不能据此反推脚本路线一律禁止。[Apple App Review 2.5.2 与 4.7](https://developer.apple.com/app-store/review/guidelines/)

插件提供 manifest、配置表单 schema、JavaScript hooks、图标和本地化。脚本负责图床协议、请求准备、签名组合和结果解释；uPic 提供网络、密码学、文件引用、凭据操作和插件自身状态，并负责持久化任务与后台传输。开发者可用 TypeScript，发布为打包后的 JavaScript；不把桌面 Node/Bun 全部能力作为两端共同契约。

宿主负责 HTTP/TLS 执行与 SHA/HMAC 等通用计算，插件决定请求和供应商签名规则。常用供应商协议可封装为独立版本的 JS 工具库，与插件打包交付，避免服务规则改变必须更新 App。重试预算与状态由宿主管理，是否幂等、如何重签或恢复分片由插件说明；不承诺任意服务都支持后台恢复。

上述职责划分已获作者接受，见 [ADR 0002](../adr/0002-host-capabilities-plugin-protocols.md)。具体函数与运行时尚未固定。

| 能独立升级的内容 | 仍需更新 App 的内容 |
| --- | --- |
| 表单、请求和解析代码、多步协议逻辑、配置转换、已有密码学能力可组合出的签名变化 | 现有 SDK 无法提供的新系统能力、密码学原语或运行时特性 |
| 使用同一 SDK 的新图床支持包 | 新的原生扩展能力或新的脚本执行器 |

同一个插件包在两端运行。实际大文件上传使用宿主执行的请求，插件 hooks 分阶段执行；进程终止后从持久化任务恢复，不把整次上传绑定在一个长期存活的 JS Promise 上。优先用首批插件中的 S3 签名 PUT、S.EE multipart 和七牛上传凭证流程验证契约，各流程仍需按当前官方协议和真实服务验收。

建议包契约包含稳定 plugin ID、publisher、版本、配置 schema 版本、运行时兼容范围、支持平台、上传能力、请求域名与权限、升级来源、摘要和可验证发布签名。官方插件不应通过特殊通道绕过这些限制。

插件生命周期必须覆盖：安装校验、配置验证、暂存升级、兼容转换、原子切换、失败回退和卸载。升级扩展域名、凭据权限或破坏配置兼容性时需重新获得用户许可。摘要只能检验完整性，发布者身份需由可信签名或明确的用户信任决定。

作者已接受升级默认值：官方插件自动升级；第三方插件提示更新，用户可为单个插件开启自动升级。自动升级不绕过新增权限或破坏配置兼容性的确认，运行中的任务继续使用固定的原版本。新设备自动补齐官方插件；第三方插件同步配置、来源与所需版本，在新设备首次安装／执行前确认发布者与权限，支持批量确认。

建议插件按授权目标和当前上传文件获取能力，不枚举全部 Keychain 或用户磁盘。HTTP 跳转、可变 endpoint、私有网络和 Authorization 转发也要遵循权限范围，不能只验证初始 URL。脚本可以表达条件和循环，但运行时需要可验证的时间、内存与宿主调用预算；不开放 shell 或任意子进程作为默认共同能力。日志过滤 token、Cookie、签名参数和预签名 URL 查询。

JavaScriptCore 是运行时候选，其公开 JSExport 和 Promise 可支持桥接；独立 JSContext 不等于硬资源隔离。需验证死循环中止、内存膨胀和宿主请求取消，再确定引擎。不能把 WebKit 私有执行时间限制接口当成公开 SDK。

同步的是插件选择和所需兼容版本；每台设备仍独立校验包和权限后安装。缺失、撤回、不兼容的插件保留目标配置并显示修复入口。云端数据本身不能授权在另一台设备执行下载代码。上传中的任务固定插件版本和配置 revision，更新不能改变正在执行的请求。

默认共同能力不包含系统命令或完整 Node。作者已接受目录外安装、新设备首次信任与升级授权策略；发布者签名、包验证和本机授权记录的具体机制仍需细化，不能将允许第三方来源理解为允许绕过权限检查。

## 上传可靠性

输入先安全取得并暂存文件，再创建持久化任务。内存中传递文件引用和元数据，大文件不默认完整读成 Data。作者已接受图片默认保持原格式、尺寸与质量，其他文件按插件限制原样上传；压缩、缩放、HEIC 转 JPEG、移除位置等元数据作为按目标保存的可选预设。处理产生明确派生文件，不修改用户原文件，不静默丢弃动画等内容；首版不做视频转码或图片编辑器。

作者已接受选定目标后直接上传，缺少目标或配置时才补全。Mac 成功后默认复制所选格式（URL、Markdown、HTML 或自定义文本模板），iOS 提供复制／分享按钮；批次可按输入顺序合并成功链接并单独展示失败项，快捷指令返回结果交由调用方处理。

任务状态至少区分等待、准备、上传、成功、可重试失败、取消、结果待确认。以文件和协议能力决定后台支持；不是所有需要多步认证或短时签名的图床都能无条件在 iOS 后台完成。

网络中断时不能一律重发：服务端可能已接收文件但响应丢失。对支持稳定 object key 或幂等标识的图床，重试复用同一个标识；不具备幂等能力时保留“结果待确认”，让用户决定是否再次上传。取消本地请求也不能保证远端文件不存在。

成功结果保留访问 URL 和可获得的远端对象标识；旧 iOS 历史缺这些信息时仅保留已有链接，不推造对象归属。作者已确认首版删除上传记录及其关联缩略图，并向其他设备同步删除，不请求删除远端文件，也不提供单独的远端删除动作。

分享扩展使用 NSItemProvider 获取授权范围内的内容并写入 App Group 暂存。需要后台传输时使用文件支持的 URLSession，主 App 与各扩展使用不同 session identifier，并处理系统回调和进程间数据一致性。不能依赖旧版启动主 App 的技巧。[Apple 扩展后台传输](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionScenarios.html)

## 旧数据导入与购买权益

作者澄清旧数据导入仍希望提供：先以新应用为主，若导入简单、成本低则尽量一起完成，复杂部分再后置。新模型稳定后按数据类型和来源评估，以可验证的简单映射优先纳入首版，不将整项预先延期，也不以补齐所有旧格式阻塞新应用。新版初始化仍须保护现有旧数据，不能覆盖或清理旧存储。

实际开展导入时，两端各自只读解析旧格式，生成可预览、可重试的导入结果、来源映射与新数据。覆盖可识别的配置、凭据、默认目标、输出模板与历史；尚无对应插件的服务保留待接入配置和历史。导入具备可重入标记、崩溃恢复和计数校验；成功前保留旧数据，不能只因一个标记写入就删除旧存储。备份和诊断也必须妥善保护其中的凭据。不发明缺失的图床归属或远端对象标识；SM.MS 与 S.EE、微博等发生过服务变化的配置需单独验证。

旧购买权益与数据导入分别处理，延后导入不代表取消已购权益。最低系统已确定为 iOS 26 / macOS 26，使用更早系统的旧用户不在本次新版支持范围内。新商业模式已经确定，旧权益的具体映射及上架配置需在发布前核验；同一 iCloud 账户不等于自动拥有两个独立商店记录的购买权益。

## 已确认的收费与试用

作者已接受两端免费下载、主动开始 14 天完整试用、永久 Pro 内购解锁；首版不提供订阅。试用涵盖完整上传、插件、同步、批量与自动化。具体价格、跨平台购买范围和商店商品配置仍待后续确认，见[设计决策树](decision-tree.md)和[收费调查](../research/monetization-study.md)。

试用不自动续费或扣费；到期保留配置和历史，允许浏览、复制与导出已有历史，新上传需要 Pro，已开始的任务不因到期中断。付费提供完整的上传、同步与插件体验，不按图床数量拆分收费。原 Mac 付费用户和旧 iOS Pro 分别通过可验证商店凭证承接权益。两个旧商店记录的跨端购买范围与实现单独核验，不因配置在 iCloud 到达就授予购买权益。

## 实施顺序与完成标准

| 阶段 | 交付 | 必须证明 |
| --- | --- | --- |
| 产品边界 | 第一轮问题与后续必要决策，形成接受的设计 | 插件能力、同步数据、最低系统和发行路径一致 |
| 可行性验证 | 两个薄 App target；共享配置、凭据与一个上传路径；最小可安装插件 | Mac 与 iPhone 真机互通；App Group、Keychain、CloudKit 和插件分发路线可行 |
| 共享核心 | 本地持久化、任务队列、三种代表图床、历史与缩略图 | 并发取消不串任务，断网和重启不丢状态，跨设备历史和容量清理符合已确认行为 |
| 原生产品 | 两端主要界面与系统入口 | 用户能从真实分享、拖放、照片、文件和自动化入口完成上传 |
| 发布准备 | 官方插件覆盖、旧购买验证、构建流水线 | 首版入口、六个官方插件与两端同步验收通过；明确延后项；原位升级不覆盖旧数据 |
| 条件纳入首版 | 可预览、可重试的旧数据导入 | 新模型稳定后评估简单映射并尽量纳入；复杂部分后置；对实际交付的导入验证重复执行、部分失败及待接入插件 |

按阶段执行的具体样例、证据与限制记录见[实施计划](implementation-plan.md)。

验证矩阵必须包括：

- 同一账户两端创建、修改、删除到零项；离线并发修改与回归；缺凭据、iCloud 关闭、账户切换、空间不足。
- 插件安装、独立升级、权限扩大、不兼容、签名错误、回退、缺包和上传过程中升级；新设备官方插件补齐与第三方首次授权。
- 批次、单个取消、大小边界、签名过期、响应丢失、App/扩展终止、重启恢复、无法再访问源文件。
- 历史长期保留、缩略图按需下载、云端预算清理、本机缓存清理与同步删除；清理旧小图不触发重复上传。
- 原位升级保护旧存储，旧购买权益单独验证。对评估后纳入版本的导入范围，补充旧格式、重名和 ID 冲突、损坏记录、重复导入、部分失败与模板方言验证。
- 14 天试用主动开始、到期限制、购买与恢复、退款后的权益变化、旧用户升级；未购买仍可读取已有历史，已开始的上传不因试用到期中断。
- 真实平台交互、VoiceOver、动态字体、键盘、深浅色与系统文件授权；不能只以截图或单元测试作通过标准。
- Mac Finder 真实右键菜单与系统分享分别验收；分享覆盖 Finder 和其他支持系统分享的 App，包含单文件、多文件、主 App 未运行时的交接、扩展结束及不可用文件。

本轮没有创建 App、注册云容器、修改签名或发布插件。上述为下一阶段可执行的设计与验证计划，不是功能已完成的声明。
