"""Exercise the packaged app in menu-only mode with an isolated preference domain and fake login."""
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import tempfile
import time
import uuid

source = Path(sys.argv[1]).resolve()
assert source.suffix == ".app" and (source / "Contents/MacOS/Luma").is_file()
with tempfile.TemporaryDirectory(prefix="luma-menu-discovery-", dir="/private/tmp") as temp:
    root = Path(temp)
    home = root / "home"
    bin_dir = home / ".local/bin"
    bin_dir.mkdir(parents=True)
    auth = home / ".claude"
    auth.mkdir()
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "PATH": f"{bin_dir}:/usr/bin:/bin",
           "TMPDIR": str(root), "CLAUDE_CONFIG_DIR": str(auth)}
    domain = "org.lumaworkbench.test.discovery." + uuid.uuid4().hex
    app = root / "LumaDiscoveryTest.app"
    subprocess.run(["/usr/bin/ditto", source, app], check=True)
    info = app / "Contents/Info.plist"
    plist = plistlib.loads(info.read_bytes())
    plist["CFBundleIdentifier"] = domain
    info.write_bytes(plistlib.dumps(plist))
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", app], check=True, capture_output=True)
    settings = "agentDiscovery.preferences.v1"
    book = "accountBook.v1"
    initial = {"preferences": {"hasConfigured": True, "enabled": True, "selected": ["claude"], "discoverNew": True}, "notices": []}
    prefs_file = root / "prefs.plist"
    prefs_file.write_bytes(plistlib.dumps({settings: json.dumps(initial).encode()}))
    def defaults(*args):
        return subprocess.run(["/usr/bin/defaults", *args], env=env, capture_output=True)
    def saved():
        res = defaults("export", domain, "-")
        res.check_returncode()
        return {key: json.loads(raw) for key, raw in plistlib.loads(res.stdout).items() if key in (book, settings)}
    def native_titles(prefs):
        return {p["name"] for p in prefs.get(book, {}).get("profiles", [])}
    def fixture(command, body):
        target = bin_dir / command
        target.write_text("#!/bin/sh\n" + body + "\n")
        target.chmod(0o700)
    def identity(email):
        replacement = auth / "next"
        replacement.write_text(json.dumps({"loggedIn": True, "authMethod": "claude.ai", "email": email}))
        os.replace(replacement, auth / ".credentials.json")
    fixture("claude", 'test "$1 $2 $3" = "auth status --json" || exit 23\nexec /bin/cat "$CLAUDE_CONFIG_DIR/.credentials.json"')
    identity("first@example.invalid")
    log = (root / "app.log").open("wb")
    proc = None
    def start():
        return subprocess.Popen([app / "Contents/MacOS/Luma", "--menu-only"], env=env, cwd=home,
                                stdout=log, stderr=log, start_new_session=True)
    def stop():
        global proc
        if proc and proc.poll() is None:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(timeout=10)
        proc = None
    def wait_for(check, label, timeout=45):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if proc.poll() is not None:
                raise RuntimeError("Isolated app exited before " + label)
            prefs = saved()
            if check(prefs):
                return prefs
            time.sleep(0.35)
        raise RuntimeError("Timed out waiting for " + label)
    try:
        defaults("import", domain, str(prefs_file)).check_returncode()
        proc = start()
        first = wait_for(lambda state: state[settings].get("known") is not None and
                         "Claude Code · first@example.invalid" in native_titles(state), "first login")
        known = set(first[settings]["known"])
        agent = next(k for k in ["crush", "qwen", "aider", "kimi"] if k not in known)
        marker = home / "unselected-was-run"
        fixture(agent, 'touch "$HOME/unselected-was-run"')
        identity("second@example.invalid")
        wait_for(lambda state: agent in state[settings]["notices"] and
                 "Claude Code · second@example.invalid" in native_titles(state), "new installation and switched login")
        assert not marker.exists()
        stop()
        identity("third@example.invalid")
        proc = start()
        last = wait_for(lambda state: "Claude Code · third@example.invalid" in native_titles(state), "restart")
        assert set(last[settings]["preferences"]["selected"]) == {"claude"}
        assert len(native_titles(last)) == 3 and set(last[settings]["notices"]) == {agent} and not marker.exists()
        print("PASS packaged menu-only app discovered external login switches and a new unselected CLI, persisted the selection and resumed after restart.")
    finally:
        stop()
        log.close()
        defaults("delete", domain)
