# 全历史会话搜索

打开「会话库 → 全历史搜索」，首次切换「启用本机索引」。建立索引期间可以先搜索已经处理的会话。输入原话、命令参数、路径或报错，选择来源、字段或项目路径来缩小范围。结果可以逐页翻阅；点击一条会从原文件的字节位置或 OpenCode 的原记录 ID 重新读取，并定位、突出显示匹配文字。文件已经替换或正文已经改动时，刷新后可以打开新记录。

| 来源 | 本机记录 |
| --- | --- |
| Codex | 默认目录和已配置的 CODEX_HOME 中的 sessions、archived_sessions，含嵌套日期目录。 |
| Claude Code | 默认目录和已配置的 CLAUDE_CONFIG_DIR 中的 projects，包括子代理的 JSONL。 |
| OpenCode | 默认数据目录和 XDG_DATA_HOME 中的 opencode/opencode.db。读取实际会话、消息、正文、工具输入、错误与归档状态。 |
| 栖光独立登录档案 | 已登记的 Codex、Claude Code 和 OpenCode 档案按各自目录或数据库独立读取。同一会话 ID 在不同档案中可分别打开。 |

索引覆盖仍保存在本机的历史。会话份数、会话年龄与搜索结果总数均无固定截止值。支持连续中文及单字查询。索引按记录建立，跨消息的短语需分别查询。已删除的原始记录无法重建。只剩压缩包、没有可读 JSONL 或 SQLite 原文的记录不在索引中。索引会列出不可读来源，以及无效或超过 16 MiB 的单条记录。

全文和搜索位置保存在当前用户的 `~/Library/Caches/org.lumaworkbench.DailyMac/SessionHistory-v1`。目录权限为 0700，数据库为 0600。索引仅在开启后建立，搜索页打开时通过文件变动通知刷新，并定期复核。增量读取从 JSONL 上次完整记录结束的位置开始，OpenCode 根据数据库变化及会话、消息、分段的更新时间刷新。关闭开关会删除索引和 SQLite 辅助文件。原始会话由相应客户端保管。

## 从终端恢复

在会话预览或全历史搜索的「命中原文」底部选择已安装的终端，点击「在终端恢复」。支持 Terminal、iTerm2、Ghostty、Warp、WezTerm、Kaku、kitty、Alacritty。栖光会再次读取会话的运行状态，并把经过核对的会话 ID 和原项目路径交给终端。终端可能要求确认打开脚本。脚本执行时会自行移除，取消后留下的脚本会在下一次恢复时清理满一天的副本。

从历史命中恢复时，栖光会复查原文与已登记档案，使用保存该记录的系统、自定义或独立登录档案。普通终端的默认账号选择会继续对之后的新会话生效。[Warp 的脚本打开方式](https://docs.warp.dev/terminal/more-features/files-and-links/) · [WezTerm 的启动参数](https://wezterm.org/config/launch.html) · [AIUsage 对照版本](https://github.com/sylearn/AIUsage/blob/v0.17.0/README.md)
