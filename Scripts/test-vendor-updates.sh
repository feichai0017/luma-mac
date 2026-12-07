#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc -module-cache-path "$scratch/modules" Sources/DailyMac/VendorUpdates.swift Tests/Smoke/VendorUpdateSmoke.swift -o "$scratch/vendor-smoke"
"$scratch/vendor-smoke"
