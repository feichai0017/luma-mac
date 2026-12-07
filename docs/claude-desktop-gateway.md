# Claude Desktop 的第三方网关

在栖光按 ⌘K 搜索「Claude Desktop 配置回滚」，可以直接打开恢复点面板。

在栖光的「Agent 连接 → Claude Desktop 第三方网关」填写组织发放的 HTTPS 地址和认证方式。网关需要承载组织获准使用的 Claude 模型，并实现流式 Anthropic Messages 和工具调用。网页登录在 Desktop 中完成。[Anthropic 网关要求](https://claude.com/docs/third-party/claude-desktop/gateway)

模型按列表顺序导出，第一项是默认模型。显示名对应 `labelOverride`，实际请求仍使用模型 ID。只在网关支持该模型的百万上下文时勾选 `supports1m`。再勾选 `prefer1m`，新会话会默认请求该窗口。留空时 Desktop 可从 `/v1/models` 发现模型。[模型配置](https://claude.com/docs/third-party/claude-desktop/models)

「检查模型目录」向填写的网关发送 `GET /v1/models`。部分网关只提供 Messages 接口，可手填模型。「测试流式工具调用」需要静态凭据和明确确认，使用首个模型发送一条固定测试消息，最多生成 32 个 token。栖光检验服务端返回的 SSE 工具调用，不执行工具。该请求可能产生网关费用。

## 本机配置与精确回滚

在「Agent 接入 → CPA 订阅池 → Claude Desktop 第三方网关」展开「本机配置与精确回滚」。配置变更、登记和还原前，请先保存工作并用 ⌘Q 退出 Claude Desktop。

**切换 Desktop 已保存的配置。** 点击「读取已保存配置」，选中目标并点「启用并备份」。栖光先保存恢复点，再更新标准版和第三方版的部署模式以及配置库的活动 ID。重新打开 Desktop 后使用所选配置，身份验证由 Desktop 和组织网关完成。在同一面板点「还原原配置」可回到切换前的状态。

**为官方导入或编辑创建恢复点。**

1. 在 Desktop 关闭时点「创建导入前恢复点」。栖光把模式文件、配置索引和 profile 的原始字节保存到当前 macOS 用户的私人目录。
2. 打开 Claude Desktop，在 Help → Troubleshooting 启用 Developer Mode，再打开 Developer → Configure Third-Party Inference。通过 Import configuration… 导入组织提供或栖光导出的 JSON，确认 Apply Changes 并重启。原厂工具可处理与当前 macOS 账号绑定的密钥。[官方导入说明](https://claude.com/docs/third-party/claude-desktop/in-app-configuration)
3. 退出 Desktop，回到栖光点「查看文件变更」。核对列出的文件并点「登记」。只有这段时间内变更且经用户确认的文件进入回滚清单；登记后会清除无变化文件的备份。
4. 需要恢复时退出 Desktop，点「还原原配置」。原来存在的文件按原始字节及权限恢复，本次新建的文件移除。还原完成后重新打开 Desktop。只想保留当前配置时，可以「放弃此恢复点」。

恢复范围包括 `~/Library/Application Support/Claude/claude_desktop_config.json`、`Claude-3p/claude_desktop_config.json` 和 `Claude-3p/configLibrary` 下的 JSON。栖光只在当前用户下登记和还原。旧配置的加密字段按原样保存。用户导出的静态密钥 JSON 可能为明文，应保存在私人目录。组织管理的设置遵循原厂策略。[Anthropic 单机设置](https://claude.com/docs/third-party/claude-desktop/installation) · [AIUsage v0.17.0 所用布局](https://github.com/sylearn/AIUsage/blob/v0.17.0/AIUsage/Services/ClaudeDesktopProfileStore.swift)

每次可保留一个恢复点，位置为 `~/Library/Application Support/Luma/ClaudeDesktopRestore/restore.json`。目录权限为 `0700`，收据为 `0600`。单个文件上限为 4 MiB，整套配置上限为 24 MiB，最多 256 个 profile。碰到符号链接、硬链接或越界文件会提示。收据在还原并读回核验后移除。中途退出栖光后可再次还原。

直接切换已保存配置后，若 Desktop 另外更改了窗口等无关设置，栖光只还原部署模式或活动 ID，保留新设置并提示。遇到活动字段冲突，或官方导入登记的文件后来又被编辑，栖光在修改前报告文件并保留恢复点。
