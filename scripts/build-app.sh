#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )); then
  printf '用法：%s [目标 app 路径]\n' "$0" >&2
  exit 2
fi
swift build -c release
binaries="$(swift build -c release --show-bin-path)"
bundle="${1:-$PWD/.build/轻屏.app}"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$binaries/LightScreen" "$bundle/Contents/MacOS/LightScreen"
install -m 644 LICENSE "$bundle/Contents/Resources/LICENSE"
for locale in zh-Hans en; do
  destination="$bundle/Contents/Resources/$locale.lproj"
  mkdir -p "$destination"
  install -m 644 "Resources/$locale.lproj/InfoPlist.strings" "$destination/InfoPlist.strings"
done
if [[ ! -f "$bundle/Contents/Resources/AppIcon.icns" || Resources/AppIcon.svg -nt "$bundle/Contents/Resources/AppIcon.icns" ]]; then
  iconwork="$(mktemp -d "${TMPDIR:-/tmp}/light-screen-icon.XXXXXXXX")"
  trap 'rm -r -- "$iconwork"' EXIT
  icons="$iconwork/AppIcon.iconset"
  mkdir -p "$icons"
  sips -s format png Resources/AppIcon.svg --out "$iconwork/AppIcon.png" >/dev/null
  for points in 16 32 128 256 512; do
    sips -z "$points" "$points" "$iconwork/AppIcon.png" --out "$icons/icon_${points}x${points}.png" >/dev/null
    pixels=$((points * 2))
    sips -z "$pixels" "$pixels" "$iconwork/AppIcon.png" --out "$icons/icon_${points}x${points}@2x.png" >/dev/null
  done
  iconutil -c icns "$icons" -o "$bundle/Contents/Resources/AppIcon.icns"
fi
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>LightScreen</string>
<key>CFBundleIdentifier</key><string>local.anthony.light-screen</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>CFBundleName</key><string>轻屏</string>
<key>CFBundleDisplayName</key><string>轻屏</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign "${LIGHTSCREEN_SIGN_IDENTITY:--}" "$bundle"
codesign --verify --strict "$bundle"
printf '已构建 %s\n' "$bundle"
