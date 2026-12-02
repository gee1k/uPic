# 2.0.0 TestFlight 记录 · 2026-10-07

本文保留 **Build 117 的 2026-10-07 历史快照**。用户已移除外部审核，转入稳定性和体验修复。2026-10-08 用户重新授权内部 TestFlight 上传，两端 Build 118 已可测试，见[新发行记录](testflight-2.0.0-118-20261008.md)；送审仍暂停，没有正式 App Store 发布。

两端 2.0.0 (117) 已上传、处理完成并加入内部 TestFlight 组。iOS内部3人、macOS内部2人，均显示“正在测试”。发行签名核验通过的是117原包，不是之后新增的源码。完整回执与包哈希见 [发行证据](../../artifacts/apple-trial-20261007/testflight-117-upload-evidence.json)。

iOS外部 Beta Review 曾显示等待审核，之后用户明确已移除；macOS最后检查为准备提交，没有继续提交。两端新Apple七天Trial、Mac永久Pro和生产CloudKit schema配置见 [后台清单](app-store-connect.md)。商品保存不等于真实交易通过。

用户已实机安装 iOS117。20:08与20:30两份完整日志均为RUNNINGBOARD `0xdead10cc`，并有PluginCatalog.withStore持有App Group文件锁的证据。修复、历史预览、拖入上传及界面改动已集成开发源码，验证记录见[专项集成](../validation/history-drag-integration-20261007.md)；当前TestFlight包尚不包含它们，不能称为上线就绪。

没有创建Git提交或推送。下一轮发行前须完成修复的两端构建、锁生命周期与取消回归、实机后台切换、图片预览、Photos跨App拖入，以及真实商品和独立扩展验收；本记录不自动授权重新送审。
