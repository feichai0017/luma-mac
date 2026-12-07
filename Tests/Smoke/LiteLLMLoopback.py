"""Run the exported Swift profile against an installed, optional LiteLLM Proxy."""
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.error import HTTPError, URLError
from urllib.request import Request, ProxyHandler, build_opener

fixture, executable = sys.argv[1:]
key = "sk-luma-fixture-client-0000000000000000"
upstream_key = "sk-luma-fixture-upstream-0000000000000"
seen = []
opener = build_opener(ProxyHandler({}))


class Upstream(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        seen.append((self.path, self.headers.get("Authorization"), body))
        content = {"id": "chatcmpl-fixture", "object": "chat.completion", "created": 1, "model": "test-upstream",
                   "choices": [{"index": 0, "finish_reason": "stop",
                                "message": {"role": "assistant", "content": "fixture-completion"}}],
                   "usage": {"prompt_tokens": 12, "completion_tokens": 2, "total_tokens": 14}}
        payload = json.dumps(content).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


with tempfile.TemporaryDirectory(prefix="luma-litellm-local-") as directory, \
        ThreadingHTTPServer(("127.0.0.1", 0), Upstream) as upstream:
    thread = threading.Thread(target=upstream.serve_forever, daemon=True)
    thread.start()
    with socket.socket() as port:
        port.bind(("127.0.0.1", 0))
        proxy_port = port.getsockname()[1]
    config = Path(directory) / "test 'config.yaml"
    command = subprocess.check_output([fixture, str(config), executable, str(upstream.server_port), str(proxy_port)], text=True).strip()
    log = Path(directory) / "proxy.log"
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": directory,
           "XDG_CACHE_HOME": directory, "XDG_CONFIG_HOME": directory, "LITELLM_LOCAL_MODEL_COST_MAP": "True",
           "TIKTOKEN_CACHE_DIR": directory, "LITELLM_TELEMETRY": "False", "PYTHONNOUSERSITE": "1",
           "NO_PROXY": "127.0.0.1,localhost", "HTTP_PROXY": "http://127.0.0.1:1", "HTTPS_PROXY": "http://127.0.0.1:1",
           "LUMA_LITELLM_CLIENT_KEY": key, "LUMA_LITELLM_UPSTREAM_KEY": upstream_key}
    base = f"http://127.0.0.1:{proxy_port}"
    with log.open("w") as output:
        runner = subprocess.Popen(["/bin/sh", "-c", command], cwd=directory, env=env,
                                  stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            ready = False
            for _ in range(150):
                if runner.poll() is not None:
                    break
                try:
                    with opener.open(Request(base + "/v1/models", headers={"Authorization": "Bearer " + key}), timeout=1) as response:
                        if response.status == 200:
                            ready = True
                            break
                except (URLError, TimeoutError):
                    time.sleep(0.25)
            if not ready:
                raise RuntimeError("LiteLLM did not become ready. " + log.read_text()[-4000:])
            payload = json.dumps({"model": "local-agent", "max_tokens": 32, "messages": [{"role": "user", "content": "fixture-input"}]}).encode()
            def request(api_key):
                return Request(base + "/v1/messages", data=payload, headers={"x-api-key": api_key,
                    "anthropic-version": "2023-06-01", "Content-Type": "application/json"})
            try:
                opener.open(request("sk-unauthorized-fixture"), timeout=10)
                raise AssertionError("An unauthenticated synthetic client reached the proxy")
            except HTTPError as error:
                assert error.code in (401, 403), error.code
            try:
                with opener.open(request(key), timeout=20) as response:
                    reply = json.load(response)
            except HTTPError as error:
                raise RuntimeError(f"{error.code}: {error.read().decode()}\n{log.read_text()[-2000:]}") from error
            assert reply["type"] == "message" and reply["content"][0]["text"] == "fixture-completion", reply
            assert len(seen) == 1, seen
            path, credential, translated = seen[0]
            assert path == "/v1/chat/completions" and credential == "Bearer " + upstream_key, seen
            assert translated["model"] == "test-upstream" and "fixture-input" in json.dumps(translated["messages"]), seen
            print("PASS: real LiteLLM, synthetic Anthropic /v1/messages → OpenAI /v1/chat/completions → Anthropic answer, rejected wrong client key")
        finally:
            try:
                os.killpg(runner.pid, signal.SIGTERM)
                runner.wait(timeout=5)
            except ProcessLookupError:
                pass
            except subprocess.TimeoutExpired:
                os.killpg(runner.pid, signal.SIGKILL)
                runner.wait()
            upstream.shutdown()
