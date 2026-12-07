# 栖光 0.5.0

[下载 Apple Silicon 版 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.5.0/Luma-0.5.0-macOS-arm64.dmg)。打开后把 `Luma.app` 拖到「应用程序」。支持 macOS 14 及以上。

Homebrew 安装会从本页自动下载同一份 DMG 并校验 SHA-256。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --cask feichai0017/luma-mac/luma-mac
```

- **账户与配额**。Cursor 使用独立网页登录。Gemini CLI、Antigravity、Kiro、Warp、Factory Droid 和 OpenCode Go 都可以绑定账号数据源。工作与个人账户各有刷新计划、预警和观测时间。桌面版支持自有客户端的 Google OAuth 与自动续期。
- **本机网关**。为三款 CLI 按协议切换账号，以实际路由记录每次请求的模型与 Token，并单列服务商金额和估算。可按模型填写输入、缓存和输出单价，历史请求保留当时费率。托管 CPA 支持验证下载、升级、回滚、授权和查看订阅池用量。Claude Desktop 可导入带模型排序、名称和 1M 上下文选项的配置。
- **Agent 工作区**。按工具参数及错误查找会话，查看能从事件确认的状态。可核对哪些项目产物在对话中出现、哪些文件共享同一份磁盘空间，在 MCP Registry 和 Skills.sh 搜索来源，并在三个客户端审阅、登记或移除项目工具与 Skills。
- **Mac 工具**。菜单栏新增电量、磁盘、热状态和应用响应提醒。Safari 可打开原生清除历史对话框，Firefox 新增扩展流程。PureMac 24 个工具页保留在主窗口，另附可交互的终端版。部分厂商应用可通过 Sparkle 核验和安装更新。
- **云盘和系统防护**。提供一次性测试文件的实盘回收与恢复验收程序。获批的 Endpoint Security 版本可用无害程序实测拦截和规则到期。公开包使用本地签名，尚无 Apple 公证和系统扩展授权。

DMG 中封装的是此前 ZIP 里的同一份 0.5.0 应用。已安装 0.5.0 的用户无需重装。应用使用本地签名，macOS 的 Gatekeeper 可能阻止首次打开。旧版客户端仍可使用原 ZIP；DMG 的校验文件以 `.dmg.sha256` 结尾。[安装方式](https://github.com/feichai0017/luma-mac/blob/main/docs/distribution.md) · [功能与验证范围](https://github.com/feichai0017/luma-mac/blob/v0.5.0/FEATURES.md)
