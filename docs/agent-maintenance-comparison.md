# 栖光与三款 Agent 管理工具的功能对照

2026 年 12 月 9 日核对。栖光以 0.16.0 桌面版源码为准。上游分别使用 AIUsage 0.17.0、Gargantua 0.5.2 和 CleanMyAgent 0.3.0 预发布版。下表的「已覆盖」对应左栏写明的具体操作。「部分覆盖」同时列出可用入口和差距。「待做」表示栖光尚无该操作入口。此前的系统清理、卸载、云端回收和系统防护对照仍见[桌面功能表](../FEATURES.md)。[AIUsage 发行版](https://github.com/sylearn/AIUsage/releases/tag/v0.17.0) · [Gargantua 发行版](https://github.com/inceptyon-labs/gargantua/releases/tag/v0.5.2) · [CleanMyAgent 预发布版](https://github.com/romainsimon/CleanMyAgent/releases/tag/v0.3.0)

## AIUsage

| 操作 | 栖光覆盖 | 能做什么，以及边界在哪里 |
| --- | --- | --- |
| 查看多账号额度，切换编码客户端 | 部分覆盖 | 「账户与配额」支持独立数据源、按账号刷新、阈值提醒及菜单栏显示。Antigravity 可选择官方 CLI 的当前模型组额度，或使用已授权 Google 来源的五小时与每周额度。Codex 和 Claude Code 的启动器可以切换独立登录档案。至少两份观测处于最近 15 分钟、窗口仍有效且覆盖一致时，栖光可比较各档案最低的剩余比例。OpenCode 按版本选择独立档案或原生账号，Go 订阅配额与 CLI 登录分别核对。Antigravity 状态行和 Harness Web 可分别识别脱敏登录与新增计量。提供商未给出的额度、重置时间或计费字段会影响可比较范围，官方客户端之间的登录互换仍受各自授权流程限制。[账号与真实来源](accounts.md) |
| 会话搜索、恢复、工具目录、用量分析 | 已覆盖 | 在三客户端的本地历史中检索正文、工具参数和错误，可恢复会话；项目 MCP 与 Skill 支持来源审阅、登记、撤销及调用覆盖分析；按项目、模型查看用量和有价格依据的费用。三者的账单与日志格式决定可读字段。[会话](session-history.md) · [工具目录和调用覆盖](agent-artifacts.md) |
| 按日、客户端、模型和计量来源查看用量 | 已覆盖 | 首页、菜单栏和 MCP 共用五款客户端的使用证据。首页可切换月历与 26 周视图，点一天、一个客户端可查看逐模型的四类 Token。「用量分析」可查看最近 7/30 天的模型、提供商和计量覆盖，另列本机代理与托管 CPA 回执。OpenCode 支持早期 JSON 和两代 SQLite 会话格式，迁移的同一条消息只计一次。可按隔离档案、DSH 官方账号事件和 Antigravity CLI 同一身份观测区间统计，历史共享记录可逐项确认与撤销。缺少逐次计量、实际账单和不透明存储时均显示相应限制。[数据来源与口径](agent-usage-calendar.md) · [AIUsage 四客户端热力图](https://github.com/sylearn/AIUsage/blob/v0.17.0/AIUsage/Views/DashboardView.swift#L115-L139) |
| 三客户端共用上游、请求间热切换 | 已覆盖 | 本机网关按所选方案分发上游，在每次请求开始时锁定节点，支持菜单栏切换、逐请求计量和自定义费率。原生转发按匹配协议运行，额外的协议转换可配置 LiteLLM。客户端直接使用官方登录时，切换档案在下次通过启动器启动时生效。[网关与计量](gateway-pool.md) · [协议转换](litellm-connector.md) |
| 运行托管 CPA、查询协议模型、配置上游及管理官方插件 | 已覆盖 | 可连接已有环回实例，或校验、安装、升级、回滚并启动官方 CPA。在托管实例内可以发起 Codex、Claude 授权；管理队列给出账号索引时可显示实际执行节点。可在停机时编辑 OpenAI 兼容上游，保存后下次启动生效。支持插件搜索、安装、停用、重新启用与移除。在官方 CPA v8.1.18 核对 57 个商店条目并在线安装 Gemini CLI。再次下载受到限流后，使用校验过的官方 1.0.0 动态库验证了真实注册、停用、重启保留、重新启用和移除。模型目录分别读取 Codex、Claude、OpenAI 与 Gemini 协议清单，保留实际 ID 和端点。[栖光托管 CPA](gateway-pool.md) · [上游 CPA 设计](https://github.com/sylearn/AIUsage/blob/v0.17.0/docs/CLIPROXYAPI_INTEGRATION_DESIGN.md) |
| 账号中心向 CPA 同步已关联授权、批量迁移 | 已覆盖 | 启动栖光托管 CPA 后，可选取最多 32 个 Codex 或 Antigravity 标准 CPA 账号导出 JSON。逐项预览重复、已存在、身份冲突和格式错误，勾选后只写入所选副本，失败项可以单独重试。还可在账号档案中一次关联标准导出，之后从本机钥匙串直接同步到账号池。首次关联需要本人选择授权，自动检测的原生登录与只读额度权限无法直接用于推理。[导入实现](../Sources/DailyMac/CPAImport.swift) · [上游同步与导入语义](https://github.com/sylearn/AIUsage/blob/v0.17.0/docs/CLIPROXYAPI_INTEGRATION_DESIGN.md) |
| 另一台 Mac 查看主机额度 | 已覆盖 | 在远端「另一台 Mac 的额度」开启共享，再在本机用受信任的 SSH 连接读取匿名快照。包括供应商、观测时间、可用计量、部分窗口及重置时间，最多 40 份档案、每份 8 项计量。主机需启用远程登录并安装 Apple Silicon Cask，连接需能免交互登录。AIUsage 使用地址、端口与共享令牌，栖光使用系统 SSH。[栖光读取器](../Sources/DailyMac/RemoteQuota.swift) · [AIUsage 远程设置](https://github.com/sylearn/AIUsage/blob/v0.17.0/AIUsage/Views/SettingsView%2BRemote.swift) |
| Claude Desktop 及其他桌面客户端 | 部分覆盖 | 栖光可准备 Claude Desktop 的官方第三方网关配置、模型显示名与 1M 选项，保存恢复点并检查外部编辑。最终导入、退出和重开由用户在官方应用执行。栖光的原生 Claude Science 研究工作区可连接授权网关，支持三种协议、模型目录、推理强度、技能文本、会话与副本。已实测两个入口和回环问答。官方独立应用的登录、组织权限和资料迁移仍走 Anthropic 流程，AIUsage 的虚拟登录及接管原厂进程模式未提供。[栖光 Desktop 配置](claude-desktop-gateway.md) · [上游产品范围](https://github.com/sylearn/AIUsage/blob/v0.17.0/README.md) |

**多后端集群**需要单独核对。AIUsage 该版本明确记录单个 CPA 内的账号池路由、冷却和故障切换，以及连接另一台主机查看额度。所查功能表和 CPA 设计没有给出跨多台主机编排推理后端、维护节点健康并自动接管的交付依据。栖光现有的多上游方案、CPA 账号池和 SSH 转发也没有提供该集群控制面。[AIUsage CPA 架构](https://github.com/sylearn/AIUsage/blob/v0.17.0/docs/CLIPROXYAPI_INTEGRATION_DESIGN.md) · [AIUsage 远程设置](https://github.com/sylearn/AIUsage/blob/v0.17.0/AIUsage/Views/SettingsView%2BRemote.swift)

## Gargantua

| 操作 | 栖光覆盖 | 能做什么，以及边界在哪里 |
| --- | --- | --- |
| 清理系统和开发工具遗留文件，查看磁盘分布 | 已覆盖 | 内置工具箱提供扫描、应用卸载与残留检查、重复文件和相似照片、目录空间查看、开发缓存与软件更新。各工具支持的路径、更新来源和可执行操作见功能明细。[栖光工具箱](../FEATURES.md) · [上游模块](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#features) |
| 解释 Agent 产物并按安全状态清理 | 部分覆盖 | 栖光按产品汇总可审阅字节、保留原因及部分统计。可预览、启停、更新、移除自己的 YAML 规则，核对来源声明、版本及文件 SHA-256。规则适用范围为指定的产品缓存目录，支持只统计或人工复核、回收与放回。Gargantua 规则格式及按类别组合清理配置另有约定，两套规则需分别编写。[栖光规则格式](maintenance-rules.md) · [上游用户规则](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#your-own-rules) |
| 用 AI 解读扫描结果 | 部分覆盖 | 打开「解读这次检查」即可读到规则摘要。在系统模型就绪且支持中文的 macOS 26 及以上，可用 Apple Intelligence 一键生成文字，也可选本机 Ollama 模型。解读只接收产品及三项汇总数值。Gargantua 另有 MLX 和可选云端引擎。[栖光解读实现](../Sources/DailyMac/MaintenanceExplanation.swift) · [上游解释引擎](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#configuration) |
| 从外部 Agent 查询和执行维护 | 部分覆盖 | 栖光通过 stdio 提供 15 个只读工具与 4 个提示。可查询各类本机观测、取得本轮维护的版本化链接，让用户在原生窗口确认，再按该轮标识查询回收、放回等收据状态。Gargantua 另有直接接受结果 ID 的清理工具及可选 SSE 通道。[栖光维护流程](agent-artifacts.md#在-mcp-中审阅维护建议) · [上游 MCP](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#mcp-server) |
| 定时后台检查 | 部分覆盖 | 菜单栏运行时可按所选时段和产品每日复查一次，候选字节达到用户设置的阈值后提示复核。工具箱另有自己的定期扫描。Gargantua 还支持独立 launchd/cron 计划、自选清理配置、跳过电池供电及定时模型审阅。[栖光每日复查](../Sources/DailyMac/MaintenanceSchedule.swift) · [上游定时功能](https://github.com/inceptyon-labs/gargantua/blob/v0.5.2/README.md#features) |

## CleanMyAgent

| 操作 | 栖光覆盖 | 能做什么，以及边界在哪里 |
| --- | --- | --- |
| 按 Agent 归属磁盘占用，审阅后回收 | 已覆盖 | 栖光识别常见 Agent 目录并区分缓存、会话、配置、日志和模型，列出占用及可审阅范围，还能查看空间增长排行。最近使用、正在运行或扫描不完整会限制回收。各产品目录与清理资格分别定义。[栖光产物规则](agent-artifacts.md) · [上游分类](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#what-it-does) |
| 核查关联 Git 工作树，回收其中的生成物 | 部分覆盖 | 可逐项复核 Python 字节码、Git 已忽略且未跟踪的 `node_modules`，或干净空闲的关联工作树。整树和私有 Git 登记一起回收、一起放回，本地分支保留。上游和默认分支的提交关系来自此机已有的 Git 引用。线上 PR 与服务端此刻的推送、合并状态仍须在代码托管平台核实。[栖光工作树核查与恢复](agent-artifacts.md#git-工作树和依赖) · [上游策略](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#cleanup-safety-model) |
| 回收已归档 Codex 会话 | 已覆盖 | 在专门的归档入口核对受管归档目录、文件名和会话头部的 UUID，按日期和大小逐项勾选。退出 Codex 桌面端和 CLI 后才可移入废纸篓，之后可从清理记录放回。文件正被占用、预览后被替换、保留设置生效或无法核实状态时会保留。常规缓存清理继续保护会话。Codex 自身的归档索引可能仍显示已移动的条目。[栖光归档检查](../Sources/DailyMac/ArchivedSessions.swift) · [上游归档清理](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#cleanup-safety-model) |
| 查看进程、内存、响应时间和速度 | 部分覆盖 | 栖光运行面板统计可归属进程和 RSS，并标出共享或无法归属的进程。过去 24 小时的计时来自本机已记录的事件，Codex、Claude Code、OpenCode 按各自字段提供样本。OpenCode 输出速率含等待时间。上游还列有 Grok Build、Hermes、Ori、Kilo 等产品，各自的支持深度不同；栖光目前没有覆盖它们的同一组运行指标。[栖光计时口径](../Sources/DailyMac/AgentRuntimeTiming.swift) · [上游产品支持表](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#supported-tools) |
| 查看按时间、模型归集的 Token | 已覆盖 | 栖光还可按项目归集，区分有依据的金额、估价和未知费用。计费页、供应商额度与本机推理速度各有独立数据来源。[栖光项目用量](../Sources/DailyMac/ProjectCost.swift) · [上游本机观测范围](https://github.com/romainsimon/CleanMyAgent/blob/v0.3.0/README.md#what-it-does) |
