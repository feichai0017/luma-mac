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

## 清理范围

在「Agent 产物」页，已知桌面产品的 Chromium GPU 和代码缓存可进入勾选流程。栖光会检查所属应用是否关闭、最近 24 小时有无写入、遍历是否完整，以及文件所有者、链接和卷边界。没有项目默认勾选。预览和执行时使用目录树元数据签名，最终移动使用系统的文件身份引用。出错或状态变化会显示逐项结果。

「项目中间产物」是独立的按需检查。它按构建目录、大小和文件头识别 ISO 与归档，展示所选项目中的相对路径，具体用途由用户复核。

会话、回滚数据、代码、工作树、日志和配置可单项定位到 Finder。文件大小按已分配块计算；APFS 克隆、压缩、快照、共享存储及废纸篓保留时间都会影响实际可用空间。默认扫描至多访问 50,000 个条目，每处 6,000 个，并有 6 秒的遍历预算；遇到限制、权限或符号链接时标记部分统计。可用产品过滤命令单独检查所关心的工具。

## 数据布局参考

- Gemini 临时区域会保存带有会话和回滚信息的检查点。[Gemini CLI checkpointing](https://geminicli.com/docs/cli/checkpointing/)
- GitHub Copilot CLI 将会话数据库、日志和配置放在专用目录。[GitHub Copilot CLI configuration directory](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference)
- OpenCode 具有独立的本地状态库、快照和日志。[OpenCode troubleshooting](https://opencode.ai/docs/troubleshooting/)
- Kimi 的两个客户端布局可分别识别配置与会话。[Kimi CLI 配置](https://moonshotai.github.io/kimi-cli/en/configuration/config-files.html) · [Kimi Code sessions](https://moonshotai.github.io/kimi-code/en/guides/sessions.html)
- MiniMax Code 与 MMX 分别使用产品自己的配置目录。[MiniMax Code 安装文档](https://github.com/MiniMax-AI/minimax-code/blob/main/docs/installation.md) · [MMX CLI](https://github.com/MiniMax-AI/cli)
- Warp 的技能、工作流、配置和本地数据库使用不同的存储位置。[Warp file and folder locations](https://docs.warp.dev/terminal/settings/file-locations/)
- Droid 的个人设置和项目定义都可以按来源定位。[Factory CLI settings](https://docs.factory.com/droid-cli/settings) · [Factory subagents](https://docs.factory.com/harness/subagents)
