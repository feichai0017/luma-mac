# 栖光 Luma 0.14.0

这版可以在 Agent 对话中问「Codex 哪些缓存可以清？」，从回答里的链接打开栖光，勾选文件并确认，再回到同一对话查清理回执。桌面上的「产物清理 → 缓存」和菜单栏的「维护建议」共用这张复核页。保留原因、数据位置与定时设置按需展开，Codex 归档管理可从会话库进入。

| 新增操作 | 怎么用 |
| --- | --- |
| 导入缓存规则 | 到「规则与定时复查 → 自定义缓存规则」存储 YAML 示例，填入产品和缓存目录。先查看匹配结果、占用与文件指纹，再决定是否启用。桌面、CLI、MCP 和每日复查共用规则。只统计与可复核两种模式可选。[格式与路径范围](https://github.com/feichai0017/luma-mac/blob/v0.14.0/docs/maintenance-rules.md) |
| 回收 Git 工作树和依赖 | 在「产物清理 → 工作树」选择项目。符合条件时可单独复核 Git 忽略的 `node_modules`，也可将干净、已合并且无占用的关联工作树及其登记一并移至废纸篓。分支保留，工作树可在原仓库的「待放回的工作树」中恢复。合并判断基于本地保存的远端引用。 |
| 导入托管 CPA 账号 | 在栖光启动的 CPA 中选择 Codex 或 Antigravity 的标准导出 JSON。可一次预览最多 32 份，区分重复和身份冲突，选中后导入，失败项可单独重试。 |
| 查看另一台 Mac 的额度 | 在远端的「账户与配额 → 另一台 Mac 的额度」允许共享，再从本机通过 SSH 查看匿名计量及观测时间。远端需安装栖光 Cask，开启远程登录，并已配好主机信任和免交互认证。 |

「解读这次检查」会显示规则摘要。支持中文且 Apple Intelligence 模型就绪的 macOS 26 及以上可直接用系统模型生成说明，其他 Mac 也可使用已安装的本机 Ollama 模型。只传入产品 ID、可复核字节、受保护项数及统计不完整项数，模型返回文本；文件操作由用户在原生窗口确认。

本机 stdio MCP 现有 **13 个只读工具和 3 个提示**。`luma_cleanup_review` 会引导客户端查询可复核范围、打开本机确认页，并以候选标识调用新增的 `luma_cleanup_result`；另外两个提示分别用于项目检查和 Agent 健康。旧链接打开后会重读磁盘，候选变化时需重新核对，确认移动后可复制实际回执编号。回执只反映已记录的操作，清空废纸篓后才会释放相应空间。[命令与回执说明](https://github.com/feichai0017/luma-mac/blob/v0.14.0/docs/agent-artifacts.md)

适用于 Apple Silicon、macOS 14 及以上。构建 16 使用本地签名，尚未经 Apple 公证。[下载 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.14.0/Luma-0.14.0-macOS-arm64.dmg) · [校验 SHA-256](https://github.com/feichai0017/luma-mac/releases/download/v0.14.0/SHA256SUMS) · [产品覆盖与差异](https://github.com/feichai0017/luma-mac/blob/v0.14.0/docs/agent-maintenance-comparison.md)

已通过 Homebrew Cask 安装的用户可在终端更新。

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```
