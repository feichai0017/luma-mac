#!/usr/bin/env python3
"""Verify a release artifact and optionally record it in the Homebrew tap."""
import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import subprocess
import tempfile
import zipfile


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def fail(message):
    raise SystemExit(message)


def verify_archive(asset, version, require_notarization):
    # Only extract a matching Luma archive; do not run anything from the ZIP.
    with zipfile.ZipFile(asset) as archive:
        seen = set()
        for member in archive.infolist():
            path = PurePosixPath(member.filename)
            if path.is_absolute() or ".." in path.parts or path.parts[:1] not in {("Luma.app",), ("__MACOSX",)}:
                fail("Unexpected path in the release archive")
            if path in seen:
                fail("Duplicate path in the release archive")
            seen.add(path)
        info = plistlib.loads(archive.read("Luma.app/Contents/Info.plist"))
        if info.get("CFBundleShortVersionString") != version or info.get("CFBundleIdentifier") != "org.lumaworkbench.DailyMac":
            fail("ZIP name does not match the bundled Luma application or version")
    with tempfile.TemporaryDirectory(prefix="luma-asset-check-") as workspace:
        run("/usr/bin/ditto", "-x", "-k", asset, workspace)
        app = Path(workspace) / "Luma.app"
        contents = app / "Contents"
        binaries = [contents / "MacOS/Luma"]
        if tuple(map(int, version.split("."))) >= (0, 4, 1):
            nested = set()
            for item in contents.rglob("*.app"):
                target = item.resolve(strict=True)
                if not target.is_relative_to(contents.resolve()):
                    fail("An update helper points outside the application")
                relative = target.relative_to(contents.resolve()).as_posix()
                if item.is_symlink() and (item.relative_to(contents).as_posix(), relative) != (
                    "Frameworks/Sparkle.framework/Updater.app", "Frameworks/Sparkle.framework/Versions/B/Updater.app"
                ):
                    fail("Unexpected updater application alias")
                nested.add(relative)
            if tuple(map(int, version.split("."))) >= (0, 5, 0):
                allowed = {"Helpers/LumaVendorUpdater.app", "Frameworks/Sparkle.framework/Versions/B/Updater.app"}
                if nested != allowed:
                    fail(f"Unexpected update helper bundle set: {sorted(nested)}")
                binaries += [contents / "Helpers/puremac", contents / "Helpers/LumaVendorUpdater.app/Contents/MacOS/LumaVendorUpdater"]
                for name in ["Sparkle-LICENSE.txt", "PureMac-CLI-LICENSE.txt"]:
                    if not (contents / "Resources" / name).is_file():
                        fail(f"Missing bundled license: {name}")
            elif nested:
                fail("The in-window toolbox release contains a nested application")
            project = Path(__file__).resolve().parents[1]
            resources = contents / "Resources"
            tables = sorted((project / "Vendor/PureMac/PureMac").glob("*.lproj/Localizable.strings"))
            if not tables or not (resources / "zh-Hans.lproj/Localizable.strings").is_file():
                fail("Missing toolbox translations")
            for source in tables:
                packed = resources / source.parent.name / source.name
                if not packed.is_file() or packed.read_bytes() != source.read_bytes():
                    fail(f"Incomplete toolbox translation: {source.parent.name}")
            for source, name in [("LICENSE", "Luma-LICENSE.txt"), ("Vendor/PureMac/LICENSE", "PureMac-LICENSE.txt")]:
                license_file = resources / name
                if not license_file.is_file() or license_file.read_bytes() != (project / source).read_bytes():
                    fail(f"Missing or incomplete license: {name}")
            binaries.extend((contents / "Library/SystemExtensions").glob("*.systemextension/Contents/MacOS/*"))
        else:
            helper = contents / "Helpers/PureMac.app"
            helper_info = plistlib.loads((helper / "Contents/Info.plist").read_bytes())
            if helper_info.get("CFBundleIdentifier") != "org.lumaworkbench.DailyMac.Tools":
                fail("Unexpected embedded tool bundle")
            binaries.append(helper / "Contents/MacOS/PureMac")
        for binary in binaries:
            if "arm64" not in run("/usr/bin/lipo", "-archs", binary).split():
                fail("An executable does not support Apple Silicon")
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
        if require_notarization:
            run("/usr/bin/xcrun", "stapler", "validate", app)
            run("/usr/sbin/spctl", "--assess", "--type", "execute", app)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--update-cask", action="store_true", help="write the verified URL, version and SHA-256 into the tap")
    mode.add_argument("--verify-only", action="store_true", help="verify the artifact without comparing it to the tap")
    parser.add_argument("--require-notarization", action="store_true", help="also require a stapled ticket and Gatekeeper acceptance")
    args = parser.parse_args()
    asset = args.archive.resolve(strict=True)
    match = re.fullmatch(r"Luma-(\d+\.\d+\.\d+)-macOS-arm64\.(zip|dmg)", asset.name)
    if not match:
        fail("Expected Luma-X.Y.Z-macOS-arm64.dmg or .zip")
    version, extension = match.groups()
    if extension == "zip":
        verify_archive(asset, version, args.require_notarization)
    else:
        verify = [str(Path(__file__).with_name("build-dmg.sh")), "--verify", str(asset)]
        if args.require_notarization:
            verify.append("--require-notarization")
        subprocess.run(["/bin/bash", *verify], check=True)
    digest = hashlib.sha256()
    with asset.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    sha = digest.hexdigest()
    if args.verify_only:
        print(f"{sha}  {asset.name}")
        return

    cask = Path(__file__).resolve().parents[1] / "Casks/luma-mac.rb"
    original = cask.read_text()
    updated = original
    for stanza, regex, replacement in [
        ("version", r'^  version "[^"]+"$', f'  version "{version}"'),
        ("sha256", r'^  sha256 "[0-9a-f]{64}"$', f'  sha256 "{sha}"'),
        ("url", r'^  url "[^"]+"$', '  url "https://github.com/feichai0017/luma-mac/releases/download/v#{version}/Luma-#{version}-macOS-arm64.' + extension + '"'),
    ]:
        updated, count = re.subn(regex, replacement, updated, flags=re.MULTILINE)
        if count != 1:
            fail(f"Cannot identify a single {stanza} stanza in {cask.name}")
    if updated != original:
        if not args.update_cask:
            fail("Cask version, URL or SHA-256 does not match this artifact")
        with tempfile.NamedTemporaryFile("w", dir=cask.parent, delete=False) as draft:
            draft.write(updated)
            temporary = Path(draft.name)
        try:
            temporary.chmod(cask.stat().st_mode & 0o777)
            os.replace(temporary, cask)
        finally:
            temporary.unlink(missing_ok=True)
    print(f"{sha}  {asset.name}")


if __name__ == "__main__":
    main()
