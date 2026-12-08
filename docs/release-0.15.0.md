# 栖光 Luma 0.15.0

打开首页，选一天，就能看到当天用了哪些 Agent，以及哪些活动有 Token 记录。日历使用这台 Mac 的本地日期，可翻阅历史月份或切换 26 周视图。点当天某个 Agent 可以查看逐模型的输入、缓存读写和输出。菜单栏展示相同的当日统计。Codex、Claude Code、OpenCode、Antigravity 和 DeepSeek Harness 共用一套统计。

- **用量识别**。支持 OpenCode 早期 JSON 及两代 SQLite 账本、DSH 的带时间戳会话，以及 Antigravity 的本地会话证据。兼容已被 Finder 标为隐藏的会话文件与目录。缺少计量、扫描不完整和不可读来源会在界面标明。
- **多账号**。本机默认日志与已登记的隔离档案一起检查。账号页显示后台跟踪和可归属的近 7 天或 30 天的档案用量。Antigravity 的已授权数据源优先显示供应商返回的五小时和每周分组额度，也可单独开启官方 CLI 当前额度跟踪。共用日志中的活动保留为未归属。OpenCode 的记录费用可能来自客户端价目表，实际收费以供应商账单为准。
- **代理账本**。在用量页展开网关统计，可查本机代理和托管 CPA 各自的请求、计量和金额。CPA 模型目录使用各协议返回的具体模型名，Claude、Codex、OpenCode 启动时接收对应 ID。托管 CPA 新增官方提供商插件管理与 OpenAI 兼容上游配置，保存的上游可在重启后继续使用。
- **在对话中查询**。新增 `luma_activity_calendar` 和 `luma_client_status`。后者需在账户页开启匿名状态共享。支持 MCP 提示的客户端可使用 `luma_usage_review` 查日期、Token 和覆盖范围。

适用于 Apple Silicon、macOS 14 及以上。构建 17 采用本地签名，尚未经 Apple 公证。[下载 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.15.0/Luma-0.15.0-macOS-arm64.dmg) · [SHA-256](https://github.com/feichai0017/luma-mac/releases/download/v0.15.0/SHA256SUMS) · [数据来源](https://github.com/feichai0017/luma-mac/blob/v0.15.0/docs/agent-usage-calendar.md)

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```
