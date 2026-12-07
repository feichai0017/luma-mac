#!/bin/bash
set -eu
test "$#" -eq 2 || { echo "Usage: render-studio-preview.sh path/to/Luma output.png" >&2; exit 2; }
fixture="$(mktemp -d)"
trap 'rm -rf -- "$fixture"' EXIT
python3 - "$fixture" <<'PY'
import datetime as dt
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
sources = [("Claude", ".claude/projects/sample/session.jsonl"), ("Codex", ".codex/sessions/sample.jsonl")]
now = dt.datetime.now(dt.timezone.utc) - dt.timedelta(seconds=5)
for name, path in sources:
    dest = root / path
    dest.parent.mkdir(parents=True, exist_ok=True)
    with dest.open("w") as f:
        for day, n in enumerate([8100, 13200, 9100, 23700, 17400, 28100, 19900]):
            stamp = (now - dt.timedelta(days=6-day)).isoformat(timespec="seconds")
            if name == "Claude":
                records = [{"type":"assistant","timestamp":stamp,"message":{"id":f"sample-{day}","model":"Claude Sonnet","usage":{"input_tokens":n,"cache_read_input_tokens":n//2,"output_tokens":n//5}}}]
            else:
                counts = {"input_tokens":n//2,"cached_input_tokens":n//8,"output_tokens":n//4}
                records = [{"type":"turn_context","payload":{"turn_id":f"turn-{day}","model":"GPT"}},{"type":"event_msg","timestamp":stamp,"payload":{"type":"token_count","info":{"last_token_usage":counts,"total_token_usage":counts}}}]
            if name == "Codex":
                dest.with_name(f"sample-{day}.jsonl").write_text("\n".join(map(json.dumps, records))+"\n")
            else:
                for obj in records:
                    f.write(json.dumps(obj) + "\n")
PY
LUMA_PREVIEW_FIXTURE="$fixture" "$1" --render-preview studio-demo "$2"
