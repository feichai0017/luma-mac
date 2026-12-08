# 从 Ollama 启动开源 Agent

进入「Agent 接入 → 自动接入 → 本地模型」。启动 Ollama，在本机至少下载一个对话模型。栖光读取 Ollama 报告的名称和大小，并列出本机已安装的 OpenCode、Aider。选择模型与客户端，点「选择项目并启动」，再选工作目录，终端会在该目录打开。Ollama 本机推理无需云端订阅或 API Key。

- **服务发现**使用默认的 `127.0.0.1:11434`，或栖光进程可见的回环 `OLLAMA_HOST`。启动前会复核模型标签和摘要，并通过 `/api/show` 检查模型来源。检测到云端模型、纯嵌入模型，或 OpenCode 选中了明确缺少工具能力的模型时，界面会提示重新选择。[Ollama 模型列表](https://docs.ollama.com/api/tags) · [模型详情](https://docs.ollama.com/api/show)
- **OpenCode** 根据已安装的主版本生成当前进程的 `OPENCODE_CONFIG_CONTENT`。1.x 指定 `--model`，2.x 使用 `--standalone`，使新会话读取这次的提供商配置。栖光将配置、会话与缓存放在 `~/Library/Application Support/Luma/LocalOpenCode/` 下。每个地址、主版本和模型独立保存。在栖光的全历史搜索中恢复会话时，会重新使用该会话原先的模型与本地服务地址。[Ollama 的 OpenCode 集成](https://docs.ollama.com/integrations/opencode) · [OpenCode 的配置优先级](https://opencode.ai/docs/config/)
- **Aider** 为所选项目创建本地模型会话，明确设置 `OLLAMA_API_BASE`，并把主模型、弱模型及编辑模型设为同一条 `ollama_chat/模型名`。启动命令不需要个人 API Key。工作区中的代码、提交和聊天记录仍由 Aider 按自身规则处理。[Aider 的 Ollama 支持](https://aider.chat/docs/llms/ollama.html)

运行 `bash Scripts/test-local-model-setup.sh` 可以用模拟 Ollama 核验模型发现、配置与启动参数。在运行脚本前设置 `AIDER_BIN`、`OPENCODE_BIN`（1.x）或 `OPENCODE_V2_BIN`（2.x）为相应可执行文件的绝对路径，还能验证真实客户端发出的本机请求。2.x 回归也会检查用原会话 ID 继续对话。
