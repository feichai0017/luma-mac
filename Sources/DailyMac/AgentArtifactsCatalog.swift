import Foundation

enum AgentArtifactRole: String, Codable {
    case cache, logs, sessions, checkpoints, settings, workspace, temporary, projection, rules
    var label: String {
        switch self {
        case .cache: return "可重建缓存"
        case .logs: return "运行日志"
        case .sessions: return "历史会话"
        case .checkpoints: return "还原点"
        case .settings: return "配置"
        case .workspace: return "工作区产物"
        case .temporary: return "执行中间件"
        case .projection: return "用量索引"
        case .rules: return "项目指令"
        }
    }
}

struct AgentArtifactRule {
    let path: String
    let role: AgentArtifactRole
    let recyclable: Bool
    init(_ path: String, _ role: AgentArtifactRole, recyclable: Bool = false) {
        self.path = path
        self.role = role
        self.recyclable = recyclable
    }
}

struct AgentProductRule {
    let id: String
    let name: String
    let app: String?
    let binary: String?
    let home: [AgentArtifactRule]
    let workspace: [AgentArtifactRule]

    init(_ id: String, _ name: String, app: String? = nil, bin: String? = nil,
         renderer: String? = nil, home: [AgentArtifactRule], workspace: [AgentArtifactRule] = []) {
        self.id = id
        self.name = name
        self.app = app
        self.binary = bin
        var rules = home
        if let renderer {
            for folder in ["GPUCache", "Code Cache"] {
                rules.append(.init("Library/Application Support/\(renderer)/\(folder)", .cache, recyclable: true))
            }
        }
        self.home = rules
        self.workspace = workspace
    }

    static let all: [Self] = [
        .init("codex", "Codex", app: "Codex.app", bin: "codex", renderer: "Codex",
              home: [.init(".codex/sessions", .sessions), .init(".codex/archived_sessions", .sessions),
                     .init(".codex/log", .logs), .init(".codex/worktrees", .workspace), .init(".codex/tmp", .temporary),
                     .init(".codex/config.toml", .settings), .init(".codex/skills", .rules)],
              workspace: [.init(".codex", .settings)]),
        .init("claude", "Claude Code / Claude", app: "Claude.app", bin: "claude", renderer: "Claude",
              home: [.init(".claude/projects", .sessions), .init(".claude/debug", .logs),
                     .init(".claude/file-history", .checkpoints), .init(".claude/settings.json", .settings),
                     .init(".claude/cache", .cache), .init(".claude/skills", .rules)],
              workspace: [.init(".claude/worktrees", .workspace), .init(".claude/skills", .rules),
                          .init(".claude/settings.json", .settings), .init("CLAUDE.md", .rules)]),
        .init("harness", "DeepSeek Harness", app: "DeepSeek Harness.app", bin: "dsh", renderer: "@deepseek-ai/dsh-desktop",
              home: [.init(".dsh/storages/session_projcache/sessions", .projection), .init(".dsh/sessions", .sessions),
                     .init(".dsh/cache", .cache), .init(".dsh/logs", .logs), .init(".dsh/profiles", .settings),
                     .init(".dsh/attachments", .workspace)]),
        .init("antigravity", "Antigravity", app: "Antigravity.app", bin: "antigravity", renderer: "Antigravity",
              home: [.init(".gemini/antigravity/brain", .workspace), .init(".gemini/antigravity/conversations", .sessions),
                     .init("Library/Application Support/Antigravity/User", .settings)],
              workspace: [.init(".agent/rules", .rules), .init(".agent/workflows", .rules)]),
        .init("opencode", "OpenCode", app: "OpenCode.app", bin: "opencode",
              home: [.init(".local/share/opencode/log", .logs), .init(".local/share/opencode/opencode.db", .sessions),
                     .init(".local/share/opencode/storage", .sessions), .init(".local/share/opencode/snapshot", .checkpoints),
                     .init(".config/opencode", .settings), .init(".cache/opencode", .cache)],
              workspace: [.init(".opencode", .settings), .init("opencode.json", .settings)]),
        .init("gemini", "Gemini CLI", bin: "gemini",
              home: [.init(".gemini/tmp", .checkpoints), .init(".gemini/settings.json", .settings)],
              workspace: [.init(".gemini/settings.json", .settings), .init("GEMINI.md", .rules)]),
        .init("cursor", "Cursor", app: "Cursor.app", bin: "cursor", renderer: "Cursor",
              home: [.init(".cursor/projects", .workspace), .init("Library/Application Support/Cursor/User", .settings),
                     .init("Library/Application Support/Cursor/logs", .logs)], workspace: [.init(".cursor/rules", .rules)]),
        .init("copilot", "GitHub Copilot CLI", bin: "copilot",
              home: [.init(".copilot/session-state", .sessions), .init(".copilot/logs", .logs), .init(".copilot/config.json", .settings)],
              workspace: [.init(".github/copilot-instructions.md", .rules)]),
        .init("kiro", "Kiro", app: "Kiro.app", bin: "kiro-cli", renderer: "Kiro",
              home: [.init(".kiro/settings", .settings), .init(".kiro/steering", .rules)],
              workspace: [.init(".kiro/specs", .workspace), .init(".kiro/steering", .rules)]),
        .init("windsurf", "Windsurf", app: "Windsurf.app", bin: "windsurf", renderer: "Windsurf",
              home: [.init("Library/Application Support/Windsurf/User", .settings), .init("Library/Application Support/Windsurf/logs", .logs)],
              workspace: [.init(".windsurf/rules", .rules)]),
        .init("kimi", "Kimi Code", bin: "kimi",
              home: [.init(".kimi/config.toml", .settings), .init(".kimi/sessions", .sessions), .init(".kimi/logs", .logs),
                     .init(".kimi-code/config.toml", .settings), .init(".kimi-code/sessions", .sessions)]),
        .init("minimax", "MiniMax Code", bin: "mcode",
              home: [.init(".minimax/config.yaml", .settings), .init(".minimax/sessions", .sessions),
                     .init(".mmx/config.json", .settings)]),
        .init("warp", "Warp", app: "Warp.app", bin: "warp",
              home: [.init(".warp/settings.toml", .settings), .init(".warp/.mcp.json", .settings), .init(".warp/workflows", .rules),
                     .init(".warp/skills", .rules), .init("Library/Logs/warp.log", .logs),
                     .init("Library/Group Containers/2BBY89MBSN.dev.warp/Library/Application Support/dev.warp.Warp-Stable", .workspace)]),
        .init("droid", "Factory Droid", bin: "droid",
              home: [.init(".factory/settings.json", .settings), .init(".factory/droids", .rules)],
              workspace: [.init(".factory/settings.json", .settings), .init(".factory/settings.local.json", .settings),
                          .init(".factory/droids", .rules)]),
        .init("aider", "Aider", bin: "aider", home: [.init(".aider.conf.yml", .settings)],
              workspace: [.init(".aider.chat.history.md", .sessions), .init(".aider.input.history", .sessions),
                          .init(".aider.tags.cache.v4", .cache)])
    ]
}
