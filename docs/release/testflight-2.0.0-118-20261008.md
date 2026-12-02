# 2.0.0 (118) TestFlight 记录 · 2026-10-08

两端 **2.0.0 (118)** 已重新归档、发行导出、上传并由 Apple 处理完成。实时 App Store Connect 的现有内部组均显示 **正在测试、90 天后过期**：iOS 3 名测试员，macOS 2 名。没有提交外部 Beta Review、正式 App Store 审核或正式发布。

本次用户明确授权新的 TestFlight 上传，并再次要求不要送审。两份上传选项均设置 `testFlightInternalTestingOnly: true`，Build 118 在后台带“内部”标记，只关联现有 `App Store Connect Users` 内部组；没有增加外部测试员。此包不能直接转为外部测试或正式上架包，后续发行须另行归档上传。

## 本轮进入发行包的改动

- iOS 后台访问插件目录时的 `RUNNINGBOARD 0xdead10cc`：限制锁等待，保护实际工作生命周期，取消完成并释放锁后才结束后台保护。
- 两端历史图片预览：先显示本机缩略图，再请求公开原图，支持缩放和重试；请求、跳转与解码均有限额，不携带存储凭据。
- iOS 接收拖入的照片和文件：顺序复制 `NSItemProvider` 回调中的临时文件，保留文件顺序与部分失败反馈，支持准备阶段取消和清理。
- 统一表单与按钮对齐，扩大上传操作点击区域，修正长文件名和展开错误详情的布局；增加中英文、大字号及 iPad 横屏验证。
- macOS 关闭主窗口后从菜单栏与 Window 菜单重开，并保持后台 Finder 上传的窗口行为。

修复范围和原生验收见[崩溃调查](../validation/ios117-crash-analysis-20261007.md)、[历史与拖入集成](../validation/history-drag-integration-20261007.md)、[错误排版集成](../validation/ui-error-layout-integration-20261008.md)及[适配复核](../validation/ui-adaptive-integration-20261008.md)。117 是旧安装基线，其发行包不包含上述后续修复；118 已包含。

## 发行与验证证据

| 检查点 | 结果 |
| --- | --- |
| 版本和源码 | `project.yml` 与生成工程均为 2.0.0 / 118；248 份生产源码、配置与资源 SHA256 在归档前后无漂移。生成器引入的额外工程变更已丢弃，仅更新原工程的 4 个全局 build 设置。 |
| 已有回归匹配 | 已验证的崩溃、历史、拖入和界面相关源码与归档输入一致。此前核心 524 项、后台保护 hosted 2 项、预览 17 项及拖入 29 项结果属于各专项记录，本轮没有重新宣称运行全量测试。 |
| 发行校验工具 | 15 项通过。修正测试中有效 Finder fixture 缺失 `LSUIElement` 的问题，并保留字段缺失 / false 时应拒绝的断言；生产校验规则没有降低。 |
| 两端 Release archive / export | 均成功；macOS 主应用和两个扩展为 arm64 / x86_64 universal。 |
| 实际发行 payload | IPA / PKG 中五个 bundle 均为 2.0.0 / 118。严格发行签名、团队/profile、App Group、共享 Keychain、生产 CloudKit / APNs、无调试权限和测试 fixture 均通过；Mac Sandbox、用户选择文件授权、bookmarks 与 Finder `LSUIElement` 通过。 |
| 官方插件资源 | 四个运行产品中的六家官方插件 manifest / JavaScript / 中英文资源与冻结源码逐字节一致。 |
| 上传和 Apple 处理 | 两端 `Upload succeeded`，后台处理完成；上传 receipt UUID 与 Build 118 后台链接一致。 |
| 内部测试和说明 | 两个既有内部组均显示 Build 118 正在测试，3 / 2 名测试员；两端中英文测试说明均保存。没有将“可下载”等同于“已安装”。 |

Mac 加密表单按当前实现选择“不属于上述的任意一种算法”：通用密码学原语调用 Apple CryptoKit / CommonCrypto / Security，网络使用 URLSession；不是自行或第三方实现的密码算法。保存后缺少出口合规证明状态消失。iOS 包中的 `ITSAppUsesNonExemptEncryption` 为 false。依据：[Apple 加密文档要求](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption)。

完整回执、包和截图哈希见 [Build 118 发行证据](../../artifacts/testflight-118-20261008/upload-evidence.json)。实际五产品校验见 [包检查结果](../../artifacts/testflight-118-20261008/five-product-distribution-verification.json)。新 archive 和 dSYM 均保留在同目录，供实机日志符号化。

![iOS 内部测试 Build 118](../../artifacts/testflight-118-20261008/ios-testflight-118-internal.jpg)

![macOS 内部测试 Build 118](../../artifacts/testflight-118-20261008/macos-testflight-118-internal.jpg)

## 当前验收边界

本轮完成了已列出的实现和界面打磨，可以进入新的内部 TestFlight 回归，仍不能称正式上线就绪。以下没有据源码、模拟器或可下载状态宣称完成：

- iOS 118 实机的长时间后台运行与崩溃回归；117 两次终止的根因已经修复，但用户实机安装的新包复验仍待完成。
- iPhone AX3 大字号横屏历史详情的完整滚动定位与操作；iPad AX3 及主应用 AX5 另有通过证据，不能替代此项。
- 真实新商品购买、恢复及退款，发行安装的独立系统 Share / Finder 扩展、跨设备生产 CloudKit 同步。

没有创建 Git 提交或推送。本记录不授权后续送审。
