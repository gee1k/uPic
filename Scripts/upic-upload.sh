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
      --keep-format         Alias for --output keep
      --batch               Pass all files in a single `shortcuts run` call
      --clipboard           Trigger clipboard upload (upic://upload-clipboard)
      --screenshot          Trigger screenshot workflow (upic://screenshot)
      --remote-url <url>    Re-host a remote http(s) URL (upic://upload-url)
  -t, --target <name>       Optional destination name for --remote-url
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
  if [[ "$line" =~ \]\(\<(https?://[^[:space:]\>]+)\>\) ]]; then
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
    local arg
    for arg in "${cmd[@]}"; do
      printf ' %q' "$arg" >&2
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
        raw|url) OUTPUT_MODE="raw" ;;
        keep|markdown|html|custom) OUTPUT_MODE="keep" ;;
        upic) OUTPUT_MODE="upic" ;;
        *) die "unsupported output mode: $2 (expected raw, keep, or upic)" ;;
      esac
      shift 2
      ;;
    --keep-format)
      OUTPUT_MODE="keep"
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
    if [[ "$DRY_RUN" -eq 0 ]]; then
      command -v shortcuts >/dev/null 2>&1 || die "'shortcuts' CLI not found on this Mac."
    fi

    ABS_FILES=()
    for file in "${FILES[@]}"; do
      [[ -e "$file" ]] || die "file not found: $file"
      [[ -f "$file" ]] || die "not a regular file (directories are not supported): $file"
      [[ -r "$file" ]] || die "file is not readable: $file"
      abs="$(resolve_file_path "$file")" || die "unable to resolve path: $file"
      ABS_FILES+=("$abs")
    done

    RESOLVED_SHORTCUT="$(resolve_shortcut_name)"
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/upic-upload.XXXXXX")"
    trap 'rm -rf -- "${tmp_dir:-}"' EXIT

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
