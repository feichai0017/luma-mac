#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-endpoint-test.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
flags=(-fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0)
xcrun clang "${flags[@]}" SystemProtection/main.m SystemProtection/ProtectionPolicy.c -framework Foundation -lEndpointSecurity -lbsm -o "$scratch/LumaEndpoint"
xcrun clang "${flags[@]}" -c Tests/Smoke/SystemProtectionFixture.m -o "$scratch/fixture.o"
xcrun clang "${flags[@]}" -c SystemProtection/ProtectionPolicy.c -o "$scratch/policy.o"
xcrun swiftc -swift-version 5 -module-cache-path "$scratch/modules" -parse-as-library \
    -target "$(uname -m)-apple-macos14.0" Sources/DailyMac/{SystemProtection,MalwareScanner,ToolProcess,CareFiles}.swift \
    Tests/Smoke/SystemProtectionSmoke.swift "$scratch/fixture.o" "$scratch/policy.o" \
    -lEndpointSecurity -lbsm -o "$scratch/test"
"$scratch/test" "$scratch"
python3 Tests/Smoke/SystemProtectionProfile.py
