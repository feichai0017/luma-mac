# 账号池与跨客户端热切换

在「AI 工作区 → Agent 接入 → 本地 API 网关」添加属于本人的 API 账号。支持 OpenAI、Anthropic、DeepSeek、OpenRouter、本机 Ollama，以及使用自定义 API 基址的服务。账号名称和路由方案保存在应用偏好中，API 凭证与本地访问令牌放在本机钥匙串的网关专用服务项中。应用也可通过 OpenRouter 官方 PKCE S256 流程取得用户授权的推理密钥，授权码和校验串只在本次授权期间存在。[OpenRouter OAuth PKCE](https://openrouter.ai/docs/guides/overview/auth/oauth)

创建「工作」或「个人」等方案，为每种协议选择账号。可为单条路由指定实际模型 ID；留空会转发客户端请求的模型。点击「启动网关」。在下方「连接已安装的客户端」选择 Codex、Claude Code 或 OpenCode，点击「在终端启动」。如需在自己的终端运行，选择「复制启动命令」。默认端口为 8766，可在网关停止时修改。启动栖光时自动恢复网关需要单独勾选，默认关闭。使用固定端口和同一钥匙串令牌，栖光重开后客户端可继续使用已有连接配置。端口被其他进程占用时，面板会显示冲突。

### 共享上游模板

在「添加服务账号」选择「自定义 API」，填写包含服务商前缀的基址（例如 `https://api.example.com/v1`），勾选服务原生支持的 Responses、Messages、Chat。Messages 可使用 x-api-key 或 Bearer。远程服务使用 HTTPS，回环服务也可用 HTTP。每个账号拥有专属钥匙串凭证和固定基址。切换服务地址时，建立该服务自己的账号并在模板中选择。

在「共享上游模板」选择已保存的账号、填写默认模型，并在模型库中登记 ID 和可选的输入、缓存、输出费率。点击「关联客户端」，选择已有方案或新建同名方案，核对并勾选要更新的客户端。每条路由可单独覆盖账号和模型，选择是否沿用模板费率。重复分发会更新已有路由。更新模板时，已关联的继承字段一并更新，进行中的响应沿用请求开始时的路由和费率。上游未原生提供目标协议时，可另行通过 LiteLLM 设置跨协议连接。

在模板内展开「已关联」可以逐项解除关联。直接在方案编辑器修改某条路由，也会解除该路由的模板关联。删除模板前可查看受影响的方案和客户端。解绑后保留当前账号和模型，后续请求按独立路由的费率规则计量。


| 客户端与协议 | 默认 Base URL | 支持的路由 |
| --- | --- | --- |
| Codex / Responses | `http://127.0.0.1:8766/v1` | OpenAI 的 `POST /v1/responses` |
| Claude Code / Messages | `http://127.0.0.1:8766` | Anthropic 的 `POST /v1/messages` 和 `/v1/messages/count_tokens`，支持 `?beta=true` |
| OpenCode / Chat Completions | `http://127.0.0.1:8766/v1` | OpenAI、DeepSeek、OpenRouter 或 Ollama 的 `POST /v1/chat/completions` |

启动命令的格式为 `Luma gateway launch codex|claude|opencode --model MODEL`。启动器从本机钥匙串读取网关令牌，传给新进程的 `LUMA_GATEWAY_KEY`。命令行、终端历史和磁盘配置不含令牌。请先启动网关并确保对应客户端在终端 PATH 中。填写实际模型映射后，快捷启动使用客户端别名 `luma`，留空时在启动面板填写真正的模型 ID。Claude Code 启动器清除该子进程中的旧 Bearer、OAuth 和自定义认证头，设置 `ANTHROPIC_API_KEY` 与本地端点。

手动接入时，Codex 和 OpenCode 可将 `LUMA_GATEWAY_KEY` 指定为密钥环境变量。Claude Code 可用 `ANTHROPIC_AUTH_TOKEN` 发送 Bearer，或用 `ANTHROPIC_API_KEY` 发送本地令牌。请仅为该客户端进程启用一种本地认证。初次设置 Base URL 后重启客户端使设置生效，后续切换方案沿用同一端口、地址和令牌。模型名称在上游之间不同时，可在各方案中固定实际模型，让客户端一直使用相同的名称。[Codex 配置](https://developers.openai.com/codex/config-reference/) · [Claude Code 网关](https://code.claude.com/docs/en/llm-gateway) · [OpenCode 提供商](https://opencode.ai/docs/providers/)

点击「切换」后，接下来的请求在认证通过时一次性取得该方案中的账号、协议和模型。在途响应继续完成，包括 SSE。只有在所选方案的全部凭证成功读取后才切换。未配置的协议返回 503。上游的 401、403、429 等状态传回请求方；如需改用其他账号，由用户在面板中选择。网络转发限制在表中列出的上游，凭证按提供商单独组装，浏览器跨站请求和上游重定向会被拒绝。网关不接收 API 用户输入的任意目标 URL。

在服务账号列表，可直接查询 DeepSeek 账户余额和 OpenRouter 当前密钥的用量及剩余额度。可一次刷新所有支持的账号，或手动开启本页每分钟刷新；离开页面会取消轮询，遇到上游限流后等待五分钟。显示上游记录与获取时间，推理密钥无需复制到账号中心。OpenRouter 管理端总余额与 OpenAI 组织账单需要不同权限的密钥，请在账户与配额中单独连接。[DeepSeek 余额接口](https://api-docs.deepseek.com/api/get-user-balance/) · [OpenRouter 当前密钥](https://openrouter.ai/docs/api/api-reference/api-keys/get-current-api-key)

网关使用本地 HTTP/1.1、JSON 请求和 JSON/SSE 响应。Responses 的 WebSocket、文件上传、跨供应商协议转换和第三方订阅登录凭证不在该路径内。跨协议连接可选择独立的 [LiteLLM 配置](litellm-connector.md)。订阅计划和允许的客户端范围以供应商实际授权为准。

## 本机验证

运行 `Scripts/test-gateway-pool.sh` 可验证两个方案、三个协议、SSE 跨切换、限流返回和服务重启。已安装三个 CLI 的 Mac 可运行 `Scripts/test-gateway-clients.sh`。可通过 `CODEX_BIN`、`CLAUDE_BIN`、`OPENCODE_BIN` 指定测试程序。测试使用临时配置、合成凭证和只允许本机回环的独立进程。真实客户端发出推理请求后，本机模拟上游核对协议与模型并结束请求，无需云端计费账号。

## 连接已有的 CLIProxyAPI 与 Claude Desktop

在「Agent 接入 → CPA 订阅池」输入已启动的本机服务端口与客户端 key，栖光只访问指定环回端点的模型目录。选择返回的模型后，可以启动 Codex、Claude Code 或 OpenCode。只把属于本次启动的客户端凭证交给新进程，命令行使用一次性钥匙串票据。订阅账号、提供商授权和网关自身的路由由现有 CPA 实例管理。[CLIProxyAPI 配置](https://help.router-for.me/configuration/basic)

组织在 Claude Desktop 使用受支持的第三方推理时，可在同一页面展开「Claude Desktop 第三方网关」，为拥有合法访问权的 HTTPS 服务导出 JSON，然后在 Desktop 的第三方推理设置中导入、复核并重启。交互式认证方案可避免把静态密钥写入导出文件；选择静态认证时，该文件包含用户填写的网关凭证。[Claude Desktop 导入配置](https://claude.com/docs/third-party/claude-desktop/in-app-configuration)

## 托管 CPA 的上游与插件

「CPA 订阅池」可添加 OpenAI 兼容上游。停机后填写服务名称、API 基址、密钥和 1 至 64 个模型 ID，保存后启动生效。密钥存入栖光钥匙串，更换地址时需要重新输入密钥。启动后可在模型目录核对服务端实际发布的模型 ID。

在「本机安装与服务 → 提供商插件」查看本机插件。展开「官方商店 · 提供商」后可按名称、标识或作者搜索，选择一项安装。商店收录的插件来自不同作者，代码在托管 CPA 进程内运行。GitHub 限流时，面板会按服务返回的等待时间提示重试。

托管插件可单独停用、启用和移除。停用后保留文件和配置，下次启动仍保持停用。面板根据 CPA 的实际生效标志显示状态，刚停用时插件可能仍在运行时的注册表里。商店离线时，栖光仍会通过本机清单核对已保存的插件来源和版本，再执行这些操作。[CPA 官方 v8 管理接口](https://github.com/router-for-me/CLIProxyAPI/blob/v8.1.18/internal/api/server_management_v8.go#L69-L75) [CPA 插件状态定义](https://github.com/router-for-me/CLIProxyAPI/blob/v8.1.18/internal/api/handlers/management/plugins.go)

## 查看每次转发的账号、模型与费用

在「本地 API 网关 → 网关请求明细」查看最近 2,000 次转发。请求进入网关时锁定账号，长连接期间切换方案，明细仍归到本次实际转发的账号。表中分别显示请求模型、服务端返回模型、HTTP 状态、耗时、输入、输出和缓存。上游未提供的字段显示为「—」。未识别的模型 ID 归为「其他模型」。计数端点、提示词、答复、会话内容和密钥均不进入明细库。

Responses、Messages、Chat 的 JSON 和 SSE 可在传输过程中提取服务端用量。Anthropic 的输入总数包含缓存读写。部分 Chat 客户端默认不要求最后的用量帧，可打开「为 Chat 流请求附加用量」；客户端显式设置的选项优先。[OpenRouter 用量说明](https://openrouter.ai/docs/cookbook/administration/usage-accounting)

「上游费用」显示服务端明确返回的金额，包括 OpenRouter 返回的零费用。「Token 估算」使用返回模型、标准文本单价及本次输入、缓存命中和输出数量计算，单位为美元。当前覆盖 GPT-4.1、GPT-4.1 mini、GPT-4.1 nano 和 GPT-5 mini。估算范围为标准文本 token，工具调用、折扣与账单调整由供应商结算。缺少缓存明细、未知 SKU 或非标准服务档位时留空。[OpenAI 模型定价](https://developers.openai.com/api/docs/pricing)

在「自定义模型费率」可为指定服务、精确模型 ID 添加或编辑每百万 token 的美元单价，分别填写未缓存输入、缓存读取、输出，以及按需填写的缓存写入。自定义规则优先于内置公开价；请求明细保存当时使用的自定义费率和估算。有缓存写入时需要相应单价，缺少计量时金额留空。使用托管 CPA 时，在服务列表选「托管 CPA」。

在路由方案里点击「把账号用于所有兼容路由」，可将同一账号一次分给其支持的客户端。OpenAI 同时支持 Codex 的 Responses 和 OpenCode 的 Chat；Claude Code 可在同一方案中连接具备 Messages 能力的另一个账号。使用 CPA 时，三个客户端均可连接同一回环端口，由 CPA 分配已授权的上游。

## 托管 CPA 订阅池

打开「Agent 接入 → CPA 订阅池 → 本机安装与服务」，检查最新版本并选择安装。直接下载版使用官方仓库的稳定 v8 macOS 发行包，按这台 Mac 的架构选择，并核对 GitHub 资产 SHA-256、文件大小、发布方的 checksums.txt 和 Mach-O 架构。更新保留上一个已验证版本，停止服务后可升级或回滚。程序和账号目录位于当前用户的“资源库/Application Support/Luma/CPA”。[CLIProxyAPI 官方发行版](https://github.com/router-for-me/CLIProxyAPI/releases)

在该页选端口启动后，可从「授权账号」进入 Codex 或 Claude 的 CPA 授权流程。客户端和管理密钥由栖光为这次运行生成，数据端点和管理端点均绑定 127.0.0.1。托管服务运行时，栖光读取专用管理队列中的执行记录，保留 CPA 返回的账号索引、服务商、模型、计量和状态。显示精确账号索引需要上游提供该字段。连接另外运行的 CPA 实例时，客户端密钥仅用于获取模型清单和启动客户端，该实例的管理队列由它原有的消费者使用。[CPA v8 用量队列](https://github.com/router-for-me/CLIProxyAPI/blob/v8.1.17/internal/api/handlers/management/usage.go)

运行 `Scripts/test-gateway-meter.sh` 可验证分片 SSE、上游金额、估算和本地明细。要验证真实发行包，可向该脚本传入含当前版本与 previous 子目录的测试目录以及空闲回环端口。两个目录均需包含官方 release.json、对应架构归档和 checksums.txt。


## CPA 协议模型目录

在「Agent 接入 → CPA 订阅池」连接服务，选择客户端后展开「协议模型目录」。可以搜索长清单、选取或复制模型 ID，并复制对应的请求端点。Codex、Claude Code、OpenCode 可带上所选 ID 在终端启动。Gemini API 提供端点和模型 ID 供其他客户端使用。

| 客户端 | 模型目录及返回字段 | 请求端点 |
| --- | --- | --- |
| Codex | `GET /v1/models?client_version=` → `models[].slug` | `POST /v1/responses` |
| Claude Code | 含 Anthropic 版本头的 `GET /v1/models` → `data[].id` | `POST /v1/messages` |
| OpenCode | OpenAI Chat 兼容的 `GET /v1/models` → `data[].id` | `POST /v1/chat/completions` |
| Gemini API | `GET /v1beta/models` → `models[].name` | 服务声明支持 `generateContent` 时展示模型专用端点 |

CPA 可为同一个上游模型返回不同的客户端别名。栖光读取当前实例的目录，遇到通用清单会标注「当前协议未核实」。目录检查没有推理费用，实际调用取决于账号权限和上游可用性。服务声明有后续分页时，界面会提示当前显示范围。[CPA v8.1.18 协议路由](https://github.com/router-for-me/CLIProxyAPI/blob/v8.1.18/internal/api/server_routes.go)

## 批量加入托管 CPA 账号池

在 Agent 接入的 CPA 页启动「本机安装与服务」，展开「从导出文件导入账号」。每次可选 1–32 个标准 CPA 导出的 Codex 或 Antigravity 账号 JSON。预览会显示提供商、邮箱、文件名和处理结果。勾选想导入的项目再提交，单项失败时可单独重试。

同提供商、同邮箱的相同副本只会导入一次。若多个文件的内容冲突，重新选择想用的一份。已在池中的身份会跳过。确认后，栖光会复查源文件，将导出存入本机托管 CPA 的私有账号目录，由运行中的 CPA 加载。带自定义代理、端点或无法识别扩展字段的导出可改用 CPA 自带的官方登录流程。[CPA 账号目录](https://help.router-for.me/configuration/auth-dir) · [CPA v8 管理 API](https://help.router-for.me/management/apiv8#credentials)
