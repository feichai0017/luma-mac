# Agent 使用日历

在「总览」点一天，右侧列出五款 Agent 当天的读数。点一个 Agent 可看当天各模型的未缓存输入、缓存读、缓存写和输出，最多展开八项并注明省略数量。默认显示月历，选择「26 周」可以浏览过去 182 个本地日期。菜单栏的「今日 Agent 用量」读取同一份日历。点「近期用量」可看近 7 天和近 30 天的模型、提供商、输入/缓存/输出及日志记录的费用。日期按这台 Mac 的时区切分。

| 日历读数 | 含义 |
| --- | --- |
| Token 数 | 找到了能归到当天的模型计量。若来源有扫描上限，数字只涵盖核实的部分。 |
| 仅活动 | 有带时间的交互或模型事件，但缺少可用的逐日 Token。 |
| 未见记录 | 可读范围内没有找到这一天的活动。 |
| 数据未知 | 来源不可用、有不透明文件或检查不完整，无法判断当天是否使用。 |

## 五款客户端的来源

| 客户端 | 用来确定日期的证据 |
| --- | --- |
| Codex | 会话与归档 JSONL 的带时间事件。用轮次和累计计数核对 Token 增量，跳过重复快照。可确认结束的轮次也可提供使用日期。 |
| Claude Code | 项目 JSONL 的助手消息，按消息身份核对流式或复制记录。排除合成提示和 API 错误。 |
| OpenCode | 本地 SQLite 新旧两代会话表，以及早期版本的助手消息 JSON。迁移时按会话和消息身份去重。使用助手消息、计量字段和记录时间；日志声明的成本单独计入 USD。 |
| Antigravity | CLI 或桌面客户端在本机留下的带时间会话步骤和可识别的提示记录。斜杠命令、应用启动与文件修改时间不会产生模型用量。只有不透明的会话数据库时，显示覆盖有限。 |
| DeepSeek Harness（DSH） | v4 原始会话的带时间消息与请求计量，包括可解压的 zstd JSONL。支持有日粒度的本地投影。无法从只有生命周期合计的会话推断每一天的用量。 |

指定日志目录中，Finder 的隐藏标记不影响已知格式的会话识别。客户端格式、读取权限、保留时长和扫描预算会影响能核对的范围。日期色点表示找到证据；协议端点、订阅余额和应用是否正在运行均不能确定某天用了哪个 Agent。

OpenCode 从早期 JSON 迁移到 SQLite 后，同一条消息按会话和消息身份去重，采用数据库内的修订值。[OpenCode 官方历史消息格式](https://github.com/anomalyco/opencode/blob/v1.1.25/packages/opencode/src/session/message-v2.ts#L349)

### Harness 和 Antigravity 的计量依据

**Harness** 的 `session.v4.jsonl` 或 `session.v4.jsonl.zstd` 记录每次模型调用。栖光读取助手消息的已提交计量，缺少该字段时取同次尝试中最后一份流式计量。同一步重复写入的记录更新原读数，真实重试分别累计。跨午夜请求按已知的步骤开始时间归日，缺少开始记录时使用结算时间。原始记录不可读时，可以使用有日期的 `contextActivity` v7 投影；同一会话只采用一份来源。[Harness 官方会话格式](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/session.md) · [栖光读取实现](../Sources/DailyMac/UsageHarnessEvents.swift)

**Antigravity** 的 CLI、桌面应用和 IDE 分别使用 `~/.gemini/` 下的 `antigravity-cli`、`antigravity` 和 `antigravity-ide`。栖光从会话的 `brain/<会话>/.system_generated/logs/transcript.jsonl` 读取步骤创建时间及已完成模型回复的 Token，紧凑轨迹缺失时尝试 `transcript_full.jsonl`。本机核实的 `agy 1.5.26` 只读命令 `conversations list` 提供会话大小、修改时间和状态，未提供带日期的步骤导出。对于本机确认的 v1 SQLite 格式，若 `steps` 与 `gen_metadata` 两张表都为空，并确认没有待提交的日志，日历可显示「未见记录」。有行但读不出日期、文件损坏或只有旧二进制历史时，会标明覆盖不足。[Google 会话管理说明](https://antigravity.google/docs/cli/conversations/) · [栖光读取实现](../Sources/DailyMac/UsageAntigravityEvents.swift)

发布前用本机 Harness 的独立会话做了匿名对账。逐事件汇总的未缓存输入、缓存读、缓存写和输出四项分别与客户端自己的累计投影一致。本机 Antigravity 的历史只有斜杠命令，已核实的会话数据库两表均空，日历呈现「未见记录」。合成会话另外验证了跨午夜请求、重复轨迹和重试，非空、损坏或仍有待处理日志的库会标明覆盖不足。[回归用例](../Tests/Smoke/DatedAgentUsageSmoke.swift)

## 账号与代理

「账户与配额」展示后台跟踪的客户端及最近核对时间。「正在查看」指当前展示的栖光档案。「本档案用量」可选择近 7 天或 30 天。Codex、Claude Code 和 OpenCode 优先使用已登记的独立档案目录。多处副本的归属冲突时，计量只保留一份，列为未归属。

### Antigravity 和 Harness 如何识别账号

- **Antigravity CLI** 在「接入状态行」后，从下一次官方状态行事件开始显示脱敏账号、最近观测时间和客户端报告的套餐。已有自定义状态行时，栖光会提示冲突。两次连续观测必须属于同一账号和同一会话，间隔最长 120 秒。栖光只把这段时间内有计量的模型步骤归给该账号。首次观测前、长时间空档和切换账号期间的步骤保留为未归属。状态行显示的上下文占用与会话 Token 分开统计。[Google 状态行字段](https://antigravity.google/docs/cli/statusline/) · [本机证据处理](../Sources/DailyMac/AntigravityStatusEvidence.swift)
- **DeepSeek Harness** 在「账号与额度 → 本机账号与会话归属」接入桌面版后，DSH 的日常桌面配置会加载扩展。通过栖光启动的 Harness Web 仍有独立的授权开关。桌面与 Web 各自保存心跳；两个宿主的同一条计量只计一次，身份冲突时保留为未归属。客户端暂未报告用户 ID 时，身份保持未知。扩展在本机生成账号摘要，约每 30 秒更新一次。超过 90 秒没有更新，或你撤销了授权，栖光就停止显示当前身份。重新开启后需等待新观测，之前已核实的历史归属仍会保留。历史用量只匹配 `deepseek-account` 通道，核对会话摘要、助手事件序号和结算毫秒。任一项不符、身份冲突或只有按日汇总的投影时，这条记录保留为未归属。设备 ID、运行配置名称和第三方模型的请求都不能证明 DeepSeek 账号归属。[Harness 账号服务](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/account.md) · [会话事件](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/session.md) · [本机匹配逻辑](../Sources/DailyMac/HarnessStatusEvidence.swift)

在「本档案用量 → 核对用量归属」中，选择已观测的登录账号并点「关联此档案」，已有及后续符合证据的计量会归入该档案。一个登录账号只能关联一个同产品档案。改绑前先解除原有关联。缺少登录证据的历史可在「按会话确认」中按供应商逐项核对。每次确认只覆盖列表中的那一批计量，续聊产生的新事件单独列出。点「撤销归属」可撤回手工确认。无论是否关联，客户端合计都只计一次。[归属规则](../Sources/DailyMac/UsageSessionAttribution.swift)

单独开启 Antigravity CLI 配额查询后，栖光每五分钟通过官方 `agy usage --json` 读取模型组窗口和重置时间。该命令的返回值缺少账号身份，读数标明来自当前客户端。通过 Google 授权接入的档案优先展示五小时和每周分组配额，服务端未提供分组窗口时回退到逐模型读数。

用量页的网关账本可以按 7/30 天查看本机转发和托管 CPA 分别记录的请求、Token、实录金额及估算金额。本机最多保留近期 2,000 条回执。同一模型请求可能同时出现在客户端会话、本机代理及 CPA，因此逐项展示各自的读数。OpenCode 记录的成本可能来自客户端价目表。实际收费以供应商账单为准。

## CLI 和 MCP

```sh
luma-mac-cli agent calendar --json
luma-mac-cli agent calendar --json --weeks 26
luma-mac-cli agent calendar --json --month 2026-12
luma-mac-cli agent calendar --json --date 2026-12-08
luma-mac-cli agent connections --json
luma-mac-cli agent usage --json --days 7 --source dsh
luma-mac-cli agent usage --json --days 30 --basis gateway
```

在支持 MCP 的客户端，`luma_activity_calendar` 返回日历、来源覆盖和打开本机日历的 `nextAction`。按天传 `period: "YYYY-MM-DD"`，按月传 `"YYYY-MM"`，传 `"26w"` 可查询过去 182 天。按天查询时，`modelDetails` 列出各客户端的模型及四种 Token。26 周响应以同一组日期对齐五款客户端的状态与 Token。`luma_usage` 支持五个客户端来源，`dsh` 与 `harness` 对应同一来源。选择 `basis: "gateway"` 可单独读取代理账本。

`luma_client_status` 只读取后台保存的匿名观测。先在「账户与配额」开启「允许本机 Agent 查询后台检测状态」。安装和登录各有观测时间；打开此查询不会发起新的登录检查。订阅额度沿用原有的独立共享开关。通过 MCP 提供的用量与发现状态不包含账号名、账号档案 ID、会话正文或登录凭证。
