"""Use installed clients with synthetic API keys in a separate HOME. Never call an inference endpoint."""
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import uuid

check, root = map(Path,sys.argv[1:])
home = root / "Test user's home"
tools = home / ".local/bin"
tools.mkdir(parents=True)
codex = Path(os.environ.get("CODEX_BIN") or shutil.which("codex") or "")
claude = Path(os.environ.get("CLAUDE_BIN") or shutil.which("claude") or "")
opencode = Path(os.environ.get("OPENCODE_BIN") or shutil.which("opencode") or "")
for name, path in [("codex",codex),("claude",claude),("opencode",opencode)]:
    if not path.is_file(): sys.exit(f"Pass {name.upper()}_BIN to an installed {name}")
    (tools/name).symlink_to(path.resolve())

env = dict(HOME=str(home), ZDOTDIR=str(home), PATH=str(tools)+":/usr/bin:/bin:/opt/homebrew/bin", TMPDIR=str(root),
           XDG_CACHE_HOME=str(home/"cache"), XDG_CONFIG_HOME=str(home/"config"), XDG_STATE_HOME=str(home/"state"),
           XDG_DATA_HOME=str(home/"data"), OPENCODE_DISABLE_MODELS_FETCH="1", OPENCODE_DISABLE_AUTOUPDATE="1",
           CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", DISABLE_TELEMETRY="1", CI="1", NO_COLOR="1")
profile = "(version 1)(allow default)(deny network*)(deny mach-lookup (global-name \"com.apple.securityd\") (global-name \"com.apple.secd\"))"
def run(args,*,config=None,stdin=None,allowed=(0,)):
    p = subprocess.run(["/usr/bin/sandbox-exec","-p",profile,*map(str,args)],cwd=home,env=env | (config or {}),
                       input=stdin,text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=20)
    if p.returncode not in allowed: raise RuntimeError(f"{Path(args[0]).name} exited {p.returncode}")
    return p.stdout,p.stderr
def shell(args,**kwargs):
    return run(["/bin/zsh","-dfc",". \"$HOME/.zshrc\"\n" + shlex.join(map(str,args))],**kwargs)
run([check,root,"setup"])
version_out, version_err = run([tools/"opencode", "--version"])
match = re.fullmatch(r"(?:opencode )?v?([12])\.\d+\.\d+(?:[-+][\w.-]+)?", (version_out + version_err).strip())
if match is None: raise RuntimeError("Unable to identify the installed OpenCode version")
legacy_opencode = match.group(1) == "1"
ids = [str(uuid.uuid4()) for _ in range(2)]
for n, account in enumerate(ids):
    folder = home/"Library/Application Support/Luma/QuotaProfiles"/account
    folder.mkdir(parents=True,mode=0o700)
    key = "sk-luma-disconnected-fixture-" + ("1234" if n == 0 else "9876")
    run([tools/"codex","-c",'cli_auth_credentials_store="file"',"login","--with-api-key"],config={"CODEX_HOME":str(folder)},stdin=key+"\n")
    run([check,root,"switch","codex",account])
    out,err = shell(["codex","login","status"])
    assert key[-4:] in out+err, "plain Codex must identify the selected fake key"
    if legacy_opencode:
        opdata = folder/"opencode"
        opdata.mkdir()
        (opdata/"auth.json").write_text(json.dumps({("anthropic","openai")[n]:{"type":"api","key":"local-fixture-key"}}))
        run([check,root,"switch","opencode",account])
        out,err = shell(["opencode","auth","list"])
        assert ("Anthropic","OpenAI")[n] in out and "1 credentials" in out, "plain OpenCode must load the chosen auth store"
    run([check,root,"switch","claude",account])
    # The packaged Claude CLI owns subscription login. With keychain and network access disabled, exercise
    # its ordinary binary in the selected profile with a local settings read / diagnostic only.
    (folder/"settings.json").write_text(json.dumps({"env":{"ANTHROPIC_API_KEY":"sk-ant-offline-fixture"}} if n else {}))
    out,_ = shell(["claude","auth","status","--json"],allowed=(0,1))
    status = json.loads(out)
    assert status["loggedIn"] == bool(n) and status["authMethod"] == ("api_key" if n else "none")

# Test onboarding against the same disposable signed-in profiles. Codex must
# follow the selected native backend, rather than forcing Luma's isolated mode.
(folder/"config.toml").write_text('cli_auth_credentials_store="file"\n')
for kind, config in [
    ("codex", {"CODEX_HOME":str(folder)}), ("claude", {"CLAUDE_CONFIG_DIR":str(folder)}),
]:
    run([check,root,"native-probe",kind],config=config)
if legacy_opencode:
    run([check,root,"native-probe","opencode"],config={"XDG_DATA_HOME":str(folder)})
    print("PASS actual OpenCode 1.x auth list distinguished both synthetic provider stores.")
assert not (home/".codex/auth.json").exists() and not (home/"data/opencode/auth.json").exists()
print("PASS actual Codex distinguished two isolated logins, and Claude distinguished signed-out and API-key profiles. No live OAuth or inference.")

# OpenCode 2.x uses an ephemeral local server even in standalone mode.
# Provision two fictional connections through its own interactive prompt.
if newer := (os.environ.get("OPENCODE2_BIN") or (None if legacy_opencode else str(opencode))):
    import fcntl
    import pty
    import select
    import struct
    import termios
    import time

    second = root / "OpenCode 2 Test Home"
    binary = second / ".local/bin/opencode"
    binary.parent.mkdir(parents=True, mode=0o700)
    binary.symlink_to(Path(newer).resolve(strict=True))
    loopback = (profile + '(allow network-bind (local ip "localhost:*"))'
                '(allow network-inbound (local ip "localhost:*"))'
                '(allow network-outbound (remote ip "localhost:*"))(allow network* (local unix-socket))')
    clean = dict(HOME=str(second), CFFIXED_USER_HOME=str(second), TMPDIR=str(root), PATH=str(binary.parent)+":/usr/bin:/bin",
                 XDG_CONFIG_HOME=str(second/"config"), XDG_DATA_HOME=str(second/"data"), XDG_CACHE_HOME=str(second/"cache"),
                 XDG_STATE_HOME=str(second/"state"), OPENCODE_DISABLE_MODELS_FETCH="1")

    for n in range(2):
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        cmd = ["/usr/bin/sandbox-exec", "-p", loopback, str(binary), "auth", "login", "openai", "--standalone", "--method", "key"]
        with subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, env=clean, cwd=second) as process:
            os.close(slave)
            try:
                pending = b""
                sent = False
                end = time.monotonic() + 20
                while time.monotonic() < end and process.poll() is None:
                    if select.select([master], [], [], 0.25)[0]:
                        chunk = os.read(master, 4096)
                        if not chunk:
                            break
                        pending = (pending + chunk)[-4096:]
                        if not sent and b"API key" in pending:
                            os.write(master, f"sk-luma-offline-fixture-{n}12345678901234567890123456789012345678\r".encode())
                            sent = True
                if process.wait(timeout=3) != 0 or not sent:
                    raise AssertionError("Isolated OpenCode 2.x login did not finish")
            finally:
                if process.poll() is None:
                    process.kill()
                os.close(master)
    command = ["/usr/bin/sandbox-exec", "-p", loopback, str(check), str(second), "native-opencode2"]
    subprocess.run(command, cwd=second, env=clean, stdin=subprocess.DEVNULL, timeout=60, check=True)
