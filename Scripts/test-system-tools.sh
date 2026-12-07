#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -module-cache-path "$work/modules" Sources/DailyMac/{BrowserHistoryDialog,SystemHealthProbe,SystemRelease,VendorUpdates}.swift Tests/Smoke/SystemHealthSmoke.swift -o "$work/health"
"$work/health"
node Tests/Smoke/BrowserSmoke.cjs
if [[ $# -eq 1 ]]; then
  updater="$1/Contents/Helpers/LumaVendorUpdater.app/Contents/MacOS/LumaVendorUpdater"
  frameworks="$(cd "$1/Contents/Frameworks" && pwd)"
  xcrun clang -fobjc-arc -ISystemTools -F "$frameworks" -framework AppKit -framework Sparkle -Wl,-rpath,"$frameworks" Tests/Smoke/VendorPolicySmoke.m -o "$work/policy"
  "$work/policy"
  "$updater" --version
  mkdir "$work/Foreign.app"
  if "$updater" --check-target "$work/Foreign.app" invalid 1 https://example.invalid/feed; then exit 1; else [[ $? == 3 ]]; fi
  "$1/Contents/Helpers/puremac" --version
  "$1/Contents/Helpers/puremac" --help | rg -q 'optimize'
  mkdir "$work/sample"
  /usr/sbin/mkfile 16k "$work/sample/example.bin"
  "$1/Contents/Helpers/puremac" analyze "$work/sample" --json > "$work/analysis.json"
  rg -q 'example.bin' "$work/analysis.json"
fi
