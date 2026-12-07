"""Embed and sign the optional Endpoint Security extension before the host is signed."""
import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
HOST = "org.lumaworkbench.DailyMac"
EXT = HOST + ".Endpoint"
INSTALL = "com.apple.developer.system-extension.install"
CLIENT = "com.apple.developer.endpoint-security.client"


def certified_entitlements(profile, identifier, entitlement, fingerprint):
    ent = profile.get("Entitlements", {})
    teams = profile.get("TeamIdentifier", [])
    if len(teams) != 1 or not re.fullmatch(r"[A-Z0-9]{10}", teams[0]):
        raise ValueError("Profile has no unambiguous signing team")
    team = teams[0]
    qualified = team + "." + identifier
    if ent.get("com.apple.developer.team-identifier") != team or ent.get("com.apple.application-identifier") != qualified:
        raise ValueError("Profile does not match this explicit macOS App ID")
    if ent.get(entitlement) is not True or ent.get("get-task-allow") or ent.get("com.apple.security.get-task-allow"):
        raise ValueError("Profile does not authorize the requested distribution entitlement")
    if profile.get("ProvisionsAllDevices") is not True or "ProvisionedDevices" in profile or "OSX" not in profile.get("Platform", []):
        raise ValueError("A Developer ID macOS distribution profile is required")
    expiry = profile.get("ExpirationDate")
    if not isinstance(expiry, datetime.datetime) or expiry.replace(tzinfo=datetime.timezone.utc) <= datetime.datetime.now(datetime.timezone.utc):
        raise ValueError("Provisioning profile has expired")
    if not any(hashlib.sha1(cert).hexdigest().upper() == fingerprint for cert in profile.get("DeveloperCertificates", [])):
        raise ValueError("The selected signing identity is not authorized by the profile")
    return {"com.apple.application-identifier": qualified, "com.apple.developer.team-identifier": team, entitlement: True}


def package(app, host_entitlements):
    host_path = os.environ.get("LUMA_ES_HOST_PROFILE")
    ext_path = os.environ.get("LUMA_ES_EXTENSION_PROFILE")
    if not host_path and not ext_path:
        return
    identity = os.environ.get("LUMA_DEVELOPER_ID", "")
    if not host_path or not ext_path or not identity.startswith("Developer ID Application:") or not os.environ.get("LUMA_NOTARY_PROFILE"):
        raise ValueError("Set both ES provisioning profile paths and the Developer ID/notary settings")
    identities = subprocess.check_output(["/usr/bin/security","find-identity","-v","-p","codesigning"],text=True)
    matches = re.findall(r'\b([0-9A-Fa-f]{40})\s+"' + re.escape(identity) + '"', identities)
    if len(matches) != 1:
        raise ValueError("Missing or ambiguous Developer ID signing identity")
    def decode(path):
        return plistlib.loads(subprocess.check_output(["/usr/bin/security","cms","-D","-i",path]))
    host = certified_entitlements(decode(host_path), HOST, INSTALL, matches[0].upper())
    ext = certified_entitlements(decode(ext_path), EXT, CLIENT, matches[0].upper())
    team = ext["com.apple.developer.team-identifier"]
    if host["com.apple.developer.team-identifier"] != team:
        raise ValueError("Provisioning profiles use different teams")
    contents = app / "Contents"
    info_path = contents / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    if info["CFBundleIdentifier"] != HOST:
        raise ValueError("Unexpected host identifier")
    bundle = contents / "Library" / "SystemExtensions" / (EXT + ".systemextension")
    binary = bundle / "Contents" / "MacOS" / "LumaEndpoint"
    binary.parent.mkdir(parents=True,exist_ok=False)
    archs = subprocess.check_output(["/usr/bin/lipo","-archs",contents/"MacOS"/info["CFBundleExecutable"]],text=True).split()
    if not archs or set(archs) - {"arm64","x86_64"}:
        raise ValueError("Unsupported host architectures")
    cmd = ["/usr/bin/xcrun","clang","-mmacosx-version-min=14.0","-O2","-Wall","-Wextra","-fobjc-arc","-fblocks"]
    for arch in archs:
        cmd.extend(["-arch",arch])
    subprocess.run(cmd+[HERE/"main.m",HERE/"ProtectionPolicy.c","-framework","Foundation","-lEndpointSecurity","-lbsm","-o",binary],check=True)
    usage = "在系统授权执行用户程序时复核已经 ClamAV 命中的文件。"
    ext_info = {"CFBundleIdentifier":EXT, "CFBundleExecutable":binary.name, "CFBundlePackageType":"SYSX",
                "CFBundleName":"LumaEndpoint", "CFBundleDisplayName":"栖光系统防护",
                "CFBundleVersion":info["CFBundleVersion"], "CFBundleShortVersionString":info["CFBundleShortVersionString"],
                "CFBundleInfoDictionaryVersion":"6.0","LSMinimumSystemVersion":"14.0",
                "NSSystemExtensionUsageDescription":usage,"NSEndpointSecurityMachServiceName":team+"."+EXT+".xpc","LumaSigningTeam":team}
    (bundle/"Contents/Info.plist").write_bytes(plistlib.dumps(ext_info))
    shutil.copyfile(ext_path,bundle/"Contents/embedded.provisionprofile")
    shutil.copyfile(host_path,contents/"embedded.provisionprofile")
    with tempfile.TemporaryDirectory() as staging:
        entitlements = Path(staging)/"endpoint.entitlements"
        entitlements.write_bytes(plistlib.dumps(ext))
        subprocess.run(["/usr/bin/codesign","--force","--options","runtime","--timestamp","--entitlements",entitlements,"--sign",identity,bundle],check=True)
        subprocess.run(["/usr/bin/codesign","--verify","--strict",bundle],check=True)
    helper = contents / "Helpers" / "LumaProtectionCheck"
    helper.parent.mkdir(exist_ok=True)
    subprocess.run(cmd + [HERE / "SelfTest.c", "-o", helper], check=True)
    subprocess.run(["/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp", "--sign", identity, helper], check=True)
    info.update({"LumaProtectionTeam":team,"NSSystemExtensionUsageDescription":usage})
    info_path.write_bytes(plistlib.dumps(info))
    merged = plistlib.loads(host_entitlements.read_bytes())
    merged.update(host)
    host_entitlements.write_bytes(plistlib.dumps(merged))


if __name__ == "__main__":
    package(Path(sys.argv[1]),Path(sys.argv[2]))
