# 自定义 Agent 缓存规则

在「维护建议」的设置中展开「自定义缓存规则」。点「存储示例」可获得一份 YAML 文件。修改后用「导入 YAML」查看匹配目录、当前测得的空间、是否可复核和文件指纹。点「使用规则」才会保存。更新同名规则会先展示新的预览，并保留原来的启用状态。

```yaml
version: 1
id: codex-renderer-shaders
product: codex
path: Library/Application Support/Codex/DawnGraphiteCache
mode: review
minimumAgeHours: 72
```

本例为栖光的规则格式。每个文件描述一个确切目录，最多可安装 32 条。文件须为不超过 16 KiB 的 UTF-8 文本。支持顶层键值、空行、注释、普通单行值及 JSON 双引号字符串。未知或重复字段、嵌套映射、YAML 标签、锚点、通配符及 shell 表达式不在格式内。

| 字段 | 用途 |
| --- | --- |
| `version`、`id`、`product` | 版本填 `1`。ID 以小写字母开头，可以包含小写字母、数字与连字符。产品填栖光清单中的 ID。 |
| `path` | 填写相对于用户主目录的路径。目录须在下列两类范围中。 |
| `mode` | `inspect` 只统计。选用 `review` 时，满足现场检查的目录可由用户单独勾选并复核。 |
| `minimumAgeHours` | 可选。目录及其中所有内容距上次修改至少经过的小时数，默认为 24，可填 24 至 8760。 |
| `source`、`revision` | 可选的作者声明。来源填写无凭据、查询串或片段的 HTTPS 地址。提交版本填写来源对应的完整小写哈希。栖光在本地计算导入文件的 SHA-256；不会取回或执行来源网址的内容。 |

**支持的目录**

- 已有 Chromium 渲染缓存归属的产品，可以指定同一渲染根目录下的 `DawnGraphiteCache`、`DawnWebGPUCache`、`GrShaderCache` 或 `ShaderCache`。示例使用 Codex 的第一个目录。
- 可指定 `Library/Caches/<product>/<子目录>`，例如 `Library/Caches/codex/example`。使用 `review` 时，缓存生产程序需在被选目录中写有标准的 `CACHEDIR.TAG`。没有标记时仍可读取用量，界面会注明缺少证据。产品范围根本身、工作区、配置和会话目录不能作为自定义目标。[缓存目录标记格式](https://bford.info/cachedir/)

保存后，桌面、`luma-mac-cli agent artifacts --json`、`agent review --json` 与对应的 MCP 查询共用已启用规则。产物 JSON 的 `ruleID` 标识匹配的自定义规则。关闭保留开关之外，还需要应用已退出、目录和内容身份可核对、目录可完整扫描且已达到规则保留时长，才能回收。移动前会重新核对规则版本、文件和打开状态；移入废纸篓的目录可从清理记录放回。停用或移除规则会让旧预览失效，文件仍在原处。
