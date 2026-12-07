# 栖光 0.6.0

[下载 Apple Silicon 版 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.6.0/Luma-0.6.0-macOS-arm64.dmg)。支持 macOS 14 及以上。打开映像，将 Luma 拖入「应用程序」。同页提供 SHA256SUMS。

- **空间增长排行**可以回答「这周哪个项目又长大了」。在总览按 ⇧⌘G 添加项目或启用 Agent 观察。首次测量建立基线，有后续采样后可比较近 7、30 天并查看趋势。
- **清理恢复**为 Agent 缓存与选中的项目构建归档保存回收记录。按 ⇧⌘R 可在重开栖光后逐项放回。原路径已占用时会提示，废纸篓清空后无法恢复。
- **项目成本**按工作目录和 Git 工作树合并 Codex、Claude Code、OpenCode 记录。按 ⇧⌘P 可以查看账本金额、费率估算、未定价记录，或设置项目月预算。
- **Agent 工作区**新增按项目查会话、定位和高亮匹配内容、导出 Markdown、从菜单栏恢复最近会话，以及为不同账户分别显示菜单栏指标。三个客户端可共用模型与费率模板，并保留各自的节点设置。支持从选定的 cc-switch 数据库导入静态配置，确认前可预览端点和模型。
- **Mac 工具箱**可以切换上游提供的语言和浅深外观，新增文稿旧版本和已知 Wi-Fi 审阅、网络质量检查、外置卷空间与内存压力提醒。总览加入三个项目入口，悬停、选中和页面切换的动效遵循系统的「减少动态效果」。

已经用项目 tap 安装的用户可运行以下命令。

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```

首次安装请按[安装说明](https://github.com/feichai0017/luma-mac/blob/v0.6.0/docs/distribution.md)添加 tap。桌面版使用本地签名，尚未经 Apple 公证，Gatekeeper 可能阻止首次打开。真实配额、云盘权限、系统扩展授权与各产品仍有的差异见[功能对照](https://github.com/feichai0017/luma-mac/blob/v0.6.0/FEATURES.md)。
