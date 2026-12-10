# 栖光 Luma 0.17.0

打开「账号与额度 → 本机账号与会话归属」，一次接入 DeepSeek Harness 桌面版。之后从 Dock 或 Finder 打开 DSH，账号识别和计量归属都会随桌面应用启动。

- **日常桌面用量**。栖光扩展在本机记录匿名账号与 DeepSeek 账号通道的新计量，界面显示近 7 天和 30 天的 Token。桌面与 Web 分别授权、分别显示登录状态。桌面接入后也支持继续旧会话。分叉继承的消息和重复回执只计一次，冲突的身份和无法核实的历史会话保留为未归属。
- **切换编码客户端账号**。Codex 和 Claude Code 可以从账户列表切回原客户端的登录，切换前后核对官方身份，核对失败可恢复原选择。Codex 配额会考虑服务器返回的限制，Claude 状态行的额度会与启动档案的身份核对。
- **Claude Science**。从研究工作区直接打开官方网页版，检查旧桌面版、定位已有项目、进入官方迁移。导出的 Jupyter Notebook 可以逐个预览和引用单元。导入材料不会执行其中的代码，发送前可编辑正文。

适用于 Apple Silicon 和 macOS 14 及以上。构建 20 使用本地签名，尚未经 Apple 公证。[下载 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.17.0/Luma-0.17.0-macOS-arm64.dmg) · [SHA-256](https://github.com/feichai0017/luma-mac/releases/download/v0.17.0/SHA256SUMS) · [功能对照表](https://github.com/feichai0017/luma-mac/blob/v0.17.0/docs/agent-maintenance-comparison.md)

~~~sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
~~~
