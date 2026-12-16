# 核心配置

环境变量已移除原来的 `NOVA_PERSONAL_AGENT_` 前缀，例如 `PIPELINE_MODE`、`CODEX_WORKSPACE`。升级前请同步修改已有 `.env`、服务和 CI 配置中的键名；旧名称不再读取。`DASHSCOPE_API_KEY` 等供应商密钥名称不变。桌面偏好设置会覆盖管线、语言等部分非密钥变量；这些环境变量也供直接启动运行时使用。

通常在桌面设置中选择模型和填写密钥即可。源码运行也可以在项目 `.env` 中配置；修改后重启桌面应用。

Windows 桌面端会在 PATH、自定义 npm 前缀和 `%APPDATA%\npm` 中查找 Codex，支持 nvm-windows 管理的 npm 安装。也可以在设置中手动填写 npm 安装的 `codex.cmd` 完整路径，即使它不在 PATH 中。自动检测优先使用安装包内的原生程序；需要使用 npm 启动器时，会校验官方包，再将 `codex.js` 作为独立参数传给 `node.exe`，Node 需位于启动器同目录或 PATH 中。检测和启动均不通过 shell 执行 `.cmd`。直接启动 runtime 时，`CODEX_BIN` 仍需指向原生程序；脚本解析由桌面宿主负责。

Codex 认证继续支持已有登录和 NearSide 中配置的 API Key。共享本机 Codex 配置的会话在登录检查失败后，还会检查 `~/.codex/config.toml` 中选中的 `model_providers.<model_provider>`：要求 `base_url` 非空，并且配置了 `experimental_bearer_token`，或同一 Codex 配置目录下的 `auth.json` 中有非空的 `OPENAI_API_KEY`。因此，即使 `codex login status` 显示 `Not logged in`，这类 provider 也可使用。凭据保留在现有文件中，不会复制到任务记录、日志或命令参数。

这条 provider 配置通路沿用普通 CLI 对旧配置字段的兼容解析；执行前仍会校验生效后的权限、禁用功能和 MCP 配置。已有登录和显式 API Key 通路继续使用严格配置解析。

## 本地数据位置

新安装的 NearSide 把本地数据（个人状态、记忆与知识库数据库、对话、Codex 目录和托管工作区）存放在 `~/.nova-personal-agent`。旧版本使用 `~/.nova-audio-agent`；该目录存在时 NearSide 原样继续使用，启动时不移动任何数据，也无需任何操作。数据仍在旧目录期间，设置页会显示一行提示。如果 `~/.nova-audio-agent` 是你创建的链接（例如指向另一块磁盘），会原地使用，不会移动。显式设置的路径（如 `MEMORY_PATH`、`KNOWLEDGE_PATH`、`BLACKBOARD_PATH`、`CODEX_MANAGED_ROOT` 或设置页中的路径）按原样使用。

### 把数据迁移到新目录（可选）

先退出 NearSide（桌面端、运行时或服务端以及其他 `npa` 会话），再运行：

```
nearside migrate-data --dry-run   # 显示将移动的内容、大小和冲突，不做任何修改
nearside migrate-data             # 执行迁移
```

只要有 NearSide 进程、桌面窗口或数据锁存在，命令就会拒绝执行。它在同一卷内逐项重命名，把 `~/.nova-audio-agent` 的内容移入 `~/.nova-personal-agent`，不复制、不覆盖。数据库只与其 `-wal`、`-shm`、`-journal` 和 `.memory` 配套文件一起移动。新目录中已有内容不同的同名项，或同一数据库在两个目录中都存在时，命令会在移动任何内容之前停止；把其中一份移开后再运行即可。全部移动完成后，`~/.nova-audio-agent` 变成指向新目录的链接，旧版本和已保存的路径继续可用；指向旧目录的桌面端设置和使用现有数据的 Space 配置会被更新；最后写入 `.data-root-migrated.json` 表示完成。命令中断时会留下 `~/.nova-personal-agent/.data-root-migration.journal.json`，在你再次运行 `nearside migrate-data`（继续或回滚）之前 NearSide 拒绝启动。如果回滚会覆盖文件，日志文件会保留，命令会打印具体的处理步骤。命令运行期间持有 `~/.nova-personal-agent.migration.lock`，该文件存在时 NearSide 拒绝启动。锁不会被自动接管：如果崩溃的运行遗留了它，先确认没有 `nearside migrate-data` 在运行，再删除该文件。`~/.nova-personal-agent` 必须是真实目录，命令拒绝迁移到符号链接。如果数据已迁移但 `~/.nova-audio-agent` 链接缺失或指向别处，NearSide 继续使用新目录，把指向旧目录的已保存路径映射到新目录，并显示提示；运行 `nearside migrate-data` 即可重建链接。

已有的桌面配置目录 `Nova Audio Agent Ambient Orb`（源码启动，或打包版只有该目录保存了设置时，为 `@nova-audio-agent/ambient-orb`）继续原地使用，已保存的设置和加密密钥保持可读：macOS 钥匙串条目、Linux Secret Service 条目和 Windows `Local State` 中的密钥都沿用原来的存储名。新安装使用 `Nova Personal Agent` 配置目录（源码启动为 `@nova-personal-agent/desktop`）。`nearside migrate-data` 不迁移桌面配置目录。

## 最小配置

默认的 Qwen 实时语音只需要一把密钥：

```dotenv
DASHSCOPE_API_KEY=你的百炼密钥
```

只有所选语音管线的密钥是必填的。搜索、摄像头监控、记忆和知识库缺少密钥时自动关闭，设置页和 `npa doctor` 会写明各自需要的密钥。配置了 `TAVILY_API_KEY` 时用 Tavily 搜索，否则用百炼 MCP 搜索。桌面切换级联模式时，默认使用火山识别、DeepSeek 和火山合成，需要 `DOUBAO_BIGMODEL_API_KEY`、`DEEPSEEK_API_KEY`。个人记忆等辅助模型仍使用百炼，保留 `DASHSCOPE_API_KEY`。

选择 Qwen Audio 3.1 时使用 `qwen-audio-3.1-realtime-plus` 和配套音色 `longanqian_v3.1`。StepAudio 3 为预览接入，尚待真实环境验收。选择 StepAudio 3 时，`STEPFUN_API_KEY` 同时用于实时语音和默认辅助对话、视觉模型 Step 3.7 Flash。本地记忆嵌入仍需单独配置嵌入服务；不使用本地记忆时可关闭它。每个供应商使用自己的模型地址：`DASHSCOPE_MODEL_BASE_URL`、`DEEPSEEK_MODEL_BASE_URL`、`OPENAI_MODEL_BASE_URL`、`GEMINI_MODEL_BASE_URL` 和 `STEPFUN_MODEL_BASE_URL`；方舟沿用专属的 `VOLCENGINE_ARK_BASE_URL`。这些地址只作用于文本、视觉和辅助模型通道；实时音频仍使用各供应商的 `*_REALTIME_URL`，嵌入使用独立的 `EMBEDDING_BASE_URL`/`EMBEDDING_API_KEY`。已移除的通用 `MODEL_BASE_URL`/`MODEL_API_KEY` 不再作用于任何供应商。兼容网关使用 `OPENAI_COMPATIBLE_BASE_URL`/`OPENAI_COMPATIBLE_API_KEY`，自托管服务使用 `SELF_HOSTED_LLM_BASE_URL`/`SELF_HOSTED_LLM_API_KEY`。

## 常用选项

只填写需要更改的项，其他保持默认。密钥不要提交到 Git。

直接启动运行时时，级联 LLM 默认使用 DeepSeek；可通过 `CASCADE_LLM_PROVIDER` 选择其他提供方。

<!-- BEGIN GENERATED ENV CONTRACT -->
| 变量 | 默认 | 用途 |
|---|---|---|
| `NOVA_SPACE_HOST_CONFIG` | 无 | 隔离数据空间私密配置的绝对路径，让本 runtime 使用自己的数据与模型路由。 |
| `NOVA_LOCAL_TOOL_APPROVAL` | ask | 本地 Build 写入、编辑和命令审批：ask 或 never；独立于执行器审批。 |
| `DASHSCOPE_MODEL_BASE_URL` | https://dashscope.aliyuncs.com/compatible-mode/v1 | Qwen 文本与视觉模型地址；独立于实时音频、ASR、TTS、搜索和嵌入。 |
| `DEEPSEEK_MODEL_BASE_URL` | https://api.deepseek.com | DeepSeek 文本与视觉模型地址。 |
| `OPENAI_MODEL_BASE_URL` | https://api.openai.com/v1 | OpenAI 文本模型地址；实时端点仍使用 OPENAI_REALTIME_URL。 |
| `GEMINI_MODEL_BASE_URL` | https://generativelanguage.googleapis.com/v1beta/openai | Gemini 文本模型地址；实时端点仍使用 GEMINI_REALTIME_URL。 |
| `STEPFUN_MODEL_BASE_URL` | https://api.stepfun.com/v1 | StepFun 文本与视觉模型地址；实时端点仍使用 STEPFUN_REALTIME_URL。 |
| `PIPELINE_MODE` | integrated | 产品管线形态：集成或级联。 |
| `PROMPT_LANGUAGE` | zh-CN | AI system prompt 语言：zh-CN 或 en；桌面端会提供其保存的偏好。 |
| `INTEGRATED_PROVIDER` | qwen | 集成实时提供方。 |
| `CASCADE_LLM_PROVIDER` | deepseek | 级联 LLM 提供方。 |
| `CASCADE_LLM_MODEL` | provider default | 级联 LLM 模型覆盖。 |
| `CODEX_APPROVAL_MODE` | ask | 编程审批模式，适用于 Codex 与 ACP 执行器；Pi 不接受询问模式。 |
| `CAPABILITIES_CONFIG` | ~/.nova-personal-agent/capabilities.json | 能力注册表路径。 |
| `MEMORY_CONNECTION` | local | 记忆连接：disabled、local 或 remote。 |
| `MEMORY_PROVIDER` | 无 | 已弃用本地提供方：voicemem 保留账本迁移；mem0 保留独立模式。不能与新记忆变量共用。 |
| `MEMORY_RECALL_ENGINE` | ledger | 高级本地召回引擎：ledger、voicemem 或 mem0；账本仍是权威。无界面选择器。 |
| `MEMORY_EXTRACTORS` | ledger | 提取器 ledger 或 ledger,voicemem；VoiceMem 仅增加短期回复风格背景，不写事实。不能与 MEMORY_PROVIDER 共用。 |
| `DASHSCOPE_API_KEY` | 无 | Qwen 实时凭据。 |
| `QWEN_REALTIME_MODEL` | qwen-audio-3.0-realtime-plus | Qwen 实时模型。 |
| `QWEN_REALTIME_VOICE` | longanqian | Qwen 实时音色。 |
| `OPENAI_API_KEY` | 无 | OpenAI API 凭据。 |
| `GEMINI_API_KEY` | 无 | Gemini API 凭据。 |
| `STEPFUN_API_KEY` | 无 | StepFun 实时凭据。 |
| `DEEPSEEK_API_KEY` | 无 | DeepSeek 官方级联 LLM 凭据。 |
| `ARK_API_KEY` | 无 | 方舟级联 LLM 凭据。 |
| `DOUBAO_BIGMODEL_API_KEY` | 无 | 火山 TTS 及 ASR 回退凭据。 |
| `CODEX_WORKSPACE` | 无 | 主机批准的 Codex 工作区。 |
| `CODEX_BIN` | codex | 主机批准的 Codex app-server 可执行文件。 |
| `TAVILY_API_KEY` | 无 | Tavily 搜索凭据。 |
<!-- END GENERATED ENV CONTRACT -->

`ask` 保留权限确认；`yolo` 允许 Codex 无审批执行，请按信任范围选择。

还有几个变量用于较少见的配置。`COMPOSIO_API_KEY` 用于通过 Composio 授权 Google 连接器（Gmail 与 Calendar）。`NOVA_GITHUB_TOKEN` 用于 GitHub 连接器和 GitHub MCP 预设；小诺不会读取环境里已有的 `GITHUB_TOKEN`。`OPENROUTER_API_KEY` 提供 Jev 判定模型，用于给个人记忆候选内容（Todo、Idea、Goal、Profile）打分，以及给资讯排序相关性；缺少此密钥时，这两项功能都会保持关闭。`DOUBAO_ASR_VOICEPRINT_ENABLED` 与 `DOUBAO_ASR_VOICEPRINT_ID`、`DOUBAO_ASR_VOICEPRINT_NAME`、`DOUBAO_ASR_VOICEPRINT_HEALTH_URL` 搭配使用，开启可选的 ASR 声纹校验。`NEWS_LANGUAGE` 独立于界面语言设置资讯流的语言。`MEMORY_LEDGER_PATH` 可覆盖统一记忆账本 SQLite 文件的存放位置（默认 `~/.nova-personal-agent/workspace-graph.sqlite`）。

选择远程记忆或关闭记忆时，移除本地 provider 配置。远程记忆设置见[个人记忆](personal-memory.md)；手机连接见[iPhone 指南](iphone.md)。

### 辅助模型命名

`SUPPORT_MODEL` 选择主动沟通、编码接入/取消目标判断、任务验收、个人记录提取和个人内容生成共用的辅助 LLM。这是模型选型，不是包揽所有功能的业务角色。`GatewayProactivity`、`GatewayTaskVerifier` 和 `GatewayPersonalWriter` 各自承担独立职责；理解和新闻复用已有工厂。Jev 判断、规划、压缩和视觉维持原有路由。

请在环境配置中将 `SURROGATE_MODEL` 改为 `SUPPORT_MODEL`。旧变量不再读取，不提供兼容别名；如果环境中仍设置了它，启动时会输出 `[config-warning] SURROGATE_MODEL is no longer read; rename it to SUPPORT_MODEL`。只有新变量参与选型。原有 provider 默认值、级联模型与端点配对规则保持不变。

TypeScript API 变化：`Settings.surrogate_model` 改为 `support_model`；原来的宽接口 `GatewaySurrogate` 由上述三个适配器替代。原 `watch()` 调用改为 `GatewayProactivity.select()`，其他功能迁移到各自模块。本次不切换 Jev，也不迁移事件协议；既有序列化 `surrogate` 标识和模型可见提示词保留历史拼写。

### 目标解析

`GatewayTargetResolver` 将工作区/session 识别（`resolveIntake`）和运行任务选择（`resolveWork`）从需求提取中独立出来。`intakeModels` 的第四个参数可注入目标解析器，通过 `models.targets` 暴露；取消路径调用同一个解析器。需求提取与目标解析共用 `SUPPORT_MODEL` 及其 gateway，规划保持原有模型选型。

一次正常评估现在依次调用需求模型和目标模型，两步共用原来的评估截止时间；放弃需求时跳过目标解析。宿主仍在执行动作前校验原话证据、明确的 session 延续意图、确认与过期结果。新工作区名称和目标澄清句仍由 LLM 生成，因此该边界尚不能直接替换成 Jev。本次不新增模型配置。

目标校验失败后，当前重试会重跑两个阶段；最多四次模型调用共用原来的两次尝试、30 秒评估预算。

[返回上手指南](getting-started.md)

OpenAI 与 Gemini 的模型选项、独立密钥、级联配置和协议限制见 [海外模型接入说明](global-providers.md)。


### 记忆引擎服务要求

账本权威的 SDK 召回可用 `MEMORY_RECALL_ENGINE=mem0` 或 `voicemem`；可选 `MEMORY_EXTRACTORS=ledger,voicemem` 增加短期回复风格抽取。请勿同时设置 `MEMORY_PROVIDER`；没有 `MEMORY_BACKEND` 别名。复用现有 embedding 与 fast/抽取路由的凭据及 OpenAI 兼容 `/embeddings`、`/chat/completions` 端点；DashScope 默认复用 `DASHSCOPE_API_KEY`，无需 Mem0 云密钥。默认仍是纯账本。同意校验、有效期与持久重试机制见[记忆架构](archs/02-memory.md)。
