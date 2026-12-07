# Mac App Store 沙盒版

`Store/LumaStore.xcodeproj` 是 macOS 14+ 的独立原生应用工程。用户通过系统文件选择器授权单个本地文件夹，栖光按大小、修改日期和内容展示大文件、旧文件和重复项，可在 Finder 定位相应文件。扫描在后台进行，允许取消。扫描完成后，点击大文件、旧文件或重复文件的数量可直接查看相应结果，类型切换遵循系统「减少动态效果」设置。窗口中可以开启菜单栏面板，查看磁盘可用容量和本次分析摘要。

「账户与配额」可按用户选择查询服务商 API 并为每份档案维护独立网页登录。「云端回收」支持以自有令牌连接 Google Drive、OneDrive 和 Dropbox，逐项确认回收或恢复。

这个版本请求 App Sandbox、出站网络及用户选择文件的只读权限。文件夹授权仅覆盖本次扫描。实际比较重复文件前会核验身份、跳过符号链接和云端占位。仓库的全功能版另包含邮件自动化、Agent 会话目录和 PureMac 工具箱，商店构建的输入文件由独立 Xcode target 明确列出。商店截图与描述应使用这个 target 的真实界面。[App Sandbox](https://developer.apple.com/documentation/security/app-sandbox) · [Apple 审核指南第 2.4.5 节](https://developer.apple.com/app-store/review/guidelines/#hardware-compatibility)

## 本地验证

在已安装完整 Xcode 的 Mac 上从仓库根目录运行 `bash Store/verify.sh`。脚本生成临时签名的 Release archive，核验签名、沙盒文件与网络权限、图标和隐私清单。设置 LUMA_STORE_ARCHIVE_PATH 为尚不存在的绝对路径，可保留已验收的 xcarchive。额外的测试构建会比较容器内两个合成文件，并确认未经过文件选择器授权的外部测试文件无法读取。测试入口只在专用编译条件下存在。

## 首次申请开发者会员

个人独立发布可以用已开启双重认证的 Apple 账户，选择个人注册并填写法定姓名。用户会在商店的销售商栏看到这个姓名。若希望以公司名义发布，请用有签约权的组织代表注册，准备组织法定名称、D‑U‑N‑S 编号（政府机构例外）、工作域名邮箱和公开网站。身份核验后由本人或组织代表签署协议并支付会费。Apple 列出的标准年费为 99 美元，实际价格以所在地区注册页面为准。[Apple 注册入口和所需材料](https://developer.apple.com/programs/enroll/)

## 由团队签名并上架

1. 选择已加入 Apple Developer Program 的个人或组织团队。由 Account Holder 核对并签署 Apple 当前要求的协议。团队在 Certificates, Identifiers & Profiles 注册显式 App ID。当前工程使用 `org.lumaworkbench.DailyMac.Store`，如需更换请在首次上传前修改 `Store/Store.xcconfig`。在 Xcode → Settings → Accounts 登录，在 LumaStore → Signing & Capabilities 选择该团队和自动签名。[Apple 开发者计划](https://developer.apple.com/programs/whats-included/) · [注册 App ID](https://developer.apple.com/help/account/identifiers/register-an-app-id/)
2. 以 Account Holder、Admin 或 App Manager 身份进入 App Store Connect → Apps → ＋ → New App。选择 macOS，核对名称可用性，主要语言选简体中文，选择与 Xcode 相同的 Bundle ID，并设置团队内唯一的 SKU。工程当前版本是 `0.5.0`，构建号是 `7`。同一构建号如已上传过，请先递增。[创建应用记录](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/)
3. 在 Xcode 的 LumaStore scheme 选 Any Mac → Product → Archive。在 Organizer 选择 Distribute App → App Store Connect → Upload。使用团队的分发签名和描述文件，等待 Apple 处理上传的 build。团队可先用 TestFlight 验证实际签名后的钥匙串、云盘授权与菜单栏体验。[上传构建](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)
4. 在商店版本页面选择处理完成的 build，填入描述、关键词、类别、截图、定价与地区、年龄分级、出口合规及审核联系人。仓库提供中英文产品文案和两张 1440 × 900 的沙盒版实拍图。填写公开支持 URL 和隐私政策 URL，在 App Privacy 核对本版本、本地存储和所连接服务的数据处理方式后发布答卷。应用的「帮助」菜单可打开同一份隐私政策。[产品页素材](Presentation/) · [隐私政策](https://github.com/feichai0017/luma-mac/blob/main/docs/store-privacy.md) · [支持](https://github.com/feichai0017/luma-mac/issues) · [Apple 隐私答卷指引](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/)
5. 在 App Review Information 提供有效联系方式和复现说明。审核员可创建两个内容相同的临时文件，打开「文件空间 → 选择文件夹 → 重复文件」，或在「账户与配额」试用手动记录。对于需要第三方凭证的功能，由团队在审核的私密字段提供可用的测试账号和含示例文件的云盘，或与 Apple 确认合适的完整演示方式。选择 **Add for Review**，在草稿提交中点击 **Submit for Review**。审批后按所选发布方式上线。[App Review 2.1](https://developer.apple.com/app-store/review/guidelines/#app-completeness) · [提交审核](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app)

## 发行包及上传

在 Xcode 登录已获准管理该应用的团队、注册商店 Bundle ID 并建立 App Store Connect 记录后，可使用同一脚本导出已签名的安装包或上传构建。输出目录须为新目录。团队签名和描述文件由 Xcode 管理，上传不会自动送审。

```sh
LUMA_STORE_TEAM=YOUR_TEAM_ID bash Store/distribute.sh --export /path/to/new-store-export
LUMA_STORE_TEAM=YOUR_TEAM_ID bash Store/distribute.sh --upload /path/to/new-store-upload
```

中英文产品说明、真实沙盒界面截图及重现方法见[商店素材](Presentation/)。
