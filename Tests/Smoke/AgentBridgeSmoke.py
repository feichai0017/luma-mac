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
    request(12, "tools/call", {"name":"luma_worktrees","arguments":{"project":"relative"}}),
    request(13, "tools/call", {"name":"luma_maintenance_review","arguments":{"product":False}}),
    request(14, "tools/call", {"name":"luma_maintenance_review","arguments":{"product":"unknown"}}),
    request(15, "tools/call", {"name":"luma_account_advice"}),
    request(16, "tools/call", {"name":"luma_maintenance_review","arguments":{"product":"opencode"}}),
    request(17, "prompts/list"),
    request(18, "prompts/get", {"name":"luma_project_review","arguments":{"project":"/tmp/demo"}}),
    request(19, "prompts/get", {"name":"luma_project_review","arguments":{"project":"relative"}}),
    request(20, "tools/call", {"name":"luma_project_growth","arguments":{"project":"/tmp/demo","days":True}}),
    request(21, "tools/call", {"name":"luma_cleanup_result","arguments":{"revision":"wrong"}}),
    request(22, "tools/call", {"name":"luma_cleanup_result","arguments":{"revision":"0"*64}}),
    request(23, "prompts/get", {"name":"luma_cleanup_review","arguments":{"product":"codex"}}),
    request(24, "tools/call", {"name":"luma_activity_calendar","arguments":{"period":"2025-02-30"}}),
    request(25, "tools/call", {"name":"luma_activity_calendar","arguments":{"period":"2025-02-02"}}),
    request(26, "tools/call", {"name":"luma_client_status"}),
    request(27, "tools/call", {"name":"luma_usage","arguments":{"source":"dsh","days":7}}),
    request(28, "tools/call", {"name":"luma_usage","arguments":{"basis":"gateway"}}),
    request(30, "tools/call", {"name":"luma_activity_calendar","arguments":{"period":"26w"}}),
    request(29, "tools/call", {"name":"luma_usage","arguments":{"basis":"gateway","source":"codex"}}),
]
result = subprocess.run([sys.argv[1],"mcp"], input="\n".join(lines)+"\n",text=True,capture_output=True,timeout=45,check=True)
rows = [json.loads(line) for line in result.stdout.splitlines()]
assert len(rows) == len(lines) - 1
assert [r["error"]["code"] for r in rows[:3]] == [-32700, -32700, -32002]
assert rows[3]["result"]["protocolVersion"] == "2025-06-18"
assert {r["name"] for r in rows[4]["result"]["tools"]} == {"luma_inventory","luma_storage","luma_usage","luma_artifacts","luma_calls","luma_quota","luma_project_cost","luma_maintenance_review","luma_account_advice","luma_runtime","luma_worktrees","luma_project_growth","luma_cleanup_result","luma_client_status","luma_activity_calendar"}
assert all(r["annotations"]["readOnlyHint"] for r in rows[4]["result"]["tools"])
storage = json.loads(rows[5]["result"]["content"][0]["text"])
assert storage["totalBytes"] >= storage["availableBytes"] >= 0
assert all(r["error"]["code"] == -32602 for r in rows[6:8])
assert rows[8]["id"] == "ping" and rows[8]["result"] == {}
assert all(r["error"]["code"] == -32602 for r in rows[10:15])
quota = json.loads(rows[9]["result"]["content"][0]["text"])
assert isinstance(quota["sharing"],bool) and isinstance(quota["accounts"],list)
assert next(t for t in rows[4]["result"]["tools"] if t["name"] == "luma_project_cost")["inputSchema"]["required"] == ["project"]
advice=json.loads(rows[15]["result"]["content"][0]["text"])
assert isinstance(advice["sharing"],bool) and isinstance(advice["clients"],list)
review=json.loads(rows[16]["result"]["content"][0]["text"])
assert len(review["candidateRevision"]) == 64 and all(row["id"] == "opencode" for row in review["products"])
assert rows[3]["result"]["capabilities"]["prompts"]["listChanged"] is False
assert {item["name"] for item in rows[17]["result"]["prompts"]} == {"luma_project_review","luma_agent_health","luma_cleanup_review","luma_usage_review"}
assert rows[18]["result"]["messages"][-1]["content"]["type"] == "resource"
assert all(row["error"]["code"] == -32602 for row in rows[19:22])
receipt=json.loads(rows[22]["result"]["content"][0]["text"])
assert receipt["revision"]=="0"*64 and receipt["recordedItems"]==0 and receipt["recordedPhases"]=={}
assert json.loads(rows[23]["result"]["messages"][-1]["content"]["resource"]["text"])=={"product":"codex"}
assert "product=opencode" in review["nextAction"] and review["candidateRevision"] in review["nextAction"]
print("PASS stdio handshake, 15 read-only tools, local storage, invalid inputs, oversize recovery, notification silence")

assert rows[24]["error"]["code"] == -32602
calendar=json.loads(rows[25]["result"]["content"][0]["text"])
assert [d["date"] for d in calendar["days"]]==["2025-02-02"]
assert {c["source"] for c in calendar["days"][0]["sources"]}=={"codex","claude","opencode","antigravity","harness"}
assert isinstance(json.loads(rows[26]["result"]["content"][0]["text"])["sharing"],bool)
assert json.loads(rows[27]["result"]["content"][0]["text"])["coverage"][0]["source"]=="harness"

assert rows[28]["result"].get("isError") != True and rows[-1]["error"]["code"] == -32602
heat=json.loads(rows[-2]["result"]["content"][0]["text"])
assert len(heat["dates"])==182 and len(heat["series"])==5
assert all(len(s["states"])==len(s["tokens"])==182 for s in heat["series"])
assert "modelDetails" in calendar["days"][0]
