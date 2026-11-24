# 本地模型（端侧 ASR / LLM / TTS）

状态：1.0.2 进行中。macOS 桌面端的任务执行已接通本地 LLM，下面「实现状态」列出已完成和未完成的部分。

## 目标与边界

用户可以把「模型服务」切换到本地，按需下载开源模型在设备上运行，并在折叠的高级配置里逐环节选择本地模型或已有的云端服务。中文是第一优先级。

- **平台**：macOS（仅 Apple 芯片）和 iOS 17+ 的 Flutter 客户端优先；Android、Windows 只保证模型目录和接口可移植。
- **引擎**：LLM 统一用 llama.cpp（GGUF，带 mmproj 视觉投影），ASR/TTS 统一用 sherpa-onnx。
- **交付顺序**：任务执行 → mobile-use 任务执行 → 语音级联管线。
- **不做**：Apple 系统模型、全双工语音、声音克隆、本地 embedding、自定义 GGUF 导入、iOS 后台推理（iOS 不允许后台使用 GPU）、iOS 上的 mobile-use（沙盒不允许操作其他 App）、旧的原生 iOS 客户端。

## 模型目录

`clients/desktop/src/main/local-models/catalog.json` 是唯一来源。每个文件都固定了字节数和 sha256，LLM 同时有 ModelScope 和固定 commit 的 Hugging Face 两个下载源，按界面语言决定先用哪个：中文先用 ModelScope（国内可直连），英文先用 Hugging Face，另一个作为备用。sherpa-onnx 模型目前只有 GitHub release。`npm run verify:local-models --workspace @nova-personal-agent/desktop` 会对每个下载源发一个 1 字节的 Range 请求，确认文件大小与目录一致，并确认支持断点续传。

| 环节 | 模型 | 下载大小 | 说明 |
|---|---|---|---|
| LLM | Qwen3.5 0.8B | 0.7 GB | 最省资源；不适合任务执行 |
| LLM | MiniCPM-V 4.7 1B | 1.8 GB | 视觉较强；不适合任务执行 |
| LLM | Qwen3.5 2B | 1.9 GB | 8 GB 内存 Mac 的默认档 |
| LLM | Gemma 4 E2B | 3.4 GB | 备选，中文偏弱 |
| LLM | Qwen3.5 4B | 3.4 GB | 16 GB 及以上 Mac 的默认档 |
| ASR | SenseVoice Small / Paraformer 中英流式 / Qwen3-ASR 0.6B | 0.17–0.88 GB | 默认 SenseVoice |
| TTS | Kokoro 中英 v1.1 / Matcha 中英 | 0.13–0.15 GB | 默认 Kokoro |

设备适配先看平台，再看物理内存：本地模型只支持 Apple 芯片的 Mac，其他平台和架构显示「不支持此设备」，下载请求由服务端拒绝，macOS x64 安装包也不带引擎文件。内存低于最低要求时不可下载，介于最低和建议之间时可下载但提示，达到建议值时标为「推荐」。

## 桌面端架构

- `local-models/manager.mjs`：下载管理。下载中的文件放在 `userData/local-models/.partial/<id>/`，用 HTTP Range 断点续传；每个文件校验 sha256 后，压缩包只解出白名单内的条目，最后整体 rename 到 `userData/local-models/<id>/` 并写入安装标记。镜像失败时换下一个源；下载前检查磁盘空间。
- `local-models/llama-server.mjs`：同一时间只运行一个 llama-server，监听 `127.0.0.1` 随机端口，每次启动生成随机 bearer key。key 通过 `--api-key-file` 传入（文件权限 0600，服务就绪后删除），不会出现在进程列表里。参数带 `--jinja`（模型原生工具调用模板）和 `--mmproj`。同一模型在后台重启时复用已经加载好的进程；退出应用或发起新的启动时，仍在加载的旧启动会被放弃，不会拖住退出流程。
  - 停止：所有停止请求共用同一次清理（SIGTERM，超时后 SIGKILL），新引擎等旧进程退出后才启动；SIGKILL 之后仍不退出的进程不再等待，pid 记录保留给下次启动清理。退出应用时最多等 6 秒就强制结束引擎，进程 `exit` 事件里再兜底一次；退出开始后，还没完成的后台启动不会再加载模型。
  - 就绪：除了 `/health` 正常，还要求这个子进程自己的日志报告在该端口监听，避免把占用端口的其他程序当成引擎。
  - 崩溃：在原端口、用原 key 重启，runtime 的连接地址不变；10 分钟内最多自动重启 2 次，再失败就在设置页显示错误并发系统通知。
  - 残留：每次启动前，清掉上次应用异常退出留下的引擎进程和 key 文件。只结束父进程已退出、可执行文件是 llama-server、且 `--api-key-file` 完整路径与记录一致的进程，不碰用户自己的 llama-server；读不到进程信息时保留记录。
  - 日志只记录错误码和原因，不记录请求内容。
- `local-models/settings.mjs`：设置项 `modelService: cloud|local` 和 `localModels {llm, asr, tts, stages}`。启动后台时，把选为本地的环节改走 runtime 现有的 `self-hosted` 通道（`SELF_HOSTED_LLM_BASE_URL` + `MODEL_ROUTES`）。本地引擎不可用时仍然选 self-hosted 并给空地址，让 runtime 明确报错，而不是悄悄改用用户已经切走的付费云端服务。
  - Host Space：路由原本保存在 Space 自己的配置文件里。本地模式下会读取这些路由，把本地环节合并进去，再通过 `MODEL_ROUTES` 传给 runtime。因此本地模式开启期间，Space 的模型路由编辑器是只读的。
  - 没有单独配置的环节默认跟随对话模型。对话切到本地之前，桌面端先用 runtime 的 `implicitModelRoutes` 算出这些环节（含视觉监控）在云端的实际模型并写进 `MODEL_ROUTES`，所以留在云端的环节不会被悄悄带到本地。对应的云端 key 没配时，该环节报“未配置”。例外：OpenAI 和 Gemini 没有已验证的视觉适配，没有单独配置的视觉监控会跟随对话走本地引擎，同时清除原来的 `WATCH_MODEL`。
  - `MODEL_ROUTES` 读不出来时原样交给 runtime 报错，不用生成的路由覆盖。
  - self-hosted 只有一组连接配置（`SELF_HOSTED_LLM_*`）。如果某个仍走云端的环节用的是远程自建服务，就无法同时接本地模型；没有单独配置、但默认跟随到远程自建服务的环节也算，远程地址没填的也算。这种情况下不启动本地引擎，设置页提示冲突，runtime 报配置错误。
- 体验对话（`experience-model.mjs`）跟随「任务执行与对话」：选本地时只用本地引擎，不可用就报 `experience_unavailable`，不会改用云端 key 或托管的试用模型；选云端时与云端模式相同，没配 key 仍会用托管的试用模型。
- 设置页「模型 → 本地模型」：云端/本地开关、模型卡片（大小、内存要求、适配标签、许可证、下载/暂停/删除）、折叠的「高级配置」（逐环节选择本地或云端）。

下载进度每 200 毫秒最多通知一次界面，每个文件的开始和完成除外。删除模型时先标记为正在删除，期间不能重新下载。

环节对应关系：「任务执行与对话」对应 `conversationText` 和 `CASCADE_LLM_*`；「信息整理与后台」对应 `support`、`fast`、`compressor`。`watch`（视觉监控）和 `embedding` 继续使用云端配置。

## 本地工具集

任务执行与对话用本地模型时，桌面端设置 `CONVERSATION_TOOL_PROFILE=local`，所有档位使用同一个固定工具集；各模式原有的权限仍然生效，两者取交集：

| 模式 | 可用工具 |
|---|---|
| Chat | `search__search`、`memory__remember`、`memory__lookup` |
| Plan | 上述工具中 Plan 允许的部分，加 `publish_plan` |
| Build | `file_read`、`file_write`、`file_edit`、`shell_execute`、`finish_build`，加 Chat 的三个工具和 `cancel` |
| 语音委派（级联管线） | 另有 `dispatch`、`cancel`，不能派发给电脑、浏览器和手机执行器 |

- 不开放定时任务、记忆检索（recall/evidence）和电脑操作。提示词只多一行，告诉模型这些不支持、到哪里改成云端模型；Chat 提示词在本地模式下不再把定时任务引向 Plan/Build。
- 定时运行保持原有的只读范围；集成语音使用自己的云端模型，不受影响。
- 不带会话 ID 的旧客户端走共享图。那里的执行器保持注册（其他会话和定时运行要用），由工具视图和宿主入口共同限制；停止任务始终允许。共享图的 `dispatch` schema 仍会列出这些执行器（schema 与注册的执行器必须一致），派发时由宿主拒绝。
- 启动时先清除继承来的 `CONVERSATION_TOOL_PROFILE` 和 `LOCAL_ENGINE_BASE_URL`，云端模式不会被环境变量收窄。

**本地引擎适配**（`self-hosted-tool-schema.ts`）：桌面端把自己引擎的地址写进 `LOCAL_ENGINE_BASE_URL`，runtime 只对与它完全一致的地址启用，其他 self-hosted 端点（包括本机上的）收到的 schema 和参数保持原样。
- 去掉 llama.cpp 无法表达的顶层分支，嵌套的按类型分支合并成一个带枚举的对象，字段说明里标注适用范围（语言跟随当前提示词，中文或英文）；`\d` 改为 `[0-9]`；`origin_ref` 由宿主提供，不发给模型。
- 每个分支都要求的字段（`operation`，以及 `task` 的 `source_refs`）合并后仍是必填。
- 收到调用后，只删除属于其他 operation/类型的字段，以及值为 null 或空字符串的可选 `cursor`。其他空值不删，因为省略 `slot`、`since`、`task_id` 会扩大读取或操作范围。不认识的字段、operation 原样交给宿主；多数工具会按完整 schema 拒绝，但共享图的 `cancel`/`dispatch` 入口沿用原有行为，会忽略不认识的字段。

## 工具调用评测

- `runtime/eval/local-tools/`：单轮中文用例，使用 runtime 真实的 `frontendInstructions(modules)`、工具 schema 和本地引擎适配，参数按宿主的完整 schema 打分，并检查 `memory__remember` 的引文来自当前用户原话。`--profile task|chat|local|local-chat`；本地工具集不支持的请求改为“必须如实拒绝”。
- `runtime/eval/local-agent/`：8 个多步编程任务，用真实的本地工具执行器，检查磁盘结果，以及要求的验证是否真的执行过。模型写的命令在 macOS sandbox-exec 里运行：不能联网、不能写项目外的文件、不能读用户主目录；没有沙箱时拒绝运行。

```bash
# 在独立输出目录构建，不要用共享的 runtime/dist；命令会打印根目录，--dist 指向其下的 runtime/dist
(cd runtime && node scripts/test-isolated.mjs --output-root <绝对路径> --run-id <会话 ID> self-hosted-tool-schema)
node runtime/eval/local-tools/run.mjs --dist <runtime/dist> --llama-server clients/desktop/build/llama.cpp/llama-server \
  --gguf <model.gguf> --mmproj <mmproj.gguf> --label qwen3.5-4b --profile local --repeat 2 --out report.json
```

**定档门槛**：
- `recommended`：通过率 ≥ 85%、选对工具 ≥ 90%、参数合法 ≥ 95%、误调用 ≤ 10%，四项全部达到。
- `unsupported`：通过率低于 50%。不会被选为默认模型，选中时设置页给出警告。
- `experimental`：其余情况。

**结果**：llama.cpp b12400，M5 / 32 GB，开启 thinking。轮次不同，列在表里。

| 档位 | 工具集 | 轮数 | 通过 | 选对工具 | 参数合法 | 误调用 |
|---|---|---|---|---|---|---|
| Qwen3.5 4B | local | 8 | 93.6% | 95.1% | ≥ 99% | 10.0%（12/120） |
| Qwen3.5 4B | local-chat | 6 | 89.1% | 94.2% | 97.5% | 10.7%（9/84） |
| Qwen3.5 2B | local | 2 | 55% | 61% | 91% | 33% |
| Qwen3.5 2B | local-chat | 2 | 73% | 77% | 96% | 18% |
| Gemma 4 E2B | local | 2 | 62% | 68% | 100% | 20% |
| Gemma 4 E2B | local-chat | 2 | 65% | 73% | 100% | 4% |
| Qwen3.5 0.8B | local-chat | 2 | 31% | 54% | 66% | 50% |
| MiniCPM-V 4.7 1B | local-chat | 2 | 27% | 35% | 65% | 43% |

Build 任务（每个任务 2 次）：4B 16/16；2B 11/16。

**定档**：4B、2B、Gemma 为 `experimental`，0.8B 和 MiniCPM 为 `unsupported`。4B 的 local 误调用正好在门槛上，local-chat 没有达到，所以不标 `recommended`。

**怎么读这些数字**
- 单轮波动很大：4B 每轮误调用在 0% 到 29% 之间，单次达标不能作为定档依据。4B 的 8 轮包含一次只有 88%、误调用 17% 的运行；它发给模型的内容与后面相同，但用的是改严之前的打分。
- 其他档位只有 2 轮，2B 的 55% 离 50% 门槛很近。
- 用例是调试提示词和适配时用过的同一批，没有另外的留出集，线上表现可能更低。
- **以上数字是在最近一轮适配和打分改动之前测的，尚未重测。** 之后 `operation`/`source_refs` 改为必填、只删空 `cursor`、打分更严，Build 评测加了本地提示行和沙箱。
- 单轮评测不统计宿主拒绝后下一轮能否修正，也不检查 `source_refs` 是否编造。Build 评测只提供五个 Build 工具，没有搜索、记忆和 `cancel`。
- 完整工具集下的旧结果（不同提示词和 schema 变体，4B 89%–98%，2B 53%–59%）和这里的用例构成不同，不能直接相减。

**观察到的问题**
- **4B**：失败集中在“提醒我”一类请求，会用 `memory__remember` 记下来，或在 Chat 里把用户引向 Plan/Build。local 下其余类别都在 7/8 以上，只有“缺信息时追问”是 13/16；local-chat 下引导切换模式的用例是 12/18。
- **2B 和 Gemma**：主要是选错工具或不调用工具，属于能力下限，精简提示词和去掉记忆工具都没有解决；还会声称做了没做的事。
- **1B 及以下**：Chat 里也不可靠。

## 实现状态

已完成（`feat/local-models` 分支）：
- 模型目录、下载管理、设备适配，以及设置数据模型和启动环境映射，均有单元测试。
- llama-server 进程管理，以及设置页的本地模型面板。
- Mac 打包：llama-server 和它依赖的 dylib 已纳入 extraResources、原生资源清单和签名流程。
- 端到端验证：在 M5 / 32 GB 上用 Qwen3.5 4B Q4（带 mmproj）测试，模型 3.4 秒内加载完成，不带 key 的请求返回 401；两个中文工具调用（创建提醒、检索记忆）都选对了工具，参数是合法 JSON；生成速度约 26–33 tok/s。runtime 自带的流式 chat-completions 客户端也能和它完成两轮工具调用。

未完成：
- **打包验证**：`package:mac*` 会先运行 `npm run fetch:llama-server`，下载固定版本 `b12400` 并校验 sha256，只保留 llama-server 和它链接的 10 个 dylib（约 32 MB，全部是普通文件）。这些文件装进 `Resources/native/llama.cpp/`，原生资源清单把 llama-server 登记为 `llama_server`，dylib 会被自动扫描进清单，再由签名钩子逐个签名。还没有用正式证书打包、公证并在干净机器上验证启动。
- **本地视觉**：runtime 的模型目录把 `self-hosted` 标为纯文本，需要按本地模型的能力放开图片输入。
- **mobile-use**：桌面执行器的 `EXECUTOR_BASE_URL/MODEL/MODEL_FAMILY` 指向本地 VLM。
- **语音级联**：基于 sherpa-onnx、兼容现有 self-hosted ASR/TTS 协议的本地语音服务，加上设置页的 ASR/TTS 卡片。
- **iOS**：`clients/flutter/packages/nova_local_ai`（llama.cpp xcframework + sherpa-onnx），`ModelProtocol.local`、`SpeechProvider.local`，后台下载，以及 increased-memory-limit entitlement。
- sherpa-onnx 模型的国内镜像。
