#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
scratch=$(mktemp -d "$PWD/.build/luma-privacy.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{CareFiles,PrivacyReviewDesk}.swift Tests/Smoke/PrivacyReviewSmoke.swift -o "$scratch/verify"
"$scratch/verify"
