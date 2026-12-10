# 连接 DeepSeek Harness 桌面版

在「Agent 接入 → DeepSeek Harness」选择「连接桌面版」。之后照常从 Dock 或访达打开 DeepSeek Harness 即可。已经打开的桌面版通常会自动加载扩展。待面板显示「已收到桌面响应」，即可在栖光查看是否已有登录身份。若一直没有响应，请先保存工作，再退出并重新打开 Harness。

桌面版和通过栖光启动的 Harness Web 各有独立授权；可以只连接其中一个。两边同时运行或登录不同账号时，「DeepSeek Harness 账号」分别列出桌面版和 Web 的状态。最近收到未登录响应、已配置但尚未收到响应、已有匿名账号是三种不同情况。90 秒内没有新响应时，栖光会隐藏过期的当前身份。

## 什么会计入用量

- 客户端通过官方 [DeepSeek 账号扩展接口](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/account.md) 报告身份。栖光在本地生成匿名标识，客户端身份变化后会重新核对。
- 每次请求仍以客户端完成的计量事件为准。只有通过 `deepseek-account` 路由且能与同一会话、事件序号、结算时间匹配的记录，才计入该账号。
- API Key 和其他服务商的请求可计入客户端用量，不会自动归给当前 DeepSeek 登录。登录状态不能用于追溯安装前的历史账号。订阅剩余额度和已经发生的 Token 计量分别展示。
- 继续已有会话时，只从能核对请求路由的新步骤开始归属。如果在一次请求中途接入或切换账号，这次请求不会自动分给新账号。会话分叉继承的消息不重复计入子会话。
- 「断开桌面连接」立即撤销桌面授权、移除栖光的桌面加载项和它对应的原生开关，保留已有统计和 Web 授权。在 Harness 自己的插件面板停用观察器后，「修复桌面连接」会重新启用它。

## 本机数据和诊断

栖光按官方 [Desktop 配置机制](https://github.com/deepseek-ai/deepseek-harness/blob/master/apps/desktop/README.md) 在 `$DSH_HOME/profiles/desktop/cordis.patch.yml` 插入一个标为 `luma-harness-desktop-account` 的扩展，不改 MCP、其他插件或客户端账号。未设置 `DSH_HOME` 时使用 `~/.dsh`。普通桌面配置、用户注释和其他插件的原生开关都保留。无法安全合并的 YAML 会提示错误。合并工具使用 macOS 自带 Ruby 的 Psych 语法解析器，不执行 YAML 中的标签。

观察器程序和两个独立的授权文件保存在 `~/Library/Application Support/Luma/HarnessLaunch`。匿名账号观察和用量匹配保存在 `$DSH_HOME/storages/luma-usage/v1`，文件只允许当前用户读写。桌面端使用 `current-desktop.json` 和 `events-desktop.jsonl`，Web 端使用 `current.json` 和 `events.jsonl`。不保存提示词、对话正文、邮箱、原始账号 ID 或登录凭据。若配置被外部工具改成无法安全删除的结构，断开仍先撤销桌面授权，并提示检查保留下来的配置。

也可通过 Homebrew 的命令行入口管理桌面连接：

```sh
luma-mac-cli agent harness-desktop check
luma-mac-cli agent harness-desktop enable
luma-mac-cli agent harness-desktop disable
```

仓库的 `bash Scripts/test-harness-auto-setup.sh --native` 需本机已安装正式 Desktop。它在临时 HOME、独立 Electron 用户数据和本机网络限制下启动真正的桌面程序，验证正常打开、热加载、重开和撤销；不登录、不调用模型。测试进程使用外层 macOS Seatbelt，替代 Electron 无法嵌套的内部沙箱。正常使用时不需这些测试参数。
