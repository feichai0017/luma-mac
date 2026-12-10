# 多账号配额

## 后台跟踪

打开「Agent 接入 → 自动接入 → 后台发现」，勾选客户端后点「开启后台发现」。有登录接口的客户端会在检测到切换后显示新的登录身份，也会把支持登记的账号加入「账户与配额」。Codex、Claude Code 的 API 登录若未返回身份，只显示登录方式。OpenCode 2.x 可按服务商连接显示当前选择。

关闭主窗口后，菜单栏进程继续跟踪。文件变化会触发检查，系统钥匙串或客户端数据库内的变更通过每五分钟一次的复查发现。计算机唤醒或栖光重新启动后会核对当前状态。点菜单栏里的「Agent 后台发现」可以暂停、恢复或修改选择。栖光退出期间需等到下次启动才能发现变化。

移除自动接入的账号后，后台会记得这个决定。需要恢复时，在「账号」点击「检测并接入已登录账号」。后台身份检查和配额刷新是两个独立选项，保留现有提醒、额度快照和手动选择的账号。

### Antigravity 当前客户端额度

选择跟踪 Antigravity 后，可以在「账户与配额 → 后台跟踪」另行开启「允许已登录的 agy 在后台读取模型额度」。栖光通过官方 CLI 的 `agy usage --json` 显示模型组、剩余百分比与重置时间，后台约每五分钟刷新，也可以手动刷新。CLI 需为已支持独立 usage 命令的 1.x（1.5.22 起）。旧版、未登录、Gemini API Key 模式、无法解析的响应会提示不可用。额度属于当前客户端，接口没有提供可用于命名账号的身份。[Google 官方额度命令](https://antigravity.google/docs/cli/commands/usage/) · [原生 JSON 输出记录](https://github.com/google-antigravity/antigravity-cli/issues/1801)

### 在本机识别账号和用量

「账号与额度 → 本机账号与会话归属」显示 Antigravity CLI 和 DeepSeek Harness 的脱敏身份、最近观测时间、近 7 天或 30 天的可核对用量。首次可在对应档案的「本档案用量 → 核对用量归属」关联一个身份。随后同一身份的新增计量自动归入该档案。可随时解除，或逐次核对缺少身份的历史会话。[计量规则](agent-usage-calendar.md)

- **Antigravity CLI**。接入后打开 agy 会话。官方状态行提供邮箱时，栖光在本机保留加盐摘要与遮盖后的账号标签。两个连续观测之间的计量须匹配同一账号、同一会话，间隔最多 120 秒。自定义状态行会阻止接入。「断开状态行」和「清除观测」可分别操作。命令行可用 `luma-mac-cli agent antigravity-status enable|check|disable`。[官方状态行](https://antigravity.google/docs/cli/statusline/)
- **DeepSeek Harness**。在「本机账号与会话归属」打开接入设置，选择「接入桌面版」。通过访达或 Dock 正常打开 DSH，栖光就能识别桌面登录身份，并核对 DeepSeek 账号通道的新增计量。桌面与 Web 的授权、当前账号及撤销操作相互独立，原来的 Web 启动方式仍可使用。命令行可用 `luma-mac-cli agent harness-desktop enable|check|disable`，Web 对应 `agent harness-observer`。账号切换不会把旧的共享会话重新算到新账号。[Harness 账号机制](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/account.md)

### 从账号中心同步到 CPA

Codex、Antigravity 档案的「同步到托管 CPA」可关联你选择的标准 CPA 授权导出。选择时确认服务商和邮箱，有 Codex 登录指纹时还会核对匹配。授权单独存入本机钥匙串，账号档案只保存校验摘要。启动托管实例后点「同步到账号池」，栖光会检查本机监听进程、已有身份和授权摘要，再把私有副本写入该池。可以在原文件移走后重新同步。移除关联或档案会删除栖光的授权，池内已有副本由 CPA 独立管理。客户端原生登录和只读额度授权只用于其原有用途。[批量导入与账号池](gateway-pool.md)

## 自动接入已有登录

在「Agent 接入」的「自动接入」中点「检测并接入已登录账号」。栖光在后台并行询问已安装的 Codex、Claude Code 和 OpenCode，已确认的记录进入「账户与配额」。再次检测会更新同一条记录，保留原有名称、选中账号和提醒设置。尚未登录时点对应的「官方登录」，完成授权后回到栖光会自动复核。

| 客户端 | 自动登记的内容 |
| --- | --- |
| Codex | 使用官方 app-server 读取原有客户端档案的身份。ChatGPT 账号在服务端返回时附上配额窗口。API Key 登录显示客户端确认的登录方式。 |
| Claude Code | 使用原生 `claude auth status` 读取身份，按邮箱和组织区分账号。该接口只报告登录状态。实时配额仍可从独立档案的会话状态栏读取。 |
| OpenCode | 结构化账号列表可用时，按服务商及连接 ID 逐个登记。1.x 的列表仅返回已存服务商登录数，此时登记一条客户端状态。Go 套餐配额需要对应的 Go Key。 |

栖光使用启动它时有效的 CODEX_HOME、CLAUDE_CONFIG_DIR、XDG_DATA_HOME、XDG_CONFIG_HOME 和 OPENCODE_DB；Finder 启动通常使用各客户端默认目录。终端自动切换、模型配置及网关可单独接入。取消连接只需在账号列表移除记录，原客户端登录继续可用。只有可验证的官方 CLI 来源会自动登记。供应商环境变量和浏览器登录凭证不参与扫描。[Codex app-server](https://github.com/openai/codex/tree/main/codex-rs/app-server) · [Claude CLI](https://code.claude.com/docs/en/cli-reference) · [OpenCode 官方命令](https://opencode.ai/docs/cli/commands/)

## 独立账号与其他供应商

在「账户与配额」中添加账号，选择数据源，为同一供应商的个人、工作账号分别命名。「刷新全部账号」同时最多查询三个账号。每张卡片显示最后一次成功观测；请求失败会显示原因并保留上次记录。可以按账号设置后台刷新周期或阈值通知。

| 来源 | 读取内容 | 授权与时效 |
| --- | --- | --- |
| Codex | 官方客户端返回的主、次和模型配额窗口、重置时间 | 添加订阅账号后选择「登录此档案」，以独立 CODEX_HOME 登录。刷新使用本机 codex app-server 的 account/read 和 account/rateLimits/read。 |
| Claude Code | 官方 statusLine 事件中的五小时和七天使用率 | 登录对应的 CLAUDE_CONFIG_DIR，点击「启动并接收配额」。服务端提供窗口时更新；没有会话事件时显示上次记录的时间。 |
| Kimi Code、MiniMax | 服务商返回的订阅窗口 | Kimi 按中国或国际账户选取对应端点；MiniMax 使用国际 Token Plan。Kimi 同时兼容新旧计量格式，矛盾且无法核实时保留上次成功记录。 |
| DeepSeek、OpenRouter、OpenAI API | 余额、累计消费、密钥额度或组织费用 | 选择与密钥权限匹配的数据源。DeepSeek Harness 可使用相关联的 DeepSeek 账单。 |
| GitHub Copilot | UTC 当月个人 AI Credits 消费及净计费 | 需要有权查询个人账单的身份；组织付款账单需在组织账户查看。 |
| OpenCode Go | 滚动五小时、周和月窗口 | 以该订阅 API Key 读取个人或团队成员的用量和重置时间。[OpenCode Go 使用接口](https://opencode.ai/docs/console/go/#usage) |
| Cursor | 套餐、Auto、API 使用率及已报告的按需费用 | 在该档案窗口登录 Cursor。栖光通过同一 WebKit 会话读取固定的用量页面。 |
| Gemini CLI、Antigravity | Antigravity 优先显示模型组五小时和每周的已用比例、重置时间。旧响应按模型显示。Gemini 使用项目下各模型的配额。 | 可提供 Google OAuth 访问令牌及项目 ID。桌面版也支持自有 OAuth 桌面客户端、浏览器同意、PKCE 及钥匙串内续期。两个产品分别请求配额。已跟踪 Antigravity 的用户也可在后台跟踪中单独开启「当前客户端额度」。栖光通过受支持的 agy usage --json 查询，结果按客户端展示。 |
| Kiro | 基础 Credits、本期用量和重置时间 | 需要获准调用 GetUsageLimits 的账号访问令牌。个人账号使用美国东部源，可通过 Profile ARN 指定受支持的美国或欧洲区域。赠送 Credits 无法拆分时保留原始计数。 |
| Warp | 本期 Credits、月度上限及重置时间 | 使用 Warp 个人 API Key。此来源为实验性，第三方请求可能被限流，可在栖光直接打开 Warp 的 Billing and usage。无限额度账号只显示有依据的计数。 |
| Factory Droid | Standard / Core 套餐窗口，或 Enterprise 成员本月的个人 FSC | 用个人 Factory API Key 建档，并按实际套餐选择一种来源。FSC 保留为 Credits。 |
| 其他订阅 | 独立的供应商官方网页、手动使用率和重置时间 | 每份档案分配独立的 WebKit 数据存储。界面标注手动数据的观测时间。 |

Codex 和 Claude 的 CLI 登录档案留在本机的栖光应用支持目录。移除账号前可在该 CLI 档案退出登录，并自行决定如何处理其本地历史。商店沙盒版提供 API、网页和手动来源。转发客户端模型请求请在「Agent 接入」配置账号池。

接口依据见 [Codex app-server](https://github.com/openai/codex/tree/main/codex-rs/app-server)、[Claude Code status line](https://code.claude.com/docs/en/statusline)、[Kimi Code](https://github.com/MoonshotAI/kimi-code)、[MiniMax Token Plan](https://www.minimax.io/m-plan) 和 [GitHub 个人计费 API](https://docs.github.com/en/rest/billing/usage)。

本次新增来源的成功、空响应、分区及凭据续期分支可运行 `bash Scripts/test-live-quota.sh` 验证。实际套餐须连接相应账号。参考 [Factory 个人用量](https://docs.factory.com/api-reference/analytics)、[Warp 计量](https://docs.warp.dev/support-and-community/plans-and-billing/credits/)、[Gemini CLI 配额](https://geminicli.com/docs/resources/quota-and-pricing/) 和 [CodexBar 各服务接口说明](https://github.com/steipete/CodexBar/blob/main/docs/providers.md)。

## 普通终端的默认账号

打开「账户与配额 → 默认客户端账号」。Codex 和 Claude Code 可以使用已在各自官方 CLI 登录的独立档案。先在对应的栖光账号中点「登录此档案」。OpenCode 1.x 在这个面板提供专属登录按钮。

1. 选择客户端和终端启动文件，点「接入终端」。栖光向所选文件添加一个带标记的 PATH 段。macOS 默认 zsh 使用 `.zshrc`。选择 Bash 登录文件时沿用已有的 `.bash_profile`、`.bash_login` 或 `.profile`。Fish 3.2 及以上使用 `~/.config/fish/config.fish`，或应用环境中位于个人目录内的 `XDG_CONFIG_HOME/fish/config.fish`。Fish 仅在交互会话中调整 PATH。自定义 ZDOTDIR、以符号链接管理配置或使用其他 shell 时，可以手动接入。[Fish 启动配置](https://fishshell.com/docs/current/index.html#configuration)
2. 首次接入后打开一个新终端。点工作或个人档案的「设为默认」，首次绑定时核对官方身份。从普通终端直接输入 `codex`、`claude` 或 `opencode` 即使用所选档案。在已接入的终端，之后每次启动都会读取新的选择。正在生成回复的进程继续使用它启动时的环境。
3. 「恢复原客户端默认」恢复此前的命令和环境。「切回」可重新选择上一个档案。「移除接入」删除对应的 shell 配置段，重新打开终端后仅使用原有 PATH。移除正在使用的栖光账号也会解除其默认选择。

IDE 或定时任务如支持自定义 CLI 可执行文件，可点「复制供 IDE 或自动化使用的启动路径」。将绝对路径填入工具后，即使没有加载交互 shell 配置，每次启动也会读取所选档案。

### 选回已有登录，核对额度归属

如果原先已在 Codex 或 Claude Code 登录并通过栖光登记，展开「默认客户端账号与配额建议」，在「原客户端登记的登录」中点「核对并切回」。栖光会询问它能看到的原客户端目录，核实登录后切回。账号已登出或已更换时，界面会让你重新核对。长期交替使用多个登录，可以给每个账号建立独立档案。设为默认后栖光会再次读取官方身份，遇到身份变化就恢复此前的选择。[Codex 认证](https://developers.openai.com/codex/auth/) · [Claude Code 多账号配置](https://code.claude.com/docs/en/authentication#log-in-with-multiple-accounts)

- **Codex** 在读取用量前后核对订阅登录与工作区。若服务端同时提供计费账号 ID，栖光只保存它的摘要。同一邮箱切到另一计费账号后，原档案会保留上次读数并提示身份不符。服务端明确报告套餐或消费控制已触限时，该档案暂停参与推荐。缺少恢复确认的后续读数继续保留限制。有可用的重置次数时，账号详情会单独列出。[Codex 0.166 官方配额响应](https://github.com/openai/codex/blob/rust-v0.166.0/codex-rs/app-server-protocol/schema/json/v2/GetAccountRateLimitsResponse.json)
- **Claude Code** 从独立档案点「启动并接收配额」。栖光用官方登录状态核对启动时与采集窗口时的邮箱和组织，并为这次读数保存摘要。一个窗口完全相同的重复回调在一分钟内复用原读数和原时间。旧会话仍可显示窗口，重新从档案启动并收到已核对的新读数后才参与账号推荐。[Claude Code 官方状态行](https://code.claude.com/docs/en/statusline)
- **OpenCode** 支持原生多账号的版本可以在同一面板列出已有连接，选择账号后重新核对该服务商的活动连接。1.x 只报告已存服务商数量，适合通过独立档案登录和启动。[OpenCode 官方账号命令](https://opencode.ai/docs/cli/providers/)

| 客户端 | 栖光核对的身份 | 配置、历史与适用范围 |
| --- | --- | --- |
| Codex | 官方 app-server 的 `account/read`，ChatGPT 登录核对邮箱，API 登录显示凭证类型。 | 普通命令通过官方 `CODEX_HOME` 和文件凭证后端启动。各个档案的配置、MCP 与会话分开存放，恢复原默认可继续使用原有资料。 |
| Claude Code | 复读官方 `claude auth status --json`。订阅核对邮箱和组织，档案内 API Key 按官方类型显示。身份改变时提示核对。 | 使用官方 `CLAUDE_CONFIG_DIR`。Claude 自行管理钥匙串与续期；单独配置目录不适用于共享的无 API Key Console 登录。 |
| OpenCode 1.x | `opencode auth list` 核对独立档案中是否有已登录服务商，1.x 未报告账户名称。 | 普通命令从档案的 `XDG_DATA_HOME` 读取登录和 SQLite 会话库。服务商环境变量与项目模型仍可能影响实际推理账户。 |
| 具有原生多账号的 OpenCode | 点「读取已登录账号」后，按原生 credential ID 调用 `opencode auth switch` 并复读活动账号。 | 此入口使用 OpenCode 自身的数据与会话。可从同一面板切回旧账号。正使用 1.x 隔离档案时，先点「恢复原客户端默认」。 |

栖光只在选择记录中保存档案 ID 与客户端路径。首次确认的官方身份保存在本机账号偏好中。原有 shell alias、显式指定的 CLI 可执行文件和从 Finder 打开的桌面客户端遵循各自的配置。使用 `command -v codex`、`command -v claude` 或 `command -v opencode` 可检查当前 shell 的命令解析结果。

常规回归运行 `bash Scripts/test-default-clients.sh`。已安装三款 CLI 时可增加 `--native`，并通过 `OPENCODE_BIN`、`CODEX_BIN`、`CLAUDE_BIN` 指定可执行文件。此测试在独立 HOME 中使用合成 API Key，并禁用网络和钥匙串服务。真实订阅的登录与账单需在官方客户端授权。[Codex 登录与凭证存储](https://developers.openai.com/codex/auth/) · [Claude Code 多账户](https://code.claude.com/docs/en/authentication#log-in-with-multiple-accounts) · [OpenCode 账号命令](https://opencode.ai/docs/cli/providers/)


## 查看另一台 Mac 的额度

在提供额度的 Mac 上安装当前栖光 Cask，打开账户页的「另一台 Mac 的额度」，启用 SSH 匿名额度共享。在读取额度的 Mac 上展开同一面板，输入已经配置好主机信任和免交互登录的 SSH 主机别名或 `user@host`，点「读取远端额度」。远端 SSH 用户应为开启共享的 macOS 用户。

共享内容包括提供商、额度数值、单位、窗口和更新时间。每次读取使用 SSH 执行 `/opt/homebrew/bin/luma-mac-cli agent shared-quota --json`，显示远端已记录的快照。远端关闭开关后，下次读取会显示共享已关闭。此开关与本机 Agent 的 MCP 共享独立。
