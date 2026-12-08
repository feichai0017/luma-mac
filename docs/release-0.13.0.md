# 栖光 Luma 0.13.0

这一版可以直接问已经接入栖光的 Agent「这个项目最近一周增加了多少空间？哪些工作树值得复核？」。栖光提供项目增长、工作树状态和项目成本的本机读数，列出观测日期和缺失的样本。支持 MCP 提示的客户端可以选用 `luma_project_review` 或 `luma_agent_health`。

- **维护建议**。从菜单栏或工具箱按 Agent 查看缓存、保留原因和部分统计的空间。可逐项复核并移入废纸篓，随后从清理记录放回。可为单个产品设置保留，也可开启每日只读复查、设置范围、时段与提醒阈值。
- **本机解读**。默认的规则解释随扫描显示。选择已安装的本机 Ollama 模型后，可以用产品 ID、可复核字节与计数生成一段解读。文件路径、会话内容和账户信息留在模型请求之外。
- **Git 工作树**。核对已暂存、已修改和未跟踪的内容、可见的工作进程、本地上游与默认分支引用。观察被 Git 忽略的依赖占用；符合条件的 Python 字节码可单独复核、回收和放回。整棵工作树与分支保留。
- **Codex 归档**。在工具箱或「产物清理 → Codex 归档」核对归档日期和占用。归档文件、会话头身份、进程状态与占用经复查后，才可逐项送往废纸篓，并从清理记录恢复。
- **运行监视器**。查看可归属的进程与常驻内存。Codex、Claude Code 和 OpenCode 在本地记录含有相应字段时提供耗时、首个 Token 延迟或输出速率。面板显示对应样本数。
- **账号建议**。Codex 或 Claude Code 有多个独立档案时，栖光对照过去 15 分钟同一客户端可比较的限额窗口与重置时间。用户可在原生界面复核并切换。只读账号建议沿用已有的配额共享开关。

各项能力与上游的具体差异见[功能对照](https://github.com/feichai0017/luma-mac/blob/v0.13.0/docs/agent-maintenance-comparison.md)。适用于 Apple Silicon 和 macOS 14 及以上。构建 15 使用本地签名，尚未经 Apple 公证。[下载 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.13.0/Luma-0.13.0-macOS-arm64.dmg) · [SHA-256 校验](https://github.com/feichai0017/luma-mac/releases/download/v0.13.0/SHA256SUMS)

通过 Homebrew 安装的用户可以运行以下命令。

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```
