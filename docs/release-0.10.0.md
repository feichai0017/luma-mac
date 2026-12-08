# 栖光 Luma 0.10.0

**首次选好要跟踪的 Agent，之后可以关掉主窗口。** 打开「Agent 接入 → 自动接入 → 后台发现」，勾选客户端，点「开启后台发现」。

- Codex、Claude Code 和 OpenCode 切换登录后，栖光会向所选客户端确认身份，更新本机账户列表。相同身份沿用原记录，用户移除过的账号可在「账号」里手动恢复。身份识别范围取决于客户端版本和登录方式。
- 安装发现支持 18 种客户端，包括 DeepSeek Harness、OpenCode、Aider、Qwen Code、Crush 和 Goose。可以提前勾选尚未安装的客户端。开启新安装提示后，菜单栏会显示数量，点开可查看、加入跟踪或忽略。
- 关掉主窗口后继续运行。安装和部分登录文件变化会触发检查，其余变化通过每五分钟一次的复查发现。唤醒或重新启动栖光后会恢复选择，菜单栏面板可开启「登录时启动」。

公开版为 macOS 14 及以上的 Apple Silicon Mac 提供构建 12，本地签名，尚未经 Apple 公证。Homebrew Cask 和 GitHub 使用同一份 DMG。[下载磁盘映像](https://github.com/feichai0017/luma-mac/releases/download/v0.10.0/Luma-0.10.0-macOS-arm64.dmg) · [SHA-256 校验](https://github.com/feichai0017/luma-mac/releases/download/v0.10.0/SHA256SUMS)

通过 Homebrew 安装的用户可以直接更新。

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```
