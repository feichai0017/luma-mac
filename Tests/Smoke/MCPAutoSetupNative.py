"""Read the staged user-scope binding with four real clients. This test requires macOS."""
import json
import os
from pathlib import Path
import re
import select
import secrets
import subprocess
import sys
import time

home = Path(sys.argv[1])
assert home.name == "test-user" and home.is_relative_to("/private/tmp") and not home.samefile(Path.home())
commands = [
    ("Codex", "CODEX_BIN", ["mcp", "get", "luma", "--json"], "mcp"),
    ("Claude Code", "CLAUDE_BIN", ["mcp", "get", "luma"], "connected"),
    ("Gemini CLI", "GEMINI_BIN", ["mcp", "list"], "connected"),
    ("OpenCode", "OPENCODE_BIN", ["mcp", "list"], "connected"),
]
env = {
    "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
    "HOME": str(home), "CFFIXED_USER_HOME": str(home), "CODEX_HOME": str(home / ".codex"),
    "GEMINI_CLI_HOME": str(home), "GEMINI_TELEMETRY_ENABLED":"false",
    "XDG_CONFIG_HOME": str(home / ".config"), "XDG_DATA_HOME": str(home / ".local/share"),
    "XDG_STATE_HOME": str(home / ".local/state"), "XDG_CACHE_HOME": str(home / ".cache"),
    "OPENCODE_DISABLE_AUTOUPDATE": "true", "OPENCODE_DISABLE_MODELS_FETCH": "true",
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "NO_COLOR": "1", "TERM":"dumb",
    "TMPDIR": str(home.parent),
}
policy = '(version 1)(allow default)(deny network-outbound)(deny mach-lookup (global-name "com.apple.securityd"))'
project = home.parent / "fixture-project"
project.mkdir(exist_ok=True)
removed = "--removed" in sys.argv
(home / ".gemini/trustedFolders.json").write_text(json.dumps({str(project): "TRUST_FOLDER"}))

# 2.x returns an empty list while a new service loads config plugins. Poll a dedicated
# loopback server, keeping the existing user's background service entirely out of the test.
def check_open_code_v2(binary):
    only_local = policy + '(allow network-outbound (remote ip "localhost:*") (remote unix-socket))'
    base = ["/usr/bin/sandbox-exec", "-p", only_local, binary]
    local_env = env | {"OPENCODE_SERVER_PASSWORD": secrets.token_urlsafe()}
    def run(*args):
        return subprocess.check_output([*base, *args], env=local_env, cwd=project, timeout=10, text=True)
    docs = json.loads(run("debug", "config", "--standalone"))
    entries = [doc["info"].get("mcp", {}).get("servers", {}) for doc in docs if doc["type"] == "document"]
    assert any("luma" in servers for servers in entries) != removed
    if removed:
        print("PASS OpenCode 2.x reloaded its user configuration after removal")
        return
    with subprocess.Popen([*base, "serve", "--hostname", "127.0.0.1", "--port", "0"],
                          env=local_env, cwd=project, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as server:
        try:
            assert select.select([server.stdout], [], [], 10)[0], "OpenCode server failed to start"
            address = re.search(r"http://127\.0\.0\.1:\d+", server.stdout.readline())
            assert address, "OpenCode did not report a loopback address"
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                status = run("mcp", "list", "--server", address.group())
                if re.search(r"\bluma\s+connected\b", status):
                    print("PASS OpenCode 2.x connected to Luma over the temporary user registration")
                    return
                time.sleep(0.25)
            raise AssertionError("OpenCode never listed Luma as connected")
        finally:
            server.terminate()
            try:
                server.wait(timeout=3)
            except subprocess.TimeoutExpired:
                server.kill()

for name, key, args, marker in commands:
    if name == "OpenCode":
        info = subprocess.check_output(["/usr/bin/sandbox-exec", "-p", policy, os.environ[key], "--version"],
                                       env=env, cwd=project, text=True, timeout=8)
        if re.search(r"\bv?2\.\d+\.", info):
            check_open_code_v2(os.environ[key])
            continue
    if removed and name != "OpenCode":
        continue
    result = subprocess.run(["/usr/bin/sandbox-exec", "-p", policy, os.environ[key], *args],
                            env=env, cwd=project, capture_output=True, text=True, timeout=45)
    output = (result.stdout + result.stderr).lower()
    if removed:
        assert result.returncode == 0 and "luma" not in output
        print("PASS OpenCode 1.x no longer lists the removed server")
        continue
    if result.returncode or "luma" not in output or marker not in output or "disconnected" in output:
        raise SystemExit(f"{name} did not confirm the temporary registration: {output[-1300:]}")
    print(f"PASS {name} loaded the temporary user registration")
