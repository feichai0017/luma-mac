"""Package the release executable and original artwork into a macOS .app."""
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

project = Path(__file__).resolve().parents[1]
executable = Path(sys.argv[1]).resolve(strict=True)
toolbox = Path(sys.argv[2]).resolve(strict=True)
destination = project / "dist" / "Luma.app"
bundle_id = "org.lumaworkbench.DailyMac"
destination.parent.mkdir(exist_ok=True)

def run(*args):
    subprocess.run([str(arg) for arg in args], check=True)

identity = os.environ.get("LUMA_DEVELOPER_ID")
profile = os.environ.get("LUMA_NOTARY_PROFILE")
if bool(identity) != bool(profile):
    raise SystemExit("Set both LUMA_DEVELOPER_ID and LUMA_NOTARY_PROFILE for a notarized release.")
if identity and not identity.startswith("Developer ID Application:"):
    raise SystemExit("LUMA_DEVELOPER_ID must name a Developer ID Application identity.")

def sign(path, entitlements):
    if identity:
        run("/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp",
            "--entitlements", entitlements, "--sign", identity, path)
    else:
        run("/usr/bin/codesign", "--force", "--sign", "-", path)

def zip_app(app, archive):
    metadata = ["--sequesterRsrc"] if identity else ["--norsrc", "--noextattr", "--noacl"]
    run("/usr/bin/ditto", "-c", "-k", "--keepParent", *metadata, app, archive)

with tempfile.TemporaryDirectory() as staging, tempfile.TemporaryDirectory(dir=destination.parent) as delivery:
    stage = Path(staging)
    app = stage / "Luma.app"
    contents = app / "Contents"
    macos = contents / "MacOS"
    resources = contents / "Resources"
    macos.mkdir(parents=True)
    resources.mkdir()
    shutil.copy(executable, macos / "Luma")
    shutil.copyfile(project / "Sources/DailyMac/Resources/Art.png", resources / "Art.png")
    shutil.copyfile(project / "Sources/DailyMac/Resources/AgentStudio.jpg", resources / "AgentStudio.jpg")
    shutil.copyfile(project / "Design/Luma.icns", resources / "Luma.icns")
    shutil.copytree(project / "Sources/DailyMac/BrowserExtension", resources / "BrowserExtension")
    shutil.copyfile(project / "Vendor/PureMac/LICENSE", resources / "PureMac-LICENSE.txt")
    shutil.copyfile(project / "LICENSE", resources / "Luma-LICENSE.txt")
    helper = contents / "Helpers/PureMac.app"
    helper.parent.mkdir()
    shutil.copytree(toolbox, helper, symlinks=True, copy_function=shutil.copy)
    # Release builds can otherwise contain DWARF source paths from the build Mac.
    run("/usr/bin/strip", "-S", macos / "Luma")
    run("/usr/bin/strip", "-S", helper / "Contents/MacOS/PureMac")
    entitlements = stage / "automation.entitlements"
    with entitlements.open("wb") as handle:
        plistlib.dump({"com.apple.security.automation.apple-events": True}, handle)
    sign(helper, entitlements)
    info = {
        "CFBundleDevelopmentRegion": "zh_CN", "CFBundleDisplayName": "栖光",
        "CFBundleName": "Luma", "CFBundleIdentifier": bundle_id, "CFBundleExecutable": "Luma",
        "CFBundleIconFile": "Luma", "CFBundlePackageType": "APPL",
        "CFBundleInfoDictionaryVersion": "6.0", "CFBundleVersion": "4",
        "CFBundleShortVersionString": "0.4.0", "LSMinimumSystemVersion": "14.0",
        "NSAppleEventsUsageDescription": "栖光可按你的请求在终端恢复选定的 Agent 会话，或通过邮件 App 审阅和整理你选定的邮箱。",
        "NSHighResolutionCapable": True, "LSApplicationCategoryType": "public.app-category.utilities",
    }
    with (contents / "Info.plist").open("wb") as handle:
        plistlib.dump(info, handle)
    run("/usr/bin/python3", project / "SystemProtection/package.py", app, entitlements)
    sign(app, entitlements)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    if identity:
        submission = stage / "submission.zip"
        zip_app(app, submission)
        run("/usr/bin/xcrun", "notarytool", "submit", submission, "--wait", "--keychain-profile", profile)
        run("/usr/bin/xcrun", "stapler", "staple", app)
        run("/usr/bin/xcrun", "stapler", "validate", app)
        run("/usr/sbin/spctl", "--assess", "--type", "execute", app)
    # Cloud-synced folders may add Finder metadata to .app directories. Make
    # the distributable from the verified local bundle before delivering it.
    output = Path(delivery)
    archive = output / "Luma.zip"
    zip_app(app, archive)
    if identity:
        checked = stage / "roundtrip"
        run("/usr/bin/ditto", "-x", "-k", archive, checked)
        run("/usr/bin/xcrun", "stapler", "validate", checked / "Luma.app")
    local_app = output / "Luma.app"
    shutil.copytree(app, local_app, symlinks=True, copy_function=shutil.copy)
    previous = output / "previous.app"
    if destination.exists():
        with (destination / "Contents/Info.plist").open("rb") as handle:
            if plistlib.load(handle).get("CFBundleIdentifier") != bundle_id:
                raise RuntimeError("Destination contains another application")
        os.rename(destination, previous)
    try:
        os.rename(local_app, destination)
        os.replace(archive, destination.with_suffix(".zip"))
    except OSError:
        if previous.exists():
            os.rename(previous, destination)
        raise
print(destination)
