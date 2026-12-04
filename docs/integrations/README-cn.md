# uPic 生态集成指南

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

将 **uPic** 接入 **Typora**、**Obsidian**、**Raycast**、**Alfred** 与 **Apple 快捷指令**（macOS / iPhone / iPad）。

## 两种接入方式

1. **Apple 快捷指令 + [`Scripts/upic-upload.sh`](../../Scripts/upic-upload.sh)**：上传本机文件并在标准输出返回链接，适用于 **Typora**、**Obsidian**、**Alfred 文件操作**与命令行脚本。
2. **`upic://` URL Scheme**：一行链接触发剪贴板上传、截图上传或网络图片转存，适用于 **Raycast**、**Alfred**、**BetterTouchTool** 与 **Keyboard Maestro**。

> **菜单栏小技巧**：点击 macOS 菜单栏的 **最近上传**，每条记录都会显示本机缓存缩略图、上传目标与相对时间；直接点击可按当前格式复制链接，**按住 `⌥ Option` 键**可即时切换复制备用格式（当前为 Markdown / HTML / 自定义模板时复制原始 **URL**；当前为 URL 时复制 **Markdown**）。

---

## 1. 一键配置快捷指令（Typora / Obsidian / CLI 前置步骤）

在 uPic 中打开 **设置 → 集成**：

1. 点击 **「一键添加快捷指令」**，在弹出的系统窗口中点击 **「添加快捷指令」**（会自动添加预置好的 **`通过 uPic 上传`**）。
2. uPic 已内置上传脚本，无需手动下载或执行 `chmod +x`，直接复制下方命令即可使用：

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh
```

> 如需在终端验证，可执行：`/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh /path/to/sample.png`（成功后在 stdout 输出 `https://...`）。
> 若需要独立的单文件可执行脚本，可在 **设置 → 集成** 点击 **「导出上传脚本…」**，uPic 会自动保存并赋予执行权限。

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

### 在 Typora 中指定特定图床

在「快捷指令」App 中复制 **`通过 uPic 上传`** 并重命名（例如 **`上传到博客 R2`**），把其中 **上传目标** 固定为对应图床（保留末尾的「合并文本」与「停止并输出」动作），然后将 Typora 命令改为：

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh -s "上传到博客 R2"
```

---

## 3. Obsidian 集成

### 方式一：Image Auto Upload 插件（`obsidian-image-auto-upload-plugin`）

1. 在 Obsidian 中进入 **设置 → 第三方插件**，安装并启用 **Image Auto Upload**。
2. 打开 **Image Auto Upload** 插件设置：
   - **Custom（自定义命令）模式（推荐）**：直接填入：
     ```sh
     /bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh
     ```
   - **内置 uPic 模式**：在 **uPic → 设置 → 集成** 点击 **「导出 Obsidian uPic 脚本…」**（自动赋予执行权限并复制路径），将导出的脚本路径填入插件的 **uPic 路径** 即可。
3. 在笔记中粘贴或拖入图片即可自动上传并替换链接。

### 方式二：转存笔记中的网络图片

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh --remote-url "https://example.com/diagram.png" --target "Cloudflare R2"
```

---

## 4. Raycast 集成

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

### Open URL 工作流（剪贴板 / 截图 / 网络转存）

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

uPic 原生内置 4 项跨平台 App Intents，支持 macOS、iOS 与 iPadOS：

| 操作名称 | 主要参数 | 行为说明 |
| --- | --- | --- |
| **通过 uPic 上传** | `文件`、`上传目标`、`目标名称`、`输出格式` | 按输入顺序上传文件并返回格式化链接列表（`[String]`） |
| **上传剪贴板内容** | `上传目标`、`目标名称`、`输出格式` | 读取剪贴板图片/文件/链接/文本，上传后复制并返回格式化链接 |
| **上传最新截图** | `上传目标`、`目标名称`、`输出格式` | 自动读取照片图库中最新一张截图，上传后复制并返回链接 |
| **转存网络图片链接** | `链接地址`、`上传目标`、`目标名称`、`输出格式` | 下载远程 HTTP/HTTPS 资源并转存至自有图床，复制并返回链接 |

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

- `-s, --shortcut <名称>`：指定要运行的 Apple 快捷指令名称（也可通过环境变量 `UPIC_SHORTCUT_NAME` 指定）。
- `-o, --output <raw|keep|upic>`：`raw`（默认）自动提取纯 `http(s)://` 链接；`keep` 原样保留快捷指令输出；`upic` 附带 `Output URL:` 头以兼容旧版工具。
- `-u, --upload`：兼容旧版 uPic CLI 参数风格。
- `--batch`：在单次 `shortcuts run` 调用中传入全部文件（默认逐个顺序执行）。
- `--clipboard` / `--screenshot` / `--remote-url <url> [--target <名称>]`：在脚本中直接触发对应的 `upic://` 路由。
- `--dry-run`：仅校验参数并将即将执行的命令输出到 stderr，不实际发起上传。
