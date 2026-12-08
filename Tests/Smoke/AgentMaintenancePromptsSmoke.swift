import Foundation

@main struct AgentMaintenancePromptsSmoke {
    typealias Object = AgentMaintenancePrompts.Object
    static func main() throws {
        let list = try AgentMaintenancePrompts.list(["_meta": [:] as Object])
        let items = list["prompts"] as! [Object]
        precondition(items.compactMap { $0["name"] as? String } == ["luma_project_review", "luma_agent_health", "luma_cleanup_review", "luma_usage_review"])
        let arguments = items[0]["arguments"] as! [Object]
        precondition(arguments.count == 2 && arguments[0]["required"] as? Bool == true && arguments[1]["required"] as? Bool == false)
        do {
            _ = try AgentMaintenancePrompts.list(["cursor": "not-issued"])
            fatalError("unknown cursor was accepted")
        } catch is AgentMaintenancePrompts.InvalidParameters {}

        let path = #"/tmp/项目 with spaces/"example" $(touch ignored)"#
        let response = try AgentMaintenancePrompts.get(["name": "luma_project_review", "arguments": ["project": path]])
        let messages = response["messages"] as! [Object]
        let command = (messages[0]["content"] as! Object)["text"] as! String
        precondition(!command.contains(path) && !command.contains("touch ignored"))
        precondition(["luma_storage", "luma_project_growth", "luma_worktrees", "luma_project_cost", "luma-workbench-tool://git-worktrees"].allSatisfy(command.contains))
        let block = messages[1]["content"] as! Object
        let resource = block["resource"] as! Object
        let values = try JSONSerialization.jsonObject(with: Data((resource["text"] as! String).utf8)) as! [String: String]
        precondition(block["type"] as? String == "resource" && resource["mimeType"] as? String == "application/json")
        precondition(values == ["project": path, "period": "month"])
        precondition(JSONSerialization.isValidJSONObject(response))
        let health = try AgentMaintenancePrompts.get(["name": "luma_agent_health"])
        let healthMessage = (health["messages"] as! [Object])[0]["content"] as! Object
        let prompt = healthMessage["text"] as! String
        precondition(["luma_quota", "luma_account_advice", "luma_runtime", "luma-workbench-tool://agent-runtime"].allSatisfy(prompt.contains))
        let cleanup = try AgentMaintenancePrompts.get(["name": "luma_cleanup_review","arguments":["product":"codex"]])
        precondition((cleanup["messages"] as? [Object])?.count == 2)
        var invalid: [Object] = [
            ["name": "luma_cleanup_review","arguments":["product":"foreign"]], [:], ["name": "unknown"], ["name": "luma_project_review"], ["name": "luma_agent_health", "arguments": ["project": "/tmp"]],
            ["name": "luma_agent_health", "arguments": false], ["name": "luma_agent_health", "_meta": "wrong"],
            ["name": "luma_agent_health", "other": 1]
        ]
        for args: Object in [
            ["project": "relative"], ["project": "/tmp/../etc"], ["project": "//server"],
            ["project": "/x\ny"], ["project": "/x\0y"], ["project": "/" + String(repeating: "x", count: 4095)],
            ["project": "/tmp", "period": false], ["project": "/tmp", "period": "year"], ["project": "/tmp", "other": true]
        ] { invalid.append(["name": "luma_project_review", "arguments": args]) }
        for request in invalid {
            do {
                _ = try AgentMaintenancePrompts.get(request)
                fatalError("invalid prompt accepted")
            } catch is AgentMaintenancePrompts.InvalidParameters {}
        }
        print("MCP maintenance prompt fixtures passed")
    }
}
