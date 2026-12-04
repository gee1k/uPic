# uPic Ecosystem Integrations

<p align="center">
  <strong>English</strong> · <a href="README-cn.md">简体中文</a>
</p>

Connect **uPic** with **Typora**, **Obsidian**, **Raycast**, **Alfred**, and **Apple Shortcuts** on macOS, iPhone, and iPad.

## Two Ways to Integrate

1. **Apple Shortcuts + [`Scripts/upic-upload.sh`](../../Scripts/upic-upload.sh)** — Upload local files and print links to stdout. Best for **Typora**, **Obsidian**, **Alfred File Actions**, and shell scripts.
2. **`upic://` URL Schemes** — Trigger clipboard uploads, screenshots, or remote URL re-hosting with a single URL. Best for **Raycast**, **Alfred**, **BetterTouchTool**, and **Keyboard Maestro**.

> **Menu Bar Tip:** In the macOS menu bar under **Recent Uploads**, each recent item displays its local cached thumbnail, destination, and relative time. Click an item to copy in your active link format, or hold **`⌥ Option`** to copy the alternate format (**URL** when active format is Markdown/HTML/Custom, or **Markdown** when active format is URL).

---

## 1. One-Click Shortcut Setup (Required for Typora, Obsidian & CLI)

Open **uPic → Settings → Integrations**:

1. Click **Add Shortcut**, then click **Add Shortcut** in the macOS Shortcuts sheet to install the preconfigured **`Upload with uPic`** shortcut.
2. The upload helper script is already bundled inside `uPic.app` — no download or `chmod +x` required:

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh
```

> To verify from Terminal: `/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh /path/to/sample.png` (prints the uploaded `https://...` URL on stdout).
> Need a standalone executable script path? Click **Export Upload Script…** in **Settings → Integrations** — uPic saves it with execute permission already set.

---

## 2. Typora

1. Open **Typora → Settings → Image**.
2. Set **When Insert...** to **Upload image**.
3. Set **Image Uploader** to **Custom Command**.
4. Paste the bundled command (one-click copy in **uPic → Settings → Integrations**):

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh
```

5. Click **Test Uploader** to verify Typora receives uploaded image URLs.

### Targeting a Specific Destination in Typora

Duplicate **`Upload with uPic`** in the Shortcuts app (for example, name it **`Upload to Blog R2`** and select your blog bucket in **Destination**, keeping the trailing **Combine Text** and **Stop and Output** actions), then set Typora's Custom Command to:

```sh
/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh -s "Upload to Blog R2"
```

---

## 3. Obsidian (Official Plugin)

uPic provides an official Obsidian desktop plugin distributed via **[gee1k/obsidian-upic](https://github.com/gee1k/obsidian-upic)** (source maintained in **[gee1k/uPic-Integrations](https://github.com/gee1k/uPic-Integrations/tree/main/integrations/obsidian)**) — no third-party uploader plugin required:

1. **Install**:
   - **Community Plugins / BRAT (Recommended)**: Search for **uPic** in Obsidian Community Plugins and install directly, or install via **BRAT** using `gee1k/obsidian-upic`.
   - **Manual Install**: Download `manifest.json`, `main.js`, and `styles.css` from [obsidian-upic Releases](https://github.com/gee1k/obsidian-upic/releases/latest) into `<YourVault>/.obsidian/plugins/upic/`, reload Community plugins, and enable **uPic**.
2. **Verify & Use**: Open **Settings → uPic** — the plugin detects `upic-upload.sh` and your Apple Shortcut automatically (with one-click **Add shortcut** if needed). Click **Test upload** to verify.
3. **Capabilities**: Auto-upload on paste/drop, File Explorer & editor context menus, **Upload all local images in current note**, **Re-host remote images in current note**, and per-vault Shortcut overrides.

> Full plugin documentation: [uPic for Obsidian README](https://github.com/gee1k/obsidian-upic/blob/main/README.md).

---

## 4. Raycast

### Official Raycast Extension (Recommended)

Install **uPic** by **Svend** from the **Raycast Store** (source maintained in **[gee1k/uPic-Integrations](https://github.com/gee1k/uPic-Integrations/tree/main/integrations/raycast)**) for 5 native commands:

- **Upload Selected Files** — Upload selected Finder files and copy URLs
- **Upload Files** — Pick local files with `URL` / `Markdown` format & Shortcut selector
- **Upload Clipboard** — Trigger `upic://upload-clipboard` silently
- **Screenshot & Upload** — Trigger `upic://screenshot`
- **Re-Host Image URL** — Auto-fill clipboard HTTP/HTTPS URL and re-host to a named destination

You can also download `uPic-raycast.zip` from [uPic-Integrations Releases](https://github.com/gee1k/uPic-Integrations/releases/latest) or read the [Raycast Extension README](https://github.com/gee1k/uPic-Integrations/blob/main/integrations/raycast/README.md).

### Quicklinks (Zero Code)

Open **Raycast → Create Quicklink** and add any of these:

| Name | Link | Notes |
| --- | --- | --- |
| **uPic: Upload Clipboard** | `upic://upload-clipboard` | Uploads clipboard image/files and copies the link |
| **uPic: Screenshot & Upload** | `upic://screenshot` | Triggers your configured screenshot tool in uPic (Built-in Area/Window, CleanShot X, Shottr, Longshot, ScreenFloat 2, or Custom URL) |
| **uPic: Re-host Image URL** | `upic://upload-url?url={argument name="Image URL"}` | Raycast automatically percent-encodes the pasted HTTP/HTTPS URL |
| **uPic: Re-host to Bucket** | `upic://upload-url?url={argument name="Image URL"}&target=Cloudflare%20R2` | Routes directly to a named destination |

Assign a Raycast hotkey or alias (e.g. `uc`, `us`, `uu`) to any Quicklink for instant access.

### Raycast Script Commands

Save either snippet below in your Raycast Script Commands folder:

- **Upload File by Path Argument** (uploads the passed file via `upic-upload`, copies the URL to clipboard, and prints it):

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

- **Upload Clipboard Silently** (triggers clipboard upload in the background without stealing window focus):

```bash
#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title Upload Clipboard with uPic
# @raycast.mode silent
# @raycast.packageName uPic

open -g "upic://upload-clipboard"
```

---

## 5. Alfred

### Official Alfred Workflow (Recommended)

Download **`uPic.alfredworkflow`** from [uPic-Integrations Releases](https://github.com/gee1k/uPic-Integrations/releases) and double-click to import into Alfred (supports Alfred 5 & 6):

- Keyword **`upicc`** — Upload clipboard (customizable in Configure Workflow)
- Keyword **`upics`** — Screenshot & upload (customizable in Configure Workflow)
- Keyword **`upicu <url>`** — Re-host remote URL (customizable in Configure Workflow)
- File Action **Upload with uPic** — Upload one or more selected files, copy links, and show a notification

See the [Alfred Workflow README](https://github.com/gee1k/uPic-Integrations/blob/main/integrations/alfred/README.md).

### Manual Open URL Workflows (Clipboard, Screenshot, Remote URL)

Create a new workflow in **Alfred Preferences → Workflows**:

1. **Clipboard Upload**: **Keyword** (`uc`, no argument) or **Hotkey** → **Actions → Open URL** → `upic://upload-clipboard`
2. **Screenshot Upload**: **Keyword** (`us`, no argument) or **Hotkey** → **Actions → Open URL** → `upic://screenshot`
3. **Re-host Remote URL**: **Keyword** (`uu`, Argument Required) → **Actions → Open URL** → `upic://upload-url?url={query}` *(keep Alfred's **Encode `{query}`** enabled)*

### Universal / File Action (Upload Selected Finder Files)

1. Add **Triggers → File Action** (accepts **Multiple Files**).
2. Connect to **Actions → Run Script** (`/bin/bash`, with **input as argv**):

```bash
URLS="$(/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh "$@")"
printf '%s' "$URLS" | pbcopy
printf '%s\n' "$URLS"
```

3. Connect to **Outputs → Post Notification** (`Title: Uploaded with uPic`, `Text: {query}`).

> **BetterTouchTool / Keyboard Maestro:** Any trigger can run `open -g "upic://upload-clipboard"` or `open -g "upic://screenshot"` in the background (`-g` prevents stealing window focus).

---

## 6. Apple Shortcuts (macOS, iPhone & iPad)

uPic ships four native App Intents that sync across macOS, iOS, and iPadOS:

| Action Title | Key Parameters | Behavior |
| --- | --- | --- |
| **Upload with uPic** | `Files`, `Destination`, `Destination Name`, `Output Format` | Uploads files in input order and returns formatted links (`[String]`) |
| **Upload Clipboard with uPic** | `Destination`, `Destination Name`, `Output Format` | Uploads clipboard image/file/URL/text, copies formatted link, and returns it |
| **Upload Latest Screenshot with uPic** | `Destination`, `Destination Name`, `Output Format` | Grabs the most recent screenshot from Photos, uploads, copies & returns the link |
| **Re-host URL with uPic** | `URL`, `Destination`, `Destination Name`, `Output Format` | Downloads a remote HTTP/HTTPS URL, uploads it to your storage, copies & returns the link |

`Output Format` options: **App Default**, **URL**, **Markdown**, **HTML**, **Custom Template**.

### Popular Shortcut Ideas

- **iPhone Action Button / Back Tap**: Bind **Upload Latest Screenshot with uPic** directly to the Action Button or Settings → Accessibility → Touch → Back Tap to take a screenshot and instantly get a shareable link on your clipboard.
- **macOS Finder Quick Action**: Create a Shortcut receiving Files from Finder, add **Upload with uPic**, followed by **Copy to Clipboard**.
- **Safari Image Re-host**: Enable "Show in Share Sheet" (accepting URLs) and run **Re-host URL with uPic** with **Output Format** set to **Markdown**.

---

## 7. Public `upic://` URL Scheme & Script Reference

### Public URL Routes (macOS)

| Route | Description |
| --- | --- |
| `upic://upload-clipboard` | Uploads current clipboard file or image and copies the resulting link |
| `upic://screenshot` | Starts the screenshot method configured in uPic Settings |
| `upic://upload-url?url=<encoded_http_url>` | Downloads and uploads a remote `http://` or `https://` resource using the current destination |
| `upic://upload-url?url=<encoded_http_url>&target=<encoded_name>` | Downloads and uploads a remote `http://` or `https://` resource to a specific named destination |
| `upic://x-callback-url/acceptSnip?x-source=<app>` | Callback for external screenshot tools (such as Longshot) to hand off a clipboard screenshot |

> `upic://` routes handle clipboard, screenshot, and public HTTP/HTTPS URLs only; use `upic-upload.sh` or Shortcuts for local files.

### `Scripts/upic-upload.sh` Options

```sh
upic-upload.sh [options] <file1> [file2 ...]
```

- `-s, --shortcut <name>` — Override the Apple Shortcut name (or set `UPIC_SHORTCUT_NAME`).
- `-o, --output <raw|keep|upic>` — `raw` (default) extracts clean `http(s)://` URLs; `keep` preserves the Shortcut output verbatim; `upic` prefixes `Output URL:` for legacy v1 parsers.
- `-u, --upload` — Accepted for compatibility with legacy uPic CLI arguments.
- `--batch` — Pass all files in one `shortcuts run` invocation instead of per-file sequential calls.
- `--clipboard` / `--screenshot` / `--remote-url <url> [--target <name>]` — Trigger `upic://` routes from scripts.
- `--dry-run` — Validate arguments and print the resolved command to stderr without running it.
