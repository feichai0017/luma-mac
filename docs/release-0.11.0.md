# 栖光 Luma 0.11.0

「日常总览」的侧栏和工作区换上了 macOS 原生毛玻璃，图标、文字和磁盘读数都绘制在材质上方。macOS 26 及以上的搜索和导航控件使用 Liquid Glass。

- 首页光环会回应指针，扫描时的光带跟随实际检查进度。磁盘仪表可以在已用与可用空间之间切换，同时显示百分比和容量。
- 三张工作区卡片显示各自的键盘快捷键。可以在「编辑入口」里替换卡片，或交换已有入口的位置。
- 「最近检查」会从本机历史恢复上次完成扫描的时间、位置数和缓存占用。点击可回看整理活动，刚完成的扫描可以直接打开明细。
- 开启系统的「减少动态效果」后，悬停位移和扫描光带会停用，百分比继续更新。「降低透明度」会把窗口切换为实色背景。

![栖光日常总览，包含空间扫描、磁盘仪表和工作区快捷入口](https://raw.githubusercontent.com/feichai0017/luma-mac/v0.11.0/docs/overview.jpg)

适用于 Apple Silicon、macOS 14 及以上。构建 13 使用本地签名，尚未经 Apple 公证。GitHub 与 Homebrew Cask 使用同一个磁盘映像。[下载 DMG](https://github.com/feichai0017/luma-mac/releases/download/v0.11.0/Luma-0.11.0-macOS-arm64.dmg) · [SHA-256 校验](https://github.com/feichai0017/luma-mac/releases/download/v0.11.0/SHA256SUMS)

已通过 Homebrew 安装的用户可运行以下命令。

```sh
brew update
brew upgrade --cask feichai0017/luma-mac/luma-mac
```
