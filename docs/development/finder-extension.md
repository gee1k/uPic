# macOS 访达扩展

## 三个独立入口

- **文件右键 → 通过 uPic 上传**：`uPic-macOS-Finder`，扩展点 `com.apple.FinderSync`。
- **服务 → 通过 uPic 上传**：已有宿主 `NSServices`。
- **分享 → uPic**：已有 `com.apple.share-services` 扩展。

macOS 的“文件提供程序”系统设置分组也列出 Finder Sync。uPic 不在该分组创建虚拟云盘，不实现 `NSFileProviderReplicatedExtension`，不列举或下载远端存储内容。

本轮核对 [Mist 的 MSTFinderSync.m](https://github.com/missuo/mist/blob/main/MistFinder/MSTFinderSync.m)：其使用 Finder Sync、设置 `/` 为菜单覆盖目录，并以自定义 URL 拼接路径交给宿主。uPic **不在自定义 URL 中携带任何文件路径**，而是通过私有 App Group 收件箱（`FinderUploadInbox`）签发一次性 UUID 回执 `upic://finder-upload?v=2&request=<UUID>` 交给对应的包含 App；外部进程无法凭公开 URL 注入或伪造任意路径。

## 边界与权限

扩展拥有 App Sandbox、App Group（`group.svend.uPic`，仅用于一次性回执收件箱）、用户所选文件只读权限和 `bookmarks.app-scope`，且设置 `LSUIElement: true`。扩展没有网络、CloudKit 或 Keychain 权限，仅链接 `UPicLocalization`，不包含 `UPicEngine`、`UPicData`、`UPicPlugins`、官方插件和上传管线。扩展只读取 Finder 当次选择并写入一次性元数据回执；不读取文件内容、不建立观察回调、不打标记。

监控目录设为 `/`，目的为在个人文件夹和挂载卷提供一致菜单。`directoryURLs` 是 Finder 的显示范围，不是全盘读取权限；实际读取仍必须通过系统 sandbox/TCC。Apple 的 [Finder Sync 指南](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Finder.html)主要定位此扩展用于同步目录，也明确其不是一般 Finder UI 修改机制；全局文件上传菜单是本产品选择，需在发行验收中继续核实系统行为及分发审核。

只在 `contextualMenuForItems` 且选择非空时添加“通过 uPic 上传”菜单，空白背景、侧栏和工具栏不添加该动作。[selectedItemURLs](https://developer.apple.com/documentation/findersync/fifindersynccontroller/selecteditemurls())仅在菜单回调或动作中有效，动作内重新读取，避免缓存旧选择。选择最多 100 个；超量整批拒绝，不静默丢弃；拒绝非文件、远端 file host、带 query/fragment 的 URL，重复选择按原顺序去重。

## 一次性回执交付与宿主授权

扩展点击菜单后，先通过 `FinderUploadSelection` 校验当次选择，再用 `FinderUploadInbox.shared().submit(files:)` 在 App Group 容器的 `Finder Upload Inbox/` 目录以 `O_CREAT | O_EXCL | O_NOFOLLOW` 和 `0600` 权限原子写入单次 JSON 记录（单路径上限 4,096 B、总载荷上限 65,536 B、有效期 300 秒），生成不含路径的回执 URL `upic://finder-upload?v=2&request=<UUID>`。

随后通过 [NSWorkspace.open(_:withApplicationAt:configuration:completionHandler:)](https://developer.apple.com/documentation/appkit/nsworkspace/open(_:withapplicationat:configuration:completionhandler:)) 将回执 URL 发给本扩展所在 `uPic.app`（`allowsRunningApplicationSubstitution = false`、`activates = false`、`arguments = ["--background-upload"]`）。启动前只从自身 principal/main bundle 确认扩展 ID 与 `…/uPic.app/Contents/PlugIns/…appex` 结构，不回退到可能对应其他安装的 bundle-ID 查找，也不在扩展沙盒内读取外部 `Bundle(url: application)?.bundleIdentifier`（实测返回 `nil`）；真实进程身份通过原生回调验证。失败日志递归记录 NSError domain/code，不记录所选文件路径或内容；非模态错误提示由 `FinderFailurePresenter` 持有至点击“好”，避免阻塞 Finder。

宿主 `MacAppDelegate.application(_:open:)` 收到回执 URL 后（冷启动前亦可通过 `hasPendingReceipt()` 保持后台运行不自动弹出主窗口），通过 `FinderUploadInbox.shared().consume(_:)` 以 `renameat` + `O_NOFOLLOW` + `fstat` 原子认领并立即删除回执（缺失、过期、未来时间戳、符号链接、超限、非本人/宽松权限或重复认领一律失败关闭）。

macOS 的文件与回执打开事件统一由 AppKit `MacAppDelegate.application(_:open:)` 处理；共享 `RootView.onOpenURL` 仅用于 iOS，避免 SwiftUI 单 URL 回调将多选拆成多个单文件批次。宿主同时声明 `CFBundleDocumentTypes` 接收 `public.data`（`Viewer`、`LSHandlerRank = None`），用于处理显式拖放或文件交付而不争抢默认打开方式。

由于 Finder 选择本身不授予读取权限，宿主在自己的 App Sandbox 内通过 `FinderAuthorizationPresenter` 向用户请求读取**刚才所选文件的直接父文件夹**（原生 Powerbox `NSOpenPanel`，支持已有主窗口 sheet 或独立面板；用户无需重新选择文件）。面板只接受规范化后的确切父目录，拒绝其他目录、祖先目录或 `/`；跨目录批次逐一确认，取消任意一步则整批不派发并释放已获取的 scope。

获准后在**宿主自身 sandbox** 的 `Application Support/Finder Permissions/folders.json` 保存只读 app-scoped security-scoped bookmark（权限 `0600`，最多 256 项）。后续以新鲜回执派生确切父目录，校验已存 bookmark 的 resolved URL 一致后激活 scope，完成整批常规文件/非符号链接检查后交由 `requestExternalUpload` 暂存并入队；错配、无法激活或过期刷新失败均重新请求该目录授权。取消、元数据失败、暂存失败与完成均通过 `FinderAccessLease` 的 `@Sendable` 受锁一次性释放回调归还 scope，安全适配并发回调队列与后台释放。

不把成功派发回调当作读取或上传成功。真实读取权限与上传必须以 Finder → 宿主 sandbox → staging → 上传的本机验收为依据；不放宽 sandbox、不使用裸路径/AppleScript/全盘权限绕过。参见 Apple [macOS sandbox 文件访问](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)。

## 安装与启用

1. 把包含该扩展的完整 `uPic.app` 安装到“应用程序”，启动一次；只重新启动旧的 App 不会得到新扩展。
2. uPic → 设置 → 通用 → 访达 → **管理扩展…**，使用 Apple 的 `FIFinderSyncController.showExtensionManagementInterface()` 打开系统管理界面。
3. 在系统设置 → 通用 → 登录项与扩展 → 文件提供程序中启用 **uPic**。系统标签随 macOS 版本可调整，优先用上述原生管理按钮。
4. 返回 uPic 后设置状态从 `FIFinderSyncController.isExtensionEnabled` 重新读取；本机状态不保存到云端、不用独立假开关。
5. 访达选中一个或多个文件，右键应出现 **通过 uPic 上传**。首次使用一个文件夹时，在系统面板点击 **允许访问** 确认其当前文件夹；后续同目录选择不重复确认。分享与服务的启用是另外两项系统入口，不替代这项验收。

开发查证可执行 `pluginkit -m -A -D -i com.svend.uPic.macos.FinderExtension`，核对嵌入的版本和完整安装路径；该只读命令不启用扩展。调试注册用 `pluginkit -a /完整路径/uPic.app/Contents/PlugIns/uPic-macOS-Finder.appex`；启用由原生系统 UI 完成，不在 App 中暗中改系统偏好或重启 Finder。

## 验证

`uPic-macOS-FinderTests` 包含 26 项合同测试（覆盖 `FinderUploadRequest`、`FinderUploadInbox`、`FinderUploadSelection`、`FinderFolderAccess`），涵盖空选择、Unicode/标点 URL 原样交付、重复项次序、非法来源与伪造/重放/过期/未来/符号链接/越权回执拒绝、并发竞争单次消费、上限、确切宿主安装路径、原生回调运行实例身份，以及直接父目录授权、整批常规文件验证、授权持久复用、bookmark 错配拒绝、失败/取消时 scope 释放、过期刷新，以及 MainActor 创建的 lease 在后台回调与后台 `deinit` 安全释放。bookmark 测试使用可注入的系统操作，真实系统授权另以原生面板验收。测试 target 另外链接 Domain/Data/Plugins 用于 2 项可选手动 fixture 生成器（`FinderManualFixtureTests`、`StatusManualFixtureTests`），不影响生产扩展依赖；生成器默认跳过，只有在测试环境明确设置对应环境变量时才创建隔离 fixture。

`MacSystemIngressUITests.testSystemMultiFileOpenPreservesOneOrderedBatchForSelectedTarget` 使用原生 `NSWorkspace.open` 的 URL 数组检查两项同批、position 0/1、当前非默认目标、源字节与暂存字节一致，以及无重复入队。编译与单测结果不能替代真实签名 App 下的 Finder 右键联调验收。

`Scripts/Validation/read_finder_fixture.py` 对指定本任务 UUID fixture 使用 SQLite `mode=ro` / `query_only`，报告 jobs、目标 ID、错误、记录数量与 staging 文件大小/哈希；不调用有恢复/预算清理副作用的 `LibraryStore.snapshot`。编译、注册、菜单出现、文件授权暂存、最终上传是独立验证状态；本机结果另记在 `docs/validation/finder-extension.md`。
