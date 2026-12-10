#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d /private/tmp/luma-harness.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
swiftc -O -module-cache-path "$stage/modules" Sources/DailyMac/HarnessAutoSetup.swift Sources/DailyMac/HarnessDesktopSetup.swift Tests/Smoke/HarnessAutoSetupSmoke.swift -o "$stage/check"
"$stage/check" "$stage" > "$stage/plan"
python3 Tests/Smoke/HarnessDesktopPatchSmoke.py "$stage/check" "$stage"
node Tests/Smoke/HarnessAccountObserverSmoke.mjs "$stage/plan" "$stage"
tail -1 "$stage/plan"
if [[ "${1:-}" == "--native" ]]; then
    # Inspect the installed DSH SDK with a private fixture account and a fully offline session.
    sdk_root="$stage/sdk-session"
    mkdir -m 700 "$sdk_root" "$sdk_root/dsh"
    cp Tests/Smoke/HarnessSessionNative.cjs "$sdk_root/test.cjs"
    cp Sources/DailyMac/Resources/HarnessAccountObserver.mjs "$sdk_root/observer.mjs"
    (
        cd "$sdk_root"
        # Electron inspects its output descriptors on startup. A pipe also works when
        # the caller directs the test output to a file outside this sandbox.
        env -i HOME="$sdk_root" CFFIXED_USER_HOME="$sdk_root" TMPDIR="$sdk_root" DSH_HOME="$sdk_root/dsh" \
            PATH=/usr/bin:/bin ELECTRON_RUN_AS_NODE=1 /usr/bin/sandbox-exec -D "FIXTURE=$sdk_root" -p \
            '(version 1)(allow default)(deny network*)(deny mach-lookup)(deny appleevent-send)
             (deny file-read* file-write* (subpath "/Users") (subpath "/Volumes"))
             (deny file-write*)(allow file-write* (subpath (param "FIXTURE")) (subpath "/dev"))' \
            "/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness" "$sdk_root/test.cjs" 2>&1 | cat
    )
    python3 Tests/Smoke/HarnessObserverNative.py "$stage/check" "$stage"
    python3 Tests/Smoke/HarnessDesktopNative.py "$stage/check" "$stage"
fi
