#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc -module-cache-path "$scratch/modules" Sources/DailyMac/MailReview.swift Tests/Smoke/MailReviewSmoke.swift -o "$scratch/mail-smoke"
"$scratch/mail-smoke"
