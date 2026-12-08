# 栖光 Luma 0.9.0

构建 11，适用于 macOS 14 及以上版本的 Apple Silicon Mac。

这版可以直接在栖光里接入本机 Agent。打开「Agent 接入 → 自动接入」，或按 ⌘K 搜索「Agent 自动接入」。

- **复用现有登录。** 在「账号」点「检测并接入已登录账号」，栖光会向已安装的 Codex、Claude Code 和 OpenCode 查询状态。已确认的登录会出现在「账户与配额」，下次检测更新同一记录。需要重新登录时，点「官方登录…」并完成授权，回到栖光后会自动复核。Codex 的 ChatGPT 订阅可显示服务端返回的配额窗口。Claude 的登录检查提供身份信息，OpenCode 2.x 可逐个登记服务商连接，1.x 则显示本机已存登录的数量。Gemini CLI 和 Antigravity 提供官方登录入口，需要用量配额时另行授权。
- **一次给多个 Agent 接上栖光。** 在「MCP 工具」勾选 Codex、Claude Code、OpenCode 或 Gemini CLI，点击「接入所选客户端」，再重新打开相应客户端。它们就可以调用栖光的七个只读工具，例如查询磁盘、Agent 用量和项目成本。每个客户端有独立的结果和撤销入口。遇到同名配置会提示核对。
- **用本机模型打开项目。** 启动 Ollama 并准备好本地对话模型后，在「本地模型」选模型、选 OpenCode 或 Aider，再点「选择项目并启动…」。还缺客户端时，可展开「安装开源客户端」，通过本机 Homebrew 安装所选工具。OpenCode 使用独立的本机档案，搭配支持工具调用的模型。用栖光的全历史搜索找到会话后，可以用原来的本地模型继续对话。Aider 会将主模型、编辑模型和辅助模型都指向选中的 Ollama 模型。
- **把栖光带进 DeepSeek Harness。** 在「DeepSeek Harness」点击「配置并启动 Harness」。栖光为这次 `dsh web` 传入包含只读 MCP 工具的启动补丁，在本机打开 Web 界面。用自己的 Harness 账号和模型即可使用，在启动终端按 Ctrl-C 结束服务。

## 下载或更新

直接下载 [Luma 0.9.0 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.9.0/Luma-0.9.0-macOS-arm64.dmg)，打开后将 `Luma.app` 拖入「应用程序」。公开版使用本地签名，尚未经 Apple 公证。Homebrew Cask 使用同一份 DMG 并核验 SHA-256。[校验文件](https://github.com/feichai0017/luma-mac/releases/download/v0.9.0/SHA256SUMS)

已经通过 Homebrew 安装的用户可以用以下命令更新。

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```

首次安装的命令和可选的源码构建方式见分发指南。[安装指南](https://github.com/feichai0017/luma-mac/blob/v0.9.0/docs/distribution.md) · [完整功能对照](https://github.com/feichai0017/luma-mac/blob/v0.9.0/FEATURES.md)
