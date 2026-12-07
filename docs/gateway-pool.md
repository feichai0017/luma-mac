# 账号池与跨客户端热切换

在「AI 工作区 → Agent 接入 → 本地 API 网关」添加属于本人的 API 账号。支持 OpenAI、Anthropic、DeepSeek、OpenRouter 和本机 Ollama。账号名称和路由方案保存在应用偏好中，API 凭证与本地访问令牌放在本机钥匙串的网关专用服务项中。应用也可通过 OpenRouter 官方 PKCE S256 流程取得用户授权的推理密钥，授权码和校验串只在本次授权期间存在。[OpenRouter OAuth PKCE](https://openrouter.ai/docs/guides/overview/auth/oauth)

创建「工作」或「个人」等方案，为每种协议选择账号。可为单条路由指定实际模型 ID；留空会转发客户端请求的模型。点击「启动网关」。在下方「连接已安装的客户端」选择 Codex、Claude Code 或 OpenCode，点击「在终端启动」。如需在自己的终端运行，选择「复制启动命令」。默认端口为 8766，可在网关停止时修改。启动栖光时自动恢复网关需要单独勾选，默认关闭。使用固定端口和同一钥匙串令牌，栖光重开后客户端可继续使用已有连接配置。端口被其他进程占用时，面板会显示冲突。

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
