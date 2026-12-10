# Claude Desktop 的第三方网关

在栖光按 ⌘K 搜索「Claude Desktop 配置回滚」，可以直接打开恢复点面板。

在栖光的「Agent 接入 → CPA 订阅池 → Claude Desktop 第三方网关」填写组织发放的 HTTPS 地址和认证方式。网关需要承载组织获准使用的 Claude 模型，并实现流式 Anthropic Messages 和工具调用。网页登录在 Desktop 中完成。[Anthropic 网关要求](https://claude.com/docs/third-party/claude-desktop/gateway)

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

## Claude Science 研究工作区

按 ⌘K 搜索「Claude Science 研究工作区」，也可从「Agent 接入 → CPA 订阅池」展开。「打开官方 Science」直达 [claude.ai/science](https://claude.ai/science)。使用官方研究环境需要受支持的已登录账号；Team 和 Enterprise 还受组织设置控制。栖光不会读取官方登录凭据。[官方使用说明](https://support.claude.com/en/articles/16563838-get-started-with-claude-science)

### 已有旧版 Claude Science 项目

展开「旧版 Claude Science 与资料迁移」。栖光只在展开时或点「刷新」时检查独立 macOS 应用、其可见进程和默认 `~/.claude-science/orgs` 目录。已安装且通过 Anthropic 签名检查的旧版可以直接启动。选择自定义存储目录后可在 Finder 定位 `orgs`。栖光不会枚举项目、启动远程作业、复制或上传目录。

1. 等远程任务结束。若需要手写的 Notebook 单元，先在每个旧版会话菜单中打开 View notebook，选择 .ipynb 导出并解压 ZIP。普通项目迁移不会保留所有手写单元及其输出。准备好以后用 ⌘Q 退出独立应用。
2. 通过「前往官方迁移」在浏览器核实目标账号及组织，选择 `orgs` 和要上传的项目。原件留在本机。旧版此后的编辑不会自动同步。
3. 查看官方迁移报告并重新授权连接器、存储与远程计算。在「引用材料 → Jupyter Notebook 单元」或「预览已导出的 Notebook」可选取解压出的 `.ipynb` 文件，在栖光继续阅读或引用一条单元。栖光只取选中代码或 Markdown 的源文本，不运行代码，不把输出、附件、元数据或其他单元加入草稿。预览和加入草稿期间不发送网络请求。

官方已停止提供独立应用下载。按 [Anthropic 迁移 FAQ](https://claude.com/docs/claude-science/migration-faq)，个人和 Team 版独立应用可用至 2026 年 12 月 16 日，Enterprise 至 2027 年 1 月 8 日。停用日期和组织可迁移范围以官方说明为准。栖光不能启动未安装的旧版、开通订阅、代迁移账号、远程作业或访问受管组织的项目。

### 栖光内使用自己的研究路由

栖光内的研究会话通过你授权的模型服务工作。选用已启动的栖光网关、本机 CPA 或自定义端点。栖光网关显示当前方案和上游，固定模型跟随方案。CPA 可读取该协议的模型清单。自定义端点填写 HTTPS API 前缀（如 `https://api.anthropic.com/v1`）或本机回环地址，按网关要求使用 x-api-key 或 Bearer。手动切换地址会清除原密钥。

- **提问**。选用 Messages、Responses 或 Chat，可按模型支持情况指定推理强度。「发送」会向所选服务提交请求，可能计费。每次默认只发送编辑框里的内容；勾选附带上文后还会发送当前会话的过往问答，最多 32 轮。每次成功发送后该选项复位。不同路由可能把材料送往不同的服务商。
- **引用材料**。选择 UTF-8 文本、Markdown、CSV 或 JSON，单个文件上限 96 KiB。也可引用本机技能的 SKILL.md 正文。内容会先插入编辑框，可在发送前编辑。Notebook 支持 [nbformat 4](https://nbformat.readthedocs.io/en/latest/format_description.html)，最大 4 MiB、4,096 个单元，每个可选单元上限 96 KiB。「Claude Code 项目的 MCP 与 Skills」复用项目工具目录，登记或移除工具仍需单独确认。研究会话只接收文本回复。
- **会话与副本**。栖光在运行期间保留问答和草稿，可新建、切换会话或恢复刚关闭的会话。退出前使用「会话副本 → 另存已完成的对话」保存私有 JSON，文件包含已发送文字、回复、时间、模型、协议、推理强度和目标主机。副本上限 8 MiB，权限为 `0600`。选择「以新会话打开副本」会校验格式后建立单独会话。网关密钥和未发送草稿留在内存中，打开副本时由你重新选择路由。

可运行 `bash Scripts/test-claude-science.sh`，用隔离回环服务验证原生输入、请求范围、三种协议、重定向拒绝和副本恢复。[Claude Messages](https://platform.claude.com/docs/en/api/messages/create) · [推理强度](https://platform.claude.com/docs/en/build-with-claude/effort) · [参考产品功能](https://github.com/sylearn/AIUsage/tree/v0.17.0)
