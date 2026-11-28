#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Assemble a fresh app so a previous build's resources never leak into the image.
mkdir -p dist
work="$(mktemp -d "$PWD/dist/.light-screen-dmg.XXXXXXXX")"
volume="$work/volume"
mount="$work/mount"
mounted=false
cleanup() {
  if [[ "$mounted" == true ]]; then
    hdiutil detach -quiet "$mount" || return
  fi
  rm -r -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

mkdir -p "$volume" "$mount"
app="$volume/轻屏.app"
./scripts/build-app.sh "$app"

version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
architectures="$(lipo -archs "$app/Contents/MacOS/LightScreen")"
name="light-screen-$version-${architectures// /-}.dmg"
# Populate a writable image directly so the system Applications link is never traversed.
used_kb="$(du -sk "$app" | cut -f1)"
size_mb=$(( (used_kb + 1023) / 1024 + 24 ))
hdiutil create -quiet -size "${size_mb}m" -fs HFS+ -volname "轻屏" "$work/layout.dmg"
hdiutil attach -quiet -nobrowse -mountpoint "$mount" "$work/layout.dmg"
mounted=true
ditto --norsrc --noextattr --noacl "$app" "$mount/轻屏.app"
ln -s /Applications "$mount/Applications"
hdiutil detach -quiet "$mount"
mounted=false
hdiutil convert "$work/layout.dmg" -format UDZO -o "$work/$name"
hdiutil verify -quiet "$work/$name"

hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$work/$name"
mounted=true
[[ "$(readlink "$mount/Applications")" == /Applications ]]
[[ -x "$mount/轻屏.app/Contents/MacOS/LightScreen" ]]
codesign --verify --deep --strict "$mount/轻屏.app"
cmp "$app/Contents/MacOS/LightScreen" "$mount/轻屏.app/Contents/MacOS/LightScreen"
cmp LICENSE "$mount/轻屏.app/Contents/Resources/LICENSE"
hdiutil detach -quiet "$mount"
mounted=false

(cd "$work" && shasum -a 256 "$name" > "$name.sha256")
out="$PWD/dist/$version"
mkdir -p "$out"
mv "$work/$name" "$work/$name.sha256" "$out/"
printf 'DMG: %s\n' "$out/$name"
cat "$out/$name.sha256"
