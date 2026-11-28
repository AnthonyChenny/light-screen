#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Command Line Tools ships Swift Testing's macros outside the default plugin path.
plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
args=(--disable-xctest)
if [[ -d "$plugins" ]]; then args+=(-Xswiftc -plugin-path -Xswiftc "$plugins"); fi
exec swift test "${args[@]}" "$@"
