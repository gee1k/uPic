#!/bin/bash
# Build a same-team, locally signed Release DMG. This is not a notarized release.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
output_dir="${1:-$repo_root/artifacts/macOS-local}"
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
derived_dir="$repo_root/.build/MacOS-Local-Package"
staging_dir="$(mktemp -d "${TMPDIR:-/tmp}/upic-dmg.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
build_overrides=()
if [[ -n "${UPIC_LOCAL_BUILD_NUMBER:-}" ]]; then
  [[ "$UPIC_LOCAL_BUILD_NUMBER" =~ ^[0-9]+$ ]]
  build_overrides+=("CURRENT_PROJECT_VERSION=$UPIC_LOCAL_BUILD_NUMBER")
fi

xcodebuild -project "$repo_root/uPic.xcodeproj" -scheme uPic-macOS \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath "$derived_dir" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  "${build_overrides[@]}" \
  build > "$output_dir/build.log" 2>&1

app_path="$derived_dir/Build/Products/Release/uPic.app"
codesign --verify --deep --strict "$app_path"
python3 - "$app_path" <<'PY'
import pathlib, plistlib, subprocess, sys
app = pathlib.Path(sys.argv[1])
for bundle in [app, *sorted((app / 'Contents/PlugIns').glob('*.appex'))]:
    result = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(bundle)],
                            check=True, capture_output=True)
    entitlements = plistlib.loads(result.stdout)
    if entitlements.get('com.apple.security.get-task-allow'):
        raise SystemExit(f'Debugger entitlement remains in {bundle.name}')
    if any('temporary-exception' in key for key in entitlements):
        raise SystemExit(f'Test-only sandbox exception remains in {bundle.name}')
    if not entitlements.get('com.apple.security.app-sandbox'):
        raise SystemExit(f'App Sandbox is missing in {bundle.name}')
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
if info['CFBundleIdentifier'] != 'com.svend.uPic.macos':
    raise SystemExit('Unexpected application identity')
if not (app / 'Contents/PlugIns/uPic-macOS-Finder.appex').is_dir():
    raise SystemExit('Finder extension is missing')
PY

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist")"
build_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app_path/Contents/Info.plist")"
dmg_path="$output_dir/uPic-$version-$build_number-local.dmg"
# Never replace an already delivered image with different bytes.
test ! -e "$dmg_path"
ditto "$app_path" "$staging_dir/uPic.app"
ln -s /Applications "$staging_dir/Applications"
cat > "$staging_dir/安装说明.txt" <<'TEXT'
将 uPic.app 拖入 Applications，然后从“应用程序”启动。
设置 → 通用 → 访达 → 管理扩展，确认启用 uPic。
首次上传某个文件夹时，允许访问该文件夹；同目录后续上传应复用授权。
若右键菜单暂未更新，可在复制完成、启动应用后重新打开访达。

这是使用现有开发者团队 Apple Development 证书签名的 Release 本机验收包。
不含调试授权或测试目录例外；尚未进行 Developer ID 签名和 Apple 公证。
不删除配置、钥匙串凭据、iCloud 数据或上传历史。
TEXT
hdiutil create -quiet -volname "uPic $version" -srcfolder "$staging_dir" \
  -format UDZO -o "$dmg_path"
hdiutil verify "$dmg_path"
shasum -a 256 "$dmg_path" > "$dmg_path.sha256"
printf '%s\n' "$dmg_path"
