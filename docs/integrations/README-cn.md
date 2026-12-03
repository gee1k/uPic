# uPic 生态集成指南

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

本指南介绍如何将 App Store 沙盒版 **uPic** 无缝接入 **Typora**、**Obsidian**、**Raycast**、**Alfred** 与 **Apple 快捷指令**（macOS / iPhone / iPad），全程保持 App Sandbox 安全边界，绝不通过公开 URL 暴露本机文件路径。

## uPic 自动化机制说明

为了符合 Mac App Store 沙盒安全要求，公开的 `upic://` URL Scheme **绝不接受任意本机文件路径**（访达右键上传通过私有 App Group 一次性回执完成）。第三方工具集成基于以下两种原生安全通道：

1. **Apple 快捷指令与 App Intents**：通过系统 `IntentFile` 安全传入本机文件，并配合 [`Scripts/upic-upload.sh`](../../Scripts/upic-upload.sh) 在标准输出（stdout）直接返回干净的上传链接，适用于 **Typora**、**Obsidian**、**Alfred 文件操作**与命令行脚本。
2. **公开 `upic://` URL Scheme**：零配置触发剪贴板上传、截图上传与网络链接转存，适用于 **Raycast**、**Alfred**、**BetterTouchTool** 与 **Keyboard Maestro**。

> **菜单栏小技巧**：点击 macOS 菜单栏的 **最近上传**，每条记录都会显示本机缓存缩略图、上传目标与相对时间；直接点击可按当前格式复制链接，**按住 `⌥ Option` 键**可即时切换复制备用格式（当前为 Markdown / HTML / 自定义模板时复制原始 **URL**；当前为 URL 时复制 **Markdown**）。

---

## 1. 创建基础快捷指令（Typora / Obsidian / CLI 前置步骤）

使用 `Scripts/upic-upload.sh` 上传本机文件前，只需创建一个单步骤快捷指令（约 30 秒）：

1. 打开 macOS **快捷指令（Shortcuts）** App，点击 **`+`** 新建快捷指令。
2. 命名为 **`通过 uPic 上传`**（英文系统下命名为 **`Upload with uPic`**，`upic-upload.sh` 会自动识别中英文名称）。
3. 添加操作 **uPic → 通过 uPic 上传**：
   - **文件**：设为 **快捷指令输入**
   - **输出格式**：建议设为 **URL** *（这样即使 uPic 主界面选择了 Markdown 或 HTML，编辑器依然稳定获得纯 `https://` 链接）*
   - **上传目标**：留空即使用 uPic 默认上传目标，也可固定为指定图床
4. 为辅助脚本添加可执行权限并在终端验证：

```sh
chmod +x /path/to/uPic/Scripts/upic-upload.sh
/path/to/uPic/Scripts/upic-upload.sh /path/to/sample.png
```

成功时会在标准输出（stdout）打印干净的 `https://...` 链接。

> **建议**：将 `Scripts/upic-upload.sh` 复制或软链接到不含空格的固定路径（例如 `~/.local/bin/upic-upload.sh` 或 `/usr/local/bin/upic-upload`），方便各编辑器长期引用。

---

## 2. Typora 集成

Typora 支持通过 **自定义命令（Custom Command）** 在粘贴或拖入图片时自动调用 uPic 上传：

1. 打开 **Typora → 设置 → 图像**。
2. 将 **插入图片时…** 设为 **上传图片**（可按需勾选对本地图片 / 网络图片应用规则）。
3. 将 **上传服务** 选为 **Custom Command（自定义命令）**。
4. 在 **命令** 栏填入 `upic-upload.sh` 的完整路径：

```sh
/usr/local/bin/upic-upload
```

*（如未建立软链接，请填写实际绝对路径，例如 `/Users/<你的用户名>/.local/bin/upic-upload.sh`；路径建议避免空格。）*

5. 点击 **验证图片上传选项**，确认测试图片上传成功并返回有效链接。

### 在 Typora 中指定特定图床

复制上述快捷指令并重命名为例如 **`上传到博客 R2`**，在其中固定 **上传目标**，随后将 Typora 的自定义命令改为：

```sh
/usr/local/bin/upic-upload -s "上传到博客 R2"
```

---

## 3. Obsidian 集成

### 方式一：Image Auto Upload 插件（`obsidian-image-auto-upload-plugin`）

1. 在 Obsidian 中进入 **设置 → 第三方插件**，安装并启用 **Image Auto Upload**。
2. 打开 **Image Auto Upload** 插件设置：
   - **使用内置 uPic 模式**：
     将 **默认上传器** 设为 **uPic**。若所用插件版本需要兼容旧版 uPic CLI 的 `Output URL:` 输出头，可创建一个两行包装脚本并填作 **uPic 路径**：

     ```sh
     #!/usr/bin/env bash
     exec /usr/local/bin/upic-upload --output upic "$@"
     ```

   - **使用自定义命令（Custom）模式**：
     直接将命令指向 `/usr/local/bin/upic-upload` 即可。脚本同时兼容直接传入文件路径以及旧版 `-u` / `-o url` 参数，并在 stdout 每行输出一条干净的链接。

3. 在任意笔记中粘贴或拖入图片，插件将自动调用 uPic 上传并替换为云端链接。

### 方式二：转存笔记中的网络图片

如需将外链图片转存到自己的云存储，可通过命令行、Raycast 或 Alfred 调用远程链接转存路由：

```sh
/usr/local/bin/upic-upload --remote-url "https://example.com/diagram.png" --target "Cloudflare R2"
```

uPic 会在后台下载并上传到目标存储，同时自动将格式化后的链接写入剪贴板。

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
URLS="$(/usr/local/bin/upic-upload "$TARGET")"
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
URLS="$(/usr/local/bin/upic-upload "$@")"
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
| **上传最新截图** | `上传目标`、`目标名称`、`输出格式` | iOS / iPadOS 自动读取相册中最新一张截图，上传后复制并返回链接 |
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

### 安全边界

- 公开 `upic://` 路由**严格拒绝** `file://` 地址、本机文件系统路径、携带账号密码的 URL（`user:pass@host`）、未声明的多余查询参数及超长载荷。
- 非法或不受支持的外部链接会被静默忽略，绝不弹出干扰窗口，也绝不访问本机文件。
- 访达右键上传始终由 App Group 私有容器内的一次性 UUID 回执（`FinderUploadInbox`）与用户显式授权的目录书签保护。

### `Scripts/upic-upload.sh` 参数说明

```sh
upic-upload.sh [选项] <文件1> [文件2 ...]
```

- `-s, --shortcut <名称>`：指定要运行的 Apple 快捷指令名称（也可通过环境变量 `UPIC_SHORTCUT_NAME` 指定）。
- `-o, --output <raw|keep|upic>`：`raw`（默认）自动提取纯 `http(s)://` 链接，避免编辑器二次包裹 Markdown/HTML；`keep` 原样保留快捷指令返回的文本；`upic` 附带 `Output URL:` 头以兼容旧版工具。
- `-u, --upload`：兼容旧版 uPic CLI 参数风格。
- `--batch`：在单次 `shortcuts run` 调用中一次性传入全部文件（默认逐个顺序执行，确保单步快捷指令稳定按序输出）。
- `--clipboard` / `--screenshot` / `--remote-url <url> [--target <名称>]`：在脚本中直接触发对应的安全 `upic://` 路由。
- `--dry-run`：仅校验参数并将即将执行的命令输出到 stderr，不实际发起上传。
