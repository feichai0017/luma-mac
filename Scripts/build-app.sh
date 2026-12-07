#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release "$@"
bin_dir="$(swift build -c release "$@" --show-bin-path)"
/usr/bin/python3 Scripts/package-app.py "$bin_dir/Luma"
