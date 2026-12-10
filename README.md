# 栖光 · Luma

An open-source macOS utility for storage cleanup, menu-bar monitoring, and local coding-agent usage.

栖光是面向 macOS 的开源日常管家。单击菜单栏的四角星即可查看 CPU、内存、可用磁盘、电量、网络和 Agent 用量，也可以直接扫描空间或打开文件夹空间构成。关闭主窗口后四角星继续可用。在面板右下角点「退出栖光」可退出进程，左下角可选择登录时启动。

<img src="docs/overview.jpg" alt="栖光总览的磁盘扫描和容量仪表，以及五款 Agent 的月历、热图和每日 Token" width="950">

## 首页的 Agent 使用日历

在「总览」点一天，查看 Codex、Claude Code、OpenCode、Antigravity 和 DeepSeek Harness 的使用记录。色点表示该日有证据。点客户端可查看当天各模型的四类 Token，或切到「26 周」浏览半年的活动。菜单栏直接显示今天的统计。点「近期用量」查看 7 天或 30 天的模型、Token 和已记录费用。账号页能查看后台发现和独立登录档案的用量。已接入 MCP 的 Agent 也可以回答「上周五我用了哪些 Agent？」。[数据来源和读数](docs/agent-usage-calendar.md) · [0.17 新版说明](docs/release-0.17.0.md)

在「账号与额度 → 本机账号与会话归属」可一次接入平时使用的 DeepSeek Harness 桌面版，之后从 Finder 或 Dock 打开 DSH 即可按脱敏身份查用量。桌面版和 Harness Web 分别显示当前身份。Antigravity CLI 继续通过官方状态行接入。Codex 与 Antigravity 档案还可以把已关联的授权同步到托管 CPA。按 ⌘K 搜索「Claude Science」，选择模型、引用本地材料并保存独立研究会话。[账号接入](docs/accounts.md) · [研究工作区](docs/claude-desktop-gateway.md) · [插件与网关](docs/gateway-pool.md)

## 让 Agent 查这台 Mac

在已接入栖光的客户端里问「Codex 哪些缓存可以清？」。Agent 会列出可复核的空间、保留原因和一个本机链接。打开链接，在栖光勾选并确认要移入废纸篓的项目。回到对话后，可让 Agent 核对这次的清理回执。支持 MCP 提示的客户端可直接选用 `luma_cleanup_review`；查项目增长、成本或账号与运行状态，可选 `luma_project_review`、`luma_agent_health`。[维护流程与命令](docs/agent-artifacts.md)

菜单栏的「维护建议」和侧栏的「产物清理 → 缓存」共用同一复核页。先看可选项目，需要时再展开保留原因、数据位置、规则和定时复查。「解读这次检查」会展示规则摘要；在支持中文且系统模型就绪的 Mac 上，点「用 Apple Intelligence 解读」即可生成文字，也可选自己的本机 Ollama 模型。[0.14 维护功能说明](docs/release-0.14.0.md)

| 想做什么 | 在哪里操作 |
| --- | --- |
| 让栖光识别一种新缓存 | 在「规则与定时复查 → 自定义缓存规则」存储示例、修改 YAML，再导入查看命中与占用。点「使用规则」后，桌面、CLI 和 MCP 会识别它。[支持的路径与格式](docs/maintenance-rules.md) |
| 收回已经合并的工作树或依赖目录 | 在「产物清理 → 工作树」选择项目，检查已忽略的 `node_modules` 或空闲的关联工作树。退出占用它的进程后，可逐项复核、移入废纸篓并放回。[条件与恢复入口](docs/agent-artifacts.md#git-工作树和依赖) |
| 把已有账号加入本机 CPA 池 | 启动栖光托管的 CPA，在「从导出文件导入账号」选择 Codex 或 Antigravity 的标准 CPA JSON，核对重复和冲突后导入选中项。 |
| 看另一台 Mac 上次记录的额度 | 在远端「账户与配额 → 另一台 Mac 的额度」开启共享，再在本机输入受信任的 SSH 主机别名或 `user@host`。远端需安装本项目 Cask，并为同一远端系统账户配置免交互 SSH 登录。[覆盖与边界](docs/agent-maintenance-comparison.md) |

## 让本机 Agent 自动接入

第一次打开「Agent 接入 → 自动接入 → 后台发现」，勾选要跟踪的客户端，点「开启后台发现」。也可以提前选中尚未安装的 Agent。关掉主窗口后，栖光会留在菜单栏，继续检测所选客户端的登录和安装变化。想在重启 Mac 后自动恢复，可在菜单栏面板开启「登录时启动」。

后台跟踪 Codex、Claude Code 和 OpenCode 的登录状态。其他 15 种客户端可跟踪安装，包括 DeepSeek Harness、Aider、Goose、Crush 和 Qwen Code。开启「提示新安装的 Agent」后，新安装会显示在菜单栏计数中，点开即可查看、加入或忽略。选「账号」仍可立即检测一次。

| 我想做什么 | 在栖光里怎么操作 |
| --- | --- |
| 复用已登录的账号 | 在「账号」点「检测并接入已登录账号」。栖光向 Codex、Claude Code 和 OpenCode 查询状态，将已确认的登录登记到「账户与配额」。再次检测会更新原有记录。需要登录时点「官方登录…」，在客户端完成授权后回到栖光。 |
| 让几个客户端都能查磁盘、用量和项目成本 | 在「MCP 工具」勾选所需的 Codex、Claude Code、OpenCode 或 Gemini CLI，点「接入所选客户端」，再重新打开它们。每行显示配置路径和登记结果，之后可以单独撤销。 |
| 用开源 Agent 跑本地模型 | 先启动 Ollama 并准备一个本地对话模型。若缺少 OpenCode 或 Aider，可在「本地模型」展开「安装开源客户端」并通过 Homebrew 安装所选工具。选择模型和客户端，点「选择项目并启动…」。栖光会在所选目录打开终端，把这次会话的模型请求发到本机 Ollama。 |
| 从 DeepSeek Harness 使用栖光 | 安装 Harness 后，在「DeepSeek Harness」点「配置并启动 Harness」。栖光调用 `dsh web`，为这次 Web 会话加载栖光的只读工具。账号和模型在 Harness 中选择，在启动它的终端按 Ctrl-C 可结束服务。 |

Codex 的 ChatGPT 订阅可显示官方返回的配额窗口。Claude Code 的登录检查提供身份信息，配额由独立档案的会话状态栏提供。OpenCode 2.x 可逐个登记服务商连接，1.x 会登记一条本机状态，并显示已保存登录的数量。已安装的 Gemini CLI 和 Antigravity 也可从「账号」打开官方登录，两者的配额授权在「账户与配额」单独完成。[账号接入与配额来源](docs/accounts.md)

<img src="docs/agent-setup.jpg" alt="栖光的 Agent 自动接入页面，可选跟踪的账号客户端、开源 Agent 和新安装提醒" width="950">

## 桌面导航与整理活动

总览、工具箱、AI 工作区和菜单栏面板共用一套 macOS 玻璃材质。用量图支持悬停查看单日数据，也可以用左右方向键切换日期。「最近检查」会显示上次扫描的时间、位置数和缓存占用，重新打开栖光也能回看。切换表盘可以查看可用或已用空间。点「编辑入口」选择三个常用工作区，用 ⌥⌘← 和 ⌥⌘→ 后退、前进。完成空间扫描后，可在空间清理页点击占比图筛选相应缓存。工具箱中的「整理活动」汇总最近扫描和本机、云盘的回收收据，支持按来源回看。

## 项目工作区

| 在总览打开 | 日常用法 |
| --- | --- |
| 空间增长排行 ⇧⌘G | 添加项目目录，或开启 Agent 观察。首次采样建立基线，随后可按近 7 天、30 天的磁盘占用变化找出增长最快的项目或工具。点开一项可看样本时间和趋势。 |
| 清理恢复 ⇧⌘R | 在「Agent 产物」里选择缓存或构建归档并移至废纸篓后，可在此核对路径并放回。原位置已占用时会保留两份文件。清空废纸篓后无法恢复。 |
| 项目成本 ⇧⌘P | 按 Git 工作树或记录的目录汇总 Codex、Claude Code、OpenCode 的账本金额、API 费率估算和未定价记录。可按项目设月预算和提醒阈值。 |

<img src="docs/growth.jpg" alt="空间增长排行示例，展示观察目录、磁盘增长量及逐日曲线，数据为合成样本" width="900">

<img src="docs/agent-studio.jpg" alt="栖光原生 AI 工作区，展示合成样本的七天用量趋势与模型排行" width="950">

在[项目成本示例](docs/project-cost.jpg)中可以看到，同一仓库的三种客户端记录如何计入月预算。

## AI 工作区

| 页面 | 可以做什么 |
| --- | --- |
| 用量分析 | 按 7 天或 30 天查看五款 Agent 有计量依据的 Token、缓存、模型和提供商。可悬停或点按日期查看输入、缓存和输出，也可以用左右键逐日查看。费用只计入账本明确记录的 USD。可单独展开本机转发和托管 CPA 的用量回执。工具调用页统计所选时段内可读取的 MCP、Skill 和工具频次。 |
| 会话库 | 可开启会话全文索引，搜索留存在磁盘上的历史记录并定位原文，关闭可删除本地索引。搜索 Codex、Claude Code 和 OpenCode 会话。可预览近期对话，复制恢复命令或从预览在终端恢复。三种来源均可从头分页阅读，按正文、工具参数或错误查找、定位到命中页、按项目分组、固定会话或导出 Markdown。 |
| 产物清理 | 查看 15 款工具的安装、本机数据和所选项目的占用。已审核的缓存可逐项移至废纸篓。选中项目后可另行审阅构建目录中的大体积 ISO 和归档。跨项目视图按会话路径与文件身份关联产物，并对共享空间去重。模型盘点识别 Ollama、Hugging Face 和 LM Studio，按文件身份去重。 |
| 账户与配额 | 可从账户页绑定默认终端账号，也可为每个账户单独登录或定时刷新。Codex 查询官方客户端，Claude Code 接收会话配额事件，Kimi、MiniMax、DeepSeek、OpenRouter 和 OpenAI 使用各自的接口，GitHub 展示个人 AI Credits 账单。Cursor、Gemini CLI、Antigravity、Kiro、Warp、OpenCode Go 与 Factory Droid 也可连接各自的账号数据源。API 凭证保存在本机钥匙串，可将常用账户分别固定到菜单栏并查看额度和告警。 |
| Agent 接入 | 为 Codex、Claude Code 和 OpenCode 生成 MCP 或模型配置，保存端点并按配置启动。账号池可为三种协议分别选账号和模型，也可导入选定的 cc-switch 上游配置。在菜单栏切换方案，已接入网关的客户端在下一次请求使用新方案，正在生成的回复继续使用原方案。已安装 LiteLLM Proxy 时可使用跨协议连接。可在工具箱打开「Claude Desktop 配置回滚」，也可安装、更新或回滚本机 CPA，查看服务端报告的节点计量，并为三个客户端登记或移除 MCP 与 Skills。 |

## 安装

| 渠道 | 安装方式 |
| --- | --- |
| GitHub Releases | 在[最新发布页](https://github.com/feichai0017/luma-mac/releases/latest)下载 DMG。打开磁盘映像，将 `Luma.app` 拖到旁边的「应用程序」文件夹。支持 Apple Silicon、macOS 14 及以上。 |
| Homebrew | 项目 Cask 会自动下载同一个 DMG，核对 SHA-256 并安装应用和 `luma-mac-cli`。 |

首次通过 Homebrew 安装：

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --cask feichai0017/luma-mac/luma-mac
```

后续通过 `brew upgrade --cask feichai0017/luma-mac/luma-mac` 更新。0.17.0 的应用使用本地签名，尚未经 Apple 公证，macOS 首次打开时可能阻止运行。已装完整 Xcode 的用户也可[通过同一 tap 从源码构建](docs/distribution.md#用-homebrew-从源码安装)。

## 日常使用

<img src="docs/folder-space.jpg" alt="按实际磁盘占用展示视频、归档、图像、音频和文稿，来自隔离样例目录" width="820">

- 「空间清理」显示应用和开发工具的缓存、Agent 临时产物及其路径。默认空选。预览时，标为可移动的下载缓存可在确认后送入废纸篓，操作前会复核目录身份。进入废纸篓后仍占用磁盘，可从 Finder 放回。
- 「文件与应用」可检查应用包和关联文件，在选定目录查看大文件、旧文件、内容相同的副本，再选择要移动的项目。重复文件操作会重新比对选定副本和保留副本。下载可按来源筛选和快速查看。应用管理可筛出长期未用的应用，以及备份、重置和还原普通用户偏好。
- 在侧栏打开「工具箱」，点击「重复文件」即可选文件夹并查看内容相同的副本。空间浏览、相似照片、完整卸载等 24 个 PureMac 页面都在这个主窗口中使用。点左上角返回或按 ⌘[ 回到之前的工具或目录，搜索词、分类和收藏会保留。定期扫描与自动清理需分别开启，并在栖光运行期间执行。
- 邮件审阅使用 Apple 邮件，需由用户连接并批准 macOS 自动化权限。云盘本地副本通过 File Provider 或 iCloud 元数据展示，iCloud 操作会核对上传及冲突状态。Google Drive、OneDrive 和 Dropbox 的云端回收操作会保存恢复收据。支持的账户可在应用内还原，工作或学校 OneDrive 可打开租户回收站。跨账号目录查重使用已配置的 rclone。浏览器扩展从应用中导出并由用户加载。ClamAV 文件检查与可选下载保护需要本机的程序和病毒库。下载保护默认关闭，启用后检查下载目录顶层新完成的普通文件。系统级执行防护使用 Apple Endpoint Security 扩展，须在获批并签名的构建中启用。[系统防护](docs/system-protection.md)

<img src="docs/toolbox.jpg" alt="栖光工具箱的分类、收藏和工具卡片" width="950">

用 ⌘K 搜索页面和单个工具，⌘1 至 ⌘9 可直接打开对应页面。总览会随系统的「减少动态效果」和「降低透明度」设置调整动效和材质。各模块范围和已知差异见 [功能对照](FEATURES.md)。

## 从 Agent 使用栖光

在「Agent 接入 → 自动接入 → MCP 工具」选择客户端，即可登记下列查询。需要自订配置时也可以打开「MCP 配置」查看示例，或直接运行本地命令。Cask 安装提供命令 `luma-mac-cli`，源码 Formula 提供 `luma-mac`。MCP 仅通过标准输入输出通信，每次由客户端启动一个本机进程。

```sh
luma-mac-cli toolbox --help
luma-mac-cli agent inventory --json
luma-mac-cli agent artifacts --json --product codex
luma-mac-cli agent review --json --product codex
luma-mac-cli agent quota --json
luma-mac-cli agent project-cost --json --project "$PWD" --period month
luma-mac-cli mcp
```

可查询的 15 个只读工具为 `luma_storage`、`luma_inventory`、`luma_artifacts`、`luma_usage`、`luma_calls`、`luma_quota`、`luma_project_cost`、`luma_project_growth`、`luma_maintenance_review`、`luma_runtime`、`luma_worktrees`、`luma_account_advice`、`luma_cleanup_result`、`luma_activity_calendar` 和 `luma_client_status`。配额查询由账户页开启，只读取上次记录，不带账号名称或登录身份。响应含有计量覆盖范围；会话正文、凭证和文件删除操作没有作为 MCP 工具开放。连接自有模型、已支持的数据源和各产品差异见[功能对照](FEATURES.md)。

## 构建

发布包要求 macOS 14 或更新版本。完整构建需要 Xcode 和其 macOS SDK，固定版本的 PureMac 源码、浏览器扩展和视觉资源均已随附。当前发布的二进制为 Apple Silicon 架构。

```sh
bash Scripts/build-app.sh
open dist/Luma.app
```

脚本将栖光与 PureMacKit 编译为同一个可执行文件，把本地化资源和许可证装入应用，再签名、验证并生成 `dist/Luma.zip`。个人使用可将解压后的应用放入自己的 Applications 文件夹。构建公开压缩包及 Developer ID 签名和公证的步骤见 [发布说明](docs/distribution.md)。

## 验证

```sh
swift test --filter EmbeddedDuplicateFinderTests
for test in Scripts/test-*.sh; do bash "$test" || exit 1; done
node Tests/Smoke/BrowserSmoke.cjs
python3 Tests/Smoke/AgentBridgeSmoke.py dist/Luma.app/Contents/MacOS/Luma
dist/Luma.app/Contents/MacOS/Luma --check-menu-lifecycle
dist/Luma.app/Contents/MacOS/Luma --check-tool-route
```

两个原生检查分别验证关闭窗口后菜单栏可用、以及在同一主窗口打开、离开并再次显示重复文件页面。独立测试使用临时文件、模拟邮箱、云盘和进程输出。涉及真实数据的移动、邮件、云端和恶意软件处置不属于自动验收流程。

## 开源来源

栖光宿主和浏览器扩展采用 [MIT 许可证](LICENSE)。桌面工具箱来自 [PureMac v3.4.0](https://github.com/momenbasel/PureMac/releases/tag/v3.4.0)，上游提交为 `944b7a6d27f2fc74c8afd9c5e082b3a5145f0668`。上游代码和许可证保存在 [Vendor/PureMac](Vendor/PureMac)，集成修改见 [来源说明](Vendor/PureMac/LUMA-INTEGRATION.md)。
