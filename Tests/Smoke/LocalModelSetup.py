"""Start a loopback Ollama fixture. Optionally verify real clients against the local endpoint."""
import json
import os
import signal
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

scratch = Path(sys.argv[1]).resolve()
project = scratch / "work ' area"
project.mkdir()
home = scratch / "private home"
home.mkdir()
captured = threading.Event()
aider_request = threading.Event()
seen = []


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, body, code=200):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        assert self.path == "/api/tags"
        rows = [dict(name=name, digest="new", size=12) for name in
                ["updated","only-embeddings","fixture:small","fixture:small","a:cloud","x-cloud","remote-alias","no-tools","bad;name"]]
        rows.append(dict(name="upstream",digest="a",size=23,remote_host="https://cloud.invalid"))
        self.reply({"models": rows})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/api/show":
            payload = {"capabilities": ["completion"]}
            if body["model"] != "no-tools":
                payload["capabilities"].append("tools")
            if body["model"] == "only-embeddings":
                payload["capabilities"] = ["embedding"]
            if body["model"] == "remote-alias":
                payload["remote_model"] = "upstream"
            self.reply(payload)
        elif self.path == "/api/chat":
            if body.get("model") == "fixture:small" and "Reply red." in json.dumps(body.get("messages", [])):
                aider_request.set()
            self.reply({"model":"fixture:small","message":{"role":"assistant","content":"red"},"done":True})
        elif self.path == "/v1/chat/completions":
            seen.append((body["model"], self.headers.get("Authorization")))
            captured.set()
            if body.get("stream"):
                chunks = []
                for delta, finish in [({"role":"assistant","content":"Fixture reply."},None),({},"stop")]:
                    chunks.append({"id":"chatcmpl-fixture","object":"chat.completion.chunk","created":1700000000,
                                   "model":body["model"],"choices":[{"index":0,"delta":delta,"finish_reason":finish}]})
                payload = ("".join("data: "+json.dumps(chunk)+"\n\n" for chunk in chunks)+"data: [DONE]\n\n").encode()
                self.send_response(200)
                self.send_header("Content-Type","text/event-stream")
                self.send_header("Content-Length",str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
            else:
                self.reply({"id":"chatcmpl-fixture","object":"chat.completion","created":1700000000,"model":body["model"],
                            "choices":[{"index":0,"message":{"role":"assistant","content":"Fixture reply."},"finish_reason":"stop"}]})
        else:
            self.reply({"error":"unknown route"},404)


server = ThreadingHTTPServer(("127.0.0.1",0),Fixture)
threading.Thread(target=server.serve_forever,daemon=True).start()
endpoint = f"http://127.0.0.1:{server.server_port}"
# With both quotes and spaces in the project path, exercise the exact command passed to Terminal.
probe = scratch / "stub ' client"
probe.write_text("#!/bin/sh\n/usr/bin/env > captured-env\n/usr/bin/printf '%s\\n' \"$@\" > captured-args\n")
probe.chmod(0o700)
subprocess.run([scratch/"check",scratch,endpoint,probe],check=True,timeout=20)
plans = json.loads((scratch/"plans.json").read_text())
for key, plan in plans.items():
    subprocess.run(["/bin/sh","-c",plan["terminal"]],env={**os.environ,"OPENAI_API_KEY":"fixture-foreign-secret",
                   "OPENCODE_AUTH_CONTENT":"fixture-foreign-secret","OLLAMA_API_KEY":"fixture-foreign-secret"},
                   check=True, timeout=5)
    env = (project/"captured-env").read_text()
    assert "fixture-foreign-secret" not in env
    assert (project/"captured-args").read_text().splitlines() == plan["args"]
    if key == "aider":
        config_file = Path(plan["args"][plan["args"].index("--config") + 1])
        assert config_file.is_relative_to(home) and json.loads(config_file.read_text()) == {}
        assert config_file.stat().st_mode & 0o077 == 0
        assert plan["env"]["OLLAMA_API_BASE"] == endpoint and "ollama_chat/fixture:small" in plan["args"]
        assert plan["env"]["PYTHON_DOTENV_DISABLED"] == "1" and "OLLAMA_API_BASE="+endpoint in plan["args"]
    else:
        config = json.loads(plan["env"]["OPENCODE_CONFIG_CONTENT"])
        assert config["model"] == "luma-ollama/fixture:small"
        assert Path(plan["env"]["XDG_DATA_HOME"]).resolve().is_relative_to(home.resolve())
        if key == "openCode2":
            assert plan["args"] == ["--standalone"]
            assert config["providers"]["luma-ollama"]["settings"]["baseURL"] == endpoint+"/v1"
        else:
            assert config["provider"]["luma-ollama"]["options"]["baseURL"] == endpoint+"/v1"
print("PASS local discovery, cloud alias and embedding/tool guards, digest changes, quoted paths, scoped environment, OpenCode 1/2 and Aider launch arguments")
exe = os.environ.get("OPENCODE_BIN")
if exe:
    env = plans["openCode1"]["env"]
    profile = '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))'
    command = ["/usr/bin/sandbox-exec","-p",profile,exe,"run","--model","luma-ollama/fixture:small","Reply red."]
    with (scratch/"real-client.log").open("w") as log:
        proc = subprocess.Popen(command,cwd=project,env=env,stdin=subprocess.DEVNULL,stdout=log,stderr=log,start_new_session=True)
        try:
            assert captured.wait(25), "OpenCode did not reach the loopback model endpoint"
        finally:
            if proc.poll() is None:
                os.killpg(proc.pid,signal.SIGTERM)
            proc.wait(timeout=5)
    assert seen and all(row==("fixture:small","Bearer ollama") for row in seen), seen
    print("PASS actual OpenCode 1.x -> isolated local Ollama-compatible endpoint, correct model and local-only placeholder")
exe2 = os.environ.get("OPENCODE_V2_BIN")
if exe2:
    env = plans["openCode2"]["env"]
    profile = '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))'
    base = ["/usr/bin/sandbox-exec","-p",profile,exe2]
    def native(*args):
        return subprocess.run([*base,*args],cwd=project,env=env,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT,timeout=30,text=True)
    def expect_request(*args):
        count = len(seen)
        result = native("run","--standalone","--format","json",*args)
        assert len(seen)>count and all(item==("fixture:small","Bearer ollama") for item in seen[count:]), result.stdout[-3000:]
    expect_request("Reply green.")
    sessions = native("session","list","--standalone","--format","json")
    assert sessions.returncode == 0, sessions.stdout[-3000:]
    rows = json.loads(sessions.stdout)
    assert len(rows)==1, rows
    session_id = rows[0]["id"]
    expect_request("--session",session_id,"Reply blue.")
    again = json.loads(native("session","list","--standalone","--format","json").stdout)
    assert [row["id"] for row in again]==[session_id], again
    binary = home / ".opencode/bin/opencode"
    binary.parent.mkdir(parents=True)
    binary.symlink_to(Path(exe2).resolve())
    subprocess.run([scratch/"check",scratch,"verify-native-history",session_id],check=True,timeout=25)
    # A migrated database may retain both table generations. Include overlapping and legacy-only IDs.
    import sqlite3
    db_path = Path(env["XDG_DATA_HOME"]) / "opencode/opencode.db"
    with sqlite3.connect(db_path) as db:
        db.executescript("""
            CREATE TABLE session(id TEXT PRIMARY KEY,title TEXT,directory TEXT,time_updated INTEGER,time_archived INTEGER);
            CREATE TABLE message(id TEXT PRIMARY KEY,session_id TEXT,data TEXT,time_created INTEGER,time_updated INTEGER);
            CREATE TABLE part(id TEXT PRIMARY KEY,message_id TEXT,session_id TEXT,data TEXT,time_created INTEGER,time_updated INTEGER);
            INSERT INTO session VALUES('ses_legacy','old session','/tmp',1,NULL);
            INSERT INTO message VALUES('m','ses_legacy','{"role":"user"}',1,1);
            INSERT INTO part VALUES('p','m','ses_legacy','{"type":"text","text":"Only in legacy tables."}',1,1);
        """)
        db.execute("INSERT INTO session VALUES(?,?,?,2,NULL)",(session_id,"stale legacy copy","/tmp"))
    subprocess.run([scratch/"check",scratch,"verify-mixed-history",session_id],check=True,timeout=25)
    print("PASS actual OpenCode 2.x -> local Ollama endpoint, session listing and resume with same model and session ID")
aider = os.environ.get("AIDER_BIN")
if aider:
    sandbox = '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))'
    plan = plans["aider"]
    args = ["/usr/bin/sandbox-exec","-p",sandbox,aider,*plan["args"],"--no-git","--no-check-update",
            "--no-show-model-warnings","--no-analytics","--yes-always","--message","Reply red."]
    with (scratch/"real-aider.log").open("w") as log:
        proc = subprocess.Popen(args, cwd=project, env=plan["env"], stdin=subprocess.DEVNULL,
                                stdout=log, stderr=log, start_new_session=True)
        try:
            assert aider_request.wait(55), "Aider did not reach the selected local model"
        finally:
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(timeout=5)
    print("PASS actual Aider -> local Ollama chat endpoint with the selected model")
server.shutdown()
