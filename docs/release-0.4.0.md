# 栖光 0.4.0

适用于 Apple Silicon，macOS 14 或更新版本。

- **多账号配额**。Codex 独立档案可通过官方客户端查询订阅窗口。Claude Code 运行时接收五小时、七天配额事件。新增 Kimi Code、MiniMax Token Plan 与 GitHub 个人 AI Credits，并列展示各账户数据来源及观测时间。可以在账户页开启只读 MCP / CLI 的额度摘要。
- **账号池与热切换**。为 Responses、Messages 和 Chat Completions 分别选择账号和模型，从菜单栏切换整套方案。已接入的 Codex CLI、Claude Code、OpenCode 在下一次请求使用新方案，正在传输的回复沿用原账号。也可连接自己已配置的本机 CLIProxyAPI，读取模型目录并从所选模型启动客户端。Claude Desktop 支持导出官方的第三方推理配置供手动导入。
- **云端回收**。逐项确认 Google Drive、OneDrive 或 Dropbox 文件的回收，保存可核对的恢复收据。Google Drive、个人 OneDrive 和 Dropbox 支持在应用内恢复；工作或学校 OneDrive 可打开租户回收站。rclone 模式支持跨账号目录样本查重。
- **系统防护与维护**。提供 Gatekeeper 评估、ClamAV 文件及下载检查。新增可编译的 Endpoint Security 扩展，获批签名版本可阻止再次执行已确认命中且身份一致的程序。增加 DNS 刷新、Spotlight 重建及精简本地备份快照的确认入口。
- **会话库**。Codex、Claude Code 与 OpenCode 都可从头分页阅读，并在本机按需搜索已索引会话正文。界面显示读取上限。

## 安装

下载本页的 `Luma-0.4.0-macOS-arm64.zip`，用同页 `SHA256SUMS` 检查下载。预编译版使用本地签名，尚无 Apple 公证。macOS Gatekeeper 可能阻止打开；希望保留系统默认验证的用户可用项目 Homebrew tap 从源码构建。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --build-from-source feichai0017/luma-mac/luma-mac-source
```

同一 tap 也提供 `brew install --cask feichai0017/luma-mac/luma-mac`。公开 ZIP 和 Cask 的系统级拦截需要具有 Apple 专项授权的独立发行版本。Mac App Store 使用单独沙盒工程；上架状态及各功能范围见[功能对照](https://github.com/feichai0017/luma-mac/blob/v0.4.0/FEATURES.md)、[系统防护](https://github.com/feichai0017/luma-mac/blob/v0.4.0/docs/system-protection.md)和[商店工程](https://github.com/feichai0017/luma-mac/tree/v0.4.0/Store)。
