#!/bin/bash
# Runs the real .app via LaunchServices so its own Accessibility grant is tested.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
diagnose_only=0
if [[ "${1:-}" == "--diagnose" ]]; then diagnose_only=1; shift; fi
bundle="${1:-$root/.build/轻屏.app}"
if [[ ! -f "$bundle/Contents/Info.plist" || $# -gt 1 ]]; then
  printf '用法：%s [--diagnose] [轻屏.app 路径]\n' "$0" >&2
  exit 2
fi
bundle="$(cd "$bundle" && pwd)"
folder="$(mktemp -d "${TMPDIR:-/tmp}/light-screen-smoke.XXXXXXXX")"
fixture_pid=''
cleanup() {
  if [[ -n "$fixture_pid" ]]; then
    kill "$fixture_pid" 2>/dev/null || true
    wait "$fixture_pid" 2>/dev/null || true
  fi
  rm -rf -- "$folder"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# open -W waits for termination, but does not propagate the launched process's exit code.
run_app() {
  : > "$folder/result.json"
  /usr/bin/open -n -W -g -a "$bundle" --stdout "$folder/result.json" --stderr "$folder/app.log" --args "$@"
  if ! /usr/bin/python3 -m json.tool "$folder/result.json" >/dev/null; then
    cat "$folder/app.log" >&2
    echo '未收到应用的 JSON 诊断结果。' >&2
    exit 1
  fi
  cat "$folder/result.json"
}
flag() {
  /usr/bin/python3 -c 'import json,sys; print(str(json.load(open(sys.argv[1]))[sys.argv[2]]).lower())' "$folder/result.json" "$1"
}
run_app --diagnose
if [[ "$diagnose_only" == 1 ]]; then exit 0; fi
if [[ "$(flag accessibilityGranted)" != 'true' ]]; then
  echo '轻屏尚未获得窗口控制权限。可从应用菜单打开授权设置，完成后重试。' >&2
  exit 3
fi
nonce="$(uuidgen | tr '[:upper:]' '[:lower:]')"
fixture="$folder/WindowFixture.app"
mkdir -p "$fixture/Contents/MacOS"
cat > "$fixture/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.lightscreen.smoke.$nonce</string>
<key>CFBundleExecutable</key><string>WindowFixture</string>
<key>CFBundleName</key><string>Light Screen Test Window</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
cat > "$folder/main.swift" <<'SWIFT'
import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 480, height: 280),
    styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
window.title = "轻屏 · 专用验证窗口"
window.isReleasedWhenClosed = false
window.orderBack(nil)
FileManager.default.createFile(atPath: CommandLine.arguments[1], contents: Data())
Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { _ in app.terminate(nil) }
app.run()
SWIFT
xcrun swiftc "$folder/main.swift" -o "$fixture/Contents/MacOS/WindowFixture"
"$fixture/Contents/MacOS/WindowFixture" "$folder/ready" &
fixture_pid=$!
for ((i=0; i<80; i++)); do
  if [[ -f "$folder/ready" ]]; then break; fi
  if ! kill -0 "$fixture_pid" 2>/dev/null; then echo '测试窗口启动失败。' >&2; exit 2; fi
  sleep 0.1
done
run_app --smoke-window "$fixture_pid" "$nonce"
[[ "$(flag passed)" == 'true' ]]
