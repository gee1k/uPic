# 分享生命周期的签名宿主测试

这组测试直接运行真实 `ShareUploadSession.submit()` / `close()`，使用签名 App 的 Data Protection Keychain 开启独立 UUID 资料库的本机体验。不会购买商品、连接真实图床、读写现有配置或取消实际任务；只向本机 `127.0.0.1` 发送合成文件，服务保持连接以验证取消。

覆盖提交目标与标题快照、删除原目标后仍保留提交上下文、关闭等待提交且无迟到任务、只取消自身批次、账户变化后可退出且新账户同 UUID 任务保持。

`testClosingFailedSharePreservesMainAppsActiveRetryAndItsOriginalPresentation` 使用同一个任务 ID 的两次真实 HTTP 请求：分享请求收到 403 后，由独立主 App coordinator 重试，服务保持第二次连接；关闭原分享会话后再返回 200，必须写入成功历史，且原分享仍呈现它已观察到的失败结果。每次重试具有新的本机 `attemptID`，分享取消和结果归属只匹配原 attempt；旧任务 JSON 无该字段时沿用任务 ID。2026-10-03 Round11 两端签名宿主均已执行该新增用例，各 4 项通过、0 skipped；结果在 `.build/TestResults/Autopolish-Share-{Mac,iOS}-Round11`。

对应 Swift Package 回归已在本机 loopback 通过：分享自己执行首轮失败、主 App 抢先执行分享首轮失败这两种路径，旧分享关闭均不能取消主 App 活跃重试；此外验证了同一账户同一状态下的原子 attempt 比较、旧 JSON 解码、原 attempt 的终态展示。上述测试不依赖真实存储服务或 iCloud。

两端专用 scheme 是 `uPic-macOS-ShareTests` / `uPic-iOS-ShareTests`，配置 `Debug-ShareTesting`。它们设置 `UPIC_TEST_STORAGE_NAME=uPic-Share-Host`，禁止宿主发现真实资料库。Mac 仅此配置使用 `macOS-ShareTests-Host.entitlements` 允许本机测试 listener，发布配置不增加服务端网络权限。

Xcode 的自定义配置不会自动为 Swift Package 打开 @testable，构建时显式传入 `ENABLE_TESTABILITY=YES`：

```sh
xcodebuild -project uPic.xcodeproj -scheme uPic-macOS-ShareTests \
  -configuration Debug-ShareTesting ENABLE_TESTABILITY=YES ONLY_ACTIVE_ARCH=YES \
  -destination 'platform=macOS' -derivedDataPath .build/Share-Host-Mac build-for-testing
```

运行使用该目录生成的 `.xctestrun` 和 `test-without-building`，不要在 UI 测试期间重新读取活跃工程包。iOS 替换 scheme、destination 及 derivedDataPath，必须选择本地测试模拟器。测试串行运行，每个 fixture 清理自己的体验 Keychain 项与目录。

保留配置名的 `Debug-` 前缀，并核对 App 与 `UPicUI` 的 Swift 编译命令均包含 `-DDEBUG`。仅将自定义配置在工程中标为 debug 并不足以保证 Swift Package 使用 DEBUG；测试隔离快捷键和登录启动服务依赖这一条件。macOS 主 App 的 UI 测试相应使用 `Debug-UITesting`。

2026-10-03：初版 Mac、iPhone 各 3 项通过（0 skipped），结果在 `.build/TestResults/Autopolish-{Mac,iOS}-Share-Host-Run`。此前第一次构建因 Swift Package 未启用测试失败，补显式测试构建参数后两端成功；未调整业务授权断言。
