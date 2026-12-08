"""Verify the production Swift client against a caller-supplied official CPA v8 binary."""

import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time


def check(binary, probe):
    with tempfile.TemporaryDirectory(prefix="luma-cpa-models.") as temp:
        root = Path(temp)
        (root / "accounts").mkdir()
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        config = root / "fixture.yaml"
        config.write_text(f"""config-version: 8
server:
  host: "127.0.0.1"
  port: {port}
management:
  allow-remote: false
  disable-control-panel: true
access:
  api-keys: ["fixture-token"]
oauth:
  auth-dir: "{root}/accounts"
api-keys:
  openai-compatibility:
    - name: "local-example"
      base-url: "http://127.0.0.1:1/v1"
      keys:
        - api-key: "sample-key"
      models:
        - name: "real-model"
          alias: "sample-alias"
""", encoding="utf-8")
        profile = '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))'
        args = ["/usr/bin/sandbox-exec", "-p", profile, str(binary), "-config", str(config), "-local-model"]
        env = {"HOME": temp, "PATH": os.defpath, "TMPDIR": temp, "XDG_CONFIG_HOME": temp}
        process = subprocess.Popen(args, env=env, cwd=root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            for _ in range(120):
                if process.poll() is not None:
                    raise RuntimeError("CPA fixture failed to start")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                        break
                except OSError:
                    time.sleep(0.05)
            else:
                raise TimeoutError("CPA fixture did not listen on loopback")
            subprocess.run([probe, "--catalog-probe", str(port)], check=True, timeout=60)
        finally:
            process.terminate()
            process.wait(timeout=10)


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve(strict=True), Path(sys.argv[2]).resolve(strict=True))
