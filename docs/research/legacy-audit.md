# uPic 旧项目与 mist 调查

本调查为两端重写建立源码基线，覆盖现有功能、发布身份、上传实现、持久化、同步、插件和迁移。最重要的发现是：两端保留各自 Bundle ID 与共享新工程并不冲突；旧 macOS 没有复用 UPicCore，两端的数据格式和功能入口也没有统一。

研究日期为 2026 年 10 月 1 日。三个旧项目仅作只读检查，没有运行 App、访问用户实际数据库、读取运行时凭据、上传文件或连接商店后台。公网服务是否仍可用需要后续专项验收。

## 版本与证据范围

| 项目 | 本地基线 | 现状 |
| --- | --- | --- |
| macOS uPic | develop，`5d6b01949823223255acbec4bde94ec53a2669ed` | 干净；2026 年 6 月 12 日提交主题为 released 1.4.9 |
| iOS uPic | master，`c9d7a8aa194796fbbca9fbd1d171797d754309dc` | 工作区 293 个变更路径，主要为删除；全部源码调查读取 Git HEAD |
| UPicCore 当前 checkout | next，`d9d643f26b3ac3811da9838723855b7f4937d66a` | 干净；SwiftData 实验线，不能认定已发布 |
| UPicCore 本地远程跟踪引用 | origin/master，`7c43c15ea3b3d9c2f50e7b21b1f18f941261822a` | 老架构对照；没有 fetch，不能据此声称是当前远端最新版 |
| UPicCore 标签 0.0.40 | `c776e22c245e4d09eb919fa85e4b4b3bb5834181` | 与上述 master HEAD 不同；iOS 未见可确认解析版本的锁文件 |
| mist | `42dd7f38c0cdbcc7206b574e7b62bcd9fc3e1fd1` | 从用户提供的公开仓库浅克隆，只读审阅，无执行 |

下文的 `iOS HEAD:path:line` 和 `Core master:path:line` 表示 Git 对象中的行号，不是当前工作区文件。可以在相应仓库通过 `git show HEAD:path` 或 `git show origin/master:path` 复查。未给不存在的工作区文件制造链接。

## 发布身份与工程

| 项目 | macOS | iOS 与 iPadOS |
| --- | --- | --- |
| 主 App Bundle ID | `com.svend.uPic.macos` | `com.svend.uPic.ios` |
| 分享扩展 Bundle ID | `com.svend.uPic.macos.uPicShareExtension` | `com.svend.uPic.ios.share` |
| 工程中的 Team | `W863J6W8DZ` | `W863J6W8DZ` |
| 工程版本 | 1.4.9，build 39 | 1.4.5，build 73 |
| 当前 target 下限 | macOS 13 | iOS 13，支持 iPhone 和 iPad |
| 主要 UI | AppKit、Storyboard、XIB、手工 NSView | UIKit、Storyboard、自定义 View |
| 共享容器 | `group.svend.uPic` | `group.svend.uPic` |
| 云配置 | 未见 iCloud entitlement 或实现 | 独立 iCloud 容器与 KVS entitlement |
| 上传核心 | App 内自有 uploader，未引用 UPicCore | 通过 SPM 引用 UPicCore master 分支 |

证据：[macOS 工程](/Users/svend/Develop/Workspace/Mine/uPic/uPic.xcodeproj/project.pbxproj:1370)、[macOS entitlements](</Users/svend/Develop/Workspace/Mine/uPic/uPic/Supporting Files/uPic.entitlements:5>)；`iOS HEAD:uPic.xcodeproj/project.pbxproj:1237`、`:1247`、`:1307`、`:1390`，`iOS HEAD:uPic/uPic.entitlements:7`。

macOS README 以 App Store 为最新发布渠道，其他渠道停留在 v0.21.1。旧 ReleaseTutorial 的 Sparkle 说明与当前依赖不一致，不能当作现行发布流程。iOS 有 Pro 购买与恢复逻辑，重写需保留旧购买权益的识别路径。这里没有验证商店实际版本、付费状态、签名证书或开发者后台容器权限。

证据：[macOS README](/Users/svend/Develop/Workspace/Mine/uPic/README-cn.md:36)；购买与恢复见 `iOS HEAD:uPic/Controller/Purchase/PurchaseViewController.swift:241`；Pro 限制见 `iOS HEAD:uPic/Extension/UPicCoreExtension.swift:18`。

## 用户功能清单

| 能力 | macOS 已见实现 | iOS 已见实现 |
| --- | --- | --- |
| 文件上传 | 文件、目录递归、批次 | 系统文件选择器，多选，多种文件类型 |
| 图片输入 | 剪贴板、拖放、浏览器图片、截图 | 自建 PhotoKit 相册，照片与视频，最多 9 项；图片拖放 |
| 系统入口 | 菜单栏、快捷键、Share Extension、URL Scheme、CLI、AppleScript | Share Extension、URL Scheme、桌面长按 Upload |
| 上传体验 | 进度、取消、自动复制、图片压缩 | 进度 banner、取消、上传前确认和改名、HEIC 转 JPEG |
| 历史 | 缩略图和表格、预览、复制、本地清空 | 日期分组网格、详情、复制、分享 URL、远端视频播放、本地删除 |
| 输出 | URL、HTML、Markdown、UBB、自定义模板、URL 编码 | 同类格式，自定义模板语法与 Mac 不一致 |
| 配置管理 | 多上传目标、默认目标、导入导出 | 多上传目标、默认目标、配色、手动 iCloud 上传下载 |
| 其他 | 开机启动、日志导出 | Pro 内购与恢复、反馈可附加日志 |

没有找到 iOS Siri、Intents 或 App Intents 实现；图标长按入口不等于快捷指令。也没有找到完整远端文件浏览、移动或删除功能。旧版“删除历史”是本地操作。

证据：[Mac 菜单](/Users/svend/Develop/Workspace/Mine/uPic/uPic/StatusMenuController.swift:62)、[Mac 上传入口](/Users/svend/Develop/Workspace/Mine/uPic/uPic/AppDelegate.swift:438)、[CLI](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Cli/Cli.swift:32)、[Scheme](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Extensions/URLSchemeExt.swift:14)；`iOS HEAD:uPic/Controller/History/HistoryRecordViewController.swift:149` 的文件入口及 `:417` 的拖放、`iOS HEAD:uPic/Controller/PictureViewer/PictureViewerController.swift:379` 的照片数量限制。

外部兼容契约需要专门测试：Mac 的 `uPic://files?...`、`uPic://url?...`，CLI 的 `-u/--upload`、`-o/--output`、`-s/--slient`（旧拼写）、`-h/--help`，以及 AppleScript 转发。不能在重写时静默改变行为或误上传本地路径。

## 图床与插件现状

两端都是编译时写死的类型与分派。新增图床需要改上传代码、配置类型和专属 UI；没有插件安装、包签名、独立版本或升级机制。

| 图床类别 | 认证与协议 | 重写需考虑 |
| --- | --- | --- |
| 阿里云 OSS | PUT，客户端签名 | 区域、bucket、访问密钥、路径、域名与后缀 |
| 腾讯 COS | PUT，COS 签名 | secretId、secretKey、规范化请求 |
| 百度 BOS | multipart，policy 签名 | 不应假设与 S3 完全相同 |
| 七牛 KODO | multipart，生成 upload token | 上传区域、token 时效、访问域名 |
| 又拍云 USS | PUT，operator/password 签名 | 凭据与路径规范化 |
| S3 compatible | SotoS3 PutObject | 自定义 endpoint、region、ACL；不同厂商需分别验收 |
| GitHub | Contents API PUT，base64 | owner、repo、branch、token，文件大小限制与覆盖语义 |
| Gitee | Contents API POST，base64 | API 与 token 注入方式不同 |
| Imgur | Client-ID、multipart | 旧实现 10 MiB 限制，当前服务能力待复查 |
| SM.MS | Core/iOS 线仍为 smms.app | 不应与 Mac 新服务直接合并迁移 |
| S.EE | Mac 的 SmmsUploader 已换 S.EE 地址 | 沿用旧类型名不代表 token 和 API 完全兼容 |
| 微博 | 用户名密码或 Cookie | 老分支存在，UPicCore next 已移除；是否恢复需产品和服务验证 |
| Custom | POST/PUT、header/body、multipart 或 JSON base64、结果路径 | 是声明式接入雏形，但还不是可安装插件 |

Mac 的 enum 有 12 类，SM.MS/S.EE 占用同一个历史类型。Core master 有 12 类，next 去掉微博后为 11 类。不能将上表行数当作某个版本的图床计数。

集中证据：[Mac 类型](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Models/HostType.swift:11)、[Mac S.EE 上传](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Models/Smms/SmmsUploader.swift:19)、[Core 类型](/Users/svend/Develop/Workspace/Mine/UPicCore/Sources/UPicCore/Model/HostType.swift:12)、[Core 上传分派](/Users/svend/Develop/Workspace/Mine/UPicCore/Sources/UPicCore/UPicCore.swift:70)、[Custom 上传](/Users/svend/Develop/Workspace/Mine/UPicCore/Sources/UPicCore/Uploader/Custom/CustomUploader.swift:15)。各供应商目录的实现已读取；本轮未对真实服务发请求。

## 数据与迁移

| 数据 | 旧 macOS | 旧 iOS | 新版迁移要求 |
| --- | --- | --- | --- |
| 图床配置 | UserDefaults `uPic_hostItems`，字符串数组，每项为 Host JSON，data 又是 JSON 字符串 | Documents/uPic.db，WCDB hostTable，id/name/type/data | 分开编写解析器，不假设同一个 Codable 模型可直接读取 |
| 凭据 | 混入配置及导出 JSON | 混入配置数据库及 iCloud KVS | 导入后转入凭据存储，日志和普通导出不携带原值 |
| 默认目标 | `uPic_DefaultHostId` | configTable | 与迁移后的稳定 ID 同步更新 |
| 历史 | cachesDirectory 下 uPic.db，historyTable，有 host ID | Documents/uPic.db，historyTable，无 host ID | 保留已有结果；iOS 历史不能凭 URL 猜所属图床 |
| 输出模板 | outputFormatTableTable，支持 `{url}`、`{filename}` | detailSettingModel，支持 `$url$` | 保留语义，必要时标记旧模板方言 |
| 设备状态 | bookmarks、快捷键、启动、窗口设置 | 相册布局、列数、上传确认 | 明确哪些可跨设备同步，哪些只对本机有意义 |

Core master 为 `id/name/type/data`；next 改成 SwiftData `@Model` 的 `id/name/typeRaw/dataRaw`，但没有 ModelContainer 或同步实现。next 的格式只应在确认存在实际用户数据时作为额外导入源，不能冒充已发布格式。

旧 Host ID 使用秒级时间戳，不能作为跨设备全局唯一 ID。迁移需要新 UUID、来源映射和可重复执行的导入记录；两台设备历史上各自创建的相同数字 ID 不能直接覆盖。疑似同一上传目标可提示合并，不能只按显示名称自动合并。

证据：[Mac 配置 keys](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Utils/PreferenceKey.swift:11)、[Mac Host 编解码](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Models/Host.swift:40)、[导入](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Managers/ConfigManager.swift:175)、[导出](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Managers/ConfigManager.swift:248)、[Mac 数据库路径](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Utils/Constants.swift:18)、[Core next 模型](/Users/svend/Develop/Workspace/Mine/UPicCore/Sources/UPicCore/Model/HostModel.swift:13)；`iOS HEAD:uPic/Manager/DBManager.swift:14`、`iOS HEAD:uPic/Model/HostDbModel.swift:14`、`iOS HEAD:uPic/Model/HistoryModel.swift:12`。

## 旧同步为何无法满足目标

macOS 没有云同步代码或 entitlement。iOS 使用独立的 KVS 标识，把整个 hostList 手动上传，下载时按旧 ID 插入或覆盖，没有自动监听、删除传播、冲突处理，也没有同步默认目标和历史。相同 App Group 只解决设备内共享，不能构成跨设备云同步。

iOS 所谓上传成功通过读取本机 KVS 中刚写入的时间戳判断，不能证明另一台设备已经收到。Apple 同样明确说明 `synchronize()` 不会强制立即传到另一台设备。[Apple KVS 同步说明](https://developer.apple.com/documentation/foundation/synchronizing-app-preferences-with-icloud)

源码：`iOS HEAD:uPic/Controller/Preferences/PreferencesViewController.swift:233` 至 `:273`。该入口只对 Pro 展示，不能不经重新审查直接照搬旧商业规则。

## 已确认的工程问题

1. **秘密进入日志。** Mac 上传入口记录完整配置序列化，iOS 上传入口记录完整 hostModel，日志都可落盘。这是源码可确定的泄漏路径，未检查任何用户日志。[Mac 记录点](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Models/BaseUploader.swift:147)、[日志落盘](/Users/svend/Develop/Workspace/Mine/uPic/uPic/Logger/Logger.swift:60)；`iOS HEAD:uPic/UPicUploader.swift:148`。
2. **任务生命周期与 UI 耦合。** Mac 的队列和结果放在 AppDelegate 全局可变状态；Core 的回调、Requester.currentRequest 和取消槽共享。S3 又绕过同一个请求槽，难以形成统一取消与恢复契约。[Core Requester](/Users/svend/Develop/Workspace/Mine/UPicCore/Sources/UPicCore/Utils/Requester.swift:22)
3. **文件整体进入内存。** Core 用 Data(contentsOf:)；部分协议还要 base64，带来额外复制。新队列需要文件暂存、大小限制和明确的并发预算。[文件入口](/Users/svend/Develop/Workspace/Mine/UPicCore/Sources/UPicCore/UPicCore.swift:102)
4. **正式数据放在可清理缓存。** Mac 历史和输出模板共用缓存目录数据库，重写应迁到持久目录，旧缓存存在时尽力导入。
5. **分享扩展交接脆弱。** Mac 传原始路径；iOS 复制到 App Group 后通过 responder 的 openURL selector 尝试启动主 App。需要重新实现受支持的文件接收与后台交接。[Mac 扩展](/Users/svend/Develop/Workspace/Mine/uPic/uPicShareExtension/ShareViewController.swift:28)；`iOS HEAD:ShareExtension/UPicShareViewController.swift:61`。
6. **失败信息不足。** Core 成功只返回 URL、失败是字符串，没有稳定远端对象标识或结构化重试分类；读文件失败可能静默返回。
7. **验证基础薄弱。** Mac 与 iOS 没有现存测试 target；Core 测试为 print 型且引用过时属性。未实际构建，因此不宣称编译失败；Mac Travis 配置与当前 SPM 工程明显不一致。

## mist 的价值与局限

mist 当前是 Objective-C 原生 macOS App，菜单栏、Finder Sync、剪贴板、历史、压缩与 EXIF 处理值得做交互参照。仓库提供 Developer ID 签名、公证、Sparkle 和 Homebrew 发布路径；这些不等于 Mac App Store 的发布能力。[项目说明](https://github.com/missuo/mist/tree/42dd7f38c0cdbcc7206b574e7b62bcd9fc3e1fd1)

实际上传 factory 只在 S3 与 S.EE 两类实现间分派，多个 S3 品牌共用一个实现，未见动态插件。配置模型仍包含 accessKey、secretKey 和 seeToken。[Provider factory](https://github.com/missuo/mist/blob/42dd7f38c0cdbcc7206b574e7b62bcd9fc3e1fd1/Mist/Services/Providers/MSTProviderFactory.m#L19)、[配置序列化](https://github.com/missuo/mist/blob/42dd7f38c0cdbcc7206b574e7b62bcd9fc3e1fd1/Mist/Models/MSTS3HostConfig.m#L165)

同步使用 NSUbiquitousKeyValueStore，整个配置列表序列化为一个值。读取远端后覆盖本地列表；代码还要求数组 count > 0 才应用，因此从源码可推导“另一端删到零个目标”不会通过这一路径清空本地列表。此为静态路径判断，尚未运行复现。[写入实现](https://github.com/missuo/mist/blob/42dd7f38c0cdbcc7206b574e7b62bcd9fc3e1fd1/Mist/Services/MSTiCloudSyncManager.m#L168)、[应用远端列表](https://github.com/missuo/mist/blob/42dd7f38c0cdbcc7206b574e7b62bcd9fc3e1fd1/Mist/Services/MSTConfigManager.m#L414)

因此它可提供原生操作和发布自动化的参考，但不是两端同步与开放插件架构的现成答案。仓库当前 LICENSE 为 PolyForm Noncommercial 1.0.0；研究中没有复制其实现到本项目，如需复用代码应另行核查授权。[LICENSE](https://github.com/missuo/mist/blob/42dd7f38c0cdbcc7206b574e7b62bcd9fc3e1fd1/LICENSE)

## 后续仍需验证

- Apple Developer 与 App Store Connect 中两端的实际身份、App ID prefix、容器授权和现有购买项目；源码相同 Team 不是后台证明。
- 使用匿名化、合成的旧格式 fixture 测试迁移，再在授权下验证真实升级；不能仅靠模型名称推断 WCDB 列的实际编码。
- 每个拟保留图床的当前 API、大小限制、错误、认证、重复上传语义与服务条款。
- 真机 iCloud、凭据同步、分享扩展、系统杀进程、旧版本升级和权限边界。
- 本文覆盖了直接影响重写的主要实现路径，并非逐行安全审计，也没有宣称发现全部旧版问题。
