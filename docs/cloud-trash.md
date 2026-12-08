# 云端回收与恢复

在「工具箱 → 远端云盘 → 云端回收与恢复」连接云盘。打开文件夹、勾选文件、核对账号与文件 ID 后可以移入服务商的回收站；一次最多 100 个文件。该操作会同步到同一云盘的设备。保留期限由云盘和组织策略决定。

| 云盘 | 移入回收站 | 在栖光恢复 |
| --- | --- | --- |
| Google Drive | Drive v3 按 ID 重读文件，核对版本、父目录、操作能力，然后更新 `trashed`。回收与还原均要求服务返回 ETag，并发送 If-Match。 | 可在「回收站文件」中按页浏览，有权限的显式回收文件可以还原；也能按操作收据恢复。还原前检查原文件夹中的名称。 |
| OneDrive | Microsoft Graph 按 ID 删除到回收站，指定原来的 eTag；服务端拒绝已变化的项目。 | 个人账号通过 Graph restore 按 ID 恢复。本地收据提供原名称与父目录。工作和学校账号使用该租户的官方回收站；Graph 的这个 restore 接口仅支持个人版。 |
| Dropbox | delete_v2 用文件 ID 和 `parent_rev` 校验选中的版本。 | 从收据里的修订号恢复内容到唯一临时位置，再以 move_v2 放回原路径。路径碰撞时保留临时位置，并显示在收据中；移走同名文件后可以重试。 |

Google Drive v3 的版本检查与更新是两次请求。若服务未返回 ETag，栖光会停止；若版本在两次请求之间发生变化，服务端将通过 If-Match 拒绝更改。Dropbox 还原的文件可能获得新的对象 ID；收据记录服务确认的 ID。所有提供商的文件夹和快捷方式均不会由本页递归删除。

## 授权

桌面版支持系统浏览器与 PKCE。注册自己的桌面 OAuth 客户端，启用目标 API，将回调设置为界面显示的 `http://127.0.0.1:53687/luma-cloud-callback`。Google 可选桌面客户端，Microsoft 使用支持桌面重定向的「移动和桌面应用程序」，Dropbox 在应用设置内登记完整 Redirect URI 并启用所需作用域。身份由提供商返回的账号或 drive ID 确认，账号名称仅供显示。

- Google 浏览器授权请求 `drive`。已有 `drive.file` 令牌也可连接，仅能看到该客户端已获访问权的文件。
- OneDrive 的回收最低委托权限是 `Files.ReadWrite`，个人账号的应用内恢复需要 `Files.ReadWrite.All`。浏览器授权使用后者。
- Dropbox 需要 `account_info.read`、`files.metadata.read`、`files.content.read` 与 `files.content.write`。

桌面版和商店沙盒工程也可直接输入已有访问令牌。勾选保存后，令牌及浏览器登录时获得的可续期授权保存在本机钥匙串。在「使用已存授权」时会检查过期时间并尝试续期。选择「忘记授权」移除本机副本。rclone 的浏览与查重使用独立页面；回收流程不读取 rclone 密钥。

## 操作记录

操作将在网络请求前写入应用支持目录 `Luma/CloudRecovery/receipts.json`，每次网络操作使用跨进程锁。若连接中断，可以在同一账号的收据上「核对状态」。核对失败会保留待确认状态；单个 HTTP 404 不能证明对象已成功进入回收站。写入恢复目标前会检查冲突，目录过大或目录页无法核实时会停止。官网回收站始终可从当前账号页打开。

验收使用三家服务的确定性 HTTP 夹具和实际 macOS 回环回调，覆盖分页、过期或错误授权、同名冲突、条件写入、账号切换、重启恢复和中途中断。测试没有连接真实个人云盘。运行 `bash Scripts/test-cloud-trash.sh`；在允许使用本地端口的测试机上设置 `LUMA_TEST_CLOUD_OAUTH_LOOPBACK=1` 可同时验证 PKCE 与真实回调。

[Google Drive 回收与恢复](https://developers.google.com/workspace/drive/api/guides/delete) · [Microsoft Graph 回收](https://learn.microsoft.com/en-us/graph/api/driveitem-delete?view=graph-rest-1.0) · [Microsoft Graph 恢复及支持范围](https://learn.microsoft.com/en-us/graph/api/driveitem-restore?view=graph-rest-1.0) · [Dropbox 路由与数据结构](https://github.com/dropbox/dropbox-api-spec/blob/main/files.stone) · [Dropbox 修订恢复](https://docs.dropboxapi.com/dropbox-api/api-reference/user-endpoints/files/restore)

[Google 桌面 OAuth](https://developers.google.com/identity/protocols/oauth2/native-app) · [Microsoft 授权码与 PKCE](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow) · [Dropbox OAuth](https://developers.dropbox.com/oauth-guide)

使用一次性测试账号运行 `bash Scripts/verify-live-cloud.sh google`、`onedrive` 或 `dropbox` 可验收真实往返。令牌由终端隐藏输入。程序按随机名称创建一个空文件，仅对新建对象的 ID 执行身份复核、回收、恢复与元数据对比，之后把样本留在原位。OneDrive 要求支持应用内恢复的个人测试盘。


连接测试账号后，「验证恢复能力」会显示账号及将要创建的空文件名。确认后，栖光在云盘根目录创建一个随机命名的文件，按服务端 ID 与版本回收、恢复，再核对名称、位置及大小。空文件留在原位，收据可在「整理活动」及云盘页查看。Google Drive、Dropbox 和个人 OneDrive 支持此操作。工作或学校 OneDrive 使用租户回收站。
