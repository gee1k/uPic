# uPic 生态集成指南

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

将 **uPic** 接入 **Typora**、**Obsidian**、**Raycast**、**Alfred** 与 **Apple 快捷指令**（macOS / iPhone / iPad）。

## 三种接入方式

1. **内置本地服务（推荐）**：在 **uPic → 设置 → 集成 → AI 与 CLI** 中开启，提供本机 `127.0.0.1` 认证接口与 Streamable HTTP / STDIO MCP 服务，原生接入 **Claude Code**、**OpenAI Codex**、**Cursor**、**VS Code / Copilot**、**Claude Desktop**、**Cherry Studio**、**WorkBuddy**；配合 `upic` 命令行（`brew install gee1k/tap/upic` 或 `npm install -g @upic/mcp`）或直接启用本地服务后，**Obsidian**、**Raycast**、**Alfred** 与 **Typora** 均可直接高速上传并按名称指定上传目标，无需配置 Apple 快捷指令。
2. **Apple 快捷指令 + [`Scripts/upic-upload.sh`](../../Scripts/upic-upload.sh)**：上传本机文件并在标准输出返回链接，适用于 **Typora**、**Obsidian**、**Alfred 文件操作**与命令行脚本。
3. **`upic://` URL Scheme**：一行链接触发剪贴板上传、截图上传或网络图片转存，适用于 **Raycast**、**Alfred**、**BetterTouchTool** 与 **Keyboard Maestro**。

> **菜单栏小技巧**：点击 macOS 菜单栏的 **最近上传**，每条记录都会显示本机缓存缩略图、上传目标与相对时间；直接点击可按当前格式复制链接，**按住 `⌥ Option` 键**可即时切换复制备用格式（当前为 Markdown / HTML / 自定义模板时复制原始 **URL**；当前为 URL 时复制 **Markdown**）。

---

## 1. 前置准备：本地服务（推荐）或 Apple 快捷指令

- **推荐：开启本地服务**：打开 **uPic → 设置 → 集成 → AI 与 CLI**，开启 **“启用本地服务”**，并在终端执行一次 `upic login --token <访问密钥>`（可直接在应用内一键复制）保存本机连接配置。完成后，**Obsidian**、**Raycast**、**Alfred** 与内置上传脚本会自动优先走本地服务直连（并在主应用未运行时静默拉起），支持按名称指定上传目标，无需配置 Apple 快捷指令。
- **可选回退：一键添加快捷指令**：若暂不开启本地服务，请打开 **uPic → 设置 → 集成 → 系统自动化**，点击 **“一键添加快捷指令”**，在系统窗口中点击 **“添加快捷指令”** 添加预置的 **`通过 uPic 上传`**。

uPic 已内置上传脚本，无需手动下载或执行 `chmod +x`：

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh
```

> 如需在终端验证，可执行：`/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh /path/to/sample.png`（成功后在 stdout 输出 `https://...`）。
> 若需要独立的单文件可执行脚本，可在 **设置 → 集成 → 系统自动化** 点击 **“导出上传脚本…”**，uPic 会自动保存并赋予执行权限。

---

## 2. Typora 集成

1. 打开 **Typora → 设置 → 图像**。
2. 将 **插入图片时…** 设为 **上传图片**。
3. 将 **上传服务** 选为 **Custom Command（自定义命令）**。
4. 在 **命令** 栏粘贴以下命令（可在 **uPic → 设置 → 集成** 一键复制）：

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh
```

5. 点击 **验证图片上传选项** 确认上传成功。

### 在 Typora 中指定特定上传目标

- **已开启本地服务（推荐）**：直接在命令后追加 `-t` 指定目标名称（例如 `"博客 R2"`）：

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh -t "博客 R2"
```

- **未开启本地服务（快捷指令回退）**：在“快捷指令”App 中复制 **`通过 uPic 上传`** 并重命名（例如 **`上传到博客 R2`**），把其中 **上传目标** 固定为对应目标（保留末尾的“合并文本”与“停止并输出”动作），然后将 Typora 命令改为：

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh -s "上传到博客 R2"
```

---

## 3. Obsidian 集成（官方插件）

uPic 提供独立的官方 Obsidian 桌面端插件（分发仓 **[gee1k/obsidian-upic](https://github.com/gee1k/obsidian-upic)**，源码统一维护于 **[gee1k/uPic-Integrations](https://github.com/gee1k/uPic-Integrations/tree/main/integrations/obsidian)**），无需依赖任何第三方图床插件：

1. **安装插件**：
   - **社区插件市场 / BRAT（推荐）**：在 Obsidian 社区插件市场直接搜索 **`uPic`** 安装，也可通过 **BRAT** 添加 `gee1k/obsidian-upic` 安装。
   - **手动安装**：前往 [obsidian-upic Releases](https://github.com/gee1k/obsidian-upic/releases/latest) 下载 `manifest.json`、`main.js`、`styles.css`，放入 `<你的笔记库>/.obsidian/plugins/upic/` 并在第三方插件中启用 **uPic**。
2. **验证与使用**：打开 Obsidian → **设置 → uPic**，插件会自动检测 `upic` CLI、本地服务与内置上传脚本/快捷指令状态（未开启本地服务且未安装快捷指令时可直接点 **“一键添加快捷指令”**），点击 **“测试上传”** 即可开始使用。
3. **支持能力**：粘贴/拖入图片自动上传、文件列表与编辑器右键上传、命令面板一键 **上传当前笔记中的所有本地图片** 与 **转存当前笔记中的网络图片**，并支持按笔记库指定上传目标（本地服务直连或备用快捷指令）。

> 完整插件文档与源码构建说明见 [uPic Obsidian 官方插件文档](https://github.com/gee1k/obsidian-upic/blob/main/README-cn.md)。

---

## 4. Raycast 集成

### 官方 Raycast 扩展（推荐）

在 **Raycast Store** 搜索 **`uPic`**（作者 **`Svend`**）一键安装官方扩展（源码维护于 **[gee1k/uPic-Integrations](https://github.com/gee1k/uPic-Integrations/tree/main/integrations/raycast)**），内置 5 项命令：

- **Upload Selected Files**：直接上传当前访达（Finder）中选中的文件并复制链接
- **Upload Files**：选择本地文件上传，支持切换 `URL` / `Markdown` 格式与指定快捷指令
- **Upload Clipboard**：静默上传剪贴板内容
- **Screenshot & Upload**：调用 uPic 配置的截图方式并上传
- **Re-Host Image URL**：自动读取剪贴板中的 HTTP/HTTPS 链接并转存到指定目标

也可前往 [uPic-Integrations Releases](https://github.com/gee1k/uPic-Integrations/releases/latest) 下载 `uPic-raycast.zip` 或查阅 [Raycast 扩展说明](https://github.com/gee1k/uPic-Integrations/blob/main/integrations/raycast/README-cn.md)。

### Quicklinks（零代码快速配置）

在 Raycast 中运行 **Create Quicklink**，按需添加以下快捷入口：

| 名称 | 链接（Link） | 说明 |
| --- | --- | --- |
| **uPic: 上传剪贴板** | `upic://upload-clipboard` | 上传当前剪贴板中的图片或文件并复制链接 |
| **uPic: 截图并上传** | `upic://screenshot` | 调用 uPic 中已配置的截图方式（内置框选/窗口、CleanShot X、Shottr、Longshot、ScreenFloat 2 或自定义 URL） |
| **uPic: 转存网络图片** | `upic://upload-url?url={argument name="图片链接"}` | Raycast 会自动对输入的 HTTP/HTTPS 地址进行 URL 编码 |
| **uPic: 转存到指定图床** | `upic://upload-url?url={argument name="图片链接"}&target=Cloudflare%20R2` | 将远程图片直接转存到指定名称的上传目标 |

可为任意 Quicklink 绑定别名（如 `uc`、`us`、`uu`）或全局快捷键。

### Raycast Script Command 示例

将以下脚本按需保存至你的 Raycast Script Commands 目录：

- **按文件路径参数上传**（通过 `upic-upload` 上传传入文件、复制链接并输出结果）：

```bash
#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title Upload File with uPic
# @raycast.mode compact
# @raycast.packageName uPic
# @raycast.argument1 { "type": "text", "placeholder": "File path" }

set -euo pipefail
TARGET="${1/#\~/$HOME}"
URLS="$(/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh "$TARGET")"
printf '%s' "$URLS" | pbcopy
printf '%s\n' "$URLS"
```

- **静默上传剪贴板**（后台触发剪贴板上传而不打断当前窗口焦点）：

```bash
#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title Upload Clipboard with uPic
# @raycast.mode silent
# @raycast.packageName uPic

open -g "upic://upload-clipboard"
```

---

## 5. Alfred 集成

### 官方 Alfred 工作流（推荐）

前往 [uPic-Integrations Releases](https://github.com/gee1k/uPic-Integrations/releases) 下载 **`uPic.alfredworkflow`** 并双击导入 Alfred（支持 Alfred 5 / 6），无需手动连线即可直接使用：

- 关键词 **`upicc`**：上传剪贴板（可在 Configure Workflow 中自定义）
- 关键词 **`upics`**：截图并上传（可在 Configure Workflow 中自定义）
- 关键词 **`upicu <链接>`**：转存网络图片/文件链接（可在 Configure Workflow 中自定义）
- 文件动作 **Upload with uPic**：多选访达文件一键上传、复制链接并弹出系统通知

详见 [Alfred 工作流说明](https://github.com/gee1k/uPic-Integrations/blob/main/integrations/alfred/README-cn.md)。

### 手动搭建 Open URL 工作流（剪贴板 / 截图 / 网络转存）

在 **Alfred Preferences → Workflows** 新建工作流：

1. **剪贴板上传**：**Keyword**（如 `uc`，无参数）或 **Hotkey** → **Actions → Open URL** → `upic://upload-clipboard`
2. **截图上传**：**Keyword**（如 `us`，无参数）或 **Hotkey** → **Actions → Open URL** → `upic://screenshot`
3. **转存网络链接**：**Keyword**（如 `uu`，Argument Required）→ **Actions → Open URL** → `upic://upload-url?url={query}` *（保持勾选 Alfred 的 **Encode `{query}`**）*

### 文件操作（Universal / File Action）上传选中文件

1. 添加 **Triggers → File Action**（勾选 **Multiple Files** 以支持多选）。
2. 连接 **Actions → Run Script**（`/bin/bash`，输入模式选 **with input as argv**）：

```bash
URLS="$(/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh "$@")"
printf '%s' "$URLS" | pbcopy
printf '%s\n' "$URLS"
```

3. 连接 **Outputs → Post Notification**（标题：`uPic 上传完成`，正文：`{query}`）。

> **BetterTouchTool / Keyboard Maestro**：任意手势或热键均可执行 `open -g "upic://upload-clipboard"` 或 `open -g "upic://screenshot"`（`-g` 参数可在后台触发，不抢占前台窗口焦点）。

---

## 6. Apple 快捷指令（macOS / iPhone / iPad）

uPic 原生内置 8 项跨平台 App Intents，支持 macOS、iOS 与 iPadOS（适配 Siri、Apple Intelligence 与快捷指令）：

| 操作名称 | 主要参数 | 行为说明 |
| --- | --- | --- |
| **通过 uPic 上传** | `文件`、`上传目标`、`目标名称`、`链接格式` | 按输入顺序上传文件并返回格式化链接列表（`[String]`） |
| **上传剪贴板内容** | `上传目标`、`目标名称`、`链接格式` | 读取剪贴板图片/文件/链接/文本，上传后复制并返回格式化链接 |
| **上传最新截图** | `上传目标`、`目标名称`、`链接格式` | 自动读取照片图库中最新一张截图，上传后复制并返回链接 |
| **转存网络链接** | `链接地址`、`上传目标`、`目标名称`、`链接格式` | 下载远程 HTTP/HTTPS 资源并转存至自有图床，复制并返回链接 |
| **列出上传目标** | 无 | 返回已配置的上传目标列表（仅公开元数据，不含凭据） |
| **搜索上传历史** | `关键词`、`数量限制` | 按文件名或上传目标检索跨设备同步的上传记录 |
| **获取历史链接** | `上传记录`、`链接格式`、`复制到剪贴板` | 按指定链接格式生成并可选复制历史记录链接 |
| **切换默认上传目标** | `上传目标` | 更新 uPic 当前默认上传目标 |

**输出格式**可选：**跟随应用设置**、**URL**、**Markdown**、**HTML**、**自定义模板**。

### 推荐实用玩法

- **iPhone 操作按钮 / 轻点背面**：将 **上传最新截图** 绑定到 iPhone Action Button 或「设置 → 辅助功能 → 触控 → 轻点背面」，截屏后一键上传并直接拿到剪贴板链接。
- **macOS 访达快速操作**：新建接收访达文件的快捷指令，串联 **通过 uPic 上传** → **拷贝至剪贴板**。
- **Safari 图片一键转存**：在快捷指令详情中开启「在共享表单中显示（接收 URL）」，添加 **转存网络图片链接** 并将输出格式设为 **Markdown**。

---

## 7. 公开 `upic://` 路由与脚本参数速查

### macOS 公开 URL Scheme 路由

| 路由 | 功能 |
| --- | --- |
| `upic://upload-clipboard` | 上传当前剪贴板中的文件或图片，并按设置复制结果链接 |
| `upic://screenshot` | 启动 uPic 设置中配置的截图工作流 |
| `upic://upload-url?url=<编码后的 http/https 链接>` | 下载远程 `http://` 或 `https://` 资源并上传到当前目标 |
| `upic://upload-url?url=<编码后的 http/https 链接>&target=<编码后的目标名称>` | 下载远程资源并上传到指定名称的上传目标 |
| `upic://x-callback-url/acceptSnip?x-source=<来源>` | 第三方截图软件（如 Longshot）完成截图后的剪贴板回调入口 |

> `upic://` 仅用于剪贴板、截图和公开 HTTP/HTTPS 链接，不支持传入本机文件路径；上传本地文件请使用 `upic-upload.sh` 或快捷指令。

### `Scripts/upic-upload.sh` 参数说明

```sh
upic-upload.sh [选项] <文件1> [文件2 ...]
```

- `-t, --target <名称>`：在已开启本地服务时按名称指定上传目标（也可通过环境变量 `UPIC_DESTINATION` 指定）。
- `-s, --shortcut <名称>`：指定要运行的 Apple 快捷指令名称（未开启本地服务或显式指定快捷指令时生效，也可通过环境变量 `UPIC_SHORTCUT_NAME` 指定）。
- `-o, --output <raw|keep|upic>`：`raw`（默认）自动提取纯 `http(s)://` 链接；`keep` 原样保留快捷指令输出；`upic` 附带 `Output URL:` 头以兼容旧版工具。
- `-u, --upload`：兼容旧版 uPic CLI 参数风格。
- `--batch`：在单次 `shortcuts run` 调用中传入全部文件（默认逐个顺序执行）。
- `--clipboard` / `--screenshot` / `--remote-url <url> [--target <名称>]`：在脚本中直接触发对应的 `upic://` 路由。
- `--dry-run`：仅校验参数并将即将执行的命令输出到 stderr，不实际发起上传。
