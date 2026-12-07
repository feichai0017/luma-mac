# 下载、Homebrew 和发布

GitHub Releases 和 Homebrew 使用同一个应用 ZIP。当前 Cask 面向 macOS 14 及以上版本的 Apple Silicon Mac。

## 安装

从 [GitHub Releases](https://github.com/feichai0017/luma-mac/releases) 下载对应版本的 `Luma-X.Y.Z-macOS-arm64.zip`，在 Finder 解压后将 `Luma.app` 移入「应用程序」。也可以通过这个仓库的自有 Homebrew tap 安装。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --cask feichai0017/luma-mac/luma-mac
```

显式 URL 告诉 Homebrew 使用源码仓库。后续用 `brew upgrade --cask feichai0017/luma-mac/luma-mac` 更新。Homebrew 6 及以上版本支持用全限定名称授权单个 Cask。[Homebrew tap 文档](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap) · [Homebrew tap 信任机制](https://docs.brew.sh/Tap-Trust)

Cask 安装的命令是 `luma-mac-cli`。源码 Formula 的 `luma-mac` 也支持 `toolbox`、`agent` 和 `mcp` 子命令，可直接用于终端或 MCP 客户端。

0.5.0 的桌面 ZIP 采用临时签名，首次打开经网络下载的应用时，macOS Gatekeeper 可能阻止运行。Homebrew 部署应用后，macOS 仍会按相同策略检查它。需要 Developer ID 发行签名的用户可等待带有 Apple 公证的版本，或从源码构建供本机使用。送审 Homebrew 官方 Cask 目录还需通过其 Gatekeeper 验收。[Homebrew 官方收录条件](https://docs.brew.sh/Acceptable-Casks) · [Apple 的 macOS 软件分发与公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## 发布一个版本

1. 更新包的版本号，执行 `bash Scripts/build-public.sh` 生成公开构建。用 release notes 注明支持的 macOS、架构和签名状态。若发布 Developer ID 版本，请先完成下节的签名、公证和装订，再使用最终 ZIP。
2. 在 macOS 上运行校验工具，用准备上传的同一份文件生成 Cask 的版本与 SHA-256。用源码仓库中的版本号替换示例值。

   ```sh
   version=0.5.0
   asset="dist/Luma-${version}-macOS-arm64.zip"
   python3 Scripts/release-asset.py --update-cask "$asset"
   python3 Scripts/release-asset.py "$asset"
   ```

3. 审阅 Cask 修改及版本源码，提交到默认分支，在这次提交上创建并推送 `vX.Y.Z` 标签。准备面向用户的版本说明文件；在源码目录中使用具有项目发行权限的 GitHub 账号发布。

   ```sh
   bash Scripts/publish-release.sh "$asset" /path/to/release-notes.md
   ```

发布脚本核对远程标签的 Cask，上传已经验证的 ZIP 与 `SHA256SUMS`，再下载公开资产按字节比对。发布完成后保留该标签及资产；签名、更正和重新打包都会改变校验值，应使用新版本号。GitHub CLI 在上传资产后发布 Release，仓库管理员可按需开启不可变发行设置。[GitHub CLI 的 Release 创建流程](https://cli.github.com/manual/gh_release_create)

## Developer ID 发行

从 Apple Developer Program 获取 **Developer ID Application** 签名身份。需要自动化 Apple 邮件的宿主应保留 `com.apple.security.automation.apple-events` entitlement。内置工具箱链接到栖光主程序，系统按栖光的身份处理文件访问和自动化授权。查看最终包内的签名以确认权限。

构建脚本支持环境变量 `LUMA_DEVELOPER_ID`（签名身份）和 `LUMA_NOTARY_PROFILE`（钥匙串中的公证凭据配置名）。同时设置两者后，运行 `bash Scripts/build-public.sh` 会签名应用，提交 Apple 公证、装订票据，再解压校验发行包。

对 `Luma.app` 启用 hardened runtime，以 Developer ID 签名并附安全时间戳。若构建包含获批的 Endpoint Security 扩展，应先使用对应的授权和描述文件签名扩展。将应用打成 ZIP，使用 `xcrun notarytool submit … --keychain-profile … --wait` 提交到 Apple。状态为 `Accepted` 后对应用运行 `xcrun stapler staple …/Luma.app`，重新用 `ditto -c -k --keepParent` 生成最终 ZIP。使用下面的命令核验最终的应用签名、已装订票据和 Gatekeeper 结果，再更新 Cask。

```sh
python3 Scripts/release-asset.py --require-notarization --update-cask "$asset"
```

上述流程用于 GitHub 和自有 Homebrew tap 的桌面版。提交 Mac App Store 使用商店专用构建、沙盒、App Store 分发证书和 App Store Connect 审核。[Apple Developer ID](https://developer.apple.com/developer-id/) · [Mac App Store](https://developer.apple.com/macos/distribution/)

## 用 Homebrew 从源码安装

Apple Silicon Mac 可通过同一个 tap 在本机编译。先安装完整 Xcode、打开一次完成组件设置，并在 Xcode 的 Locations 中选择命令行工具。Formula 要求 macOS 14 或更新和 Xcode 16 或更新；所选 Xcode 的系统要求也必须满足。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --build-from-source feichai0017/luma-mac/luma-mac-source
brew test feichai0017/luma-mac/luma-mac-source
luma-mac
```

Formula 按 Git 标签和完整提交号获取源码，在本机编译宿主及内置工具箱，生成临时签名。应用保存在 `$(brew --prefix luma-mac-source)/libexec/Luma.app`，由 Homebrew 管理。这个路径可与个人「应用程序」文件夹中的栖光并存；`luma-mac` 命令打开 Homebrew 版本。升级使用 `brew upgrade --build-from-source feichai0017/luma-mac/luma-mac-source`。此流程无需更改 Gatekeeper 设置。
