# 栖光 Luma 0.8.0

适用于 Apple Silicon Mac，系统要求为 macOS 14 或更高版本。

- **总览与空间清理**。可以自选三个首页快捷入口，用 ⌥⌘←、⌥⌘→ 在工作区后退、前进。磁盘环可切换已用和可用空间，扫描后的缓存占比图可直接筛选 Agent 缓存和开发工具缓存。扫描光效跟随进度，动效遵循系统「减少动态效果」设置。
- **整理活动**。工具箱可以按来源回看最近 90 次已完成的扫描，以及已有的 Agent、云盘回收和恢复收据。扫描记录展示候选容量，回收记录展示最后登记的状态。
- **从终端继续会话**。支持 Terminal、iTerm2、Ghostty、Warp、WezTerm、Kaku、kitty 和 Alacritty。可在历史搜索命中处选择终端，恢复前会核对原记录及所属档案。默认客户端账号增加 Fish 接入，IDE 和自动化工具可以使用所选客户端的启动器路径。
- **Mac 防护**。可在「恶意软件检查」启用启动项变化监测，查阅用户和共享启动项、系统守护进程配置的新增、修改和移除。支持通知，保留最近 50 条。安装 ClamAV 后还可查看每日签名库版本和日期，按需使用 FreshClam 更新。
- **验证云盘恢复**。Google Drive、Dropbox 和个人 OneDrive 在登录后可创建一个随机命名的空文件，按该文件的身份回收、恢复并核对结果。成功后测试文件留在原位。
- **让 Agent 查项目成本**。MCP 新增只读工具 `luma_project_cost`。也可在终端运行 `luma-mac-cli agent project-cost --json --project "$PWD" --period month`，查看这个仓库的 Token、账本金额、费率估算和未定价记录。

已安装的用户可通过 Homebrew 更新。

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```

此版本使用本地签名，尚未经 Apple 公证。系统级执行拦截需要 Apple 的 Endpoint Security 专项授权，公开版提供本机扫描、下载检查和启动项监测。真实云盘与订阅配额由各自账号授权，第三方登录遵循官方客户端的流程。[完整功能对照](https://github.com/feichai0017/luma-mac/blob/v0.8.0/FEATURES.md)
