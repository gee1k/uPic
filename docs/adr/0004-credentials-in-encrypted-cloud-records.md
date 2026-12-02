---
status: superseded by ADR-0005
---

# 配置与凭据通过同一 CloudKit 记录同步

本决策已由 [ADR-0005：SwiftData 持久化与系统自动同步](0005-native-persistence-and-automatic-sync.md) 替代。以下保留为历史背景；当前方案不再使用独立凭据 UUID、自定义加密封装或应用管理的 CloudKit 同步队列。本决策下的历史跨设备测试不能作为新持久化实现的验收结果。

2026-10-02。实际使用发现配置通过 CloudKit 到达，而独立的 iCloud Keychain 凭据仍未到达；此前的“已同步”状态因此不能代表上传目标可用。改为在上传目标的同一私有 CloudKit 记录上，以全新的 `encryptedValues["credentialEnvelopeV1"]` 字段保存凭据封装，随配置执行同一次条件保存；本机依然只在 Keychain 保存秘密，SQLite、导出文件和普通 CloudKit payload 只保留凭据 UUID。

凭据 UUID 表示不可变的整组凭据。封装版本与 UUID 必须匹配目标；接收方写入 Keychain 成功后才提交配置及同步游标。现有同步 Keychain 项继续可读，不删除或旋转用户已有密钥。新流程不依赖独立 Keychain 同步及时完成，试用状态的原有存储方式不随此修改。

升级时重放一次云游标，以本地记录的云端凭据版本判断是否补传。元数据相等仍需检查加密字段是否存在，不能把旧记录误当作完整确认。旧客户端更换 UUID 后残留的旧加密字段视为缺失，等待拥有新凭据的设备修复；不能错配使用，也不能无限报错阻止修复。删除目标清除其云端加密字段；本机历史任务仍保留所引用的凭据版本。缺凭据设备对目标的修改保留在待同步队列，等待补传；这条记录不会阻塞其他目标、偏好和历史同步。

依据 [Apple encryptedValues](https://developer.apple.com/documentation/cloudkit/ckrecord/encryptedvalues) 与 [加密用户数据](https://developer.apple.com/documentation/cloudkit/encrypting-user-data)。使用新字段而非把已有普通字段改为加密；发行时需要将新字段部署到 CloudKit 生产 schema。产品表述为“iCloud 加密同步”，不把所有账户均描述为启用了高级数据保护。
