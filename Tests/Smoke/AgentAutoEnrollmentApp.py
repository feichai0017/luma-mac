"""Exercise packaged application startup with both automatic connectors in a private Mac user directory.

Pass a packaged Luma.app. The test runs its original signed executable at the usual per-user
installation path. An argument-domain preference supplies a saved selection while Seatbelt
blocks access to the real preference daemon, user files, installed agent binaries and network.
"""

from contextlib import contextmanager
import json
from pathlib import Path
import plistlib
import shlex
import subprocess
import sys
import tempfile
import time


def install_harness_fixture(staging, applications):
    contents = staging / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    info = {"CFBundleIdentifier": "com.deepseek.dsh", "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "Harness", "CFBundleName": "DeepSeek Harness"}
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    stub = contents / "MacOS/Harness"
    stub.write_text('#!/bin/sh\ntouch "$HOME/unexpected-client-launch"\nexit 23\n')
    stub.chmod(0o700)
    staging.rename(applications / "DeepSeek Harness.app")


class Fixture:
    def __init__(self, root, source):
        self.root = root
        self.user_dir = root / "test-user"
        self.apps = self.user_dir / "Applications"
        self.bin_dir = self.user_dir / ".local/bin"
        self.apps.mkdir(parents=True)
        self.bin_dir.mkdir(parents=True)
        self.app = self.apps / "Luma.app"
        subprocess.run(["/usr/bin/ditto", source, self.app], check=True)
        self.luma = self.app / "Contents/MacOS/Luma"
        info = plistlib.loads((self.app / "Contents/Info.plist").read_bytes())
        assert info["CFBundleIdentifier"] == "org.lumaworkbench.DailyMac"
        self.settings = self.user_dir / ".gemini/antigravity-cli/settings.json"
        self.patch = self.user_dir / ".dsh/profiles/desktop/cordis.patch.yml"
        self.grant = self.user_dir / "Library/Application Support/Luma/HarnessLaunch/desktop-account-observer-v1"
        self.policy = f"""(version 1)(allow default)
            (deny network*)
            (deny file-read* file-write* (subpath "/Users") (subpath "/Volumes"))
            (deny file-read* (subpath "/opt/homebrew") (subpath "/usr/local")
                (subpath "/Applications/DeepSeek Harness.app") (subpath "/Applications/Antigravity.app"))
            (deny file-write*)(allow file-write* (subpath "{root}") (subpath "/dev"))
            (deny mach-lookup (global-name "com.apple.cfprefsd.agent")
                (global-name "com.apple.cfprefsd.daemon") (global-name "com.apple.securityd"))"""
        self.env = {"HOME": str(self.user_dir), "CFFIXED_USER_HOME": str(self.user_dir),
                    "PATH": str(self.bin_dir) + ":/usr/bin:/bin", "TMPDIR": str(root),
                    "DSH_HOME": str(self.user_dir / ".dsh")}

    def install_clients(self):
        # Publish complete installations the way a user copying an app or CLI would.
        install_harness_fixture(self.root / "harness-staging.app", self.apps)
        stub = self.root / "agy"
        stub.write_text('#!/bin/sh\ntouch "$HOME/unexpected-client-launch"\nexit 23\n')
        stub.chmod(0o700)
        stub.rename(self.bin_dir / "agy")

    @contextmanager
    def launch(self, selected):
        state = {"preferences": {"hasConfigured": True, "enabled": True,
                                 "selected": selected, "discoverNew": False}, "notices": []}
        data = "<" + json.dumps(state).encode().hex() + ">"
        args = ["/usr/bin/sandbox-exec", "-p", self.policy, self.luma,
                "-agentDiscovery.preferences.v1", data]
        with (self.root / "menu.log").open("ab") as out:
            proc = subprocess.Popen(args, env=self.env, cwd=self.user_dir, stdout=out, stderr=out,
                                    start_new_session=True)
            try:
                yield proc
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=10)

    def hook_path(self):
        return json.loads(self.settings.read_text()).get("statusLine", {}).get("command")


def wait_for(proc, check, label, timeout=35):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if proc.poll() is not None:
            raise RuntimeError("Application exited before " + label)
        if check():
            return
        time.sleep(0.25)
    raise TimeoutError(label)


def run(source):
    with tempfile.TemporaryDirectory(prefix="luma-unified-connect-", dir="/private/tmp") as tmp:
        fixture = Fixture(Path(tmp), source)
        fixture.settings.parent.mkdir(parents=True)
        fixture.settings.write_text('{"theme":"fixture"}\n')
        fixture.patch.parent.mkdir(parents=True)
        original = b"# existing desktop profile\n- insert:\n    - id: existing\n      name: fixture\n"
        fixture.patch.write_bytes(original)
        fixture.patch.chmod(0o600)
        chosen = ["antigravity", "harness"]
        with fixture.launch(chosen) as proc:
            time.sleep(2)
            assert proc.poll() is None and fixture.hook_path() is None and not fixture.grant.exists()
            fixture.install_clients()
            wait_for(proc, lambda: fixture.hook_path() and fixture.grant.exists()
                     and b"luma-harness-desktop-account" in fixture.patch.read_bytes(), "background enrollment")
            command = fixture.hook_path()
            target, *arguments = shlex.split(command)
            assert Path(target).samefile(fixture.luma) and arguments == ["agent", "antigravity-status"]
            assert json.loads(fixture.settings.read_text())["theme"] == "fixture"
            grant = fixture.grant.read_bytes()
            patch = fixture.patch.read_bytes()
            assert original.splitlines()[0] in patch and b"- id: existing\n      name: fixture" in patch
            assert len(grant) == 36
        # Relaunch with the same selection. An outside edit to agy's status line belongs to its owner.
        external = b'{"statusLine":{"type":"command","command":"fixture-custom"},"theme":"fixture"}\n'
        fixture.settings.write_bytes(external)
        with fixture.launch(chosen) as proc:
            time.sleep(4)
            assert proc.poll() is None
            assert fixture.settings.read_bytes() == external
            assert fixture.patch.read_bytes() == patch and fixture.grant.read_bytes() == grant
        assert not (fixture.user_dir / "unexpected-client-launch").exists()
        print("PASS normal application startup enrolled both selected clients after installation, preserved "
              "an external status line and retained the same desktop grant on restart.")


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())
