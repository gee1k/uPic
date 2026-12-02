---
status: accepted
---

# SwiftData 持久化与系统自动同步

2026-10-02。上传目标的普通配置与访问凭据采用同一份完整模型，以 SwiftData 持久化并由 Apple 原生 CloudKit 集成自动同步；最低支持 iOS 26、macOS 26。采用 SwiftData 是经过最小并发实验证实后的选择：独立容器读取、主程序与扩展所需的同文件多进程访问、多存储配置、历史 API 和 App Group 配置均不是必须改用直接 Core Data 实现的理由。本决策替代 [ADR-0004](0004-credentials-in-encrypted-cloud-records.md)。

`Destination.configuration` 包含普通字段和秘密字段，删除 `credentialID`，不再通过独立配置 Keychain 补齐目标。每个上传任务保存入队时完整的目标值快照和插件版本；目标改名或换凭据不能改变旧任务。执行时才按固定版本 manifest 把秘密字段分给 `ctx.secrets`，从 `ctx.config` 排除，保持插件 SDK 契约。

SwiftData 的 `@Model` 类型分别表示上传目标、历史、偏好和本机任务；每个上传目标的完整序列化值保存到一个 `Data` 属性，避免再建立独立秘密记录。该属性声明 `@Attribute(.allowsCloudEncryption)`，请求框架在 iCloud 中加密此字段。它不是应用自行加密的 envelope，也不表示本机值仍保存在 Keychain，更不表示整个 iCloud 账户的所有数据都获得同一种端到端加密保证。其他字段和缩略图不因这个属性而自动获得相同声明。参见 [SwiftData 属性选项](https://developer.apple.com/documentation/swiftdata/schema/attribute/option/allowscloudencryption) 与 [Apple Cloud Encryption 约束](https://developer.apple.com/documentation/coredata/nsattributedescription/allowscloudencryption)；加密选项用于新属性，生产 schema 不应在事后改变其加密状态。

SwiftData 负责记录生成、系统同步、重试与冲突导入。应用不再维护自定义 CloudKit outbox、游标、版本补传或凭据封装，不引入应用级配置加密。CloudKit 私有数据库使用 SwiftData/Core Data 自己管理的新 schema，不把旧自定义 CloudKit record types 当作可直接附接的原生存储。Apple 明确说明 SwiftData 使用 `NSPersistentCloudKitContainer`，并要求已有容器中的兼容 schema 由这两个框架管理；见 [官方自动同步说明](https://developer.apple.com/documentation/swiftdata/syncing-model-data-across-a-persons-devices)。容器和生产 schema 的实际部署属于发行验收，本文不表示已部署。

模型分为可同步的 Library 配置和 `.none` CloudKit 的 Local 配置。Library 保存完整目标、历史、偏好与历史缩略图；Local 保存上传任务、完成凭证和本机元数据。待上传原文件、确切 prepared request 的本机 Keychain checkpoint、传输收据、任务锁与试用记录不作为目标配置同步。主 App 与扩展共用 App Group 路径，通过跨进程文件锁、每事务新 `ModelContext`、账户代际令牌和任务状态比较协调业务写入；这些锁不控制系统 CloudKit 的导入调度。

上传成功采用可恢复的双存储流程：先在同一个本机存储提交任务成功状态与完成凭证，再按同一业务 UUID 幂等写入可同步历史；确认历史本机保存后，才清除本机完成凭证。启动和读取快照时补做未完成的历史发布。历史发布失败不应把已完成的远端上传变成可自动重传的失败任务。此流程不依赖跨存储原子性，也不把历史本机保存视为另一设备已收到。

旧自定义 SQLite 资料库只读导入，必要时从旧 Keychain 读取既有秘密，合并为完整目标配置；不删除、重写或继续双写旧库。主 App 负责迁移，扩展不能发起升级。迁移按业务 UUID 幂等，跨存储完成标记在最后保存，中断后允许重试；迁移和上传恢复均绑定账户代际，旧账户回调不得写入新分区。

26 系列公开 SwiftData API 可提供本地保存通知和持久历史，但没有等同于 CloudKit 导入/导出完成及错误的纯 SwiftData 状态 API。27 新增的存储标识映射不能用于最低 26 的无条件路径。实现可以观察公开 Core Data CloudKit 事件，并通过公开通知对象与存储 URL 限定范围；这层兼容观测需实测，不采用私有 API 或反射，也不把“已保存”“同步已启用”描述成所有设备同步完成。

最小实验以 Xcode 27 SDK、Swift 6.4 编译 macOS/iOS 26 部署目标，在 macOS 27 宿主上通过双容器读取、双独立进程 40 次加锁更新、取消后的迟到回调拒绝与本机/云配置数据分流。实验加载的全部存储均关闭 CloudKit；它不证明 macOS 26 实机、真实 App Group 签名或三端 iCloud 交付已经通过。复验脚本、证据和待验收表见 [原生持久化验证](../validation/native-persistence.md)。
