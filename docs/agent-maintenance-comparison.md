# 栖光与三款 Agent 管理工具的功能对照

2026 年 12 月 8 日核对。栖光以本仓桌面版源码为准。上游分别使用 AIUsage 0.17.0、Gargantua 0.5.2 和 CleanMyAgent 0.3.0 预发布版。下表的「已覆盖」对应左栏写明的具体操作。「部分覆盖」同时列出可用入口和差距。「待做」表示栖光尚无该操作入口。此前的系统清理、卸载、云端回收和系统防护对照仍见[桌面功能表](../FEATURES.md)。[AIUsage 发行版](https://github.com/sylearn/AIUsage/releases/tag/v0.17.0) · [Gargantua 发行版](https://github.com/inceptyon-labs/gargantua/releases/tag/v0.5.2) · [CleanMyAgent 预发布版](https://github.com/romainsimon/CleanMyAgent/releases/tag/v0.3.0)

## AIUsage

| 操作 | 栖光覆盖 | 能做什么，以及边界在哪里 |
| --- | --- | --- |
| 查看多账号额度，切换编码客户端 | 部分覆盖 | 「账户与配额」支持独立数据源、按账号刷新、阈值提醒及菜单栏显示。Codex 和 Claude Code 的启动器可以切换独立登录档案。至少两份观测处于最近 15 分钟、窗口仍有效且覆盖一致时，栖光可比较各档案最低的剩余比例。OpenCode 按版本选择独立档案或原生账号，Go 订阅配额与 CLI 登录分别核对。提供商未给出的额度、重置时间或计费字段会影响可比较范围。[账号与真实来源](accounts.md) |
| 会话搜索、恢复、工具目录、用量分析 | 已覆盖 | 在三客户端的本地历史中检索正文、工具参数和错误，可恢复会话；项目 MCP 与 Skill 支持来源审阅、登记、撤销及调用覆盖分析；按项目、模型查看用量和有价格依据的费用。三者的账单与日志格式决定可读字段。[会话](session-history.md) · [工具目录和调用覆盖](agent-artifacts.md) |
| 三客户端共用上游、请求间热切换 | 已覆盖 | 本机网关按所选方案分发上游，在每次请求开始时锁定节点，支持菜单栏切换、逐请求计量和自定义费率。原生转发按匹配协议运行，额外的协议转换可配置 LiteLLM。客户端直接使用官方登录时，切换档案在下次通过启动器启动时生效。[网关与计量](gateway-pool.md) · [协议转换](litellm-connector.md) |
| 运行 CPA、发现模型和查看账号池归属 | 部分覆盖 | 可连接已有环回实例，或校验、安装、升级、回滚并启动官方 CPA。在托管实例内可以发起 Codex、Claude 授权；管理队列给出账号索引时可显示实际执行节点。AIUsage 另有 CPA 官方提供商插件管理、兼容 API 上游向导，以及按协议展示并分发模型的目录。[栖光托管 CPA](gateway-pool.md) · [上游 CPA 设计](https://github.com/sylearn/AIUsage/blob/v0.17.0/docs/CLIPROXYAPI_INTEGRATION_DESIGN.md) |
| 账号中心向 CPA 同步凭据、批量迁移 | 待做 | AIUsage 支持将已验证类型的 Codex、Antigravity 账号单向复制到 CPA，另提供导入预览、身份冲突检查、内容去重及单项重试。栖光已有的 cc-switch 导入处理静态节点配置；本机 Agent 自动发现登记登录状态。两条路径服务于不同数据。[上游同步和导入语义](https://github.com/sylearn/AIUsage/blob/v0.17.0/docs/CLIPROXYAPI_INTEGRATION_DESIGN.md) · [栖光上游模板](gateway-pool.md) |
| 另一台 Mac 查看主机额度 | 待做 | AIUsage 的远程界面接受主机地址、端口和共享令牌。栖光可以通过 SSH 转发另一台 Mac 的推理端点，也可在显式授权后向本机 Agent 分享额度，但尚无远程额度主机和阅读端配对界面。[AIUsage 远程设置](https://github.com/sylearn/AIUsage/blob/v0.17.0/AIUsage/Views/SettingsView%2BRemote.swift) · [栖光 SSH 转发范围](gateway-pool.md) |
| Claude Desktop 及其他桌面客户端 | 部分覆盖 | 栖光可准备 Claude Desktop 的官方第三方网关配置、模型显示名与 1M 选项，保存恢复点并检查外部编辑。最终导入、退出和重开由用户在官方应用执行。AIUsage 还列有独立的 Claude Science 工作区，栖光没有该运行模式。[栖光 Desktop 配置](claude-desktop-gateway.md) · [上游产品范围](https://github.com/sylearn/AIUsage/blob/v0.17.0/README.md) |

**多后端集群**需要单独核对。AIUsage 该版本明确记录单个 CPA 内的账号池路由、冷却和故障切换，以及连接另一台主机查看额度。所查功能表和 CPA 设计没有给出跨多台主机编排推理后端、维护节点健康并自动接管的交付依据。栖光现有的多上游方案、CPA 账号池和 SSH 转发也没有提供该集群控制面。[AIUsage CPA 架构](https://github.com/sylearn/AIUsage/blob/v0.17.0/docs/CLIPROXYAPI_INTEGRATION_DESIGN.md) · [AIUsage 远程设置](https://github.com/sylearn/AIUsage/blob/v0.17.0/AIUsage/Views/SettingsView%2BRemote.swift)

## Gargantua

| 操作 | 栖光覆盖 | 能做什么，以及边界在哪里 |
| --- | --- | --- |
| 清理系统和开发工具遗留文件，查看磁盘分布 | 已覆盖 | 内置工具箱提供扫描、应用卸载与残留检查、重复文件和相似照片、目录空间查看、开发缓存与软件更新。各工具支持的路径、更新来源和可执行操作见功能明细。[栖光工具箱](../FEATURES.md) · [上游模块](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#features) |
| 解释 Agent 产物并按安全状态清理 | 部分覆盖 | 栖光按产品显示可审阅字节、被保护项与具体原因，允许按产品保留。确认移至废纸篓的支持项目可以按原身份放回。Gargantua 还提供附来源提交的 YAML 规则、按类别组合的清理配置，以及安装和校验用户自定义规则的入口。栖光当前规则随源码维护。[栖光产物与放回](agent-artifacts.md) · [上游用户规则](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#your-own-rules) |
| 用 AI 解读扫描结果 | 部分覆盖 | 栖光维护台默认用规则解释本次汇总，可以指定本机 Ollama 生成文字说明。传入模型的字段限于产品和计数、字节，模型回复不会改变回收资格。Gargantua 还支持内置 MLX 引擎、可选云服务和由外部 Agent 执行维护审阅。[栖光解读实现](../Sources/DailyMac/MaintenanceExplanation.swift) · [上游解释引擎](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#configuration) |
| 从外部 Agent 查询和执行维护 | 部分覆盖 | 栖光 stdio MCP 可查询磁盘、Agent 清单、项目用量、维护建议、工作树及本机运行情况，额度分享单独开启。两个 MCP 提示可以发起项目或 Agent 状态的综合查询。审阅链接回到原生界面，移入废纸篓由用户选择和确认。Gargantua MCP 另有基于先前扫描结果 ID 的受限清理工具、破坏性操作审计及可选的 SSE 通道。[栖光 MCP 工具](../Sources/DailyMac/AgentBridge.swift) · [上游 MCP](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#mcp-server) |
| 定时后台检查 | 部分覆盖 | 菜单栏运行时可按所选时段和产品每日复查一次，候选字节达到用户设置的阈值后提示复核。工具箱另有自己的定期扫描。Gargantua 还支持独立 launchd/cron 计划、自选清理配置、跳过电池供电及定时模型审阅。[栖光每日复查](../Sources/DailyMac/MaintenanceSchedule.swift) · [上游定时功能](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#features) |

## CleanMyAgent

| 操作 | 栖光覆盖 | 能做什么，以及边界在哪里 |
| --- | --- | --- |
| 按 Agent 归属磁盘占用，审阅后回收 | 已覆盖 | 栖光识别常见 Agent 目录并区分缓存、会话、配置、日志和模型，列出占用及可审阅范围，还能查看空间增长排行。最近使用、正在运行或扫描不完整会限制回收。各产品目录与清理资格分别定义。[栖光产物规则](agent-artifacts.md) · [上游分类](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#what-it-does) |
| 核查关联 Git 工作树，回收其中的生成物 | 部分覆盖 | 选择项目后，栖光核对 Git 登记、本机已有的 Git 引用、锁、变更和进程状态，并统计被忽略的依赖目录。可逐项回收有受控源码、身份及未占用证据的 Python 字节码。CleanMyAgent 还会核对推送或 PR 合并证据，可移除符合条件的完整工作树，以及非活动工作树中的已忽略 `node_modules`。栖光的工作树入口只展示依赖目录大小，保留工作树及分支。[栖光工作树核查](../Sources/DailyMac/WorktreeAudit.swift) · [字节码回收条件](../Sources/DailyMac/WorktreeAuditCache.swift) · [上游工作树策略](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#cleanup-safety-model) |
| 回收已归档 Codex 会话 | 已覆盖 | 在专门的归档入口核对受管归档目录、文件名和会话头部的 UUID，按日期和大小逐项勾选。退出 Codex 桌面端和 CLI 后才可移入废纸篓，之后可从清理记录放回。文件正被占用、预览后被替换、保留设置生效或无法核实状态时会保留。常规缓存清理继续保护会话。Codex 自身的归档索引可能仍显示已移动的条目。[栖光归档检查](../Sources/DailyMac/ArchivedSessions.swift) · [上游归档清理](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#cleanup-safety-model) |
| 查看进程、内存、响应时间和速度 | 部分覆盖 | 栖光运行面板统计可归属进程和 RSS，并标出共享或无法归属的进程。过去 24 小时的计时来自本机已记录的事件，Codex、Claude Code、OpenCode 按各自字段提供样本。OpenCode 输出速率含等待时间。上游还列有 Grok Build、Hermes、Ori、Kilo 等产品，各自的支持深度不同；栖光目前没有覆盖它们的同一组运行指标。[栖光计时口径](../Sources/DailyMac/AgentRuntimeTiming.swift) · [上游产品支持表](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#supported-tools) |
| 查看按时间、模型归集的 Token | 已覆盖 | 栖光还可按项目归集，区分有依据的金额、估价和未知费用。计费页、供应商额度与本机推理速度各有独立数据来源。[栖光项目用量](../Sources/DailyMac/ProjectCost.swift) · [上游本机观测范围](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#what-it-does) |
