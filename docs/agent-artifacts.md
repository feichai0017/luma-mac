# Agent 本地数据

「AI 工作区」的产物页会查找产品的应用、命令行入口和已知数据目录。在 Finder 选择一个项目后，还可查看 Claude 工作树、Kiro 规格、Aider 历史、Factory Droid 定义等项目数据。项目扫描从所选根目录的已知路径开始，可在工作树、规格等工具目录下定位占用至少 16 MiB 的 8 个最大文件。通用构建产物（如 ISO、归档和模型文件）没有单凭文件扩展名即可归属某个 Agent 的依据。

## 项目构建产物

选择项目后，可单独审阅 `build`、`dist`、`out`、`artifacts`、`target`、`output` 及常见多包布局下至少 64 MiB 的 ISO、tar 或压缩归档。列表显示项目内相对路径、格式、逻辑大小、磁盘占用与修改日期。文件头用于核对格式，生成工具、归档内容与可复现性由用户核对。文件正在使用、近期写入、具有多个硬链接、位于同步目录或身份无法核实时，都跳过移动。每次最多检查 20,000 个条目、显示 180 个候选并设有 5 秒遍历预算。

## 只读命令

```sh
Luma agent inventory --json
Luma agent artifacts --json
Luma agent artifacts --json --product harness
```

命令输出使用 UTF-8 JSON，带有 `schemaVersion: 1`。清单含产品 ID、名称、程序和数据目录证据。产物含产品、来源、相对路径、类别、可操作状态、已统计的磁盘分配字节和文件数。每次根据本机文件元数据读取，不联网、不执行被检测工具、也不读取会话正文或配置值。用量和账户另有数据源。

产品 ID 包括 `codex`、`claude`、`harness`、`antigravity`、`opencode`、`gemini`、`cursor`、`copilot`、`kiro`、`windsurf`、`aider`、`kimi`、`minimax`、`warp` 和 `droid`。位置取自默认布局；自定义数据目录可能需要从产品设置中另行核对。

## 在 MCP 中审阅维护建议

`luma_maintenance_review` 按产品给出实际测得的字节、可复核数量及保留或部分统计的原因。相同候选和文件身份对应相同的 `candidateRevision`，空候选也有稳定值。打开响应中的本机工具链接会重新读盘，初始选择为空。可从菜单栏的维护入口进入同一页。

`luma_worktrees` 需要一个本机 Git 工作树的绝对路径，返回按序号区分的改动数量、可见进程与本地分支引用证据、依赖占用和部分统计标记。其他工作树的路径、分支名和文件名留在栖光的原生窗口。`luma_project_growth` 仅读取已发布的项目观测记录，区分未跟踪、尚无样本、等待基线、统计不完整和已测得变化。`luma_runtime` 返回一次进程内存采样和最近 24 小时内有明确计时字段的汇总。

```sh
luma-mac-cli agent review --json --product codex
luma-mac-cli agent worktrees --json --project "$PWD"
luma-mac-cli agent project-growth --json --project "$PWD" --days 7
luma-mac-cli agent runtime --json
luma-mac-cli agent account-advice --json
```

## 清理范围

在「Agent 产物」页，已知桌面产品的 Chromium GPU 和代码缓存可进入勾选流程。栖光会检查所属应用是否关闭、最近 24 小时有无写入、遍历是否完整，以及文件所有者、链接和卷边界。没有项目默认勾选。预览和执行时使用目录树元数据签名，最终移动使用系统的文件身份引用。出错或状态变化会显示逐项结果。

「项目中间产物」是独立的按需检查。它按构建目录、大小和文件头识别 ISO 与归档，展示所选项目中的相对路径，具体用途由用户复核。

会话、回滚数据、代码、工作树、日志和配置可单项定位到 Finder。文件大小按已分配块计算；APFS 克隆、压缩、快照、共享存储及废纸篓保留时间都会影响实际可用空间。默认扫描至多访问 50,000 个条目，每处 6,000 个，并有 6 秒的遍历预算；遇到限制、权限或符号链接时标记部分统计。可用产品过滤命令单独检查所关心的工具。

## 会话检索与产物归属

在「AI 工作区 → 会话」选择 Codex、Claude Code 或 OpenCode，填写关键词并选择「对话正文」「工具参数」或「错误信息」。点击搜索后，栖光逐页读取本机 JSONL 或只读 SQLite 记录。打开预览可按同一字段翻页。错误匹配来自失败工具调用、非零退出码或客户端错误事件，正常工具输出保留在原客户端中。

点击「读取最近 50 个会话状态」可以在列表中查看当前匹配项的最近事件。预览中也会显示状态，分为运行中、等待输入、已结束和未知。等待输入来自提问工具事件，结束来自回合完成、中止或客户端停止原因。运行与等待只显示最近五分钟的活动记录。历史结束事件可以保留。缺少可识别事件的记录显示未知。

在「Agent 产物」或「项目构建产物」选择项目，再点击「读取项目会话与工具参数」。栖光用记录中的工作目录匹配项目及其子目录，再用工具的显式路径字段或补丁文件名匹配扫描出的文件。「引用」可能是读取、写入或编辑。文件系统分配空间使用 `st_blocks × 512`，按设备号与 inode 去重。多个会话提及同一个硬链接文件只算一份。独立会话日志另计，OpenCode 共享 SQLite 库不分摊至单个项目。单次核对最多遍历 40,000 个文件系统条目，每个 JSONL 会话最多从头读取 8 MiB，OpenCode 工具参数最多读取 32 页，总时间预算 8 秒。达到上限时面板标注部分结果。

## 项目工具目录

在「Agent 接入 → 本机 MCP 工具」选择客户端，展开「发现和登记 MCP 服务与 Skills」并选择项目。服务目录按需查询 MCP Registry，可以登记公开的 Streamable HTTP 端点，也可以手动输入 HTTPS 地址。审阅窗口展示将修改的文件、服务标识和完整端点。只有确认后才保存。客户端下次加载项目时按自身信任与授权设置连接服务。目录中的包命令与安装脚本不参与登记。[MCP Registry](https://registry.modelcontextprotocol.io/docs)

| 客户端 | 项目 MCP 配置 | 项目技能链接 |
| --- | --- | --- |
| Codex | `.codex/config.toml` | `.agents/skills/<name>` |
| Claude Code | `.mcp.json` | `.claude/skills/<name>` |
| OpenCode | `opencode.json` | `.opencode/skills/<name>` |

Codex 使用本机 CLI 在独立的临时 `CODEX_HOME` 中解析合并后的 TOML。栖光拒绝覆盖同名配置，预览后的文件变动需要重新审阅。OpenCode 项目使用 `opencode.jsonc` 时可在该文件中手动配置。客户端还可能同时发现其他兼容目录中的技能。[Codex Skills](https://developers.openai.com/codex/skills/) · [Claude Code MCP](https://code.claude.com/docs/en/mcp) · [OpenCode MCP](https://opencode.ai/docs/mcp-servers/) · [OpenCode Skills](https://opencode.ai/docs/skills/)

「发现本机技能」读取标准技能目录，也可选择包含 `SKILL.md` 的来源文件夹。「查询官方技能」查询 Anthropic 的公共仓库，并在 GitHub API 限流或不可用时加载内置的固定版本目录。审阅显示提交、来源、文件清单、可执行位、大小以及技能说明，可按文件核对文本内容和校验哈希。确认后将经 Git blob 哈希核验的文件存入 `~/Library/Application Support/Luma/SkillLibrary/<commit>/<name>` 并建立所选客户端的项目链接。客户端加载技能时可运行其中的脚本，应审阅来源和清单。撤销移除选定项目链接，同一技能的其他使用者仍可访问来源目录。[Anthropic Skills](https://github.com/anthropics/skills)

### Skills.sh 社区目录

输入关键词后，栖光通过官方开源 CLI 使用的检索地址查询 Skills.sh。点选条目可打开原始来源页。对可识别的 GitHub 来源，点击「核对固定版本」会将仓库当前 HEAD 解析为一个提交，并在该提交的文件树中查找唯一匹配的技能目录。GitHub 匿名接口限流时，安装了 GitHub CLI 的用户也可以明确选择「用已登录 gh 核对」，这一步仅向 github.com 读取提交和文件树。[Skills.sh CLI 搜索实现](https://github.com/vercel-labs/skills/blob/main/src/sources/search.ts)

审阅从固定提交下载文件到内存，检查 Git blob 哈希、路径、文件模式和 `SKILL.md` 声明的名称。确认登记后使用与官方技能相同的本机版本目录与项目链接。仅有网站来源、多个同名目录、特殊文件或无法核验的包可通过原始目录继续查看。每个包最多 160 个文件和 8 MiB，单个文件最多 2 MiB。目录查询及审阅均不运行包内安装命令。

### 调用覆盖

在「工具调用 → 按客户端核对 MCP 与 Skills」切换 Codex、Claude Code、OpenCode。栖光先读用户级标准配置与技能目录，也可选择「纳入项目配置」。登记名单与最近七天的本机调用样本匹配，面板列出该客户端查过的日志数、数据库行数和可识别调用数。项目选择影响登记名单，调用样本来自本机已索引会话。

对 MCP 使用带命名空间的服务标识；OpenCode 的复合工具名只在能归属到唯一登记服务时计数。Claude Code 与 OpenCode 的专用 Skill 调用按技能名匹配。Codex 也支持显式技能调用，但客户端可能通过上下文或文件读取加载技能；缺少显式记录时显示未知。没有可识别调用事件的来源同样显示未知。「样本中未见调用」仅对应本次样本，不触发清理。

## 数据布局参考

- Gemini 临时区域会保存带有会话和回滚信息的检查点。[Gemini CLI checkpointing](https://geminicli.com/docs/cli/checkpointing/)
- GitHub Copilot CLI 将会话数据库、日志和配置放在专用目录。[GitHub Copilot CLI configuration directory](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference)
- OpenCode 具有独立的本地状态库、快照和日志。[OpenCode troubleshooting](https://opencode.ai/docs/troubleshooting/)
- Kimi 的两个客户端布局可分别识别配置与会话。[Kimi CLI 配置](https://moonshotai.github.io/kimi-cli/en/configuration/config-files.html) · [Kimi Code sessions](https://moonshotai.github.io/kimi-code/en/guides/sessions.html)
- MiniMax Code 与 MMX 分别使用产品自己的配置目录。[MiniMax Code 安装文档](https://github.com/MiniMax-AI/minimax-code/blob/main/docs/installation.md) · [MMX CLI](https://github.com/MiniMax-AI/cli)
- Warp 的技能、工作流、配置和本地数据库使用不同的存储位置。[Warp file and folder locations](https://docs.warp.dev/terminal/settings/file-locations/)
- Droid 的个人设置和项目定义都可以按来源定位。[Factory CLI settings](https://docs.factory.com/droid-cli/settings) · [Factory subagents](https://docs.factory.com/harness/subagents)


## 放回 Agent 缓存与项目归档

从「Agent 产物」或「项目构建产物」移到废纸篓的项目，可在「清理恢复」逐项放回。记录保存在本机，包含原路径、系统返回的废纸篓位置、时间和文件身份。退出后再次打开栖光，仍可找到这些记录。打开某项的详情可查看两个位置。

放回要求原目录仍在且身份一致；原位置已有同名文件时，先在 Finder 核对。栖光使用系统的独占重命名防止覆盖同名项目。文件被移走、替换、废纸篓已清空或对应卷尚未挂载时，页面会显示原因。每项独立保存，成功放回的记录会更新状态。0.6.0 以前的操作缺少系统返回位置，可使用 Finder 的废纸篓放回。
