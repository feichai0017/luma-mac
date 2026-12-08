"""Exercise the published stdio protocol. No transcript, credential or file mutation calls."""
import json
import subprocess
import sys

def request(i, method, params=None):
    return json.dumps({"jsonrpc":"2.0","id":i,"method":method,"params":params or {}})

lines = [
    "not JSON", "x" * (128*1024+1), request(0, "tools/list"),
    request(1, "initialize", {"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"fixture","version":"1"}}),
    json.dumps({"jsonrpc":"2.0","method":"notifications/initialized"}), request(2, "tools/list"),
    request(3, "tools/call", {"name":"luma_storage"}), request(4, "tools/call", {"name":"luma_usage","arguments":{"days":8}}),
    request(5, "tools/call", {"name":"arbitrary"}), request("ping", "ping"), request(9, "tools/call", {"name":"luma_quota"}),
    request(10, "tools/call", {"name":"luma_project_cost","arguments":{"project":"relative"}}),
    request(11, "tools/call", {"name":"luma_project_cost","arguments":{"project":"/example","period":False}}),
]
result = subprocess.run([sys.argv[1],"mcp"], input="\n".join(lines)+"\n",text=True,capture_output=True,timeout=20,check=True)
rows = [json.loads(line) for line in result.stdout.splitlines()]
assert len(rows) == len(lines) - 1
assert [r["error"]["code"] for r in rows[:3]] == [-32700, -32700, -32002]
assert rows[3]["result"]["protocolVersion"] == "2025-06-18"
assert {r["name"] for r in rows[4]["result"]["tools"]} == {"luma_inventory","luma_storage","luma_usage","luma_artifacts","luma_calls","luma_quota","luma_project_cost"}
assert all(r["annotations"]["readOnlyHint"] for r in rows[4]["result"]["tools"])
storage = json.loads(rows[5]["result"]["content"][0]["text"])
assert storage["totalBytes"] >= storage["availableBytes"] >= 0
assert all(r["error"]["code"] == -32602 for r in rows[6:8])
assert rows[8]["id"] == "ping" and rows[8]["result"] == {}
assert all(r["error"]["code"] == -32602 for r in rows[10:12])
quota = json.loads(rows[9]["result"]["content"][0]["text"])
assert isinstance(quota["sharing"],bool) and isinstance(quota["accounts"],list)
assert next(t for t in rows[4]["result"]["tools"] if t["name"] == "luma_project_cost")["inputSchema"]["required"] == ["project"]
print("PASS stdio handshake, 7 read-only tools, local storage, invalid inputs, oversize recovery, notification silence")
