"""Loopback-only model response used to exercise the official CPA executable."""
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import json
import sys


class Fixture(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        if not self.path.endswith("/chat/completions") or not 0 < length < 16384:
            self.send_error(400)
            return
        self.rfile.read(length)
        response = {
            "id": "chatcmpl-fixture", "object": "chat.completion", "created": 1,
            "model": "gpt-4.1",
            "choices": [{"index": 0, "message": {"role": "assistant", "content": "ok"}, "finish_reason": "stop"}],
            "usage": {"prompt_tokens": 11, "completion_tokens": 2, "total_tokens": 13,
                      "prompt_tokens_details": {"cached_tokens": 3}},
        }
        body = json.dumps(response).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


with HTTPServer(("127.0.0.1", 0), Fixture) as server:
    Path(sys.argv[1]).write_text(str(server.server_port))
    server.serve_forever()
