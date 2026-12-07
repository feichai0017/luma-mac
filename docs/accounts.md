# 多账号配额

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
| Gemini CLI、Antigravity | 项目下各模型已用比例及服务端给出的重置时间 | 可提供 Google OAuth 访问令牌及项目 ID。桌面版也支持自有 OAuth 桌面客户端、浏览器同意、PKCE 及钥匙串内续期。两个产品分别请求配额。 |
| Kiro | 基础 Credits、本期用量和重置时间 | 需要获准调用 GetUsageLimits 的账号访问令牌。个人账号使用美国东部源，可通过 Profile ARN 指定受支持的美国或欧洲区域。赠送 Credits 无法拆分时保留原始计数。 |
| Warp | 本期 Credits、月度上限及重置时间 | 使用 Warp 个人 API Key。此来源为实验性，第三方请求可能被限流，可在栖光直接打开 Warp 的 Billing and usage。无限额度账号只显示有依据的计数。 |
| Factory Droid | Standard / Core 套餐窗口，或 Enterprise 成员本月的个人 FSC | 用个人 Factory API Key 建档，并按实际套餐选择一种来源。FSC 保留为 Credits。 |
| 其他订阅 | 独立的供应商官方网页、手动使用率和重置时间 | 每份档案分配独立的 WebKit 数据存储。界面标注手动数据的观测时间。 |

Codex 和 Claude 的 CLI 登录档案留在本机的栖光应用支持目录。移除账号前可在该 CLI 档案退出登录，并自行决定如何处理其本地历史。商店沙盒版提供 API、网页和手动来源。转发客户端模型请求请在「Agent 接入」配置账号池。

接口依据见 [Codex app-server](https://github.com/openai/codex/tree/main/codex-rs/app-server)、[Claude Code status line](https://code.claude.com/docs/en/statusline)、[Kimi Code](https://github.com/MoonshotAI/kimi-code)、[MiniMax Token Plan](https://www.minimax.io/m-plan) 和 [GitHub 个人计费 API](https://docs.github.com/en/rest/billing/usage)。

本次新增来源的成功、空响应、分区及凭据续期分支可运行 `bash Scripts/test-live-quota.sh` 验证。实际套餐须连接相应账号。参考 [Factory 个人用量](https://docs.factory.com/api-reference/analytics)、[Warp 计量](https://docs.warp.dev/support-and-community/plans-and-billing/credits/)、[Gemini CLI 配额](https://geminicli.com/docs/resources/quota-and-pricing/) 和 [CodexBar 各服务接口说明](https://github.com/steipete/CodexBar/blob/main/docs/providers.md)。
