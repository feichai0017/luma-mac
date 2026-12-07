#!/usr/bin/env python3
"""Verify one exact GitHub release ZIP, optionally recording it in the Homebrew tap."""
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
        helper = app / "Contents/Helpers/PureMac.app"
        helper_info = plistlib.loads((helper / "Contents/Info.plist").read_bytes())
        if helper_info.get("CFBundleIdentifier") != "org.lumaworkbench.DailyMac.Tools":
            fail("Unexpected embedded tool bundle")
        for binary in [app / "Contents/MacOS/Luma", helper / "Contents/MacOS/PureMac"]:
            if "arm64" not in run("/usr/bin/lipo", "-archs", binary).split():
                fail("An executable does not support Apple Silicon")
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
        if require_notarization:
            run("/usr/bin/xcrun", "stapler", "validate", app)
            run("/usr/sbin/spctl", "--assess", "--type", "execute", app)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--update-cask", action="store_true", help="write the verified version and SHA-256 into the tap")
    parser.add_argument("--require-notarization", action="store_true", help="also require a stapled ticket and Gatekeeper acceptance")
    args = parser.parse_args()
    asset = args.archive.resolve(strict=True)
    match = re.fullmatch(r"Luma-(\d+\.\d+\.\d+)-macOS-arm64\.zip", asset.name)
    if not match:
        fail("Expected Luma-X.Y.Z-macOS-arm64.zip")
    version = match.group(1)
    verify_archive(asset, version, args.require_notarization)
    digest = hashlib.sha256()
    with asset.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    sha = digest.hexdigest()

    cask = Path(__file__).resolve().parents[1] / "Casks/luma-mac.rb"
    original = cask.read_text()
    updated = original
    for stanza, regex, replacement in [
        ("version", r'^  version "[^"]+"$', f'  version "{version}"'),
        ("sha256", r'^  sha256 "[0-9a-f]{64}"$', f'  sha256 "{sha}"'),
    ]:
        updated, count = re.subn(regex, replacement, updated, flags=re.MULTILINE)
        if count != 1:
            fail(f"Cannot identify a single {stanza} stanza in {cask.name}")
    if updated != original:
        if not args.update_cask:
            fail("Cask version or SHA-256 does not match this archive")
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
