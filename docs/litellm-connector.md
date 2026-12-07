# LiteLLM 跨协议接入

打开 Agent 接入页的 LiteLLM 面板，选择上游协议，填写实际可用的模型 ID、客户端使用的别名和监听端口。在常用位置找不到程序时，可选择已有 Python 虚拟环境里的 `bin/litellm`。栖光仅生成配置和启动命令，LiteLLM Proxy 由用户自行安装。[LiteLLM CLI 快速入门](https://docs.litellm.ai/docs/proxy/quick_start)

## 凭证与客户端

在启动环境中设置 `LUMA_LITELLM_CLIENT_KEY` 为本机客户端共用的独立随机密钥。OpenAI、Anthropic、DeepSeek 官方地址分别读取 `OPENAI_API_KEY`、`ANTHROPIC_API_KEY`、`DEEPSEEK_API_KEY`。自有 HTTPS 端点使用专用的 `LUMA_LITELLM_UPSTREAM_KEY`，本机 Ollama 使用回环端点。YAML 只保存变量名。[LiteLLM YAML 配置](https://docs.litellm.ai/docs/proxy/configs)

点击「在 Terminal 启动」会打开终端，由新窗口的 shell 取得上述环境变量。如果密钥只在已打开的 shell 中临时导出，可以在该 shell 中运行导出 YAML 首行的命令。对于默认端口和名为 `luma-litellm.yaml` 的导出文件：

```sh
litellm --config ./luma-litellm.yaml --host 127.0.0.1 --port 4822
```

OpenAI 格式客户端填入 `http://127.0.0.1:4822/v1`，Anthropic 格式客户端填入 `http://127.0.0.1:4822`。两者使用面板指定的模型别名和本机客户端密钥。手动启动须包含 `--host 127.0.0.1`，LiteLLM CLI 自身默认监听所有接口。在对应终端窗口按 Control-C 停止服务。[LiteLLM 监听参数](https://docs.litellm.ai/docs/proxy/cli) · [Anthropic Messages 兼容接口](https://docs.litellm.ai/docs/anthropic_unified)

## 验证

`Scripts/test-litellm.sh` 可单独验证四种供应商配置、端点、变量作用域与启动参数。设置 `LUMA_TEST_LITELLM` 为一个已安装的 LiteLLM 可执行程序的完整路径后，此脚本还会启动两个临时回环服务，使用随机端口和合成凭证验证真实代理的 Anthropic Messages → OpenAI Chat Completions 转换。该测试已在 LiteLLM 1.112.2 上通过。
