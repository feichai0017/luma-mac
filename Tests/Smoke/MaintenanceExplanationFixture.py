"""Loopback-only Ollama fixtures. No installed model or network service is required."""
import json
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, obj):
        data = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        assert self.path == "/api/tags"
        names = ["fixture:small", "remote:cloud", "remote-alias", "too-large", "redirect", "incomplete", "embedding"]
        self.reply({"models": [{"name": name, "digest": "mock", "size": 1200} for name in names]})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        name = body["model"]
        if self.path == "/api/show":
            self.reply({"remote_host": "https://example.org" if name == "remote-alias" else None,
                        "capabilities": ["embedding" if name == "embedding" else "completion"]})
            return
        assert self.path == "/api/generate" and name not in ("remote-alias", "embedding"), (self.path, name)
        self.server.generated.append(name)
        assert set(body) == {"model", "prompt", "system", "stream", "options"}
        assert json.loads(body["prompt"]) == [{"product": "codex", "selectableBytes": 1024, "protectedCount": 2, "partialCount": 1}]
        assert body["stream"] is False and body["options"]["num_predict"] <= 256
        if name == "redirect":
            self.send_response(307)
            self.send_header("Location", "/unexpected")
            self.end_headers()
            return
        self.reply({"done": name != "incomplete", "response": "x" * 40000 if name == "too-large" else "本机解读。"})

with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
    server.generated = []
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([sys.argv[1], "http://127.0.0.1:%d" % server.server_port], check=True)
    assert server.generated == ["fixture:small", "too-large", "redirect", "incomplete"], server.generated
