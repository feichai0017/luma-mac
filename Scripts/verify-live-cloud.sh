#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in google|onedrive|dropbox) ;; *) echo "Usage: bash Scripts/verify-live-cloud.sh google|onedrive|dropbox"; exit 2 ;; esac
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{CloudTrashClient,CloudTrashRecovery}.swift Tests/Live/CloudRecovery.swift -o "$scratch/check"
printf '仅在指定测试账号新建随机空文件、移入回收站并恢复。输入该测试账号的访问令牌（隐藏输入）：' >&2
IFS= read -r -s cloud_test_token </dev/tty
printf '\n' >&2
printf '%s\n' "$cloud_test_token" | "$scratch/check" "$1"
