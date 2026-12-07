# 栖光 0.4.2 功能对照

**三款软件仍有功能差距。** 下表核对栖光 0.4.2 桌面版，另列独立商店沙盒工程的能力。对照基准是 PureMac 3.4.0、AIUsage 0.17.0，以及 2026 年 12 月 7 日查阅的 MacPaw 官网功能表。桌面源码、打包内容、真实账号验收和商店上架分别核对。[PureMac 发布说明](https://github.com/momenbasel/PureMac/releases/tag/v3.4.0) · [AIUsage 0.17.0 功能表](https://github.com/sylearn/AIUsage/blob/v0.17.0/README.md) · [CleanMyMac 各版本功能表](https://macpaw.com/support/cleanmymac/knowledgebase/missing-features)

## 各产品覆盖到哪里

| 对照对象 | 栖光桌面版可用的操作 | 部分支持或尚缺的操作 |
| --- | --- | --- |
| PureMac 桌面工具 | 已把固定版本的 24 个工具页面和扫描引擎编入主窗口。可查重、审阅卸载残留、切换工具并保留扫描结果，也可启用定期扫描。 | 栖光接管菜单栏、外观与语言。独立 PureMac 的应用更新检查和 Go 命令行交互工具未随栖光分发。24 是嵌入的页面数。发布包另有 9 项栖光工具。[集成说明](Vendor/PureMac/LUMA-INTEGRATION.md) · [页面路由](Vendor/PureMac/PureMac/Views/MainWindow.swift) · [工具目录](Sources/DailyMac/ToolLibrary.swift) |
| CleanMyMac 整理与防护 | 可核对重复文件、浏览磁盘、清理缓存，使用凭据对三家云盘执行回收及相应的恢复流程，也可手动进行 ClamAV 文件检查。 | iCloud 提供移除已上传文件本地副本的操作。三家云盘的回收分支用模拟服务验过，真实账户操作仍待验证。系统级执行拦截需要 Apple 的 Endpoint Security 授权和签名，公开版尚不能启用。栖光还缺 Safari／Firefox 浏览记录清理和部分厂商更新的应用内安装。[云端回收和恢复](docs/cloud-trash.md) · [系统防护](docs/system-protection.md) · [MacPaw 工具目录](https://macpaw.com/support/cleanmymac/knowledgebase/my-tools) |
| CleanMyMac 健康监控 | 菜单栏可查看 CPU、内存、电池、网络与可用空间。 | MacPaw 列出的蓝牙设备低电量、无响应应用等告警，以及整套 Mac Health 建议，当前缺少对应实现。[菜单栏监控](Sources/DailyMac/MenuTelemetry.swift) · [MacPaw 菜单功能表](https://macpaw.com/support/cleanmymac/knowledgebase/missing-features) |
| AIUsage 账号与网关 | 可为多个账号读取各自的额度。已连接栖光的 Codex CLI、Claude Code、OpenCode 支持在途请求完成、下一次请求切换账号。 | Cursor、Antigravity、Gemini CLI、Kiro、Warp、Droid 目前使用网页或手记额度。Claude Desktop 需要手动导入网关配置并重启。缺少 CPA 的下载、验证、更新和回滚，以及按每次请求的实际节点归集费用。[账号数据源](Sources/DailyMac/AccountSources.swift) · [网关协议与验收](docs/gateway-pool.md) · [AIUsage 网关](https://github.com/sylearn/AIUsage/blob/v0.17.0/README.md#cpa-gateway) |
| AIUsage 会话和工具 | 可查看三个 CLI 的会话、检索已索引对话、恢复会话并统计近期工具调用。 | 缺少按工具参数或报错定位会话、可靠区分运行与等待输入，以及在多个客户端发现、安装和移除第三方 MCP／Skill 的工具库。栖光提供自己的只读 MCP 服务。[会话库](Sources/DailyMac/SessionLibrary.swift) · [调用统计](Sources/DailyMac/CallActivity.swift) · [AIUsage 工具库](https://github.com/sylearn/AIUsage/blob/v0.17.0/README.md) |

### Mac App Store 构建

| 能力 | 本地沙盒版的实际入口 |
| --- | --- |
| 本机文件 | 「选择文件夹」授权后查看大文件、旧文件和重复项，并在 Finder 中定位。文件授权为只读。菜单栏可查看磁盘容量和本次分析摘要。 |
| 账号与云盘 | 支持沙盒开放的服务商 API、独立网页登录和手动数据。可为 Google Drive、OneDrive、Dropbox 配置凭据，逐项确认回收或恢复。 |
| 桌面版专属 | PureMac 工具箱、跨目录 Agent 会话与缓存扫描、三个 CLI 的本机网关、系统执行防护扩展均在桌面发行路径中。 |

这里列的是可本地构建的商店目标，尚待签名和 Apple 审核。[商店工程与发布说明](Store/README.md) · [沙盒权限](Store/Store.entitlements)

### 优先改进

1. **让每个 Agent 的占用有来由。** 把项目、会话和已确认可重建的产物关联起来，注明最近使用时间和识别依据。用两个共享缓存的项目验证计量和清理预览，避免将共享空间算两次。
2. **让每个账号的费用可核对。** 网关在请求结束时按实际路由记录账号、模型和服务端返回的 Token。有明示价格时可另列估算。用切换前后两笔请求验证归属，在界面区分订阅限额、余额和推理花费。
3. **为高影响操作补真实环境验收。** 用授权的测试云盘验证回收与恢复，再在具备授权的签名版上验证执行拦截。分别记录服务商、账户类型、macOS 版本和验收结果。

## 桌面系统工具明细

| 功能 | 桌面完整版的实现 | 范围和条件 |
| --- | --- | --- |
| 后台菜单栏 | 原生常驻面板；CPU、内存、电量、磁盘、网络上下行、已挂载卷、Agent，支持扫描和重开主窗 | 面板关闭后暂停实时指标轮询。登录启动默认由用户控制。 |
| 综合扫描及清理 | 栖光缓存扫描、可重建缓存移至废纸篓，内置工具箱提供跨类别扫描、预览、收据和可恢复条目放回 | 高级工具箱按操作分别使用废纸篓、永久移除或系统工具，执行前核对确认描述。 |
| 开发环境及 AI | 工具箱支持 Xcode、模拟器、Homebrew、Node、Docker 等。栖光另提供 15 款 Agent 清单、产物分类、会话库与本地模型盘点 | 活跃会话和项目成果按用途区分。会话累计与七天样本分别显示。 |
| 应用卸载、残留 | 原生应用清单与文件定位，工具箱提供深度残留匹配、卸载和孤立文件审阅 | 卸载涉及的个人文件由用户选择。 |
| 软件更新 | 工具箱支持 Homebrew cask 检查与更新；原厂更新页可查看支持的发布源，打开应用自身更新入口 | 精确登记的 Dia 和 MediaMate 官方源可直接检查；对其他应用，用户核对其声明的公共 HTTPS Sparkle 地址后可单次检查；Apple 商店应用走系统流程。 |
| 空间与文件整理 | 空间浏览器、大文件、旧文件、内容查重、相似照片、下载目录、备份与系统资源 | 本地重复文件二次核验，相似照片由用户目视判断。 |
| 维护、性能与自动化 | 进程、后台项目、启动项、本地快照、只读卷验证、备份目标与包含状态、DNS 配置、索引状态、定期扫描和可选自动清理 | 计划清理在栖光运行期间生效，包括菜单栏驻留期间。支持逐项确认后在终端刷新 DNS、重建启动盘 Spotlight、按 1 GB 目标精简 Time Machine 本地快照，邮箱可交给 Apple 邮件重建。RAM 和可清除空间仍由系统管理。 |
| 系统防护、隐私 | 工具箱核对 FileVault、SIP、Gatekeeper 等配置；原生权限面板列出所选应用声明的用途并打开相应系统设置；ClamAV 可按需扫描选定文件或文件夹，也可由用户开启对下载目录顶层新完成文件的后台检查 | 需要自行安装 ClamAV 和签名库。系统级版本使用 Endpoint Security、已验证文件身份及本机检测规则，需 Apple 专项授权、匹配签名、用户批准和完全磁盘访问。公开临时签名包可做 Gatekeeper 检查和 ClamAV 扫描，扩展状态在防护页显示。[系统防护](docs/system-protection.md) |
| 云存储 | 展示本机同步目录；已上传且无冲突的 iCloud 文件可移除本地副本。配置 rclone 后可按目录查看 Google Drive、OneDrive、Dropbox 的文件与大小 | 选中云端文件后可移入服务商回收站。Google Drive、个人 OneDrive 和 Dropbox 支持应用内恢复；工作或学校 OneDrive 使用租户回收站。支持通过 rclone 对照两个账号的目录样本，按相同强哈希和大小匹配，排除可识别的共享对象。[MacPaw 云盘范围](https://macpaw.com/support/cleanmymac/knowledgebase/cloud-cleanup-start) |
| 邮件和附件 | 工具箱审阅本地附件；原生邮件页可按发件人整理订阅邮件，复核后移至同账户废纸篓，或在浏览器打开 HTTPS 退订链接 | 需要已配置的 Apple 邮件账户及用户授权。检查最多 80 封中的近 30 天记录，不自动发送退订邮件。 |
| 浏览器与屏幕 | 随附 Chromium 扩展，支持标签页休眠及按类型、时间清理；屏幕清洁模式支持 Esc 和 90 秒自动退出 | 扩展须手动加载；浏览器同步的影响由该产品控制。未提供 Safari 或 Firefox 的历史直接清除。 |
| 工具组织 | 工具搜索、分类、本地收藏、窗口内前进与返回 | 主窗口和菜单均为栖光独立实现。 |

## AIUsage 与 Agent 功能

| 功能 | 栖光 0.4 的可用范围 |
| --- | --- |
| 工具检测和项目产物 | Codex、Claude Code、Antigravity、DeepSeek Harness、OpenCode、Gemini CLI、Cursor、Copilot CLI、Kiro、Windsurf、Kimi、MiniMax、Warp、Droid 与 Aider。逐项显示来源、类型、磁盘分配量以及可回收状态。[规则与证据](docs/agent-artifacts.md) |
| 工作区清理 | 可选项目范围，默认空选。只有明确登记的可重建缓存才提供废纸篓操作。再次检查活跃进程、近期写入、目录身份、符号链接及内部文件变化。Agent 工作树、历史和还原点仅列出。「项目中间产物」另按已选项目的构建目录及文件签名找出至少 64 MiB 的 ISO、tar 和压缩包，由用户逐项复核并移入废纸篓。 |
| 模型仓库 | 按 Ollama 清单和 blob、Hugging Face 快照引用、LM Studio 模型目录盘点和去重。只有满足可复核条件的独占 LM Studio 模型提供清理预览，共享权重和未匹配引用分别展示。 |
| 用量与费用 | Codex、Claude Code JSONL 和 OpenCode 的 SQLite 账本支持 7/30 天、每日堆叠、模型/提供商排行、缓存细分和来源覆盖量。OpenCode 报告已记录的 USD，缺少账单的请求保留缺失状态。Harness 累计单列。 |
| 调用分析 | 手动统计近 7 天 Codex、Claude Code、OpenCode 的可见工具调用，按来源、日期和工具名汇总。列出本次可读样本中未观察到调用的 Claude Skills。每次最多读取 80 个近期会话尾部；OpenCode 查询有时间和读取行数上限，部分结果会标记。 |
| 会话库 | 三种来源均支持元数据检索、对话预览和恢复命令。三种来源可从预览进入终端。三种来源均可从头分页阅读用户和助手正文、显式搜索本次索引覆盖的会话并取消。JSON 记录上限为 1 MiB；工具参数和内部推理未纳入正文。 |
| 账户与菜单栏 | 独立账号卡片、批量刷新、计划刷新和阈值通知。Codex 隔离登录后查询官方配额 RPC；Claude Code 在有服务端事件时显示状态栏窗口；Kimi 中国/国际、MiniMax 国际订阅读取各自服务端窗口。DeepSeek、OpenRouter 与 OpenAI 读取余额或费用，GitHub 读取按月个人 AI Credits 用量。其他来源保留独立网页会话与手动记录。显示指标来源和观测时间。[账户与配额](docs/accounts.md) |
| 连接与网关 | 支持三个客户端的 MCP、API 端点预览、保存及启动。以账号和协议编排方案，固定令牌与端口，按请求切换，各账号身份在钥匙串单独保存。可从菜单栏切换。[账号池与快捷启动](docs/gateway-pool.md) 原生网关在环回地址上提供匹配上游协议的请求转发和流式传输，使用随机本地令牌。已配置的本机 CLIProxyAPI 订阅账号池可以从栖光读取模型目录并接入三个客户端；OAuth 授权和池内路由由 CPA 管理。安装可选的 LiteLLM Proxy 后可生成跨协议配置并启动；已使用真实 LiteLLM 和模拟上游验证 Anthropic Messages 到 OpenAI Chat Completions 的往返转换。 |
| Agent 查询接口 | 本机读取器覆盖磁盘、产品、产物、Token/费用和工具调用。开启额度共享后，CLI 和 MCP 还可只读查询最近的匿名账号指标和时间。 |
| 与 AIUsage 仍有的差异 | 直接热切换覆盖接到栖光的 Codex CLI、Claude Code 和 OpenCode。官方订阅的登录、协议兼容账号池和个人用量分别管理。未接入供应商的订阅可打开该账号的官方页面。Claude Desktop 支持为团队已授权的 HTTPS 推理网关导出官方导入配置；使用者需在 Desktop 核对并重启。Claude Science 的访问由厂商订阅及组织设置控制。CPA 的安装、OAuth 管理及运行服务仍由用户配置。精确运行状态、工具参数搜索与逐节点账单归因仍有差异。 |

## 验收口径

发布包使用本地签名，已做应用签名和运行验证。交互验证包括主窗口关闭、菜单弹层、重开主窗和真实工具跳转。使用临时样本验证了查重、身份复核、缓存移动、Agent 计量与受限操作。第三方账户写入、真实邮件、恶意样本与生产卷验证留给用户按需授权使用。纯本地操作不会触发网络；检查原厂更新和远端云盘、打开退订网页等由用户发起。

0.3 桌面版另验收了三种 Agent 的合成计量、真实 OpenCode 1.19.6 会话恢复、按身份回收模型与归档、真实环回 SSE 转发、LiteLLM 1.112.2 协议转换，以及客户端对五个只读 MCP 工具的调用。OpenCode 使用隔离目录和一条合成消息，所有模型服务端使用模拟响应。发布截图使用合成数据。

性能样例使用优化构建。32 份 JSONL、9,600 条计量、约 2.3 MB 的首次汇总约 0.37 秒，重复汇总约 4 毫秒，重读日志 0 字节。另在 16,000 个目录项与 120,000 行 SQLite 的合成数据上，五个 MCP 查询合计约 0.8 秒。达到时间、行数或返回明细上限时，响应标明部分覆盖或省略行数。

0.4 的验收覆盖隔离账号、三协议热切换与流式回复、跨账户哈希对照、三家云盘的回收与恢复分支，以及系统扩展规则、XPC 和签名条件。测试使用独立临时目录、合成身份和模拟服务端；云盘凭证与个人文件由用户自行连接。
