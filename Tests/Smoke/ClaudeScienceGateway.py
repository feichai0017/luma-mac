"""A private, synthetic Messages/Responses/Chat endpoint. Never contact an upstream."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import threading

events = []


class Local(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, payload, status=200):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        if status == 307:
            self.send_header("Location", "/never-follow")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        events.append(("GET", self.path))
        assert self.path == "/v1/models"
        assert self.headers.get("x-api-key") == "fixture-science"
        assert self.headers.get("anthropic-version") == "2023-06-01"
        self.reply({"data": [{"id": "fixture-model", "type": "model"}], "has_more": False})

    def do_POST(self):
        value = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        path = self.path
        events.append(("POST", path))
        assert self.headers.get("Cookie") is None
        assert value.get("stream") is False
        model = value["model"]
        if model == "redirect":
            return self.reply({}, 307)
        if model == "bad-reply":
            return self.reply({"error": {"message": "private-output"}})
        assert model == "fixture-model"
        if path == "/v1/messages":
            assert self.headers.get("x-api-key") == "fixture-science"
            assert self.headers.get("anthropic-version") == "2023-06-01"
            assert "Authorization" not in self.headers
            messages = value["messages"]
            if messages[-1]["content"] == "first question":
                assert "output_config" not in value and len(messages) == 1
            elif messages[-1]["content"] == "follow up":
                assert [item["role"] for item in messages] == ["user", "assistant", "user"]
                assert messages[0]["content"] == "first question" and messages[1]["content"] == "native result"
                assert value["output_config"]["effort"] == "high"
            else:
                raise AssertionError("unexpected transcript")
            self.reply({"type": "message", "model": "actual-returned-model",
                        "content": [{"type": "text", "text": "native result"}]})
        elif path == "/v1/responses":
            assert self.headers.get("Authorization") == "Bearer fixture-science"
            assert value["reasoning"]["effort"] == "medium" and value["store"] is False
            assert value["input"] == [{"role": "user", "content": "response one"}]
            self.reply({"output": [{"type": "message", "content": [{"type": "output_text", "text": "result two"}]}]})
        elif path == "/v1/chat/completions":
            assert self.headers.get("Authorization") == "Bearer fixture-science"
            assert value["reasoning_effort"] == "low"
            assert value["messages"] == [{"role": "user", "content": "chat one"}]
            self.reply({"choices": [{"message": {"content": "result three"}, "finish_reason": "length"}]})
        else:
            raise AssertionError(path)


if __name__ == "__main__":
    home = Path(sys.argv[2]) / "isolated"
    home.mkdir(mode=0o700)
    with ThreadingHTTPServer(("127.0.0.1", 0), Local) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "PATH": os.defpath,
               "TMPDIR": str(home), "PACKAGE_RESOURCE_BUNDLE_PATH": os.environ["PACKAGE_RESOURCE_BUNDLE_PATH"]}
        subprocess.run([sys.argv[1], str(server.server_port), str(home)], cwd=home, env=env, check=True, timeout=50)
        server.shutdown()
    assert events == [("GET", "/v1/models"), ("POST", "/v1/messages"), ("POST", "/v1/messages"),
                      ("POST", "/v1/responses"), ("POST", "/v1/chat/completions"),
                      ("POST", "/v1/messages"), ("POST", "/v1/messages")], events
    print("PASS loopback-only research gateway, three wire protocols, opt-in context, effort and no redirected secrets")
