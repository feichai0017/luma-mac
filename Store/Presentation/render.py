#!/usr/bin/env python3
"""Render the shipping Store TabView with in-memory sample data, inside App Sandbox."""
import platform
import plistlib
import re
import shutil
import subprocess
import struct
import tempfile
from pathlib import Path

here = Path(__file__).resolve().parent
store = here.parent
sources = store.parent / "Sources/DailyMac"
app_source = (store / "StoreApp.swift").read_text()
first = app_source.index("TabView {")
last = app_source.index(".onAppear { AccountMonitor.shared.start() }", first)
tabs = app_source[first:last].strip().replace("TabView {", "TabView(selection:.constant(section)) {").replace("$showMenu", ".constant(false)")
tags = iter(range(3))
tabs = re.sub(r"\.tabItem \{[^\n]+\}", lambda m: m[0] + f".tag({next(tags)})", tabs)
assert tabs.count(".tag(") == 3
source = app_source.replace("@main\n", "", 1) + "\n" + (here / "Capture.swift").read_text().replace("CAPTURE_STORE_TABS", tabs)
pbx = (store / "LumaStore.xcodeproj/project.pbxproj").read_text()
shared = sorted({sources / s for s in re.findall(r"path = \.\./Sources/DailyMac/([\w]+\.swift);", pbx)})

with tempfile.TemporaryDirectory(prefix="luma-store-presentation-") as temp:
    work = Path(temp)
    app = work / "StorePreview.app"
    binary = app / "Contents/MacOS/StorePreview"
    binary.parent.mkdir(parents=True)
    resources = app / "Contents/Resources"
    resources.mkdir()
    shutil.copy(sources / "Resources/Art.png", resources)
    info = {"CFBundleIdentifier":"org.lumaworkbench.StorePresentation", "CFBundleExecutable":"StorePreview",
            "CFBundleName":"StorePreview", "CFBundlePackageType":"APPL", "CFBundleVersion":"1",
            "CFBundleShortVersionString":"1.0", "LSMinimumSystemVersion":"14.0", "LSUIElement":True}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    combined = work / "StoreCapture.swift"
    combined.write_text(source)
    subprocess.run(["xcrun","swiftc","-swift-version","5","-parse-as-library","-D","LUMA_STORE",
                    "-target",platform.machine()+"-apple-macosx14.0","-module-cache-path",work/"modules",
                    *shared,combined,"-o",binary],check=True)
    subprocess.run(["codesign","--force","--sign","-","--timestamp=none","--entitlements",store/"Store.entitlements",app],check=True)
    subprocess.run([binary, "0", "--verify-review"], check=True, timeout=25)
    for section, name in enumerate(("folder","accounts")):
        raw = work / "capture.png"
        with raw.open("wb") as out:
            subprocess.run([binary,str(section)],stdout=out,check=True,timeout=25)
        png = raw.read_bytes()
        width, height, depth, color_type = struct.unpack(">IIBB", png[16:26])
        assert (width, height, depth, color_type) == (1440, 900, 8, 2), "Expected opaque RGB"
        (here / (name + "-1440x900.png")).write_bytes(png)
