# 栖光 0.7.0

[下载 Apple Silicon 版 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.7.0/Luma-0.7.0-macOS-arm64.dmg)。支持 macOS 14 及以上。同页的 SHA256SUMS 可用于核对下载。

- **查历史会话**。在「会话库」打开「全历史搜索」并启用本地索引。可以跨 Codex、Claude Code 和 OpenCode 搜索留存在磁盘上的正文、工具参数或错误，按项目和来源过滤，并从结果定位原始记录。关闭此选项可删除索引。
- **切换默认终端账号**。在「账户与配额」接入常用 CLI，通过它自己的登录流程绑定档案。之后从栖光选择账号，终端中新发起的普通命令即可使用所选档案。已经运行的会话继续使用启动时的身份。不同客户端和版本的接入方式见[账号说明](https://github.com/feichai0017/luma-mac/blob/v0.7.0/docs/accounts.md)。
- **还原 Claude Desktop 配置**。在工具箱搜索「Claude Desktop 配置回滚」保存恢复点，再切换已配置的 profile 或按官方流程导入并登记改动。可还原原配置和原本不存在的文件，也会检查导入后产生的改动。[Desktop 操作与限制](https://github.com/feichai0017/luma-mac/blob/v0.7.0/docs/claude-desktop-gateway.md)
- **审阅磁盘占用和下载**。从菜单栏或工具箱打开「文件夹空间构成」，可按类型查看实际分配的空间并定位大文件。下载管理支持按来源、名称、大小和时间筛选排序，快速查看、忽略及恢复显示。
- **审阅失效启动项**。查看当前用户启动项的目标，定位配置文件，复核后可将目标已明确缺失的配置移至废纸篓。
- **管理少用应用和偏好**。在「文件与应用 → 应用管理」查看超过六个月未使用的应用。退出第三方应用后，可备份并重置它的普通用户偏好，或从恢复点还原。遇到同名的新设置会提示冲突。Spotlight 缺少日期的应用单独标记。

已经添加项目 tap 的用户可运行：

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```

公开桌面包使用本地签名，尚未经 Apple 公证。GitHub DMG 和 Homebrew Cask 均受 Gatekeeper 检查。另提供可在本机编译的 Homebrew Formula。[安装说明](https://github.com/feichai0017/luma-mac/blob/v0.7.0/docs/distribution.md) · [功能对照](https://github.com/feichai0017/luma-mac/blob/v0.7.0/FEATURES.md)
