# uPic

面向 **macOS 26、iOS 26 和 iPadOS 26** 的原生文件上传客户端重写。一个 Xcode 工程包含两端 App 和各自的分享扩展；公共业务与 SwiftUI 界面使用本地 Swift Package，两端保留各自的发布身份。

支持**简体中文和英文**，跟随系统的 App 语言选择。两端界面、上传提示及系统入口使用宿主语言资源；插件名称、描述和配置文案使用插件自己的可选语言文件，六个官方插件已提供完整中英文。用户名称、文件名和实际配置值保持原内容；未提供翻译的插件保留默认文案。覆盖范围见[多语言验证](docs/validation/localization.md)，插件作者规范见[插件语言资源](PluginSDK/docs/LOCALIZATION.md)。

完整配置（包括密钥）与历史现已使用 **SwiftData + CloudKit 自动同步**，Mac 与两台 iPhone 的双向同步、缩略图和同步后 R2 上传已实测。原生界面、上传流水线、插件安装更新和旧版 JSON 导入已具备；新链路的实际验收进度见 [原生持久化验证](docs/validation/native-persistence.md)，其他功能与发行缺项见 [实现和验证状态](docs/validation/implementation-status.md)。

## 工程

| 目录 | 内容 |
| --- | --- |
| `Apps/`、`Extensions/` | 两端 App、菜单栏/Finder 服务、分享扩展和快捷指令入口 |
| `Packages/UPicKit/` | Domain、QuickJS 插件宿主、SwiftData/CloudKit、原生上传引擎、公共 UI |
| `PluginSDK/` | 无 Node 运行时依赖的 JavaScript ABI、通用加密与编码工具、ESM 构建及打包工具 |
| `OfficialPlugins/` | S3 兼容、阿里云 OSS、腾讯 COS、七牛云、S.EE、Imgur 六个独立插件 |
| `Config/`、`project.yml` | XcodeGen 工程定义、Info.plist 和权限声明 |
| `Scripts/`、`Tests/` | 工程/图标生成、本机 HTTP 测试服务和 UI 测试 |

App 负责文件、凭据、原生网络、任务恢复和同步；插件通过 `prepareUpload` / `finishUpload` 实现服务协议，manifest 驱动原生配置表单。插件可以从本地目录或 `.upicplugin` ZIP 安装，并独立管理版本。对象存储的公开访问地址需要单独配置，上传不会修改 bucket ACL。

支持按上传目标设置保存目录与文件命名，提供常用规则、自定义模板、变量菜单及实时预览；默认按日期分目录并使用随机名称。目录/名称能力由插件声明，任务入队后固定路径，重试保持原名称。详见[文件保存规则](docs/design/file-saving-rules.md)和[插件命名合同](PluginSDK/docs/FILE-SAVING.md)。

两端历史支持图片预览：点击缩略图先显示本机预览，再加载公开链接的清晰图片，支持缩放、拖动、失败重试和返回文件详情；下载、解码及内存缓存均有上限，动图显示首帧。iOS 上传页可接收拖入的照片和文件，准备期间可取消，暂存结束后进入同一上传队列。实现、原生 UI 证据与尚需实机验证的范围见[历史与拖入集成](docs/validation/history-drag-integration-20261007.md)。

上传目标以一份完整配置保存，密钥与名称、地址一起自动同步。历史、可移植偏好和小缩略图使用同一官方镜像；任务、原文件、检查点与插件信任留在本机。没有应用内同步开关或“立即同步”按钮。本机保存成功与系统导出成功分别呈现，不能据此承诺另一设备已经收到。既有 SQLite 与 Keychain 只作为一次性迁移来源并保留，详见[原生存储决策](docs/adr/0005-native-persistence-and-automatic-sync.md)。

## 开发

需要 macOS 26+、**Xcode 26+ / Swift 6.2+**、XcodeGen、Node.js 22+ 和 Python 3。CI 使用 Node.js 24。先确认 `xcode-select -p` 指向完整 Xcode。

```sh
brew install xcodegen
npm --prefix PluginSDK ci
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
python3 PluginSDK/tests/reference-vectors.py
swift Scripts/generate-icons.swift
./Scripts/generate-project.sh
python3 Scripts/check-localization.py
swift test --package-path Packages/UPicKit
open uPic.xcodeproj
```

选择 `uPic-macOS` 或 `uPic-iOS` scheme。未签名构建、签名权限配置、测试和插件发行产物的完整命令见 [开发指南](docs/development.md)。图标由原生绘图脚本生成，资源已包含在工程中；普通构建不需要重新生成。

```sh
# 生成六个独立插件安装包及 SHA-256 清单；只在本地生成，不发布。
npm --prefix PluginSDK run package
```

插件协议、配置和限制见 [PluginSDK](PluginSDK/README.md)、[协议资料与向量](PluginSDK/docs/PROTOCOLS.md) 和 [官方插件](OfficialPlugins/README.md)。官方插件还没有部署更新服务或发行公钥；本地 SHA-256 清单不是发布者签名。

## 产品与设计

首版聚焦上传、链接、历史和系统自动化。图片默认保留格式、尺寸与质量。商业模式为通过 App Store 主动领取的 7 天完整试用，随后永久解锁 Pro；到期仍可查看、复制和导出历史。价格、跨平台购买与旧购买权益核验仍需完成，仓库中的实现不代表商品已经上架。

- [产品规格](docs/design/product-spec.md) 与 [实施计划](docs/design/implementation-plan.md)
- [领域词汇](GLOSSARY.md)、[共同脚本插件 ADR](docs/adr/0001-portable-script-plugins.md) 与 [宿主/插件职责 ADR](docs/adr/0002-host-capabilities-plugin-protocols.md)
- [旧项目调查](docs/research/legacy-audit.md)、[Bob 参考](docs/research/bob-and-plugin-responsibilities.md)、[Magpie 参考](docs/research/magpie-plugin-study.md)
- [方案建议](docs/design/rewrite-proposal.md)、[产品决策](docs/design/decision-tree.md) 与 [收费模式调查](docs/research/monetization-study.md)

旧项目只作为只读研究与迁移参考。此目录由作者初始化为单一 Git 仓库；当前开发工作尚未 Git 提交或推送。最后确认的内部 TestFlight 为两端 **2.0.0 (118)**（2026-10-08），已包含后台崩溃修复、历史预览、iOS 拖入及界面改动；随后完成的 Mac Dock/窗口显隐改动尚未入包。118 为 internal-only 构建，正式上架需要另行归档上传。2026-10-17 继续完成[本地验证与收尾](docs/validation/local-closeout-20261017.md)，没有上传、送审或正式发布，也未重新查询 Apple 后台。App、SDK 和官方插件同仓库维护，分别管理版本与发行。

## 许可证

采用 [Apache License 2.0](LICENSE)，沿用 uPic 原项目的版权声明。内嵌 QuickJS 遵循其独立 [MIT 许可证](Packages/UPicKit/Vendor/CQuickJS/LICENSE)，来源和版本记录在 [UPSTREAM.md](Packages/UPicKit/Vendor/CQuickJS/UPSTREAM.md)。

界面中的 Provider 统一称为“存储服务”，用户保存的一组配置称为“上传目标”。品牌图标的来源与许可见 [BrandAssets](Packages/UPicKit/BrandAssets/NOTICE.md)，不统一适用源码许可证。

发行配置与商品合同见 [App Store Connect 配置](docs/release/app-store-connect.md)。免费试用和永久购买是两个非消耗型商品；试用依 Apple 验证的原始交易日期计时，不再由本机钥匙串自行授予。
