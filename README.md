# 栖光 · Luma

An open-source macOS utility for storage cleanup, menu-bar monitoring, and local coding-agent usage.

栖光是面向 macOS 的开源日常管家。单击菜单栏的四角星即可查看 CPU、内存、可用磁盘、电量、网络和 Agent 用量，也可以直接扫描空间。关闭主窗口后四角星继续可用。在面板右下角点「退出栖光」可退出进程，左下角可选择登录时启动。

<details>
<summary>栖光的原创主视觉</summary>

<img src="Sources/DailyMac/Resources/Art.png" alt="紫色极光玻璃环" width="620">

</details>

## 安装

| 渠道 | 安装方式 |
| --- | --- |
| GitHub Releases | 在 [正式发布页](https://github.com/feichai0017/luma-mac/releases) 下载 Apple Silicon 压缩包，解压后将 `Luma.app` 移入「应用程序」。运行环境为 macOS 14 或更新版本。 |
| Homebrew | 通过项目 tap 安装。源码 Formula 用本机 Xcode 编译，预编译 Cask 下载 GitHub Release 并校验 SHA-256。 |
| Mac App Store | 仓库中的 [Store 版](Store/) 使用独立的沙盒工程，可分析用户选定的目录。商店版仍待开发者签名、提交与 Apple 审核。 |

在 Apple Silicon Mac 上安装完整 Xcode 16 或更新版本后，可用 Homebrew 从已发布的源码构建并打开栖光。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --build-from-source feichai0017/luma-mac/luma-mac-source
luma-mac
```

要安装预编译包，可在添加同一 tap 后运行 `brew install --cask feichai0017/luma-mac/luma-mac`。v0.2.0 预编译包采用本地签名，尚未经 Apple 公证。本机测试中下载和安装成功，Gatekeeper 的首次打开评估拒绝了该包。

## 日常使用

- 「空间清理」显示应用和开发工具的缓存、Agent 临时产物及其路径。默认空选。预览时，标为可移动的下载缓存可在确认后送入废纸篓，操作前会复核目录身份。进入废纸篓后仍占用磁盘，可从 Finder 放回。
- 「Agent 用量」支持 Codex、Claude Code 和 DeepSeek Harness。Codex 和 Claude Code 的数据来自最近七天、每种最多十二份日志的可读样本，优先按可去重的调用统计。Harness 从本地会话投影读取累计 token，跳过继承历史以避免重复。不同统计区间在界面分别标注。Antigravity 和 OpenCode 提供安装或本地数据识别。
- 「文件与应用」可检查应用包和关联文件，在选定目录查看大文件、旧文件、内容相同的副本，再选择要移动的项目。重复文件操作会重新比对选定副本和保留副本。
- 「工具箱」提供搜索和收藏。系统清理、残留、空间浏览、相似照片、备份和定期清理等入口会进入随包编译的 PureMac 原生窗口。工具箱有自己的偏好、操作确认及结果收据，定期扫描和自动清理分别启用，计划任务需要工具箱运行。
- 邮件审阅使用 Apple 邮件，需由用户连接并批准 macOS 自动化权限。云盘本地副本通过 File Provider 或 iCloud 元数据展示，iCloud 操作会核对上传及冲突状态。远端浏览使用用户已配置的 rclone。浏览器扩展从应用中导出并由用户加载。ClamAV 文件检查与可选下载保护需要本机的程序和病毒库。下载保护默认关闭，启用后检查下载目录顶层新完成的普通文件。

键盘快捷键 ⌘1 至 ⌘5 切换主窗口五个页面。打开「减少动态效果」后，侧栏与扫描效果会简化。各模块范围和已知差异见 [功能对照](FEATURES.md)。

## 构建

发布包要求 macOS 14 或更新版本。完整构建需要 Xcode 和其 macOS SDK，固定版本的 PureMac 源码、浏览器扩展和视觉资源均已随附。当前发布的二进制为 Apple Silicon 架构。

```sh
bash Scripts/build-app.sh
open dist/Luma.app
```

脚本先编译栖光，再构建内置工具箱，分别本地签名，最后验证并生成 `dist/Luma.zip`。个人使用可将解压后的应用放入自己的 Applications 文件夹。构建公开压缩包及 Developer ID 签名和公证的步骤见 [发布说明](docs/distribution.md)。`swift run Luma` 仅启动 SwiftPM 宿主，完整工具箱请使用打包脚本。

## 验证

```sh
for test in Scripts/test-*.sh; do bash "$test" || exit 1; done
node Tests/Smoke/BrowserSmoke.cjs
dist/Luma.app/Contents/MacOS/Luma --check-menu-lifecycle
dist/Luma.app/Contents/MacOS/Luma --check-tool-route
```

两个原生检查分别验证关闭窗口后菜单栏可用、以及打开内置工具的目标页面。独立测试使用临时文件、模拟邮箱、云盘和进程输出。涉及真实数据的移动、邮件、云端和恶意软件处置不属于自动验收流程。

## 开源来源

栖光宿主和浏览器扩展采用 [MIT 许可证](LICENSE)。桌面工具箱来自 [PureMac v3.4.0](https://github.com/momenbasel/PureMac/releases/tag/v3.4.0)，上游提交为 `944b7a6d27f2fc74c8afd9c5e082b3a5145f0668`。上游代码和许可证保存在 [Vendor/PureMac](Vendor/PureMac)，集成修改见 [来源说明](Vendor/PureMac/LUMA-INTEGRATION.md)。
