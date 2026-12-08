"""Loopback-only quota transport acceptance. Optional test dependency: asyncssh."""
import asyncio
import json
import plistlib
import shutil
import uuid
from pathlib import Path
import subprocess
import sys

import asyncssh


async def main(binary, folder, app_binary):
    folder = Path(folder).resolve()
    server_key = asyncssh.generate_private_key("ssh-ed25519")
    client_key = asyncssh.generate_private_key("ssh-ed25519")
    identity = folder / "test-identity"
    identity.write_bytes(client_key.export_private_key())
    identity.chmod(0o600)
    known_hosts = folder / "known_hosts"
    config = folder / "ssh_config"
    command = "/opt/homebrew/bin/luma-mac-cli agent shared-quota --json"
    served = []
    domain = "org.lumaworkbench.qa.remote-" + str(uuid.uuid4())
    contents = folder / "peer" / "Luma.app" / "Contents"
    macos = contents / "MacOS"
    macos.mkdir(parents=True)
    executable = macos / "Luma"
    shutil.copy2(app_binary, executable)
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleExecutable": "Luma", "CFBundleIdentifier": domain, "CFBundlePackageType": "APPL"}))
    book = {"profiles": [{"provider": "codex", "source": "manual", "manualPercent": 42,
                          "name": "PRIVATE-MUST-STAY-LOCAL", "manualObserved": 750000000}]}

    def set_sharing(allow):
        prefs = {"accountBook.v1": json.dumps(book).encode(), "accountBook.shareQuotaWithRemoteMac": allow}
        subprocess.run(["/usr/bin/defaults", "import", domain, "-"], input=plistlib.dumps(prefs), check=True)


    class Peer(asyncssh.SSHServer):
        def begin_auth(self, username):
            return True

        def public_key_auth_supported(self):
            return True

        def validate_public_key(self, username, key):
            return username == "fixture" and key.export_public_key() == client_key.export_public_key()

    async def serve(process):
        served.append(process.command)
        if process.command != command:
            process.exit(127)
            return
        cli = await asyncio.create_subprocess_exec(
            str(executable), "agent", "shared-quota", "--json", stdin=asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
        body, _ = await cli.communicate()
        process.stdout.write(body.decode())
        process.exit(cli.returncode)

    server = await asyncssh.create_server(Peer, "127.0.0.1", 0, server_host_keys=[server_key], process_factory=serve)
    try:
        port = server.get_port()
        known_hosts.write_bytes(f"[127.0.0.1]:{port} ".encode() + server_key.export_public_key())
        config.write_text(f"""Host peer
    HostName 127.0.0.1
    User fixture
    Port {port}
    IdentityAgent none
    IdentitiesOnly yes
    IdentityFile "{identity}"
    UserKnownHostsFile "{known_hosts}"
    GlobalKnownHostsFile /dev/null
""")
        args = json.loads(subprocess.check_output([binary, "ssh-args"]))

        async def fetch():
            proc = await asyncio.create_subprocess_exec(
                "/usr/bin/ssh", "-F", str(config), *args,
                stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
                env={"HOME": str(folder), "PATH": "/usr/bin:/bin"})
            stdout, _ = await asyncio.wait_for(proc.communicate(), timeout=15)
            return proc.returncode, stdout

        set_sharing(False)
        code, body = await fetch()
        assert code == 0 and json.loads(body)["sharing"] is False and not json.loads(body)["accounts"]
        set_sharing(True)
        code, body = await fetch()
        assert code == 0 and served == [command, command]
        report = json.loads(body)
        assert report["sharing"] and len(report["accounts"]) == 1
        assert report["accounts"][0]["metrics"][0]["value"] == 42 and b"PRIVATE-MUST-STAY-LOCAL" not in body
        known_hosts.write_text("")
        code, body = await fetch()
        assert code != 0 and not body and served == [command, command]
        print("PASS native SSH over authenticated loopback with isolated keys, exact remote command, anonymous quotas and rejection of an untrusted host.")
    finally:
        subprocess.run(["/usr/bin/defaults", "delete", domain], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        server.close()
        await server.wait_closed()


if __name__ == "__main__":
    asyncio.run(main(*sys.argv[1:]))
