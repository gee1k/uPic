# uPic AI、MCP 与 CLI 架构设计

状态：2026 年 12 月 9 日确认并进入全量实施。本设计将 AI 与自动化能力确立为 uPic 2.x 的一等公民，采用“一套原生核心，三种开放形态”的架构，全面兼顾 Mac App Store 沙盒合规、零依赖开箱体验、终端 CLI 工作流与 iOS / iPadOS 原生生态。

## 1. 产品定位与架构总览

在 AI 辅助写作与开发场景（Claude Code、OpenAI Codex、Cursor、Claude Desktop、VS Code / Copilot、Cherry Studio、WorkBuddy 等）中，uPic 扮演**个人媒体与文件发布网关**：

- 云存储凭据永远留在 uPic 本机与 iCloud 同步资料库中，绝不暴露给 AI 上下文。
- AI 发起的每一次上传与转存都自动遵循用户配置的压缩、WebP / AVIF 转换、去位置信息、命名规则与 CDN 后缀，并写入历史画廊自动跨设备同步。
- 坚持 uPic “直传自有存储、无中心中继服务器”的零后端隐私底线。

### 一套核心，三种形态

| 形态 | 适用平台与客户端 | 核心机制 |
| --- | --- | --- |
| **主应用内置原生 MCP Server（Streamable HTTP）** | macOS 26+；所有支持 Streamable HTTP 的客户端（Claude Code、Codex、Cursor、VS Code、Cherry Studio、WorkBuddy 等） | 内置在 `uPic.app` 的 `UPicAutomation`（纯 Swift + `Network.framework`），严格绑定 `127.0.0.1`，提供标准 `/mcp` 与本地 `/v1/*` 接口，无需安装外部运行环境。 |
| **伴侣 CLI（`upic`）+ `stdio` MCP 桥接 + 官方 Skill** | macOS 终端、Coding Agent、Claude Desktop 等仅支持 `stdio` 的客户端，以及 Typora / Obsidian / Raycast / Alfred | 独立分发的轻薄认证客户端（Homebrew `brew install gee1k/tap/upic` 原生通用二进制 + `@upic/mcp` npm 包），本身不含凭据与上传插件；通过读取 `~/Library/Group Containers/group.svend.uPic/Automation/connection.json` 自动发现端口与密钥，流式传输任意本地文件给 `uPic.app`，并在 `uPic.app` 未运行时静默后台唤醒。 |
| **Apple 原生 App Intents** | iOS / iPadOS 26+ 与 macOS 26+（Siri、Apple Intelligence、快捷指令） | 扩展跨平台 `AppIntent` 与 `AppEntity`（`DestinationEntity`、`UploadRecordEntity`），支持上传、转存、列出目标、搜索历史、格式化链接与切换默认目标。 |

## 2. 平台边界

- **macOS**：完整支持内置 Streamable HTTP MCP、本地流式上传 API、伴侣 `upic` CLI、`stdio` MCP 桥接、Agent Skill 与 App Intents。
- **iOS / iPadOS**：系统沙盒禁止子进程与后台常驻监听端口，不提供本地 MCP Server；通过扩展 `AppIntents` 对接 Siri / Apple Intelligence / 快捷指令，并借助 iCloud 历史同步与 Mac 端 AI 工作流天然联动。
- **Web 版 AI**：不自建官方云中继服务；进阶用户可自行通过反向隧道转发本机认证端口。

## 3. 安全、沙盒与权限模型

### 3.1 Mac App Store 沙盒合规
- 主应用在 `Config/macOS.entitlements` 中启用 `com.apple.security.network.server = true`，并强制仅绑定 `127.0.0.1`（绝不绑定 `0.0.0.0`），避免触发局域网隐私弹窗。
- 伴侣 `upic` CLI 与 `@upic/mcp` 作为独立生态包在 `gee1k/uPic-Integrations` 维护和签名公证，不塞入 Mac App Store `.app` 包内，避免 `ITMS-90296` 与沙盒 `argv` 路径拦截冲突。
- 纯 App Store 安装用户无需安装任何外部工具即可通过 Streamable HTTP + 授权目录白名单 + Base64 内容上传完整使用 MCP。

### 3.2 四层纵深防御
1. **默认关闭**：本地服务默认关闭，用户在“设置 → 集成 → AI 与 CLI”中显式开启后才监听回环端口。整个“集成”面板直接平级划分为三个互不冲突的板块：**“AI 与 CLI”**（本地服务专属主场：未开启时仅呈现一张简洁开关卡，开启后依次展示本地服务配置、协议优先的 **MCP 服务接入**（`STDIO` 模式提供 `upic mcp` / `npx -y @upic/mcp` 代码框与可折叠的 `常见客户端配置示例`；`流式 HTTP` 模式直接给出 `MCP 地址` 与 `认证请求头` 代码框；附官方 `SKILL.md`）、`upic` 命令行、权限与目录授权、最近调用记录）、**“第三方应用”**（未开启本地服务时顶部提示快捷指令/开启入口，主体优先展示 `官方扩展`（Obsidian / Raycast / Alfred，本地服务开启时带 `本地服务直连` 标识），其下为默认收起的配置型 `Typora` 卡片与完整指南入口）与**“系统自动化”**（独立于本地服务的 Apple 快捷指令、`upic://` URL Scheme 与内置上传脚本）。
2. **认证与抗 DNS Rebinding**：
   - 强制校验 `Authorization: Bearer <token>`（256-bit 随机令牌，常量时间比对，支持一键重置）。
   - 强制校验 `Host` 必须为 `127.0.0.1` / `localhost` / `[::1]`（含端口）。
   - 严格拒绝携带任意浏览器 `Origin` 请求头的请求（`403 Forbidden`），阻断恶意网页跨源/DNS Rebinding 攻击。
   - App Group 连接描述文件 `Automation/connection.json` 以 POSIX `0600` 写入，服务关闭时移除令牌。
3. **文件系统防护**：
   - 直连路径模式采用 Security-Scoped Bookmarks 授权目录白名单（规范化真实路径，拒绝符号链接逃逸到白名单外）。
   - 内置敏感路径与凭据文件硬黑名单（`.ssh`、`.aws`、`.gnupg`、`.kube`、`Library/Keychains`、`.env`、`*.pem`、`*.key`、`*.p12`、`*.pfx`、`id_rsa`、`id_ed25519` 等），默认拒绝上传。
4. **权限三档分级与审计**：
   - **基础档（默认开启）**：只读感知（状态、目标列表、搜索历史、格式化链接）+ 上传文件/内容/转存 URL（受白名单与黑名单保护）。
   - **隐私读取档（默认关闭）**：上传剪贴板（`allowClipboardUpload`）。
   - **管理与删除档（默认关闭）**：切换默认目标（`allowConfigurationMutation`）、删除本地历史（`allowHistoryDeletion`）、删除远端文件（`allowRemoteDeletion`，支持主 App 二次确认弹窗 `confirmRemoteDeletion`）。
   - **绝对红线**：永不读取/导出/修改存储服务凭据与 Endpoint，永不自动安装或启用第三方插件。
   - **审计日志**：记录最近 100 条 AI / CLI 调用（时间、来源、工具名、参数摘要、状态、耗时），设置页随时可查、可清、可一键停用。

## 4. 协议与工具契约

### 4.1 MCP 协议（`/mcp`，Streamable HTTP）
- 支持 JSON-RPC 2.0：`initialize`、`notifications/initialized`、`ping`、`tools/list`、`tools/call`、`resources/list`、`resources/read`、`prompts/list`、`prompts/get`。
- 协商协议版本：`2025-11-25`（向下兼容 `2025-06-18`、`2025-03-26`）。
- 全部工具标注 MCP Tool Annotations（`readOnlyHint`、`destructiveHint`、`idempotentHint`、`openWorldHint`），返回可读文本 `content` 与结构化 `structuredContent`。

### 4.2 工具列表（11 个高内聚工具）
1. `get_status`（只读）
2. `list_destinations`（只读，不含任何凭据字段）
3. `search_history`（只读，按关键词、目标、类型、排序、分页检索）
4. `format_links`（只读，支持 `app_default` / `url` / `markdown` / `html` / `custom`）
5. `upload_files`（批量逐项返回独立成功/失败结果，默认不覆盖剪贴板）
6. `upload_content`（Base64 或纯文本直传，单次上限 20 MiB）
7. `upload_remote_url`（批量网络链接转存，逐项返回映射）
8. `upload_clipboard`（需开启剪贴板权限）
9. `set_default_destination`（需开启配置管理权限）
10. `reupload_record`（跨目标转存历史记录）
11. `delete_history_record`（需开启删除权限，远端删除独立开关并可选弹窗确认）

### 4.3 本地 CLI / 桥接 REST 端点
- `GET /v1/health`：无需凭据或带凭据检查存活与版本（仅返回不含敏感信息的存活标识）。
- `POST /v1/upload`：认证后接收原始文件二进制（通过请求头传 `X-UPic-Filename`、`X-UPic-Destination`、`X-UPic-Format`、`X-UPic-Template`、`X-UPic-Copy`、`X-UPic-Source-Path`），供 CLI 与 `stdio` 桥接器绕开沙盒路径限制流式上传任意本地文件（上限 200 MiB，落临时文件后流式入队）。
- `POST /v1/tools/<toolName>`：认证后直接调用任意工具并返回结构化 JSON，供 `upic` CLI 复用同一引擎。

### 4.4 商业化与权益策略
- 只读能力（状态、目标列表、搜索历史、格式化链接）：永久免费。
- 上传、转存与跨目标迁移：遵循现有 `Entitlements.canUpload`（7 天免费试用 + 买断 Pro，1.x Mac 老用户自动继承），无权限时返回结构化错误码 `PRO_REQUIRED`。

## 5. 跨平台 App Intents 扩展（iOS / iPadOS & macOS）

在现有 4 个上传 Intent 基础上新增：
- `UploadRecordEntity`（`AppEntity` + `EntityStringQuery`）
- `ListDestinationsIntent`（列出上传目标）
- `SearchUploadHistoryIntent`（搜索上传历史）
- `FormatHistoryLinkIntent`（格式化并可选复制历史链接）
- `SetDefaultDestinationIntent`（切换默认上传目标）
