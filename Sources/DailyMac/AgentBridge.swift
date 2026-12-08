import Darwin
import Foundation

/// Local stdio server. There is no network listener or write-capable tool.
enum AgentBridge {
    typealias Object = [String: Any]
    private static let protocols = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let tools: [(String,String,Object)] = [
        ("luma_activity_calendar", "Read evidence of local AI activity by civil day, including active clients without token counts. Uses the Mac time zone. Omit period for the current month. Pass YYYY-MM, YYYY-MM-DD for that day’s measured models and token buckets, or 26w for 182 local dates and per-client state and token arrays in the same order. Observe coverage before interpreting empty days.", ["period":["type":"string","pattern":"^(26w|[0-9]{4}-[0-9]{2}(-[0-9]{2})?)$"]]),
        ("luma_client_status", "Read opt-in, cached, anonymous observations from the Mac's background Agent discovery. Includes selection, installation, login evidence and observation times. Does not query credentials or launch clients.", [:]),
        ("luma_cleanup_result", "Read the locally recorded outcomes of a previously reviewed cleanup revision, including restored items. An empty result means no matching receipt was found. No paths are returned.", ["revision":["type":"string","pattern":"^[0-9a-f]{64}$"]]),
        ("luma_maintenance_review", "Explain maintenance eligibility by agent product, rank reviewable bytes and return a local review link. No file names or automatic selection.", ["product":["type":"string","enum":AgentProductRule.all.map(\.id)]]),
        ("luma_runtime", "Measure local agent process RSS and explicitly recorded timing, including sample coverage. No prompts, PIDs, or paths.", [:]),
        ("luma_worktrees", "Inspect a local Git checkout and its registered worktrees. Returns anonymous per-tree status, protections and measured dependency bytes. Remote references are local snapshots.", ["project":["type":"string"]]),
        ("luma_account_advice", "Compare opted-in cached quota windows by client, with freshness and reset evidence. Never switches accounts.", [:]),
        ("luma_storage", "Get capacity and available space of the local home volume.", [:]),
        ("luma_inventory", "List supported agent products and their installed status.", [:]),
        ("luma_artifacts", "Inspect local agent artifacts and cleanup eligibility. Sizes may be partial.", ["product":["type":"string"]]),
        ("luma_quota", "Read opt-in, cached account quota metrics with their observation times. No network requests or account names.", [:]),
        ("luma_project_growth", "Read previously observed space changes for one tracked project. Includes baseline and coverage. Never enrolls a project or starts a scan.", ["project":["type":"string"], "days":["type":"integer","enum":[1,7,30]]]),
        ("luma_project_cost", "Read local AI cost totals for one absolute project directory. Separates recorded USD, estimated USD and unpriced events.", ["project":["type":"string"], "period":["type":"string","enum":["week","30d","month"]]]),
        ("luma_calls", "Get bounded 7-day counts of local tool, Skill, and MCP invocations. No prompts, arguments, or results are returned.", [:]),
        ("luma_usage", "Read local usage by day, provider, model and client. Coverage distinguishes dated activity from measured tokens and records without prices. dsh is an alias for harness. Set basis=gateway to inspect the retained proxy and CPA receipts independently of sessions. Source filtering applies to sessions only.", ["days":["type":"integer","enum":[7,30]],"source":["type":"string","enum":UsageAnalyticsSource.allCases.map(\.rawValue) + ["dsh"]],"basis":["type":"string","enum":["sessions","gateway"]]])
    ]
    static func run() async -> Int32 {
        let limit = 128 * 1024
        var chunk = [UInt8](repeating:0,count:8192)
        var line = Data(), skip = false, initialized = false
        while true {
            let count = Darwin.read(STDIN_FILENO,&chunk,chunk.count)
            if count < 0 && errno == EINTR { continue }
            if count < 0 { return 1 }
            if count == 0 { return 0 }
            for byte in chunk.prefix(count) {
                if byte == 10 {
                    if skip { if !write(error(NSNull(), -32700,"Request exceeds 128 KiB")) { return 1 } }
                    else if !line.isEmpty, let reply = await respond(line, initialized:&initialized), !write(reply) { return 1 }
                    line.removeAll(keepingCapacity:true); skip = false
                } else if !skip {
                    if line.count == limit { skip = true }
                    else { line.append(byte) }
                }
            }
        }
    }
    private static func write(_ reply: Object) -> Bool {
        do {
            var data = try JSONSerialization.data(withJSONObject:reply)
            if data.count > 256 * 1024 {
                let fallback = error(reply["id"] ?? NSNull(), -32603, "Response exceeds 256 KiB. Narrow the product or source filter.")
                data = try JSONSerialization.data(withJSONObject:fallback)
            }
            data.append(10)
            try FileHandle.standardOutput.write(contentsOf:data)
            return true
        } catch { return false }
    }
    static func respond(_ data: Data, initialized: inout Bool) async -> Object? {
        let value: Any
        do { value = try JSONSerialization.jsonObject(with:data,options:.fragmentsAllowed) }
        catch { return Self.error(NSNull(),-32700,"Parse error") }
        guard let request = value as? Object, request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else { return error(NSNull(),-32600,"Invalid Request") }
        guard let id = request["id"] else { return nil }
        let numericID = (id as? NSNumber).map { CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.rounded() == $0.doubleValue } ?? false
        guard id is String || numericID else { return error(NSNull(),-32600,"Invalid request id") }
        let params = request["params"] as? Object ?? [:]
        if request["params"] != nil && !(request["params"] is Object) { return error(id,-32602,"Invalid params") }
        func result(_ body: Object) -> Object { ["jsonrpc":"2.0","id":id,"result":body] }
        if method == "ping" { return result([:]) }
        if method == "initialize" {
            guard let version = params["protocolVersion"] as? String, params["clientInfo"] is Object, params["capabilities"] is Object else { return error(id,-32602,"Invalid initialization parameters") }
            initialized = true
            return result(["protocolVersion":protocols.contains(version) ? version : protocols[0], "serverInfo":["name":"Luma","version":"0.15.0"], "capabilities":["tools":["listChanged":false],"prompts":["listChanged":false]]])
        }
        guard initialized else { return error(id,-32002,"Initialize the server first") }
        switch method {
        case "prompts/list", "prompts/get":
            do {
                return try result(method == "prompts/list" ? AgentMaintenancePrompts.list(params) : AgentMaintenancePrompts.get(params))
            } catch { return Self.error(id,-32602,"Invalid prompt name, project path, or period") }
        case "tools/list":
            return result(["tools": tools.map { name,description,properties -> Object in
                var schema: Object = ["type":"object","properties":properties,"additionalProperties":false]
                if ["luma_project_cost", "luma_worktrees", "luma_project_growth"].contains(name) { schema["required"] = ["project"] }
                if name == "luma_cleanup_result" { schema["required"] = ["revision"] }
                return ["name":name,"description":description,"inputSchema":schema,
                 "annotations":["readOnlyHint":true,"destructiveHint":false,"openWorldHint":false]]
            }])
        case "tools/call":
            guard let name = params["name"] as? String, let definition = tools.first(where:{$0.0 == name}),
                  params["arguments"] == nil || params["arguments"] is Object else { return error(id,-32602,"Invalid tool name or arguments") }
            let args = params["arguments"] as? Object ?? [:]
            guard args.keys.allSatisfy({ definition.2[$0] != nil }) else { return error(id,-32602,"Unknown argument") }
            do {
                let payload: Data
                switch name {
                case "luma_activity_calendar":
                    guard args["period"] == nil || args["period"] is String else { return error(id, -32602, "Expected 26w, YYYY-MM or YYYY-MM-DD") }
                    do { payload = try await AgentActivityQuery.calendarPayload(period: args["period"] as? String) }
                    catch AgentActivityQuery.InvalidDate.invalid { return error(id, -32602, "Expected a past or current local date or month") }
                case "luma_client_status":
                    payload = try AgentActivityQuery.connections()
                case "luma_cleanup_result":
                    guard let revision = args["revision"] as? String, MaintenanceReviewLink.validRevision(revision) else {
                        return error(id,-32602,"Expected the candidateRevision from a maintenance review")
                    }
                    payload = try AgentMaintenanceQuery.cleanupResult(revision: revision)
                case "luma_maintenance_review":
                    if let filter = args["product"], !(filter is String && AgentProductRule.all.contains(where: { $0.id == filter as? String })) {
                        return error(id,-32602,"Unknown product ID")
                    }
                    payload = try MaintenanceReview.encode(MaintenanceReview.scan(product: args["product"] as? String).report)
                case "luma_runtime": payload = try MaintenanceReview.encode(AgentRuntime.snapshot())
                case "luma_account_advice": payload = try AccountAdviceReport.read()
                case "luma_worktrees":
                    guard let path = args["project"] as? String, path.hasPrefix("/"), !path.contains("\0") else {
                        return error(id,-32602,"Expected an absolute local Git checkout path")
                    }
                    payload = try AgentMaintenanceQuery.worktrees(path)
                case "luma_quota": payload = try AgentQuotaReport.read()
                case "luma_inventory": payload = try AgentArtifactsAPI.inventoryJSON()
                case "luma_artifacts":
                    guard args["product"] == nil || args["product"] is String else { return error(id,-32602,"Invalid product") }
                    payload = try AgentArtifactsAPI.artifactsJSON(product:args["product"] as? String)
                case "luma_project_growth":
                    guard let path = args["project"] as? String, path.hasPrefix("/"), !path.contains("\0") else {
                        return error(id,-32602,"Expected an absolute local project path")
                    }
                    let days = args["days"] as? Int ?? 7
                    if let raw = args["days"] {
                        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                              number.doubleValue == Double(days), [1,7,30].contains(days) else {
                            return error(id,-32602,"Expected 1, 7 or 30 days")
                        }
                    }
                    payload = try MaintenanceReview.encode(ProjectGrowthReport.read(project: path, days: days))
                case "luma_project_cost":
                    guard let path = usageDirectory(args["project"] as? String),
                          let period = ProjectCostPeriod(argument: args["period"] == nil ? "month" : args["period"] as? String)
                    else { return error(id,-32602,"Expected an absolute project path and week, 30d or month") }
                    payload = try await ProjectCostQuery.json(path: path, period: period)
                case "luma_calls":
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    payload = try encoder.encode(CallActivity.report(detailLimit:100))
                case "luma_usage":
                    let days = args["days"] as? Int ?? 7
                    let basis = args["basis"] as? String ?? "sessions"
                    let source = (args["source"] as? String).flatMap(AgentActivityQuery.source)
                    if let raw = args["days"] {
                        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                              n.doubleValue == Double(days), [7, 30].contains(days) else { return error(id, -32602, "Expected 7 or 30 days") }
                    }
                    guard args["basis"] == nil || (args["basis"] is String && ["sessions", "gateway"].contains(basis)),
                          args["source"] == nil || (source != nil && basis == "sessions")
                    else { return error(id, -32602, "Expected session source or gateway ledger") }
                    payload = try await AgentActivityQuery.usage(days: days, source: source, basis: basis)
                default:
                    let disk = try FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys:[.volumeAvailableCapacityKey,.volumeTotalCapacityKey])
                    var info: Object = [:]
                    if let free = disk.volumeAvailableCapacity { info["availableBytes"] = free }
                    if let total = disk.volumeTotalCapacity { info["totalBytes"] = total }
                    payload = try JSONSerialization.data(withJSONObject:info)
                }
                guard payload.count <= 96 * 1024 else {
                    return result(["isError":true,"content":[["type":"text","text":"Tool data exceeds 96 KiB. Narrow the product or source filter."]]])
                }
                return result(["content":[["type":"text","text":String(decoding:payload,as:UTF8.self)]]])
            } catch {
                return result(["isError":true,"content":[["type":"text","text":"The requested local data could not be read. Check the product name or local permissions."]]])
            }
        default: return error(id,-32601,"Method not found")
        }
    }
    private static func error(_ id: Any,_ code:Int,_ message:String) -> Object { ["jsonrpc":"2.0","id":id,"error":["code":code,"message":message] as Object] }
}
