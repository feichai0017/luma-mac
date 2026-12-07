# Claude Desktop 的第三方网关

在栖光的「Agent 连接 → Claude Desktop 第三方网关」填写组织发放的 HTTPS 地址和认证方式。网关需要承载组织获准使用的 Claude 模型，并实现流式 Anthropic Messages 和工具调用。网页登录在 Desktop 中完成。[Anthropic 网关要求](https://claude.com/docs/third-party/claude-desktop/gateway)

模型按列表顺序导出，第一项是默认模型。显示名对应 `labelOverride`，实际请求仍使用模型 ID。只在网关支持该模型的百万上下文时勾选 `supports1m`。再勾选 `prefer1m`，新会话会默认请求该窗口。留空时 Desktop 可从 `/v1/models` 发现模型。[模型配置](https://claude.com/docs/third-party/claude-desktop/models)

「检查模型目录」向填写的网关发送 `GET /v1/models`。部分网关只提供 Messages 接口，可手填模型。「测试流式工具调用」需要静态凭据和明确确认，使用首个模型发送一条固定测试消息，最多生成 32 个 token。栖光检验服务端返回的 SSE 工具调用，不执行工具。该请求可能产生网关费用。

## 导入和恢复

1. 更改前，在 Desktop 的配置窗口导出原配置。栖光的「备份旧配置」把你选定的 JSON 原样复制至一个新文件，权限为 `0600`。导出的静态密钥可能为明文，请保存在私人目录。组织管理的脱敏导出可能需要管理员重新提供凭据。
2. 通过栖光导出新配置，点击「打开 Claude Desktop」。栖光先核对 macOS Developer ID 签名、Anthropic Team ID 和 bundle ID。在 Desktop 的 Help → Troubleshooting 启用 Developer Mode，然后选择 Developer → Configure Third-Party Inference。
3. 在配置选择器中选 Import configuration…，核对配置，选择 Apply Changes，再重启。恢复原配置时导入之前的完整副本。返回标准 Desktop 可在登录页选择 Anthropic 登录。受管理设备按组织策略处理。[单机设置与恢复](https://claude.com/docs/third-party/claude-desktop/installation) · [官方导入方式](https://claude.com/docs/third-party/claude-desktop/in-app-configuration)

Desktop 的 `configLibrary` 文件可能含与当前用户绑定的加密密钥。栖光通过官方 JSON 导入交接配置，平时不读取该目录。[Anthropic 关于本机密钥的说明](https://claude.com/docs/third-party/claude-desktop/in-app-configuration)
