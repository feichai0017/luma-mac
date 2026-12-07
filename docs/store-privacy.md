# 栖光 Mac App Store 版隐私说明

适用版本为 0.5.0，更新于 2026 年 12 月 7 日。

文件夹分析在 Mac 上完成。你通过系统选择器指定目录后，栖光读取文件名、大小、时间及查重所需的内容，结果保留在当前会话。菜单栏偏好、账号显示名和最近一次用量记录保存在本机。

你连接 AI 或云盘账号时，栖光直接向该服务商发送你授权的请求。API 密钥和选择保存的云盘令牌存放在本机钥匙串。账号独立网页登录由 WebKit 保存会话，网页受相应服务商的隐私政策约束。已启用定时刷新的账户会在应用运行期间访问其计量接口。移除 AI 档案会清除其本地计量记录、专属密钥与网页数据。

云端回收或恢复按你确认的文件执行。栖光在本机保留操作状态、文件名称及服务商返回的标识，用于恢复和核对结果。你可以断开云盘、移除保存的令牌，并在服务商处撤销授权。云盘自己的回收站保留期限仍适用。操作收据保留在本机，断开连接会结束访问，保留收据供日后恢复。需要清除收据时，先在服务商处确认待恢复的文件，退出栖光，然后移除商店版沙盒中的 `Library/Application Support/Luma/CloudRecovery/receipts.json`。移除后会失去栖光依赖这些收据的恢复记录。

栖光开发者不接收你的文件、账号令牌、用量或收据。应用没有广告、追踪 SDK 或开发者运营的数据服务。公开反馈中请省略令牌和私人路径。[项目支持](https://github.com/feichai0017/luma-mac/issues)

## English

Luma 0.5.0 analyzes folders you select on your Mac. Folder names, sizes, dates and duplicate comparisons are processed locally. Account labels, usage snapshots, preferences and recovery receipts are stored on your Mac.

Connecting an AI or cloud account sends requests directly to the provider you authorize. Credentials you save use macOS Keychain. Each account's embedded web session has its own WebKit data store. If you opt into periodic refresh, Luma contacts the selected billing or quota API while running. Removing an AI profile removes its local metrics, dedicated key and web session.

Luma requests cloud trash or restore operations for files you confirm and records the provider's file identifiers, names and operation state locally for recovery. You can disconnect the cloud account, remove its stored token or revoke authorization at the provider. Provider retention periods apply. Disconnecting leaves local receipts available for recovery. To clear them, confirm outstanding recoveries with your provider, quit Luma and remove `Library/Application Support/Luma/CloudRecovery/receipts.json` from the Store app’s sandbox data directory. This removes the recovery history that Luma uses.

Luma has no developer-operated data collection service, ad SDK or tracking. For questions, use [project support](https://github.com/feichai0017/luma-mac/issues).
