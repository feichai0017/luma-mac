"""Package fixed, license-attributed Sparkle and PureMac CLI releases into the desktop app."""
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

SOURCES = [
    ("LUMA_SPARKLE_ARCHIVE", "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz", "1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"),
    ("LUMA_CLI_ARCHIVE", "https://github.com/momenbasel/PureMac/releases/download/cli-v1.1.1/puremac-cli-1.1.1.tar.gz", "c4ae4ae7fb04a7d02b73d9f95a578ebf4c2f3636985d4966581818d3d8d5bcb2"),
]

def run(*args):
    subprocess.run([str(arg) for arg in args], check=True)

def obtain(entry, temp):
    env, url, expected = entry
    name = url.rsplit("/", 1)[1]
    cache = os.environ.get("LUMA_COMPONENT_CACHE")
    path = Path(os.environ[env]) if env in os.environ else Path(cache or temp) / name
    if not path.is_file():
        if env in os.environ or cache:
            raise SystemExit(f"Missing {name} in supplied dependency cache")
        run("/usr/bin/curl", "--fail", "--silent", "--show-error", "--location", "--proto", "=https", "--proto-redir", "=https", "--retry", "2", "--max-time", "120", "-o", path, url)
    if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
        raise SystemExit(f"Checksum mismatch: {name}")
    return path

app = Path(sys.argv[1]).resolve()
contents = app / "Contents"
helpers = contents / "Helpers"
frameworks = contents / "Frameworks"
resources = contents / "Resources"
for folder in (helpers, frameworks, resources):
    folder.mkdir(parents=True, exist_ok=True)
identity = os.environ.get("LUMA_DEVELOPER_ID", "-")

def sign(path, preserve=False):
    args = ["/usr/bin/codesign", "--force", "--sign", identity]
    if identity != "-":
        args += ["--options", "runtime", "--timestamp"]
    if preserve:
        args += ["--preserve-metadata=identifier,entitlements"]
    run(*args, path)

with tempfile.TemporaryDirectory() as name:
    temp = Path(name)
    sparkle, cli = [obtain(source, temp) for source in SOURCES]
    run("/usr/bin/tar", "xf", sparkle, "-C", temp, "./Sparkle.framework", "./LICENSE")
    shutil.copyfile(temp / "LICENSE", resources / "Sparkle-LICENSE.txt")
    framework = frameworks / "Sparkle.framework"
    run("/usr/bin/ditto", "--noextattr", "--noacl", temp / "Sparkle.framework", framework)
    run("/usr/bin/tar", "xf", cli, "-C", temp, "puremac", "LICENSE")
    shutil.copyfile(temp / "LICENSE", resources / "PureMac-CLI-LICENSE.txt")
    shutil.copy2(temp / "puremac", helpers / "puremac")
    run("/usr/bin/codesign", "--verify", "--strict", helpers / "puremac")
    tool = helpers / "LumaVendorUpdater.app" / "Contents"
    (tool / "MacOS").mkdir(parents=True, exist_ok=True)
    (tool / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"org.lumaworkbench.VendorUpdater", "CFBundleName":"栖光更新", "CFBundleExecutable":"LumaVendorUpdater", "CFBundlePackageType":"APPL", "CFBundleShortVersionString":"1.0", "CFBundleVersion":"1", "LSMinimumSystemVersion":"14.0", "NSHighResolutionCapable":True}))
    run("/usr/bin/xcrun", "clang", "-fobjc-arc", "-mmacosx-version-min=14.0", "-arch", "arm64", "-arch", "x86_64", "-F", frameworks, "-framework", "AppKit", "-framework", "Security", "-framework", "Sparkle", "-Wl,-rpath,@executable_path/../../../../Frameworks", Path(__file__).with_name("VendorUpdater.m"), "-o", tool / "MacOS/LumaVendorUpdater")
    if identity != "-":
        version = framework / "Versions/B"
        for nested in [version / "Autoupdate", version / "Updater.app", *sorted((version / "XPCServices").glob("*.xpc")), framework]:
            sign(nested, preserve=True)
    sign(tool.parent)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", framework)
