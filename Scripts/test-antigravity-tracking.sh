#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-agy-status.XXXXXXXX)"
trap 'rm -rf "$scratch"' EXIT
swiftc -O -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{SessionLibrary,AgentClientConfig,AgentToolCatalog,OpenCodeVersion,MCPAutoSetupJSON,MCPAutoSetup,AntigravityStatusEvidence,AntigravityStatusLine}.swift \
    Tests/Smoke/AntigravityTrackingSmoke.swift -o "$scratch/check"
"$scratch/check" "$scratch"

contents="$scratch/Applications/Luma.app/Contents"
mkdir -p "$contents/MacOS"
cp "$scratch/check" "$contents/MacOS/Luma"
plutil -create xml1 "$contents/Info.plist"
plutil -insert CFBundleIdentifier -string org.lumaworkbench.DailyMac "$contents/Info.plist"
plutil -insert CFBundleExecutable -string Luma "$contents/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$contents/Info.plist"
ln -s "$contents/MacOS/Luma" "$scratch/luma-mac-cli"
CFFIXED_USER_HOME="$scratch" "$scratch/luma-mac-cli" --check-symlink "$contents/MacOS/Luma"
