# 栖光 Luma 0.16.1

修复通过 Homebrew 的 `luma-mac-cli` 启动时找不到栖光应用包的问题。Antigravity CLI 的状态行现在可通过 Cask 命令接入、检查和断开。

在「账号与额度 → 本机账号与会话归属」可以查看 Antigravity CLI 和 DeepSeek Harness 的脱敏登录与近 7 天、30 天的用量。能核实身份的请求会自动归属，旧会话可以手动确认或撤销。

- **Antigravity CLI** 可接入官方状态行，查看账号和上下文占用。只有同一账号、同一会话、间隔不超过 120 秒的连续观测之间的模型计量才自动记入该账号。
- **DeepSeek Harness** 可在栖光的「设置与启动」中开启账号识别。下一次从这里启动 Harness Web 时，扩展将核对 DeepSeek 账号通道的新事件。关闭开关可撤销授权。
- **Claude Science 研究工作区** 可从工具箱或 CPA 订阅池打开。支持选择模型、设置推理强度、引用本地资料、恢复会话副本。栖光使用你授权的网关，官方登录和资料迁移由 Claude 处理。
- **托管 CPA** 增加插件搜索、停用、重新启用和重启状态核对。在隔离的 CPA v8.1.18 实例中验证了官方 Gemini CLI 1.0.0 的真实加载与卸载。
- **账号同步** 支持将 Codex 或 Antigravity 的标准 CPA 导出关联到本机钥匙串，之后从档案直接同步到托管账号池。已有身份会跳过。

适用于 Apple Silicon、macOS 14 及以上。构建 19 采用本地签名，尚未经 Apple 公证。[下载 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.16.1/Luma-0.16.1-macOS-arm64.dmg) · [SHA-256](https://github.com/feichai0017/luma-mac/releases/download/v0.16.1/SHA256SUMS) · [账号接入](https://github.com/feichai0017/luma-mac/blob/v0.16.1/docs/accounts.md) · [功能对照](https://github.com/feichai0017/luma-mac/blob/v0.16.1/docs/agent-maintenance-comparison.md)

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```
