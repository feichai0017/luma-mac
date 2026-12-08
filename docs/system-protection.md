# 系统执行防护

在「工具箱 → 恶意软件检查」查看系统执行防护。所有桌面包都有 Gatekeeper 单应用评估、ClamAV 扫描、下载目录检查和启动项变化监测。含获批系统扩展的 Developer ID 版本还提供执行授权拦截。

## 本地签名库

检测到 ClamAV 时，页面从本地 daily.cvd 或 daily.cld 的 512 字节头读取版本、签名数和构建日期。扫描时的签名验证由 ClamAV 执行。安装提供 FreshClam 时，可选「联网检查并更新签名库」，使用现有配置运行一次更新，然后重新读取本地版本。更新操作沿用当前用户的网络、数据库目录和文件权限。[ClamAV 数据库格式](https://docs.clamav.net/manual/Signatures.html) · [FreshClam 配置](https://docs.clamav.net/manual/Usage/SignatureManagement.html)

## 启动项变化监测

在「工具箱 → 恶意软件检查」开启「启动项变化监测」。首次检查为每个可读目录建立基线。此后栖光在运行时每 5 分钟比较一次，也可以点「立即检查」。关闭主窗后，菜单栏进程会继续检查，下次启动会与上次的基线比较。系统通知需要单独开启。

监测范围是 `~/Library/LaunchAgents`、`/Library/LaunchAgents` 和 `/Library/LaunchDaemons` 顶层的 plist。页面记录文件的新增、内容变更、移除和无法核对内容的变化，可以在 Finder 中定位仍存在的项目。增加或更改启动配置也可能来自正常的安装和更新。每两次采样之间短暂出现又消失的文件、现代应用内嵌登录项以及所指向的程序本体位于覆盖范围之外。

栖光在后台读取普通文件，用 SHA-256 比较内容。同次运行中，文件身份、大小和状态更改时间一致时复用摘要，无需重读文件。每个目录最多检查 4096 个条目、512 个 plist、单文件 256 KiB、合计 8 MiB。使用文件描述符读取，跳过符号链接、多硬链接、离线和过大文件。文件不可读时保留已有摘要。目录检查不完整时沿用上一次基线，并在页面列出原因。摘要、文件名和最近 50 条变化保存在当前用户的栖光偏好中。关闭监测会清除这些数据。配置正文、参数和环境变量不会保存，启动项本身也保持原样。

用 `bash Scripts/test-launch-item-watch.sh` 在临时目录检查新建、修改、移除、符号链接、采集上限、重启和关闭监测。CleanMyMac 的产品对照项参见[后台健康监测说明](https://macpaw.com/support/cleanmymac/knowledgebase/cleanmymac-processes)。

## 获授权版本如何工作

1. 从系统的 `/Applications` 打开栖光，请求启用扩展，按 macOS 提示批准并为扩展授予完全磁盘访问权限。页面分别显示 macOS 登记状态、与扩展的实时连接、已应答和已阻止的执行授权次数。只有扩展已成功订阅 Endpoint Security 事件且返回了心跳，页面才显示监听已连接。[Apple 的安装示例](https://developer.apple.com/documentation/endpointsecurity/monitoring-system-events-with-endpoint-security)
2. 要持续检查，在页面开启「持续检查我启动的未签名和临时签名程序」。扩展订阅系统 `NOTIFY_EXEC`，将当前用户自己拥有、符合条件的程序交给非特权栖光进程调用本机 ClamAV。首次执行后完成扫描，确认命中时阻止后续同一文件的执行。也可以手动选择单个 Mach-O 程序做同样的检查。
3. 栖光和扩展通过相互验证代码签名的 XPC 传递只读文件描述符与 SHA-256。两端检查属主、文件身份、修改时间与格式。只有本机 ClamAV 单文件扫描明确报告一个命中，扩展独立重算摘要一致，才纳入内存规则表。没有规则的程序继续使用 macOS 原有的执行策略。
4. `AUTH_EXEC` 回调只在内存中匹配已证实的文件身份，使用不阻塞的锁、时限检查和无缓存应答。回调不启动 ClamAV，也不读文件、写磁盘或访问网络。Apple 平台程序、其他用户的程序、特权文件、符号链接、共享硬链接与超出 128 MiB 的文件不会加入规则。本版拦截目标是原生 Mach-O 文件，不覆盖脚本解释器、动态加载库或所有首次执行的程序。
5. 持续检查默认关闭，用户可随时关停。受保护的扩展按用户隔离短时事件队列，每个用户最多 8 个候查文件。客户端每 8 秒主动领取，65 秒没有续期后队列过期。只记录文件路径与身份，不采集命令参数、环境变量、会话或文件正文。重复事件去重，队列溢出明示。没有运行且启用了持续检查的栖光客户端时，扩展仍可按已有规则应答执行请求。
6. 「清除我的规则」清除当前用户的阻止规则。「停用扩展」向 macOS 请求停用。规则及系统级计数在扩展进程退出时消失；若再次启动，应重新扫描需阻止的文件。本地下载监控与系统扩展分开启停。

## 构建与签名

扩展源码在 `SystemProtection/`。常规的本地签名包保留系统策略评估，页面会说明该包缺少获授权扩展。Apple 颁发的 Endpoint Security entitlement、明确绑定 App ID 的发行描述文件和匹配的 Developer ID Application 身份均由发行团队提供。[Endpoint Security entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.endpoint-security.client) · [System Extension entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.system-extension.install)

在已有 Developer ID 和公证环境中，将 `LUMA_ES_HOST_PROFILE` 与 `LUMA_ES_EXTENSION_PROFILE` 分别设为本机描述文件的绝对路径，再运行 `bash Scripts/build-public.sh`。宿主 ID 是 `org.lumaworkbench.DailyMac`，需要 `com.apple.developer.system-extension.install`。扩展 ID 是 `org.lumaworkbench.DailyMac.Endpoint`，需要 Apple 发放的 `com.apple.developer.endpoint-security.client`。两个目标使用同一团队。打包脚本校验 App ID、证书指纹、有效期、发行类型和权限，按宿主架构编译扩展，先签扩展再签宿主，公证流程随后执行。

## 验证

`bash Scripts/test-system-protection.sh` 用实际 SDK 构建扩展，并通过匿名 XPC 在临时目录验证宿主 Swift 协议与 Objective-C 实现、文件描述符传送、SHA-256、身份匹配、队列与清除规则。测试还验证不完整或不匹配的签名配置会被拒绝。此测试使用模拟授权事件。发行验收还需要在有获批身份和描述文件的 Mac 上激活、公证并通过一次真实内核授权事件验证。直接下载的临时签名版不具备该授权。

获授权并运行的扩展在「系统执行防护」中提供「实测执行拦截」。栖光把发行团队签名的无操作测试程序复制到新的私有临时目录，先验证正常退出，然后登记仅匹配该文件身份的三秒规则，验证 macOS 拒绝启动及规则到期后恢复执行。扩展负责释放规则，即使宿主中途退出也会到期。公开临时签名版无法运行此内核测试。
