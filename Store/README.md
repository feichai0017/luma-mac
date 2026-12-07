# Mac App Store 沙盒版

`Store/LumaStore.xcodeproj` 是 macOS 14+ 的独立原生应用工程。用户通过系统文件选择器授权单个本地文件夹，栖光按大小、修改日期和内容展示大文件、旧文件和重复项，可在 Finder 定位相应文件。扫描在后台进行，允许取消。窗口中可以开启菜单栏面板，查看磁盘可用容量和本次分析摘要。

「账户与配额」可按用户选择查询服务商 API 并为每份档案维护独立网页登录。「云端回收」支持以自有令牌连接 Google Drive、OneDrive 和 Dropbox，逐项确认回收或恢复。

这个版本请求 App Sandbox、出站网络及用户选择文件的只读权限。文件夹授权仅覆盖本次扫描。实际比较重复文件前会核验身份、跳过符号链接和云端占位。仓库的全功能版另包含邮件自动化、Agent 会话目录和 PureMac 工具箱，商店构建的输入文件由独立 Xcode target 明确列出。商店截图与描述应使用这个 target 的真实界面。[App Sandbox](https://developer.apple.com/documentation/security/app-sandbox) · [Apple 审核指南第 2.4.5 节](https://developer.apple.com/app-store/review/guidelines/#hardware-compatibility)

## 本地验证

在已安装完整 Xcode 的 Mac 上从仓库根目录运行 `bash Store/verify.sh`。脚本生成临时签名的 Release archive，核验签名、沙盒文件与网络权限、图标和隐私清单。设置 LUMA_STORE_ARCHIVE_PATH 为尚不存在的绝对路径，可保留已验收的 xcarchive。额外的测试构建会比较容器内两个合成文件，并确认未经过文件选择器授权的外部测试文件无法读取。测试入口只在专用编译条件下存在。

## 由团队签名并上架

1. 使用已加入 Apple Developer Program 的团队，在 Certificates, Identifiers & Profiles 注册可用的 macOS App ID。本工程暂设 `org.lumaworkbench.DailyMac.Store`，由团队确认其可注册性，必要时修改 `Store/Store.xcconfig` 中的标识。在 Xcode 的 Signing & Capabilities 为 LumaStore 选择该团队。签名时保留 App Sandbox 与 User Selected File 的 Read Only 设置。
2. 在 App Store Connect 创建 macOS 应用记录，选择相同 Bundle ID，填写可用显示名称、主要语言与 SKU。提交下一次构建前递增 `CURRENT_PROJECT_VERSION`。从共享 scheme `LumaStore` 选择 **Any Mac → Product → Archive**。
3. 在 Organizer 使用 **Distribute App → App Store Connect → Upload**，由团队配置 Apple Distribution 签名和 App Store provisioning profile。上传后的 build 处理完毕，可用于 TestFlight 或选入商店版本。临时签名的验证归档仅用于本机验收。[上传构建](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)
4. 填写商店描述、类别、年龄分级、价格与可用地区、合规问题及审核联系人。截取本版本的窗口图像。隐私答卷应与所选版本的行为一致，隐私政策和支持页面须对审核人员公开可访问。审核说明可请审核员建立两个相同文本文件，通过「选择文件夹」分析，再在菜单栏查看摘要。[商店隐私政策](https://github.com/feichai0017/luma-mac/blob/main/docs/store-privacy.md) · [支持](https://github.com/feichai0017/luma-mac/issues) · [提交审核](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app-for-review/)

Xcode 工程未固定任何团队或签名证书。仓库不包含开发者凭据。Apple 团队资产、App Store Connect 记录、上传、TestFlight 与审核是不同于本机归档的发布环节。

## 发行包及上传

在 Xcode 登录已获准管理该应用的团队、注册商店 Bundle ID 并建立 App Store Connect 记录后，可使用同一脚本导出已签名的安装包或上传构建。输出目录须为新目录。团队签名和描述文件由 Xcode 管理，上传不会自动送审。

```sh
LUMA_STORE_TEAM=YOUR_TEAM_ID bash Store/distribute.sh --export /path/to/new-store-export
LUMA_STORE_TEAM=YOUR_TEAM_ID bash Store/distribute.sh --upload /path/to/new-store-upload
```

中英文产品说明、真实沙盒界面截图及重现方法见[商店素材](Presentation/)。
