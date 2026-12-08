# 下载、Homebrew 和发布

GitHub Releases 和 Homebrew Cask 使用同一个 DMG，适用于 macOS 14 及以上版本的 Apple Silicon Mac。

## 安装

从[最新 GitHub Release](https://github.com/feichai0017/luma-mac/releases/latest) 下载 `Luma-X.Y.Z-macOS-arm64.dmg`，双击打开，拖动 `Luma.app` 到旁边的「应用程序」文件夹，再推出磁盘映像。Homebrew 可以自动完成下载、SHA-256 核验和安装。在终端运行以下两行即可。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --cask feichai0017/luma-mac/luma-mac
```

显式 URL 告诉 Homebrew 使用源码仓库。后续用 `brew upgrade --cask feichai0017/luma-mac/luma-mac` 更新。Homebrew 6 及以上版本支持用全限定名称授权单个 Cask。[Homebrew tap 文档](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap) · [Homebrew tap 信任机制](https://docs.brew.sh/Tap-Trust)

Cask 安装的命令是 `luma-mac-cli`。源码 Formula 的 `luma-mac` 也支持 `toolbox`、`agent` 和 `mcp` 子命令，可直接用于终端或 MCP 客户端。

0.14.0（构建 16）的发行文件为 `Luma-0.14.0-macOS-arm64.dmg` 和 `SHA256SUMS`。从 DMG 安装后，请先把应用拖入「应用程序」再使用自动接入，方便客户端在下次启动时找到栖光。Cask 安装会为客户端提供可跨版本更新的命令路径。[本版发布说明](release-0.14.0.md)

应用采用临时签名。macOS Gatekeeper 可能阻止首次打开经网络下载的应用，Homebrew 安装同样受此检查。已安装完整 Xcode 的用户也可在本机从源码构建。[Apple 的 macOS 软件分发与公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## 发布一个版本

1. 更新应用版本，运行 `bash Scripts/build-public.sh` 生成应用 ZIP。发行说明中注明支持的 macOS、架构和签名状态。如果使用 Developer ID，先完成应用签名、公证和装订。
2. 用生成的 ZIP 打包 DMG。构建会核验原应用、挂载磁盘映像并检查其内容。在下面命令中替换实际版本号。DMG 生成一次，后续核验、上传和 Cask 均使用这一份文件。

   ```sh
   version=0.14.0
   archive="dist/Luma-${version}-macOS-arm64.zip"
   asset="dist/Luma-${version}-macOS-arm64.dmg"
   bash Scripts/build-dmg.sh "$archive" "$asset"
   python3 Scripts/release-asset.py --update-cask "$asset"
   python3 Scripts/release-asset.py "$asset"
   ```

3. 审阅 Cask 修改及版本源码，提交到默认分支，在这次提交上创建并推送 `vX.Y.Z` 标签。准备面向用户的版本说明文件；在源码目录中使用具有项目发行权限的 GitHub 账号发布。

   ```sh
   bash Scripts/publish-release.sh "$asset" /path/to/release-notes.md
   ```

发布脚本核对远程标签的 Cask，上传已经验证的 DMG 与 `SHA256SUMS`，再下载两个公开文件逐字节比对。0.5.0 的 DMG 是在原发行之后追加的，原标签、ZIP 和其 `SHA256SUMS` 仍然保留。该版本新映像的校验文件为 `Luma-0.5.0-macOS-arm64.dmg.sha256`。[GitHub CLI 的 Release 创建流程](https://cli.github.com/manual/gh_release_create)

## Developer ID 发行

从 Apple Developer Program 获取 **Developer ID Application** 签名身份。需要自动化 Apple 邮件的宿主应保留 `com.apple.security.automation.apple-events` entitlement。内置工具箱链接到栖光主程序，系统按栖光的身份处理文件访问和自动化授权。查看最终包内的签名以确认权限。

构建脚本支持环境变量 `LUMA_DEVELOPER_ID`（签名身份）和 `LUMA_NOTARY_PROFILE`（钥匙串中的公证凭据配置名）。同时设置两者后，运行 `bash Scripts/build-public.sh` 会签名应用，提交 Apple 公证、装订票据，再解压校验发行包。

对 `Luma.app` 启用 hardened runtime，以 Developer ID 签名并附安全时间戳。若构建包含获批的 Endpoint Security 扩展，应先使用对应的授权和描述文件签名扩展。将应用打成 ZIP，使用 `xcrun notarytool submit … --keychain-profile … --wait` 提交到 Apple。状态为 `Accepted` 后对应用运行 `xcrun stapler staple …/Luma.app`，重新用 `ditto -c -k --keepParent` 生成最终 ZIP。使用下面的命令核验最终的应用签名、已装订票据和 Gatekeeper 结果，再更新 Cask。

```sh
python3 Scripts/release-asset.py --require-notarization --update-cask "$asset"
```

上述流程用于 GitHub 和自有 Homebrew tap 的桌面版。[Apple Developer ID](https://developer.apple.com/developer-id/)

## 用 Homebrew 从源码安装

Apple Silicon Mac 可通过同一个 tap 在本机编译。先安装完整 Xcode、打开一次完成组件设置，并在 Xcode 的 Locations 中选择命令行工具。Formula 要求 macOS 14 或更新和 Xcode 16 或更新；所选 Xcode 的系统要求也必须满足。

```sh
brew tap feichai0017/luma-mac https://github.com/feichai0017/luma-mac.git
brew install --build-from-source feichai0017/luma-mac/luma-mac-source
brew test feichai0017/luma-mac/luma-mac-source
luma-mac
```

Formula 按 Git 标签和完整提交号获取源码，在本机编译宿主及内置工具箱，生成临时签名。应用保存在 `$(brew --prefix luma-mac-source)/libexec/Luma.app`，由 Homebrew 管理。这个路径可与个人「应用程序」文件夹中的栖光并存；`luma-mac` 命令打开 Homebrew 版本。升级使用 `brew upgrade --build-from-source feichai0017/luma-mac/luma-mac-source`。此流程无需更改 Gatekeeper 设置。
