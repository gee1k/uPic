---
status: accepted
---

# 可检查重定向的原生传输与持久化恢复

2026-10-02。上传使用普通 `URLSession` 的文件上传任务，拒绝 HTTP 重定向。插件只生成请求，不能自行联网；原生宿主在发送前验证 manifest 的网络权限。

Apple 文档说明，重定向 delegate 只适用于 default/ephemeral session，后台 session 会自动跟随重定向。因此这里不使用后台 `URLSession`：否则服务器可以把已验证地址的上传重定向到未授权主机，绕过插件的网络边界。参见 [URLSessionTaskDelegate](https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession%28_%3Atask%3Awillperformhttpredirection%3Anewrequest%3Acompletionhandler%3A%29)。

iOS 26 主 App 在用户发起上传后申请 `BGContinuedProcessingTask`，报告实际文件进度。申请失败时可以留在前台继续；系统取消或到期时停止该批次。这个 API 提供进程的运行时间，不保证进程被终止后完成传输。分享扩展保持窗口直到完成；快捷指令等待任务结果，不把扩展或 Intent 当作无限期后台执行环境。参见 [Apple 长任务指南](https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados/)。

发送前将确切的 prepared request、文件描述与签名时间保存到本机不可同步的 Keychain checkpoint。SQLite 保存任务、插件版本及目标快照，响应收据存本机；不在 SQLite 里存 Authorization header 或签名 URL。恢复时先使用收据和原 checkpoint 解释响应，不重新生成签名再解释旧响应。结果无法确认的上传进入“结果待确认”，用户确认可能重复后才能重试。

主 App 与分享扩展使用同一份任务库，通过 SQLite 事务和每任务文件锁协调。取消、重试和移除任务需要防止旧回调把取消状态改回上传或成功。iCloud 账号代际令牌拒绝旧账号任务的迟到写入；任务原文件、checkpoint 和传输收据不跨设备同步。

当前验证包含本机真实 URLSession 的重定向拒绝、断线、取消及恢复测试。真机后台时长、强制终止、系统取消 Live Activity 与分享扩展生命周期仍需使用正式签名设备验收。
