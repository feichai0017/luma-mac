# 栖光 · Luma

An open-source macOS utility for storage cleanup, menu-bar monitoring, and local coding-agent usage.

栖光是面向 macOS 的开源日常管家。单击菜单栏的四角星即可查看 CPU、内存、可用磁盘、电量、网络和 Agent 用量，也可以直接扫描空间。关闭主窗口后四角星继续可用。在面板右下角点「退出栖光」可退出进程，左下角可选择登录时启动。

<img src="docs/agent-studio.jpg" alt="栖光原生 AI 工作区，展示合成样本的七天用量趋势与模型排行" width="950">

## AI 工作区

| 页面 | 可以做什么 |
| --- | --- |
| 用量分析 | 按 7 天或 30 天查看 Codex、Claude Code、OpenCode 的 Token、缓存、模型和提供商。可悬停或点按日期查看输入、缓存和输出，也可以用左右键逐日查看。费用只计入账本明确记录的 USD。DeepSeek Harness 的本机会话累计单列。工具调用页统计近 7 天的 MCP、Skill 和工具频次。 |
| 会话库 | 搜索 Codex、Claude Code 和 OpenCode 会话。可预览近期对话，复制恢复命令或从预览在终端恢复。三种来源均可从头分页阅读，按正文、工具参数或错误查找，并查看日志能确认的会话状态。 |
| 产物清理 | 查看 15 款工具的安装、本机数据和所选项目的占用。已审核的缓存可逐项移至废纸篓。选中项目后可另行审阅构建目录中的大体积 ISO 和归档。跨项目视图按会话路径与文件身份关联产物，并对共享空间去重。模型盘点识别 Ollama、Hugging Face 和 LM Studio，按文件身份去重。 |
| 账户与配额 | 为每个账户单独登录或定时刷新。Codex 查询官方客户端，Claude Code 接收会话配额事件，Kimi、MiniMax、DeepSeek、OpenRouter 和 OpenAI 使用各自的接口，GitHub 展示个人 AI Credits 账单。Cursor、Gemini CLI、Antigravity、Kiro、Warp、OpenCode Go 与 Factory Droid 也可连接各自的账号数据源。API 凭证保存在本机钥匙串。菜单栏展示最近的额度和告警。 |
| Agent 接入 | 为 Codex、Claude Code 和 OpenCode 生成 MCP 或模型配置，保存端点并按配置启动。账号池可为三种协议分别选账号和模型。在菜单栏切换方案，已接入网关的客户端在下一次请求使用新方案，正在生成的回复继续使用原方案。已安装 LiteLLM Proxy 时可使用跨协议连接。可安装、更新或回滚本机 CPA，查看服务端报告的节点计量，并为三个客户端登记或移除 MCP 与 Skills。 |

## 安装

| 渠道 | 安装方式 |
| --- | --- |
| GitHub Releases | 在 [正式发布页](https://github.com/feichai0017/luma-mac/releases) 下载 Apple Silicon 压缩包，解压后将 `Luma.app` 移入「应用程序」。运行环境为 macOS 14 或更新版本。 |
| Homebrew | 通过项目 tap 安装。源码 Formula 用本机 Xcode 编译，预编译 Cask 下载 GitHub Release 并校验 SHA-256。 |
| Mac App Store | 仓库中的 [Store 版](Store/) 使用独立的沙盒工程，支持所选目录分析、账户用量、独立网页登录和云端回收。商店版仍待开发者签名、提交与 Apple 审核。 |

在 Apple Silicon Mac 上安装完整 Xcode 16 或更新版本后，可用 Homebrew 从已发布的源码构建并打开栖光。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --build-from-source feichai0017/luma-mac/luma-mac-source
luma-mac
```

要安装预编译包，可在添加同一 tap 后运行 `brew install --cask feichai0017/luma-mac/luma-mac`。v0.5.0 预编译包采用本地签名，尚未经 Apple 公证。本机 Gatekeeper 对发行包的评估结果为拒绝。上面的源码 Formula 可在本机完成编译。

## 日常使用

- 「空间清理」显示应用和开发工具的缓存、Agent 临时产物及其路径。默认空选。预览时，标为可移动的下载缓存可在确认后送入废纸篓，操作前会复核目录身份。进入废纸篓后仍占用磁盘，可从 Finder 放回。
- 「文件与应用」可检查应用包和关联文件，在选定目录查看大文件、旧文件、内容相同的副本，再选择要移动的项目。重复文件操作会重新比对选定副本和保留副本。
- 在侧栏打开「工具箱」，点击「重复文件」即可选文件夹并查看内容相同的副本。空间浏览、相似照片、完整卸载等 24 个 PureMac 页面都在这个主窗口中使用。点左上角返回或按 ⌘[ 回到之前的工具或目录，搜索词、分类和收藏会保留。定期扫描与自动清理需分别开启，并在栖光运行期间执行。
- 邮件审阅使用 Apple 邮件，需由用户连接并批准 macOS 自动化权限。云盘本地副本通过 File Provider 或 iCloud 元数据展示，iCloud 操作会核对上传及冲突状态。Google Drive、OneDrive 和 Dropbox 的云端回收操作会保存恢复收据。支持的账户可在应用内还原，工作或学校 OneDrive 可打开租户回收站。跨账号目录查重使用已配置的 rclone。浏览器扩展从应用中导出并由用户加载。ClamAV 文件检查与可选下载保护需要本机的程序和病毒库。下载保护默认关闭，启用后检查下载目录顶层新完成的普通文件。系统级执行防护使用 Apple Endpoint Security 扩展，须在获批并签名的构建中启用。[系统防护](docs/system-protection.md)

<img src="docs/toolbox.jpg" alt="栖光工具箱的分类、收藏和工具卡片" width="950">

用 ⌘K 搜索页面和单个工具，⌘1 至 ⌘9 可直接打开对应页面。打开「减少动态效果」后，侧栏与扫描效果会简化。各模块范围和已知差异见 [功能对照](FEATURES.md)。

## 从 Agent 使用栖光

在「Agent 接入」选择客户端并复制配置，或直接运行本地命令。Cask 安装提供命令 `luma-mac-cli`，源码 Formula 提供 `luma-mac`。MCP 仅通过标准输入输出通信，每次由客户端启动一个本机进程。

```sh
luma-mac-cli toolbox --help
luma-mac-cli agent inventory --json
luma-mac-cli agent artifacts --json --product codex
luma-mac-cli agent quota --json
luma-mac-cli mcp
```

可查询的工具为 `luma_storage`、`luma_inventory`、`luma_artifacts`、`luma_usage`、`luma_calls` 和 `luma_quota`。配额查询由账户页开启，只读取上次记录，不带账号名称或登录身份。响应含有计量覆盖范围；会话正文、凭证和文件删除操作没有作为 MCP 工具开放。连接自有模型、已支持的数据源和各产品差异见[功能对照](FEATURES.md)。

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
