## 栖光 0.3.0 · AI 工作区

- 面向 Codex、Claude Code、OpenCode 与 DeepSeek Harness 的本地用量、会话和工具调用分析。按数据来源展示 Token 与已记录费用。
- 15 款 Agent 的安装和产物识别，支持用户选择项目目录。可回收缓存默认空选，执行前复核。可单独审阅构建目录中的大型 ISO 和归档。模型仓库覆盖 Ollama、Hugging Face 与 LM Studio。
- 16 类多账号档案、官方 API 余额与费用、本机 Codex 配额、可选后台提醒和菜单栏摘要。
- stdio MCP 和 JSON CLI，支持 Codex、Claude Code、OpenCode 配置。内建网关支持 OpenAI、Anthropic、DeepSeek 和本机 Ollama，并可选择外部 LiteLLM 进行跨协议连接。
- 原生应用权限审阅、远端强哈希查重、更多备份与 DNS 检查，以及键盘功能搜索。完整 PureMac 3.4.0 工具箱随包提供。

桌面版面向 Apple Silicon，要求 macOS 14 或以上。GitHub Release 和 Homebrew Cask 使用同一个 ZIP。预编译包采用本地临时签名，尚未经 Apple 公证，本机 Gatekeeper 的发行评估拒绝了该包。可使用仓库 tap 的源码 Formula 在本机编译。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --build-from-source feichai0017/luma-mac/luma-mac-source
```

[功能对照与差异](https://github.com/feichai0017/luma-mac/blob/v0.3.0/FEATURES.md) · [安装与发布](https://github.com/feichai0017/luma-mac/blob/v0.3.0/docs/distribution.md)
