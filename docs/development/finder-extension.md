# macOS 访达扩展

## 系统入口

- **访达右键 → 通过 uPic 上传**：`uPic-macOS-Finder`（`com.apple.FinderSync`）。
- **服务 → 通过 uPic 上传**：宿主 `NSServices`。
- **分享 → uPic**：`com.apple.share-services` 扩展。

uPic 仅使用 Finder Sync 提供右键上传菜单，不创建虚拟云盘（非 `NSFileProviderReplicatedExtension`），也不在公开 `upic://` URL 中传递任意本地路径。

## 权限与安全交接

- **最小权限**：扩展启用 App Sandbox、App Group（`group.svend.uPic`）、用户所选文件只读权限与 `bookmarks.app-scope`，设置 `LSUIElement: true`；无网络、CloudKit 或 Keychain 权限，仅链接 `UPicLocalization`。
- **单次选择限制**：仅在选中文件时展示菜单（单次最多 100 项，自动去重并拒绝非本地文件或含 query/fragment 的 URL）。
- **一次性回执**：扩展通过 `FinderUploadInbox` 在 App Group 私有目录以 `O_CREAT | O_EXCL | O_NOFOLLOW`（`0600`，有效期 300 秒）写入单次 JSON 回执，再通过 `NSWorkspace.open` 将 `upic://finder-upload?v=2&request=<UUID>` 定向发送给同包内的 `uPic.app`（`--background-upload`，不抢占焦点）。
- **宿主原子认领与目录授权**：`MacAppDelegate.application(_:open:)` 通过 `renameat` + `O_NOFOLLOW` 原子认领并删除回执；若该父文件夹尚无已存只读 security-scoped bookmark（存放在宿主沙盒 `Application Support/Finder Permissions/folders.json`，`0600`，最多 256 项），宿主通过原生 `NSOpenPanel` 一次性请求该直接父目录只读授权并交由上传队列暂存执行。

## 安装与启用

1. 将完整的 `uPic.app` 安装到“应用程序”并启动一次。
2. 在 **uPic → 设置 → 通用 → 访达** 点击 **管理扩展…**（调用 `FIFinderSyncController.showExtensionManagementInterface()`），在系统设置中启用 **uPic**。
3. 在访达选中文件右键点击 **通过 uPic 上传**；首次访问新目录时点击 **允许访问** 授权该目录，后续同目录不再重复弹窗。

调试排查：

```sh
pluginkit -m -A -D -i com.svend.uPic.macos.FinderExtension
```

## 验证

`uPic-macOS-FinderTests` 覆盖选择校验、一次性回执防重放/过期/并发认领、宿主路径绑定及父目录 bookmark 授权与释放；`MacSystemIngressUITests` 验证多文件批次有序入队。整体发布验收见 [工程与发行状态](../STATUS.md)。
