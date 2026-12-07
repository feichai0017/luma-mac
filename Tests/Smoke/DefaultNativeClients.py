"""Use installed clients with synthetic API keys in a separate HOME. Never call an inference endpoint."""
import json
import os
from pathlib import Path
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
ids = [str(uuid.uuid4()) for _ in range(2)]
for n, account in enumerate(ids):
    folder = home/"Library/Application Support/Luma/QuotaProfiles"/account
    folder.mkdir(parents=True,mode=0o700)
    key = "sk-luma-disconnected-fixture-" + ("1234" if n == 0 else "9876")
    run([tools/"codex","-c",'cli_auth_credentials_store="file"',"login","--with-api-key"],config={"CODEX_HOME":str(folder)},stdin=key+"\n")
    # Known dummy names; no OAuth tokens or real keys. Legacy OpenCode reports provider metadata.
    opdata = folder/"opencode"
    opdata.mkdir()
    (opdata/"auth.json").write_text(json.dumps({("anthropic","openai")[n]:{"type":"api","key":"local-fixture-key"}}))
    run([check,root,"switch","codex",account])
    out,err = shell(["codex","login","status"])
    assert key[-4:] in out+err, "plain Codex must identify the selected fake key"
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

assert not (home/".codex/auth.json").exists() and not (home/"data/opencode/auth.json").exists()
print("PASS actual Codex login status distinguished two offline API keys, actual OpenCode v1 auth list distinguished two provider stores, actual Claude auth status distinguished logged-out and offline API-key profiles. No live OAuth or inference.")
