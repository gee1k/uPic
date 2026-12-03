# uPic Ecosystem Integrations

<p align="center">
  <strong>English</strong> · <a href="README-cn.md">简体中文</a>
</p>

Connect App Store sandboxed **uPic** to **Typora**, **Obsidian**, **Raycast**, **Alfred**, and **Apple Shortcuts** on macOS, iPhone, and iPad without disabling App Sandbox or exposing local filesystem paths over public URLs.

## How Automation Works in uPic

Because uPic is sandboxed for the Mac App Store, public `upic://` URLs **never accept arbitrary local file paths** (Finder contextual uploads use single-use private App Group receipts instead). Automation builds on two native, sandbox-compliant channels:

1. **Apple Shortcuts & App Intents** — Pass local files safely via `IntentFile` and receive formatted links on stdout via [`Scripts/upic-upload.sh`](../../Scripts/upic-upload.sh). Ideal for **Typora**, **Obsidian**, **Alfred File Actions**, and shell scripts.
2. **Public `upic://` URL Schemes** — Trigger clipboard uploads, screenshots, or remote HTTP/HTTPS URL re-hosting with zero setup. Ideal for **Raycast**, **Alfred**, **BetterTouchTool**, and **Keyboard Maestro**.

> **Menu Bar Tip:** In the macOS menu bar under **Recent Uploads**, each recent item displays its local cached thumbnail, destination, and relative time. Click an item to copy in your active link format, or hold **`⌥ Option`** to copy the alternate format (**URL** when active format is Markdown/HTML/Custom, or **Markdown** when active format is URL).

---

## 1. One-Time Shortcut Setup (Required for Typora, Obsidian & CLI)

Before using `Scripts/upic-upload.sh` with local files, create a single-action Apple Shortcut:

1. Open the **Shortcuts** app on macOS and click **`+`** to create a new shortcut.
2. Name it **`Upload with uPic`** (in Simplified Chinese macOS, **`通过 uPic 上传`** is also auto-detected).
3. Add the action **uPic → Upload with uPic**:
   - **Files**: set to **Shortcut Input**
   - **Output Format**: set to **URL** *(recommended so editors always receive raw `https://` links even when uPic's UI is set to Markdown or HTML)*
   - **Destination**: leave empty to use your default destination in uPic, or pick a specific destination
4. Make the helper script executable and verify from Terminal:

```sh
chmod +x /path/to/uPic/Scripts/upic-upload.sh
/path/to/uPic/Scripts/upic-upload.sh /path/to/sample.png
```

You should receive the clean uploaded `https://...` URL on stdout.

> **Tip:** Copy or symlink `Scripts/upic-upload.sh` to a stable path without spaces, such as `~/.local/bin/upic-upload.sh` or `/usr/local/bin/upic-upload`, so editor configs stay clean.

---

## 2. Typora

Typora supports uploading pasted or dropped images through its **Custom Command** uploader:

1. Open **Typora → Settings → Image**.
2. Set **When Insert...** to **Upload image** (enable **Apply above rules to local images** / **online images** as preferred).
3. Set **Image Uploader** to **Custom Command**.
4. Set **Command** to the full path of `upic-upload.sh`:

```sh
/usr/local/bin/upic-upload
```

*(If you did not symlink it, use the full path such as `/Users/<you>/.local/bin/upic-upload.sh`. If your path contains spaces, wrap it in quotes or move the script to a path without spaces.)*

5. Click **Test Uploader** to verify Typora receives clean uploaded image URLs.

### Targeting a Specific Destination in Typora

Duplicate the `Upload with uPic` shortcut (for example, name it **`Upload to Blog R2`** and select your blog bucket in **Destination**), then set Typora's Custom Command to:

```sh
/usr/local/bin/upic-upload -s "Upload to Blog R2"
```

---

## 3. Obsidian

### Option A: Image Auto Upload Plugin (`obsidian-image-auto-upload-plugin`)

1. In Obsidian, go to **Settings → Community plugins**, install and enable **Image Auto Upload**.
2. Open **Image Auto Upload** settings:
   - **Using the uPic uploader mode**:
     Set **Default uploader** to **uPic** and configure a tiny wrapper script (or point to a wrapper invoking `upic-upload.sh --output upic`) if your plugin version expects legacy `Output URL:` headers, or point directly to `/usr/local/bin/upic-upload`:

     ```sh
     #!/usr/bin/env bash
     exec /usr/local/bin/upic-upload --output upic "$@"
     ```

   - **Using a Custom / Shell Command uploader**:
     Invoke `/usr/local/bin/upic-upload` directly with image path arguments — `upic-upload.sh` accepts both bare file paths and legacy `-u` / `-o url` flags and prints one clean URL per line on stdout.

3. Paste or drag an image into any Obsidian note to upload automatically and replace the local link with the remote URL.

### Option B: Re-hosting Remote Images in Obsidian Notes

To migrate an external image URL to your own storage bucket, invoke uPic's remote URL route from Terminal, Raycast, or a shell command:

```sh
/usr/local/bin/upic-upload --remote-url "https://example.com/diagram.png" --target "Cloudflare R2"
```

uPic downloads the remote image, uploads it to your destination, and copies the formatted link to your clipboard.

---

## 4. Raycast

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
URLS="$(/usr/local/bin/upic-upload "$TARGET")"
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

### Open URL Workflows (Clipboard, Screenshot, Remote URL)

Create a new workflow in **Alfred Preferences → Workflows**:

1. **Clipboard Upload**: **Keyword** (`uc`, no argument) or **Hotkey** → **Actions → Open URL** → `upic://upload-clipboard`
2. **Screenshot Upload**: **Keyword** (`us`, no argument) or **Hotkey** → **Actions → Open URL** → `upic://screenshot`
3. **Re-host Remote URL**: **Keyword** (`uu`, Argument Required) → **Actions → Open URL** → `upic://upload-url?url={query}` *(keep Alfred's **Encode `{query}`** enabled)*

### Universal / File Action (Upload Selected Finder Files)

1. Add **Triggers → File Action** (accepts **Multiple Files**).
2. Connect to **Actions → Run Script** (`/bin/bash`, with **input as argv**):

```bash
URLS="$(/usr/local/bin/upic-upload "$@")"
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
| **Upload Latest Screenshot with uPic** | `Destination`, `Destination Name`, `Output Format` | Grabs the most recent screenshot from Photos (iOS/iPadOS), uploads, copies & returns the link |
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

### Security Boundaries

- Public `upic://` URLs **strictly reject** `file://` URLs, local filesystem paths, embedded URL credentials (`user:pass@host`), unknown query parameters, and oversized payloads.
- Malformed or unauthorized external URLs are ignored silently without stealing focus or accessing local files.
- Finder contextual uploads use private, single-use UUID receipts written inside uPic's App Group container (`FinderUploadInbox`) with per-folder security-scoped bookmarks.

### `Scripts/upic-upload.sh` Options

```sh
upic-upload.sh [options] <file1> [file2 ...]
```

- `-s, --shortcut <name>` — Override the Apple Shortcut name (or set `UPIC_SHORTCUT_NAME`).
- `-o, --output <raw|keep|upic>` — `raw` (default) extracts clean `http(s)://` URLs even if the Shortcut returned Markdown/HTML; `keep` preserves the Shortcut output verbatim; `upic` prefixes `Output URL:` for legacy v1 parsers.
- `-u, --upload` — Accepted for compatibility with legacy uPic CLI arguments.
- `--batch` — Pass all files in one `shortcuts run` invocation instead of per-file sequential calls.
- `--clipboard` / `--screenshot` / `--remote-url <url> [--target <name>]` — Trigger safe `upic://` routes directly from scripts.
- `--dry-run` — Validate arguments and print the resolved command to stderr without running it.
