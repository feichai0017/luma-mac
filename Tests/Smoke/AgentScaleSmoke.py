"""Read-only MCP checks against synthetic files and SQLite only."""
import datetime
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import time
import uuid

executable, fixture = sys.argv[1:]
home = Path(fixture).resolve()
sessions = home / ".codex/sessions"
sessions.mkdir(parents=True)
for index in range(16000):
    (sessions / f"entry-{index}").touch()
project = home / ".claude/projects/test"
project.mkdir(parents=True)
now = datetime.datetime.now(datetime.timezone.utc)
stamp = now.isoformat(timespec="seconds")
with (project / f"{uuid.uuid4()}.jsonl").open("w") as stream:
    for n in range(120):
        json.dump({"type": "assistant", "timestamp": stamp, "message": {"role": "assistant", "id": f"m{n}",
                   "model": f"model{n}", "usage": {"input_tokens": 10, "output_tokens": 12},
                   "content": [{"type": "tool_use", "id": f"call{n}", "name": f"tool{n}"}]}}, stream)
        stream.write("\n")
database = home / ".local/share/opencode/opencode.db"
database.parent.mkdir(parents=True)
with sqlite3.connect(database) as db:
    db.execute("CREATE TABLE part(id TEXT PRIMARY KEY, time_created INTEGER, data TEXT)")
    db.execute("CREATE TABLE message(id TEXT PRIMARY KEY, time_created INTEGER, data TEXT)")
    db.executemany("INSERT INTO part VALUES(?,?,?)", ((f"p{n}", int(now.timestamp() * 1000),
                   json.dumps({"type": "tool", "tool": f"action{n%171}", "callID": f"c{n}"})) for n in range(120000)))
env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "PATH": os.environ["PATH"],
       "TMPDIR": os.environ.get("TMPDIR", "/tmp")}
start = time.monotonic()
result = subprocess.run([executable, "index", str(home)], capture_output=True, text=True, env=env, check=True, timeout=10)
visited, limited = result.stdout.strip().split()
assert limited == "true" and 0 < int(visited) < 16000
print(f"Session index: {visited} entries in {(time.monotonic()-start)*1000:.1f} ms, coverage marked partial.")
names = ["luma_storage", "luma_inventory", "luma_artifacts", "luma_calls", "luma_usage"]
init = {"jsonrpc": "2.0", "id": 0, "method": "initialize",
        "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "fixture"}}}
requests = [init] + [{"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name}}
                     for i, name in enumerate(names, 1)]
start = time.monotonic()
run = subprocess.run([executable, "mcp", str(home)], input="\n".join(map(json.dumps, requests))+"\n",
                     capture_output=True, text=True, env=env, check=True, timeout=40)
lines = run.stdout.splitlines()
assert len(lines) == len(requests)
for name, line in zip(names, lines[1:]):
    size = len(line.encode())
    reply = json.loads(line)["result"]
    assert size <= 256 * 1024 and not reply.get("isError"), name
    payload = json.loads(reply["content"][0]["text"])
    if name == "luma_artifacts":
        assert any(item["relativePath"] == ".codex/sessions" and not item["complete"] for item in payload["artifacts"])
    if name == "luma_calls":
        assert payload["limited"] and 0 < payload["inspectedOpenCodeRows"] <= 20000
        assert len(payload["ranking"]) == 100 and payload["omittedRankingRows"] > 0
    if name == "luma_usage":
        assert payload["totals"]["events"] == 120 and len(payload["models"]) == 48
        assert payload["omittedModelRows"] == 72
    print(f"{name}: {size} wire bytes")
print(f"5 MCP calls in {(time.monotonic()-start)*1000:.1f} ms; 120000 SQLite rows, 16000 directory entries.")
