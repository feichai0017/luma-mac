# 栖光 Luma 0.12.0

工具箱、AI 工作区和菜单栏面板沿用首页的原生玻璃材质。三个区域都会跟随系统的「降低透明度」和「减少动态效果」设置。

- 工具箱的分类和搜索框固定在顶部。卡片会回应悬停和按压，打开工具后可在同一窗口返回原来的分类和搜索结果。
- AI 工作区的用量、工具调用、项目成本、会话、产物和账户页面统一了卡片。用量图可以悬停查看当天的明细，点击固定日期，或用左右方向键逐日查看。
- 菜单栏面板的磁盘仪表并排显示可用容量与比例。CPU 和内存卡片随采样更新；关闭面板后会停止面板采样。
- 首页光环已经在本机安装的应用上用真实指针验证。移入和在原画内移动时视差与反光会变化，移出后恢复原位。

![栖光工具箱](https://raw.githubusercontent.com/feichai0017/luma-mac/v0.12.0/docs/toolbox.jpg)

适用于 Apple Silicon、macOS 14 及以上。构建 14 使用本地签名，尚未经 Apple 公证。GitHub 和 Homebrew Cask 提供同一个安装包。[下载 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.12.0/Luma-0.12.0-macOS-arm64.dmg) · [SHA-256 校验](https://github.com/feichai0017/luma-mac/releases/download/v0.12.0/SHA256SUMS)

已通过 Homebrew 安装的用户可运行以下命令。

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```
