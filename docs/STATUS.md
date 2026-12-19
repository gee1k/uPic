# uPic 工程与发行状态

更新日期：2026-12-19。

## 核心能力

| 模块 | 状态 | 说明 |
| --- | --- | --- |
| 原生主应用（macOS / iOS / iPadOS 26+） | 已完成 | 共享 `UPicKit` 核心与原生界面；macOS 统一 Liquid Glass 标题栏导航，iOS / iPadOS 自适应标签栏布局 |
| 品牌图标与视觉体系 | 已完成 | 沿用经典蓝云母版（`Brand/Sources/`），覆盖 `AppIcon.icon`、macOS 菜单栏矢量路径、Finder 彩色图标与应用内标识 |
| 上传流水线、图片处理与历史画廊 | 已完成 | 原生直传与断点恢复、按目标目录与命名模板（`{shortid}` / `{timestamp}` / `{md5}`）、WebP / AVIF / JPEG / PNG 转换压缩与省流统计、网络 URL 转存、URL 路径编码 / CDN 后缀 / 输出模板预设、可选远端删除；历史宫格/表格双视图、批量删除记录、批量复制分享、类型筛选、跨目标转存与原图预览 |
| 原生 AI、MCP 与 CLI（`UPicAutomation`） | 已完成 | macOS 主应用在“设置 → 集成”中融合原生纯 Swift 回环 Streamable HTTP MCP Server（`127.0.0.1` + Bearer 密钥 + Origin/Host 防护 + 授权目录白名单 + 敏感路径硬黑名单 + 三档权限控制 + 审计日志）、AI 客户端一键接入向导（Claude Code / Codex / Cursor / Claude Desktop / VS Code / Cherry Studio / WorkBuddy）与官方 `SKILL.md` 导出；生态仓配套单文件原生 `upic` CLI（Homebrew / Releases）与 `@upic/mcp`（npm 同时提供 `upic` CLI 与 `upic-mcp`），Obsidian / Raycast / Alfred / `upic-upload.sh` 均优先使用 `upic` CLI 或本地服务直传，Apple 快捷指令降为可选备用通道；设计见 [AI、MCP 与 CLI 架构设计](design/ai-mcp-and-cli.md) |
| 系统入口与生态集成 | 已完成 | macOS 菜单栏拖拽与缩略图（`⌥ Option` 复制备用格式）、带缩略图与压缩统计的上传完成通知、内置与第三方截图接入、Finder 右键扩展、系统分享、全局快捷键、「设置 → 集成」引导页（一键导入快捷指令、内置/导出 `upic-upload.sh`，以及官方 Obsidian 插件、Raycast 扩展、Alfred 工作流、`upic` CLI 与 `@upic/mcp` [gee1k/uPic-Integrations](https://github.com/gee1k/uPic-Integrations)，[生态集成指南](integrations/README-cn.md)）；iOS / iPadOS 与 macOS 共享 8 项 App Intents（上传/转存/列目标/搜历史/取链接/切默认目标），适配 Siri、Apple Intelligence 与快捷指令 |
| iCloud 同步 | 已完成 | 上传目标、偏好与历史跨设备自动同步；原文件与上传队列留在本机 |
| 插件系统与 10 个官方插件 | 已完成 | [内置插件版本表](../OfficialPlugins/README.md)，7 个支持远端删除。支持服务预设、中英文地域下拉、HTTP/HTTPS 自填地址、`.upicplugin` 安装、按宿主版本筛选和 HTTPS + SHA-256 更新 |
| 中英文双语 | 已完成 | 主应用、全部系统扩展与 10 个官方插件均提供完整中英文资源（`Scripts/check-localization.py` 校验 0 错误） |
| StoreKit 商业化 | 已完成 | 7 天免费试用（不自动续费）+ 按平台一次性永久 Pro 解锁；macOS 1.x 老用户自动继承永久 Pro |
| 官网与品牌视觉 | 已完成 | 5 张跨平台宣传视觉图（`Brand/Promo/`）与双语官网、支持页、隐私政策（[upic.svend.cc](https://upic.svend.cc/)） |

## 自动化验证门禁

CI（`.github/workflows/ci.yml`）与本地发布前检查：

- `npm --prefix PluginSDK run check && npm --prefix PluginSDK run package`
- `node --test Scripts/Validation/plugin-release.test.mjs`
- `python3 PluginSDK/tests/reference-vectors.py`
- `python3 -B -m unittest discover -s Scripts/Validation/tests -p 'test_*.py'`
- `python3 -B Scripts/check-localization.py`
- `swift Scripts/generate-icons.swift && ./Scripts/generate-project.sh`
- `swift test --package-path Packages/UPicKit`
- `xcodebuild` 构建 `uPic-macOS`、`uPic-iOS` 及运行 `uPic-macOS-ShareTests`、`uPic-macOS-FinderTests`

## App Store 发行检查项

详见[应用与插件发布手册](release/app-and-plugins.md)和[App Store Connect 配置](release/app-store-connect.md)。

- [x] 完成双语商店元数据、截图、内购商品与年龄分级配置。
- [x] 上线双语官网、支持页与隐私政策并接入应用内入口。
- [x] 完成 TestFlight 构建（macOS Build 133 / iOS Build 134）上传与外部测试分发/提审。
- [x] 2.0.0（macOS Build 133 / iOS Build 134）及四项内购商品均已通过审核并正式上架 App Store（`可分发`）。
- [x] 完成 2.1.2（macOS Build 141 / iOS Build 141）全量验证、归档上传、商店资料更新与 App Review 过审发布（双端均为 `READY_FOR_SALE`）：在 2.1.1 全量升级（原生 MCP / `upic` CLI / `upload.steps`、`config.presets` 多变体与地域下拉、全新 iOS 表单、品牌化 iOS 灵动岛）基础上，新增 S3 兼容存储可选对象 ACL 覆盖（默认沿用存储桶权限，R2 预设默认隐藏）、放开各官方插件公开访问地址的 HTTP/HTTPS 支持、应用内插件更新提醒与一键升级/批量审核（官方内置插件常规修复自动静默更新），并优化全部 10 个官方插件文案与 iOS 预览链接自然折行（S3 `1.2.0`、OSS/COS/七牛 `1.1.1`、Imgur `1.1.2`、GitHub/兰空/S.EE/WebDAV/自定义 HTTP `1.0.3`）。
- [x] 2.1.2 已通过 `plugin-artifacts.yml` 同步发布全部 10 个官方插件包、更新元数据 JSON 与 `registry.json` 至 Cloudflare R2，并同步更新 `gee1k/uPic-Plugins` 与 `gee1k/uPic-Website`。
- [x] 2.1.3（macOS Build 142 / iOS Build 143）已上传至 TestFlight，记录该批构建的内置版本供核对。新增全应用 HTTP/HTTPS 自填服务地址支持（含 IPv6 与 ATS 审核说明）、历史记录批量删除、全应用 5 大模块体验排查修复、iOS 灵动岛展开时的图标和进度条裁切修复及全部 10 个官方插件版本升级（S3 `1.2.1`、OSS/COS/七牛 `1.1.2`、Imgur `1.1.3`、GitHub/兰空/S.EE/WebDAV/自定义 HTTP `1.0.4`）。
- [x] 2.1.3 Build 144 已在 iOS 和 macOS TestFlight 处理完成，均已关联内部测试组 `App Store Connect Users`。两端从此构建开始按 `minHostVersion` 选择兼容插件。两端主应用及分享扩展均内置 S3 `1.2.2`、OSS/COS/七牛 `1.1.3`、Imgur `1.1.4`、GitHub/兰空/S.EE/WebDAV/自定义 HTTP `1.0.5`。
- [x] [Publish Plugins](https://github.com/gee1k/uPic/actions/runs/50468583243) 已发布上述 10 个包和更新索引，最低宿主版本均为 `2.1.3`。[公开目录](https://github.com/gee1k/uPic-Plugins/commit/cc415086d0f8b10e00653b45a9fd3c4d380bb6cc)与 [R2 镜像](https://plugins.upic.svend.cc/registry.json) 内容一致。用 2.1.2 和 Build 142 / 143 的更新代码及归档内置插件复核，旧版读取保留的顶层索引，均未收到新包或发生降级。详见[发布手册](release/app-and-plugins.md)。
- [x] 2.1.3 Build 145 已上传两端 TestFlight，增加本机已验证永久购买的 30 天缓冲和原购买账户恢复入口。试用、家庭共享与 Mac 旧版资格规则不变。
- [x] 2026-12-19，iOS 和 macOS 的 2.1.3（Build 146，`902b831`）均已提交 App Review。提交后两端均显示“等待审核”，保留手动发布。沿用 Build 144 内置插件。暂时无法验证应用信息时保留原购买期限并暂停该笔授权，重试成功后按原期限恢复。分享扩展分别提示更新购买状态、首次使用和试用结束。
  - iOS 模拟器和 macOS 各通过 20 项 StoreKit 测试，覆盖购买记录暂缺、重试、过期、撤销和环境隔离。使用 StoreKit 测试环境模拟购买记录变化，未切换真实 Apple 账户。
  - 已校验两端发行包的 6 个签名目标，并在 iPhone 16 Pro 上安装、启动 TestFlight 146。另用独立测试应用核对恢复购买入口、历史列表和大字模式分享结果。
