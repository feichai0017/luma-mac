"""Drive the three installed clients against the native gateway with a simulated upstream."""

import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time


scratch = Path(sys.argv[1]).resolve()
clients = {
    "codex": ("responses", ["exec", "--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only", "Reply red."]),
    "claude": ("messages", ["--bare", "--no-session-persistence", "--print", "--tools", "", "--max-turns", "1", "Reply red."]),
    "opencode": ("chat", ["run", "Reply red."]),
}
# Each executable can be provided by absolute path without changing or installing
# anything in the user's tool directories.
binaries = {
    name: shutil.which(os.environ.get(name.upper() + "_BIN", name)) for name in clients
}
for name, path in binaries.items():
    if not path:
        raise SystemExit(f"Set {name.upper()}_BIN to an installed test binary for {name}.")

network_profile = '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))'


def exercise(name):
    lane, arguments = clients[name]
    home = scratch / name
    home.mkdir()
    work = home / "work"
    work.mkdir()
    env = {
        "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": str(home),
        "LANG": "en_US.UTF-8",
        "TERM": "dumb",
        "DISABLE_TELEMETRY": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        "DISABLE_AUTOUPDATER": "1",
        "OPENCODE_DISABLE_AUTOUPDATE": "1",
        "OPENCODE_DISABLE_MODELS_FETCH": "1",
        "OPENCODE_DISABLE_DEFAULT_PLUGINS": "1",
    }
    for variable in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"):
        location = home / variable.lower()
        location.mkdir()
        env[variable] = str(location)
    spec = json.loads((scratch / (name + ".json")).read_text())
    env.update(spec["env"])
    cmd = ["/usr/bin/sandbox-exec", "-p", network_profile, binaries[name], *spec["args"], *arguments]
    received = scratch / ("seen-" + lane)
    process = subprocess.Popen(cmd, cwd=work, env=env, stdin=subprocess.DEVNULL,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    try:
        for _ in range(300):
            if received.exists() or process.poll() is not None:
                break
            time.sleep(.1)
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
        process.wait()
    if not received.is_file():
        raise AssertionError(f"{name}: no authenticated request reached {lane}")
    return f"PASS {name} reached {received.read_text()} with its generated launch profile"


with subprocess.Popen([str(scratch / "server"), str(scratch)]) as fixture:
    try:
        for _ in range(100):
            if (scratch / "opencode.json").exists():
                break
            if fixture.poll() is not None:
                raise SystemExit("The loopback listener failed to start.")
            time.sleep(.05)
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            for result in pool.map(exercise, clients):
                print(result)
    finally:
        fixture.terminate()
