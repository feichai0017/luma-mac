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
puremac = project / "Vendor/PureMac/PureMac"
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
    shutil.copyfile(project / "Sources/DailyMac/Resources/SkillCatalog.json", resources / "SkillCatalog.json")
    shutil.copyfile(project / "Sources/DailyMac/Resources/HarnessAccountObserver.mjs", resources / "HarnessAccountObserver.mjs")
    shutil.copyfile(project / "Design/Luma.icns", resources / "Luma.icns")
    shutil.copytree(project / "Sources/DailyMac/BrowserExtension", resources / "BrowserExtension")
    shutil.copyfile(project / "Vendor/PureMac/LICENSE", resources / "PureMac-LICENSE.txt")
    shutil.copyfile(project / "LICENSE", resources / "Luma-LICENSE.txt")
    # PureMac's SwiftUI views and String(localized:) look in Bundle.main.
    # Keep the upstream app's display name, Services strings and icon out of Luma.
    for table in sorted(puremac.glob("*.lproj/Localizable.strings")):
        locale = resources / table.parent.name
        locale.mkdir()
        shutil.copyfile(table, locale / table.name)
    # Release builds can otherwise contain DWARF source paths from the build Mac.
    run("/usr/bin/strip", "-S", macos / "Luma")
    entitlements = stage / "automation.entitlements"
    with entitlements.open("wb") as handle:
        plistlib.dump({"com.apple.security.automation.apple-events": True}, handle)
    info = {
        "CFBundleDevelopmentRegion": "zh_CN", "CFBundleDisplayName": "栖光",
        "CFBundleName": "Luma", "CFBundleIdentifier": bundle_id, "CFBundleExecutable": "Luma",
        "CFBundleIconFile": "Luma", "CFBundlePackageType": "APPL",
        "CFBundleInfoDictionaryVersion": "6.0", "CFBundleVersion": "18",
        "CFBundleShortVersionString": "0.16.0", "LSMinimumSystemVersion": "14.0",
        "CFBundleURLTypes": [{
            "CFBundleURLName": bundle_id + ".navigation",
            "CFBundleURLSchemes": ["luma-workbench-tool"],
        }],
        "NSServices": [{
            "NSMenuItem": {"default": "在栖光中审阅卸载"},
            "NSMessage": "uninstallApp", "NSPortName": bundle_id,
            "NSRequiredContext": {}, "NSSendFileTypes": ["com.apple.application-bundle"],
        }],
        "NSDesktopFolderUsageDescription": "栖光使用桌面目录检查你选择的文件和清理项目。",
        "NSDocumentsFolderUsageDescription": "栖光使用文稿目录检查你选择的文件和清理项目。",
        "NSDownloadsFolderUsageDescription": "栖光使用下载目录审阅下载文件及执行你启用的下载检查。",
        "NSRemovableVolumesUsageDescription": "栖光访问你选择的外置卷以分析文件和空间。",
        "NSSystemAdministrationUsageDescription": "栖光在你确认系统清理或卸载操作时请求所需的管理权限。",
        "NSAppleEventsUsageDescription": "栖光可按你的请求打开 Finder、在终端恢复 Agent 会话，或通过邮件 App 审阅和整理选定的邮箱。",
        "NSHighResolutionCapable": True, "LSApplicationCategoryType": "public.app-category.utilities",
    }
    with (contents / "Info.plist").open("wb") as handle:
        plistlib.dump(info, handle)
    run("/usr/bin/python3", project / "SystemTools/package.py", app)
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
        if destination.exists():
            os.rename(destination, local_app)
        if previous.exists():
            os.rename(previous, destination)
        raise
print(destination)
