"""Run each maintenance tool as the first request against untouched macOS metadata."""

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile


def metadata(roots):
    result = {}
    for root in roots:
        for path in [root, *root.rglob("*")]:
            s = path.lstat()
            result[path] = (
                s.st_flags, stat.S_IMODE(s.st_mode), s.st_uid, s.st_gid, s.st_ino,
                s.st_nlink, s.st_size, s.st_mtime_ns, s.st_ctime_ns,
                subprocess.check_output(["/usr/bin/xattr", "-lx", str(path)]),
            )
    return result


def check(exe, tool):
    with tempfile.TemporaryDirectory(prefix="luma-first-read-", dir="/private/tmp") as scratch:
        tmp = Path(scratch)
        home, repo = tmp / "home", tmp / "project"
        children = [home / ".codex/sessions", home / ".dsh/sessions/example/conversation",
                    home / ".gemini/antigravity-cli/brain/example", home / ".claude/projects/example",
                    home / "Library/Application Support/Luma", repo]
        for path in children:
            path.mkdir(parents=True)
        for path in children[:4]:
            (path / "event.jsonl").write_text('{"type":"test"}\n', encoding="utf-8")
            hidden = path / "already-hidden"
            hidden.mkdir(mode=0o750)
            os.chflags(hidden, hidden.stat().st_flags | stat.UF_HIDDEN)
            subprocess.run(["/usr/bin/xattr", "-w", "org.lumaworkbench.qa", "preserve", str(hidden)], check=True)
        env = {"PATH": os.defpath, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp),
               "CODEX_HOME": str(children[0].parent), "CLAUDE_CONFIG_DIR": str(children[3].parents[1]),
               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0"}
        def git(*args):
            subprocess.run(["/usr/bin/git", "-C", str(repo), *args], env=env, check=True, capture_output=True)
        git("init", "-q", "-b", "main")
        (repo / "sample.txt").write_text("original\n", encoding="utf-8")
        git("add", "sample.txt")
        git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture")
        # Include Git's index and object files. git status must suppress optional index writes.
        targets = [p.parent for p in children[:2]] + [children[2].parents[1], children[3].parents[1], repo]
        original = metadata(targets)
        args = {"project": str(repo)} if tool == "luma_worktrees" else {"product": "codex"} if tool == "luma_maintenance_review" else {}
        requests = [
            {"id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18",
                "capabilities": {}, "clientInfo": {"name": "fixture", "version": "1"}}},
            {"method": "notifications/initialized"},
            {"id": 1, "method": "tools/call", "params": {"name": tool, "arguments": args}},
        ]
        payload = "".join(json.dumps({"jsonrpc": "2.0", **row}) + "\n" for row in requests)
        run = subprocess.run([exe, "mcp"], input=payload, text=True, capture_output=True,
                             cwd=home, env=env, timeout=45, check=True)
        result = json.loads(run.stdout.splitlines()[-1])["result"]
        assert not result.get("isError"), tool
        current = metadata(targets)
        changed = [str(p.relative_to(tmp)) for p in current.keys() | original.keys() if current.get(p) != original.get(p)]
        assert not changed, (tool, changed)
        print("PASS first", tool, "preserved flags, permissions, times, inode, links, size and xattrs")


if __name__ == "__main__":
    binary = Path(sys.argv[1]).resolve(strict=True)
    for name in ["luma_maintenance_review", "luma_runtime", "luma_worktrees"]:
        check(binary, name)
