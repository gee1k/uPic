#!/usr/bin/env bash
#
# upic-upload.sh — macOS CLI upload helper for uPic
#
# Wraps macOS `shortcuts run` for local file uploads so editors such as Typora
# (Custom Command) and the official uPic Obsidian plugin receive clean uploaded URLs
# on stdout, and wraps `upic://` URL routes for clipboard, screenshot, and
# remote-URL re-hosting workflows.
#
# Compatible with stock macOS /bin/bash (Bash 3.2+) with zero third-party
# dependencies.

set -euo pipefail

SHORTCUT_NAME="${UPIC_SHORTCUT_NAME:-}"
SHORTCUT_EXPLICIT=0
OUTPUT_MODE="raw"        # raw | keep | upic
LINK_FORMAT="url"        # url | app_default | markdown | html | custom
BATCH_MODE=0
DRY_RUN=0
ACTION="files"           # files | clipboard | screenshot | remote-url
REMOTE_URL=""
TARGET_NAME=""
FILES=()

usage() {
  cat <<'EOF'
Usage:
  upic-upload.sh [options] <file1> [file2 ...]
  upic-upload.sh --clipboard [--shortcut <name>]
  upic-upload.sh --screenshot
  upic-upload.sh --remote-url <https://...> [--target <destination>]

Options:
  -s, --shortcut <name>     Apple Shortcut name (default: auto-detect
                            "Upload with uPic" / "通过 uPic 上传", or
                            $UPIC_SHORTCUT_NAME)
  -o, --output <mode>       Output format on stdout:
                              raw  (default) clean http(s) URL per line
                              keep preserve Shortcut output verbatim
                              upic legacy "Output URL:" header + raw URLs
                              url  alias for raw (legacy uPic CLI compat)
  -u, --upload              Accepted for legacy uPic CLI / Obsidian compat
      --format <format>     Link Format for Local Service or upic CLI uploads:
                            url, markdown, html, custom, or keep (app default)
      --keep-format         Alias for --output keep
      --batch               Pass all files in a single `shortcuts run` call
      --clipboard           Trigger clipboard upload (upic://upload-clipboard)
      --screenshot          Trigger screenshot workflow (upic://screenshot)
      --remote-url <url>    Re-host a remote http(s) URL (upic://upload-url)
  -t, --target <name>       Destination for files or --remote-url
      --dry-run             Validate inputs and print commands without running
  -h, --help                Show this help message

Examples:
  # Typora Custom Command (no download or chmod needed):
  /bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh

  # Upload specific images with a custom Shortcut targeting a specific bucket:
  upic-upload.sh -s "Upload to R2" ~/Desktop/shot.png

  # Re-host an image URL to a named destination via Raycast / Alfred / CLI:
  upic-upload.sh --remote-url "https://example.com/pic.png" --target "Cloudflare R2"
EOF
}

die() {
  printf 'upic-upload: error: %s\n' "$1" >&2
  exit 1
}

require_macos() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    die "this helper requires macOS."
  fi
}

resolve_file_path() {
  local input="$1"
  local dir base abs_dir
  dir="$(dirname -- "$input")"
  base="$(basename -- "$input")"
  abs_dir="$(cd -P -- "$dir" 2>/dev/null && pwd -P)" || return 1
  if [[ "$abs_dir" == "/" ]]; then
    printf '/%s\n' "$base"
  else
    printf '%s/%s\n' "$abs_dir" "$base"
  fi
}

percent_encode() {
  local LC_ALL=C
  local string="$1"
  local length="${#string}"
  local i ch ord hex encoded=""
  for (( i = 0; i < length; i++ )); do
    ch="${string:i:1}"
    case "$ch" in
      [a-zA-Z0-9.~_-])
        encoded="${encoded}${ch}"
        ;;
      *)
        printf -v ord '%d' "'$ch"
        printf -v hex '%%%02X' "$(( ord & 0xFF ))"
        encoded="${encoded}${hex}"
        ;;
    esac
  done
  printf '%s' "$encoded"
}

validate_http_url() {
  local url="$1"
  if [[ ! "$url" =~ ^https?://[^[:space:]/]+ ]]; then
    return 1
  fi
  return 0
}

unescape_html_url() {
  local s="$1"
  s="${s//&amp;/&}"
  s="${s//&quot;/\"}"
  s="${s//&lt;/<}"
  s="${s//&gt;/>}"
  printf '%s' "$s"
}

extract_url_from_line() {
  local line="$1"
  # Strip CR and leading/trailing horizontal whitespace
  line="${line%$'\r'}"
  line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [[ -z "$line" ]] && return 1

  # 1. Exact raw http(s) URL
  if [[ "$line" =~ ^https?://[^[:space:]]+$ ]]; then
    printf '%s\n' "$line"
    return 0
  fi

  # 2. Markdown angle-bracket target (uPic's native Markdown output: ![alt](<url>))
  local angle_target='<(https?://[^<>]+)>'
  if [[ "$line" =~ $angle_target ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi

  # 3. HTML <img src="..."> attribute
  if [[ "$line" =~ src=\"(https?://[^\"]+)\" ]]; then
    unescape_html_url "${BASH_REMATCH[1]}"
    printf '\n'
    return 0
  fi
  if [[ "$line" =~ src=\'(https?://[^\']+)\' ]]; then
    unescape_html_url "${BASH_REMATCH[1]}"
    printf '\n'
    return 0
  fi

  # 4. Standard Markdown ![alt](url) or [text](url)
  if [[ "$line" =~ \]\((https?://[^[:space:]\)]+)\) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi

  # 5. Fallback: first http(s) URL token on the line
  if [[ "$line" =~ (https?://[^[:space:]\"\'<>]+) ]]; then
    local candidate="${BASH_REMATCH[1]}"
    candidate="${candidate%)}"
    printf '%s\n' "$candidate"
    return 0
  fi

  return 1
}

resolve_shortcut_name() {
  if [[ -n "$SHORTCUT_NAME" ]]; then
    printf '%s' "$SHORTCUT_NAME"
    return 0
  fi

  local available=""
  if command -v shortcuts >/dev/null 2>&1; then
    available="$(shortcuts list 2>/dev/null || true)"
  fi

  local candidate
  for candidate in "Upload with uPic" "通过 uPic 上传"; do
    if printf '%s\n' "$available" | grep -Fxq -- "$candidate"; then
      printf '%s' "$candidate"
      return 0
    fi
  done

  printf '%s' "Upload with uPic"
}

run_shortcut_once() {
  local shortcut="$1"
  shift
  local tmp_dir="$1"
  shift
  local out_file="$tmp_dir/output.txt"
  local err_file="$tmp_dir/stderr.txt"
  rm -f -- "$out_file" "$err_file"

  local cmd=(shortcuts run "$shortcut")
  local f
  for f in "$@"; do
    cmd+=(-i "$f")
  done
  cmd+=(-o "$out_file" --output-type public.plain-text)

  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf '[dry-run]' >&2
    local arg escaped
    for arg in "${cmd[@]}"; do
      if [[ "$arg" =~ ^[A-Za-z0-9_./:@+-]+$ ]]; then
        printf ' %s' "$arg" >&2
      else
        escaped="${arg//\'/\'\\\'\'}"
        printf " '%s'" "$escaped" >&2
      fi
    done
    printf '\n' >&2
    return 0
  fi

  local stdout_fallback=""
  if ! stdout_fallback="$("${cmd[@]}" 2>"$err_file")"; then
    local err_msg=""
    [[ -f "$err_file" ]] && err_msg="$(cat -- "$err_file")"
    if [[ -n "$err_msg" ]]; then
      printf 'upic-upload: shortcuts failed: %s\n' "$err_msg" >&2
    fi
    printf 'upic-upload: ensure the "%s" Shortcut is added (open uPic -> Settings -> Integrations to add it in one click).\n' "$shortcut" >&2
    return 1
  fi

  if [[ -s "$out_file" ]]; then
    cat -- "$out_file"
    # Ensure trailing newline
    printf '\n'
  elif [[ -n "$stdout_fallback" ]]; then
    printf '%s\n' "$stdout_fallback"
  else
    die "shortcut \"$shortcut\" produced no output (ensure it ends with \"Stop and Output\" / \"停止并输出\", or re-add it from uPic -> Settings -> Integrations)."
  fi
}

# Fast-path: when uPic's built-in Local MCP & CLI Service is enabled and live,
# stream files directly over 127.0.0.1 without Shortcuts overhead. Falls back
# transparently to Apple Shortcuts when disabled, unreachable, or when an
# explicit Shortcut name (-s) is requested.
LOCAL_SERVICE_HOST=""
LOCAL_SERVICE_PORT=""
LOCAL_SERVICE_TOKEN=""

read_local_connection() {
  # 1. Explicit environment override (matches `upic` CLI and `@upic/mcp`)
  if [[ -n "${UPIC_MCP_TOKEN:-}" ]]; then
    local raw_url="${UPIC_MCP_URL:-http://127.0.0.1:27419}"
    local stripped="${raw_url#http://}"
    stripped="${stripped#https://}"
    stripped="${stripped%%/*}"
    local env_host=""
    local env_port=""
    if [[ "$stripped" == \[::1\]* ]]; then
      env_host="[::1]"
      local rest="${stripped#\[::1\]}"
      if [[ "$rest" == :* ]]; then
        env_port="${rest#:}"
      fi
    else
      env_host="${stripped%%:*}"
      if [[ "$stripped" == *:* ]]; then
        env_port="${stripped##*:}"
      fi
    fi
    [[ -z "$env_host" ]] && env_host="127.0.0.1"
    [[ -z "$env_port" ]] && env_port="27419"
    if [[ "$env_host" == "127.0.0.1" || "$env_host" == "localhost" || "$env_host" == "[::1]" ]] \
       && [[ "$env_port" =~ ^[0-9]+$ ]]; then
      LOCAL_SERVICE_HOST="$env_host"
      LOCAL_SERVICE_PORT="$env_port"
      LOCAL_SERVICE_TOKEN="$UPIC_MCP_TOKEN"
      return 0
    fi
  fi

  local candidates=()
  if [[ -n "${UPIC_CONNECTION_FILE:-}" ]]; then
    candidates=("$UPIC_CONNECTION_FILE")
  else
    candidates=(
      "$HOME/.config/upic/connection.json"
      "$HOME/Library/Group Containers/group.svend.uPic/Automation/connection.json"
    )
  fi

  local conn_file content port token host
  for conn_file in "${candidates[@]}"; do
    [[ -r "$conn_file" ]] || continue
    content="$(cat -- "$conn_file" 2>/dev/null || true)"
    [[ -n "$content" ]] || continue
    [[ "$content" == *'"enabled"'*'true'* ]] || continue

    port="$(printf '%s\n' "$content" | sed -nE 's/.*"port"[[:space:]]*:[[:space:]]*([0-9]+).*/\1/p' | head -n 1)"
    token="$(printf '%s\n' "$content" | sed -nE 's/.*"token"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -n 1)"
    host="$(printf '%s\n' "$content" | sed -nE 's/.*"host"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -n 1)"
    [[ -z "$host" ]] && host="127.0.0.1"
    [[ -n "$port" && -n "$token" ]] || continue

    LOCAL_SERVICE_HOST="$host"
    LOCAL_SERVICE_PORT="$port"
    LOCAL_SERVICE_TOKEN="$token"
    return 0
  done
  return 1
}

detect_local_service() {
  [[ "${UPIC_NO_LOCAL_SERVICE:-0}" == "1" ]] && return 1
  [[ "$SHORTCUT_EXPLICIT" -eq 1 ]] && return 1
  [[ "$DRY_RUN" -eq 1 ]] && return 1
  command -v curl >/dev/null 2>&1 || return 1

  read_local_connection || return 1

  if curl -fsS --max-time 1 "http://${LOCAL_SERVICE_HOST}:${LOCAL_SERVICE_PORT}/v1/health" >/dev/null 2>&1; then
    return 0
  fi

  # Local Service is enabled in uPic preferences but uPic is not running yet;
  # launch uPic quietly in background-service mode and wait briefly for readiness.
  if [[ "${UPIC_NO_AUTO_LAUNCH:-0}" != "1" ]] && command -v open >/dev/null 2>&1; then
    open -g -j -b com.svend.uPic.macos --args --background-service >/dev/null 2>&1 \
      || open -g -j -a uPic --args --background-service >/dev/null 2>&1 \
      || true
    local attempt
    for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
      sleep 0.2
      read_local_connection || continue
      if curl -fsS --max-time 1 "http://${LOCAL_SERVICE_HOST}:${LOCAL_SERVICE_PORT}/v1/health" >/dev/null 2>&1; then
        return 0
      fi
    done
  fi

  LOCAL_SERVICE_HOST=""
  LOCAL_SERVICE_PORT=""
  LOCAL_SERVICE_TOKEN=""
  return 1
}

find_upic_cli() {
  [[ "${UPIC_NO_LOCAL_SERVICE:-0}" == "1" ]] && return 1
  [[ "$SHORTCUT_EXPLICIT" -eq 1 ]] && return 1
  [[ "$DRY_RUN" -eq 1 ]] && return 1

  read_local_connection || return 1

  local candidate
  if candidate="$(command -v upic 2>/dev/null)" && [[ -x "$candidate" ]]; then
    printf '%s' "$candidate"
    return 0
  fi
  for candidate in /opt/homebrew/bin/upic /usr/local/bin/upic "$HOME/.npm-global/bin/upic"; do
    if [[ -x "$candidate" ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 1
}

# plutil decodes JSON strings, including escaped quotes, slashes and Unicode.
# The current endpoint returns a one-item batch. Also accept flat responses.
read_upload_field() {
  local file="$1" key="$2" prefix value
  for prefix in "result.items.0." "result." ""; do
    if value="$(/usr/bin/plutil -extract "$prefix$key" raw -expect string "$file" 2>/dev/null)" && [[ -n "$value" ]]; then
      printf '%s\n' "$value"
      return 0
    fi
  done
  return 1
}

upload_file_via_local_service() {
  local abs_file="$1"
  local tmp_dir="$2"
  local filename encoded_name encoded_path encoded_target resp_file http_code
  filename="$(basename -- "$abs_file")"
  encoded_name="$(percent_encode "$filename")"
  encoded_path="$(percent_encode "$abs_file")"
  resp_file="$tmp_dir/local-resp.json"
  local curl_args=(
    -sS
    -o "$resp_file"
    -w '%{http_code}'
    -X POST
    -H "Authorization: Bearer ${LOCAL_SERVICE_TOKEN}"
    -H "Content-Type: application/octet-stream"
    -H "X-UPic-Client: upic-upload.sh"
    -H "X-UPic-Filename: ${encoded_name}"
    -H "X-UPic-Source-Path: ${encoded_path}"
    -H "X-UPic-Format: $LINK_FORMAT"
    --data-binary "@${abs_file}"
  )
  if [[ -n "$TARGET_NAME" ]]; then
    encoded_target="$(percent_encode "$TARGET_NAME")"
    curl_args+=(-H "X-UPic-Destination: ${encoded_target}")
  fi
  http_code="$(curl "${curl_args[@]}" "http://${LOCAL_SERVICE_HOST}:${LOCAL_SERVICE_PORT}/v1/upload" 2>/dev/null || printf '000')"
  if [[ "$http_code" != "200" ]]; then
    local err_detail=""
    [[ -f "$resp_file" ]] && err_detail="$(cat -- "$resp_file")"
    printf 'upic-upload: local service upload failed (HTTP %s): %s\n' "$http_code" "$err_detail" >&2
    return 1
  fi

  if [[ "$OUTPUT_MODE" == "keep" ]] && read_upload_field "$resp_file" formattedLink; then
    return 0
  fi
  read_upload_field "$resp_file" url || die "local service did not return an uploaded link."
}

# Parse CLI arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -s|--shortcut)
      [[ $# -ge 2 ]] || die "missing argument for $1"
      SHORTCUT_NAME="$2"
      SHORTCUT_EXPLICIT=1
      shift 2
      ;;
    -o|--output|--format)
      [[ $# -ge 2 ]] || die "missing argument for $1"
      case "$2" in
        raw|url) OUTPUT_MODE="raw"; LINK_FORMAT="url" ;;
        keep) OUTPUT_MODE="keep"; LINK_FORMAT="app_default" ;;
        markdown|html|custom) OUTPUT_MODE="keep"; LINK_FORMAT="$2" ;;
        upic) OUTPUT_MODE="upic"; LINK_FORMAT="url" ;;
        *) die "unsupported output mode: $2 (expected raw, url, keep, markdown, html, custom, or upic)" ;;
      esac
      shift 2
      ;;
    --keep-format)
      OUTPUT_MODE="keep"
      LINK_FORMAT="app_default"
      shift
      ;;
    -u|--upload)
      ACTION="files"
      shift
      ;;
    --batch)
      BATCH_MODE=1
      shift
      ;;
    --clipboard)
      ACTION="clipboard"
      shift
      ;;
    --screenshot)
      ACTION="screenshot"
      shift
      ;;
    --remote-url)
      [[ $# -ge 2 ]] || die "missing argument for $1"
      ACTION="remote-url"
      REMOTE_URL="$2"
      shift 2
      ;;
    -t|--target)
      [[ $# -ge 2 ]] || die "missing argument for $1"
      [[ -n "$2" ]] || die "missing destination name for $1"
      TARGET_NAME="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        FILES+=("$1")
        shift
      done
      ;;
    -*)
      die "unknown option: $1 (run with --help for usage)"
      ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done

require_macos

if [[ -n "$TARGET_NAME" && ( "$ACTION" == "clipboard" || "$ACTION" == "screenshot" ) ]]; then
  die "-t/--target requires file upload via the uPic Local Service or upic CLI, or --remote-url."
fi

case "$ACTION" in
  clipboard)
    if [[ "$SHORTCUT_EXPLICIT" -eq 1 ]]; then
      command -v shortcuts >/dev/null 2>&1 || die "'shortcuts' CLI not found."
      tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/upic-upload.XXXXXX")"
      trap 'rm -rf -- "${tmp_dir:-}"' EXIT
      raw_out="$(run_shortcut_once "$SHORTCUT_NAME" "$tmp_dir")"
      [[ "$DRY_RUN" -eq 1 ]] && exit 0
      if [[ "$OUTPUT_MODE" == "keep" ]]; then
        printf '%s\n' "$raw_out" | sed '/^[[:space:]]*$/d'
      else
        EXTRACTED_URLS=()
        while IFS= read -r line; do
          if extracted="$(extract_url_from_line "$line")"; then
            EXTRACTED_URLS+=("$extracted")
          fi
        done <<< "$raw_out"
        if [[ "${#EXTRACTED_URLS[@]}" -eq 0 ]]; then
          die "shortcut \"$SHORTCUT_NAME\" did not return any http(s) URL."
        fi
        if [[ "$OUTPUT_MODE" == "upic" ]]; then
          printf 'Output URL:\n'
        fi
        for url in "${EXTRACTED_URLS[@]}"; do
          printf '%s\n' "$url"
        done
      fi
      exit 0
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
      printf '[dry-run] open -g %q\n' "upic://upload-clipboard" >&2
      exit 0
    fi
    open -g "upic://upload-clipboard"
    exit 0
    ;;

  screenshot)
    if [[ "$DRY_RUN" -eq 1 ]]; then
      printf '[dry-run] open -g %q\n' "upic://screenshot" >&2
      exit 0
    fi
    open -g "upic://screenshot"
    exit 0
    ;;

  remote-url)
    validate_http_url "$REMOTE_URL" || die "invalid remote URL (must be http:// or https://): $REMOTE_URL"
    encoded_url="$(percent_encode "$REMOTE_URL")"
    route_url="upic://upload-url?url=${encoded_url}"
    if [[ -n "$TARGET_NAME" ]]; then
      encoded_target="$(percent_encode "$TARGET_NAME")"
      route_url="${route_url}&target=${encoded_target}"
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
      printf '[dry-run] open -g %q\n' "$route_url" >&2
      exit 0
    fi
    open -g "$route_url"
    exit 0
    ;;

  files)
    if [[ "${#FILES[@]}" -eq 0 ]]; then
      usage >&2
      exit 1
    fi
    ABS_FILES=()
    for file in "${FILES[@]}"; do
      [[ -e "$file" ]] || die "file not found: $file"
      [[ -f "$file" ]] || die "not a regular file (directories are not supported): $file"
      [[ -r "$file" ]] || die "file is not readable: $file"
      abs="$(resolve_file_path "$file")" || die "unable to resolve path: $file"
      ABS_FILES+=("$abs")
    done

    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/upic-upload.XXXXXX")"
    trap 'rm -rf -- "${tmp_dir:-}"' EXIT

    if [[ "$DRY_RUN" -eq 1 ]] && [[ "${UPIC_NO_LOCAL_SERVICE:-0}" != "1" ]] && [[ "$SHORTCUT_EXPLICIT" -eq 0 ]] && read_local_connection; then
      printf '[dry-run] POST http://%s:%s/v1/upload' "$LOCAL_SERVICE_HOST" "$LOCAL_SERVICE_PORT" >&2
      if [[ -n "$TARGET_NAME" ]]; then
        printf ' (destination: %s)' "$TARGET_NAME" >&2
      fi
      for abs_file in "${ABS_FILES[@]}"; do
        printf ' %s' "$abs_file" >&2
      done
      printf '\n' >&2
      exit 0
    fi

    if detect_local_service; then
      LOCAL_LINES=()
      for abs_file in "${ABS_FILES[@]}"; do
        line="$(upload_file_via_local_service "$abs_file" "$tmp_dir")" || exit 1
        LOCAL_LINES+=("$line")
      done
      if [[ "$OUTPUT_MODE" == "upic" ]]; then
        printf 'Output URL:\n'
      fi
      for line in "${LOCAL_LINES[@]}"; do
        printf '%s\n' "$line"
      done
      exit 0
    fi

    if CLI_BIN="$(find_upic_cli)"; then
      CLI_ARGS=(upload --format "$LINK_FORMAT")
      if [[ -n "$TARGET_NAME" ]]; then
        CLI_ARGS+=(--target "$TARGET_NAME")
      fi
      CLI_ARGS+=(-- "${ABS_FILES[@]}")
      if [[ "$OUTPUT_MODE" == "upic" ]]; then
        printf 'Output URL:\n'
      fi
      rm -rf -- "$tmp_dir"
      exec "$CLI_BIN" "${CLI_ARGS[@]}"
    fi

    if [[ -n "$TARGET_NAME" ]]; then
      die "-t/--target requires the uPic Local Service or upic CLI. Apple Shortcuts cannot override the destination."
    fi

    if [[ "$DRY_RUN" -eq 0 ]]; then
      command -v shortcuts >/dev/null 2>&1 || die "'shortcuts' CLI not found on this Mac."
    fi

    RESOLVED_SHORTCUT="$(resolve_shortcut_name)"

    RAW_LINES=()
    if [[ "$BATCH_MODE" -eq 1 ]]; then
      raw_out="$(run_shortcut_once "$RESOLVED_SHORTCUT" "$tmp_dir" "${ABS_FILES[@]}")"
      if [[ "$DRY_RUN" -eq 1 ]]; then
        exit 0
      fi
      while IFS= read -r line; do
        [[ -n "${line//[[:space:]]/}" ]] && RAW_LINES+=("$line")
      done <<< "$raw_out"
    else
      for abs_file in "${ABS_FILES[@]}"; do
        raw_out="$(run_shortcut_once "$RESOLVED_SHORTCUT" "$tmp_dir" "$abs_file")"
        if [[ "$DRY_RUN" -eq 1 ]]; then
          continue
        fi
        while IFS= read -r line; do
          [[ -n "${line//[[:space:]]/}" ]] && RAW_LINES+=("$line")
        done <<< "$raw_out"
      done
      if [[ "$DRY_RUN" -eq 1 ]]; then
        exit 0
      fi
    fi

    if [[ "${#RAW_LINES[@]}" -eq 0 ]]; then
      die "no upload results returned by shortcut \"$RESOLVED_SHORTCUT\"."
    fi

    if [[ "$OUTPUT_MODE" == "keep" ]]; then
      for line in "${RAW_LINES[@]}"; do
        printf '%s\n' "$line"
      done
      exit 0
    fi

    EXTRACTED_URLS=()
    for line in "${RAW_LINES[@]}"; do
      if extracted="$(extract_url_from_line "$line")"; then
        EXTRACTED_URLS+=("$extracted")
      fi
    done

    if [[ "${#EXTRACTED_URLS[@]}" -eq 0 ]]; then
      die "shortcut \"$RESOLVED_SHORTCUT\" did not return any http(s) URL."
    fi

    if [[ "$OUTPUT_MODE" == "upic" ]]; then
      printf 'Output URL:\n'
    fi
    for url in "${EXTRACTED_URLS[@]}"; do
      printf '%s\n' "$url"
    done
    ;;
esac
