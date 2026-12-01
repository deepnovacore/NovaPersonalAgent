# 本地模型（端侧 ASR / LLM / TTS）

状态：1.1.0 进行中。macOS 桌面端的任务执行已接通本地 LLM，下面「实现状态」列出已完成和未完成的部分。

## 目标与边界

用户可以把「模型服务」切换到本地，按需下载开源模型在设备上运行，并在折叠的高级配置里逐环节选择本地模型或已有的云端服务。中文是第一优先级。

- **平台**：macOS（仅 Apple 芯片）和 iOS 17+ 的 Flutter 客户端优先；Android、Windows 只保证模型目录和接口可移植。
- **引擎**：桌面端 LLM 用 llama.cpp（GGUF，带 mmproj 视觉投影）；iOS 端 LLM 用原生 MLX（`mlx-swift-lm`），看图的 MiniCPM-V 也在 MLX 上，选型依据见「iOS 端侧模型」。ASR/TTS 两端统一用 sherpa-onnx。
- **交付顺序**：任务执行 → mobile-use 任务执行 → 语音级联管线。
- **不做**：Apple 系统模型、全双工语音、声音克隆、本地 embedding、自定义 GGUF 导入、iOS 后台推理（iOS 不允许后台使用 GPU）、iOS 上的 mobile-use（沙盒不允许操作其他 App）、旧的原生 iOS 客户端。

## 模型目录

`clients/desktop/src/main/local-models/catalog.json` 是唯一来源。每个文件都固定了字节数和 sha256，LLM 同时有 ModelScope 和固定 commit 的 Hugging Face 两个下载源，按界面语言决定先用哪个：中文先用 ModelScope（国内可直连），英文先用 Hugging Face，另一个作为备用。sherpa-onnx 模型也补了 ModelScope 源（字节数与 sha256 不变），原来的 GitHub / Hugging Face 源作为备用；只有 Matcha 的压缩包在 ModelScope 上没有同字节副本，仍只有 GitHub 源。这些 ModelScope 副本都在第三方用户仓库里（sherpa-onnx 维护者自己的仓库没有这些压缩包），内容靠固定的 sha256 保证，仓库被删时回退到备用源。`npm run verify:local-models --workspace @nova-personal-agent/desktop` 会对每个下载源发一个 1 字节的 Range 请求，确认文件大小与目录一致，并确认支持断点续传。ModelScope 对小文件（非 LFS）的 Range 请求返回 200 加 `Content-Range`，只给请求的那一段；下载管理和验证脚本都把它当作续传处理。

目录里引擎为 `mlx` 的三个条目（`qwen3.5-2b-mlx`、`qwen3.5-0.8b-mlx`、`minicpm-v4.7-1b-mlx`）只给 iOS 用，桌面端不列出、不下载。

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
- **iOS**：见下一节；真机端到端验证未完成。

## iOS 端侧模型

状态：非界面部分和界面入口（模型服务页、对话模型页「本地」分段、语音服务的本机离线语音）都已实现。Flutter 应用里的整条链路还没有在真机上端到端跑过。

### 边界

- 端侧 LLM 只做纯实时对话，零工具：`LocalModelClient` 忽略工具参数，只把系统/用户/助手的轮次交给引擎。三个模型可选：Qwen3.5 2B 6bit（默认）、Qwen3.5 0.8B 8bit、MiniCPM-V 4.7 1B（JANG_8M）。上下文 4096，默认关闭 thinking。量化档按下文「量化门槛」选。
- 三个模型都能看照片：最近一条带图的用户消息最多带 2 张图，更早的图只写成「[image]」，每张按 512 token 计入上下文预算。Qwen 按像素上限缩到至多 512 个视觉 token（`ChatSession` 默认缩到 512×512 以内，认不清截图，必须覆盖）；MiniCPM-V 大图切成缩略图加最多 4 个切片。
- 记忆观察器只在 Qwen3.5 2B 上运行；另外两个模型没有评测过记忆抽取。
- 离线通话跟随对话：对话选的是端侧模型且已装，通话就用它；否则按 2B、0.8B、MiniCPM-V 的顺序取第一个已装的，一个都没装时下载入口指向对话选的模型（没选过就是 2B）。通话设置里存的模型 id 只是占位，`VoiceSettings.read` 每次读取时才定下用哪个，所以对话换模型后通话立刻跟着换，也不会因为只装了小模型而被要求再下 2B。删除模型时，只要还剩别的端侧模型，通话就留在本机；一个都不剩才改回云端。0.8B 和 MiniCPM-V 的离线通话还没有在真机上验证过。
- 端侧 ASR/TTS 用 sherpa-onnx，默认 SenseVoice Small 和 Kokoro 中英 v1.1。
- 只在前台推理：进后台或收到内存警告即卸载 LLM 和语音模型。
- 对话选了本地模型、又没有单独配置后台模型时，画像整理等后台用途报「未配置」，定时任务直接失败，都不会在端侧运行。

### 引擎 Spike

首选原生 MLX，四项门槛全过才采用，否则退回 llama.cpp xcframework（`b12400`）。实测环境：`mlx-swift-lm` 3.33.0、`mlx-swift` 0.33.0、`swift-transformers` 1.4.0、`sherpa_onnx` 2.0.3，Xcode 27.2；Mac 为 M5 / 32 GB，真机为 iPhone 13 Pro（A15，6 GB，iOS 27.2），未加 increased-memory-limit。

| 门槛 | 结果 |
|---|---|
| Qwen3.5 架构支持 | 通过。`mlx-community/Qwen3.5-2B-4bit`（`model_type: qwen3_5`）在 Mac 和 13 Pro 上都能加载、生成，`enable_thinking: false` 生效 |
| `mlx.metallib` 随 Flutter iOS 工程打包 | 通过。Flutter Runner 的 Release / iphoneos 构建（未签名）里有 `mlx-swift_Cmlx.bundle/default.metallib`（4.7 MB）和 `Frameworks/SherpaOnnxC.framework`（27 MB）；MLX 静态链进 Runner。这是构建产物检查，Runner 里的运行时加载未验证 |
| 从 ModelScope 下载后的本地目录加载 | 通过。只需 `config.json`、`chat_template.jinja`、`model.safetensors`、`tokenizer.json`、`tokenizer_config.json` 五个文件 |
| ASR + LLM + TTS 同驻内存不越界 | 13 Pro（6 GB）上通过，两次都完整跑完、未被系统杀掉。8 GB 机型未验证 |

结论：采用 MLX。

**体积**：两个新依赖让应用包增加约 31 MB（metallib 与 sherpa 框架），另加静态链进 Runner 的 MLX 代码，后者未单独测量；独立 Spike 应用里 MLX 及其依赖约 44 MB。

**构建前提**：编译 MLX 需要 Xcode 的 Metal Toolchain 组件，每台构建和发版机器都要先执行 `xcodebuild -downloadComponent MetalToolchain`，否则报 `cannot execute tool 'metal'`。

**内存（13 Pro，默认单应用上限实测约 3072 MB）**

| 状态 | 占用 |
|---|---|
| 只加载 LLM | 约 1.17 GB |
| 只加载 SenseVoice + Kokoro | 约 0.67 GB，峰值 0.70 GB |
| 三者同驻、空闲 | 约 1.69 GB |
| 三者同驻、普通对话轮峰值 | 1.98–2.04 GB（余量约 1.0 GB） |
| 三者同驻、上下文填到约 3.7K token 的峰值 | 2.42–2.46 GB（余量约 0.6 GB） |

- 上下文填满的那一轮，两次运行里有一次收到 2 次内存警告。按当前实现，内存警告会卸载模型并中断这一轮。目录要求 iOS 至少 6 GB（13 Pro 实测能跑通）、建议 8 GB；按标称容量判断（物理内存按十进制 GB 取整，6 GB 机型实际只报约 5.5 GiB）。8 GB 机型的上限和余量未验证。
- 以上是纯文本时的结果，当时不需要 increased-memory-limit。三个模型都能看图后，主应用加了 `com.apple.developer.kernel.increased-memory-limit`（扩展不加），以 3.5 GB 为预算；App ID 要开启 Increased Memory Limit 能力。iPhone 13 Pro 上实测上限约 4.3 GB（十进制，加载前占用 + 剩余可用）。
- 卸载 LLM 后内存基本全部归还（只跑 LLM 时回到 57 MB）。sherpa-onnx 两个模型卸载后仍残留约 215–440 MB，原因未查明。

**速度**

| 项 | Mac（M5） | iPhone 13 Pro |
|---|---|---|
| LLM 加载 | 0.6–1.6 秒 | 1.2–2.5 秒 |
| 首字（预热后，普通轮次） | 约 0.1 秒 | 0.35–1.1 秒 |
| 首字（首次运行，编译 Metal kernel） | 约 17 秒 | 约 7 秒 |
| 生成速度 | 50–70 tok/s | 24–26 tok/s |
| 一次性重新编码约 3.7K token 上下文 | 未测 | 14–20 秒（185–264 tok/s） |
| SenseVoice 识别 5.6 秒音频 | 未测 | 0.14 秒 |
| Kokoro 合成（实时率） | 未测 | 约 1.05，比实时略慢 |

- 首次编译的 kernel 会缓存，之后新进程的第一次生成只要约 0.35 秒；重装应用或系统更新后是否要重新编译，未验证。
- 引擎在同一段对话里复用 KV 缓存（Qwen 的复用问题已修，见「真机实测」末条）；这里的预热首字是短对话的数字。
- 「首字 < 1 秒」在 13 Pro 上预热后的普通轮次基本达到（0.35–1.1 秒），首次运行和重新编码长上下文时达不到。

**sherpa-onnx**：官方 Flutter 包 `sherpa_onnx` 2.0.3 自带 `Package.swift`，在部署目标 iOS 17、纯 SwiftPM（无 Podfile）下能链接；模拟器（iOS 27.2）和 13 Pro（iOS 27.2）上识别、合成都跑通。实际 iOS 17 系统上的行为未验证。

SenseVoice 默认已从 2025-09-09 粤语微调版（英文全大写、丢字母，开逆文本归一化会丢句首的字）换回 2024-07-17 多语版，id 不变。逆文本归一化仍关着：升级后新包下载完成前，手机上可能还在跑旧版，而旧版开它会丢字；新版开它只是多了标点和阿拉伯数字。2026-11-27 用 macOS 合成的 10 句中英与中英夹杂录音加上游样例对比：英文句新版基本无错，旧版每句 1–3 处错；纯中文两版都对，新版带标点。中英夹杂里的英文专有名词（GitHub、pull request）两版都会错。上游没有 ModelScope 镜像，目前只有 GitHub 一个下载源。旧版本安装在新包下载完成前继续可用（离线通话和听写不中断），模型行显示「有新版本」，下载后原地替换。

离线通话（听、想、说都在手机上）的限制：只能聊天，不能派活；只能在前台进行（App 进后台会卸载模型）；之前派出去的任务在离线通话中结束时，本机模型不会播报结果。

已知问题，尚未处理：
- Kokoro 会静默跳过词典外的英文词（如「iPhone」「GitHub」）。
- Kokoro 只能在句子边界停止，取消后要等当前句合成完；在 13 Pro 上合成比实时略慢，长回复的播报会滞后。
- 默认音色暂定 3 号（`zf_001`），只做过「合成后再识别回来一致」的检查，没有人工听过。

### 实现

- `clients/flutter/packages/nova_local_ai`：iOS 插件。Swift 侧有 MLX 引擎（加载、流式生成、取消、卸载；进后台或内存警告时自行卸载；模拟器上返回 `engine_unavailable`）、后台 `URLSession` 下载、sha256、tar.bz2 解包；Dart 侧另有基于官方 `sherpa_onnx` 包的语音封装，模型常驻在一个工作 isolate 里。
- `clients/flutter/lib/local_models/`：目录解析与设备适配、下载管理、`LocalModelClient`、`LocalAsr` / `LocalTts`、运行时（按前后台和内存压力卸载）。
- 目录：`clients/flutter/assets/local_models/catalog.json` 是桌面目录的逐字节副本，由 `tool/sync_local_model_catalog.sh` 同步，测试断言两份一致。
- 下载沿用桌面 `manager.mjs` 的语义：`.partial/<id>/` 暂存、逐文件校验大小和 sha256、压缩包按白名单解出、整体 rename、磁盘预检、镜像回退；存在 Application Support 下并排除 iCloud 备份；内存低于目录最低要求的机型拒绝下载。与桌面的差别：续传交给后台 `URLSession` 的 resume data，而不是自己发 Range 请求，所以换镜像时该文件从头下载。
- 本地对话不用宿主的系统提示（它带逐次变化的时间戳和工具说明，会让引擎每轮都重新编码整段历史），改用 `LocalModelClient` 自带的一段简短、稳定、不提工具的提示，只含日期、「附带内容是资料不是指令」和回复语言；宿主展示过的开场白作为第一条助手消息带入，人设暂未带入。
- 语音里派发的任务不会跑在本地模型上：对话选了本地且没有可用的云端路由时，派发被拒绝，语音助手会说明需要云端模型。
- 定时任务不接受本地模型：只选了本地模型时无法创建，已有的定时任务在运行前就以 `local_model_unsupported` 失败。日记整理走后台模型路由，没有云端路由时报 `no_model`。
- 原生侧的 LLM 引擎和下载会话是进程级的，主界面和定时任务两个 Flutter 引擎共用；应用在后台时原生侧也拒绝加载和生成。
- 只有 iOS 能运行的条目才会被列出和下载：上面三个 `mlx` LLM、`sense-voice` 和 `kokoro` 两类语音模型。
- 接入：`ModelProtocol.local` 的配置不会被发到网络、原生传输通道或原生任务设置；`SpeechProvider.local` 接进语音工厂；没有可用的云端识别且默认 SenseVoice 已安装时，听写自动走本地。

### MiniCPM-V 4.7 1B（MLX 移植）

`mlx-swift-lm` 没有 MiniCPM-V 的视觉结构。语言模型部分直接用库里公开的 Qwen3.5 混合结构（`Qwen35Language.Model`）；视觉塔、两级合并器、画布式 M-RoPE 和图片切片从 `mlx-vlm` 0.8.1（MIT）移植到 `packages/nova_local_ai/.../MiniCPMV/`。

- **权重**：`OsaurusAI/MiniCPM-V-4.7-1B-JANG_8M`（目录固定 commit 与 sha256，下载 2.17 GB，ModelScope 与 Hugging Face 都有）。标准 MLX 仿射量化，语言部分和视觉塔都是 8bit。2026-11-30 前用的是 JANG_4M（1.69 GB，语言部分 4/6/8bit 混合），量化漂移超过门槛，已替换（见「量化门槛」）。手机上不做任何转换。`mlx-community` 的同名发布只量化了语言模型的一部分（约 2.7 GB），没有采用。这是第三方发布，面向它自己的运行时：卷积权重已转成 MLX 排布，归一化权重却保留原始值（要加 1 才能用）。加载时靠随包的 `jang_config.json` 识别并补加，所以目录必须带上这个文件。
- **与参考实现对照**（`tool/minicpm_reference.py` 导出，`MiniCPMVParityTests` 比较，三张图覆盖 3×1、2×2、1×3 切片）：token 和位置编码完全一致；视觉特征在 float32 下相对误差 0.15%，bfloat16 下约 2.2%（参考实现自己的 bfloat16 与 float32 相差 2.7%）；贪心解码回答逐字相同。
- **实测（Mac M5，Release，量化版权重）**：加载 0.9 秒，常驻 1.68 GB；带一张图首字 0.3–0.6 秒，峰值 2.31 GB；生成约 126 tok/s。中文通知、仿手机设置页截图的文字都认对。1200 万像素照片的预处理约 0.3 秒（Debug 构建要 30 秒以上，不能拿 Debug 判断速度）。
- **质量抽查**：数字和城市回忆、算术、推理基本全对；「我叫什么名字」这类问题原始权重也是 0/5，常自报是 MiniCPM。是模型本身的行为。
- 移植测试需要 MLX：`NOVA_MLX_TESTS=1 xcodebuild test -scheme NovaLocalAiCore-Package`，环境变量加 `TEST_RUNNER_` 前缀传入。

### 看图（三个模型）

Qwen3.5 用 `mlx-swift-lm` 的 `VLMModelFactory` 加载。下载的权重本来就带视觉部分，缺的图片处理配置由库从 `config.json` 补出，下载清单没有改。视觉部分第一次看图时才读进内存，之后随模型一起卸载。

Mac M5、Release、MLX 实测（测量时机器有其他负载，时间仅供参考）：

| 模型 | 加载后常驻 | 看图后常驻 | 带图峰值 | 首字 |
|---|---|---|---|---|
| Qwen3.5 0.8B | 0.42 GB | 0.66 GB | 1.62 GB | 0.6–0.9 秒 |
| Qwen3.5 2B | 1.06 GB | 1.75 GB | 2.49 GB | 1.3–2.5 秒 |
| MiniCPM-V 4.7 1B | 1.68 GB | 1.68 GB | 2.31 GB | 0.3–0.6 秒 |

- 中文通知、仿手机设置页截图、客厅照片（含放大到 1200 万像素）三个模型都认对；从带图历史重建对话后追问正常。
- 换成看图加载方式后，纯文本与原加载方式一致：短提示词 logits 首选相同、平均差约 0.04；384 到 1834 token 的长对话两者都正常。贪心回答偶有分叉。
- 在 M5 的 Mac 上，MLX 0.33 单次前向超过一定长度（1500 token 复现，512 正常）会在编译 Metal 内核时崩溃，两种加载方式之前就有。应用按块喂提示词，不会走到；A19 及以后的 iPhone 上未验证。

### 真机实测（iPhone 13 Pro，6 GB，iOS 27.2，Release，带上述 entitlement）

用应用的本地运行时和客户端跑：每个模型依次算术、看中文通知、追问、看设置页截图、看 1200 万像素照片，再把离线语音识别和合成模型一起装进内存后看两张图。三个模型全部跑完，没有被系统终止。

| 模型 | 加载后占用 | 对话与看图后 | 峰值 | 首字（纯文字 / 带图） |
|---|---|---|---|---|
| Qwen3.5 2B | 1.34 GB | 约 2.0 GB | 3.33 GB（与语音模型同驻看 1200 万像素照片） | 3.7 秒 / 4.5–8.1 秒 |
| Qwen3.5 0.8B | 0.81 GB | 约 1.0 GB | 与语音同驻约 1.6 GB | 0.8 秒 / 1.6–2.3 秒 |
| MiniCPM-V 4.7 1B | 2.12 GB | 约 2.0 GB | 2.67 GB 以上（内存警告时刻） | 5.6 秒 / 4.8–10 秒 |

- 峰值 3.33 GB 超过没有 entitlement 时约 3.07 GB 的上限，所以 entitlement 是必需的。
- 过程中出现 3 次内存警告（2B 两次、MiniCPM 一次），引擎按设计释放缓存，回复没有中断。
- 首次运行包含 Metal kernel 编译，首字时间偏大。
- 认图：通知、截图、照片三个模型都认对。0.8B 的算术回答前复述了系统提示里“不能用工具”的内容。
- **Qwen 的对话缓存没有复用（已修）**：`ChatSession` 每一轮都从头编码整段历史（命中 0），纯文字对话、原来的纯文本加载方式也一样。两个原因，都在复用的前提「新提示词必须以缓存里的 token 开头」上：
  1. Qwen3.5 的对话模板在关闭思考时，会把更早回复前面的空 `<think>\n\n</think>\n\n` 去掉，而缓存里那一轮回复正是在它后面生成的；这个缓存是混合结构，不能回退，库只能重算。MiniCPM-V 的模板保留它，所以一直能复用。`ChatTemplate.swift` 在加载时改模板里写“更早回复”的那一行，关闭思考时保留空思考块。
  2. 图片处理器给带图的输入附一个全 1 的注意力掩码，库见到掩码就不复用。`QwenLoader.swift` 的处理器包装把全 1 的掩码去掉（有补齐的掩码才保留）。
  修后 Mac 上 0.8B 与 2B：追问只读 16–21 个新 token，原来是整段历史（看图后约 600）；回答与每轮从头重算的结果逐字一致（`PromptCacheTests`）。带新照片的那一轮仍然要读完整对话。
  iPhone 13 Pro（签名 Release，应用真实链路）：纯文字和看图后的追问首字 2B 约 0.2–0.24 秒、0.8B 约 0.1 秒、MiniCPM-V 约 0.12–0.24 秒。
  仍有的例外：采样偶尔生成的 token 切法和回复文字重新分词的结果不同，下一轮前缀对不上，只能整段重读一次。Mac 上 MiniCPM-V 重复 12 遍同一段对话见到几次；真机上见到一次（4.6 秒）。要避免得按生成时的 token 记历史，库的接口不支持。

### 未验证

- 界面上从下载到发照片的整条链路没有手动走过（真机实测从运行时一层开始）；发热降频未测。
- Flutter 应用里的本地对话、听写、播报在真机上端到端运行。
- 后台下载的真实行为：续传、应用挂起后恢复、被系统终止后接回任务、蜂窝网络。
- 8 GB 机型的内存上限与余量；实际 iOS 17 系统；长时间运行的内存增长与发热降频。
- 上下文预算按 1 字 ≈ 1 token 估算，没有用真实分词器校准。

## 量化门槛

端侧 LLM 的量化权重进目录前，要先和同一模型的 bf16 原版比一次漂移：**KL 均值 ≤ 0.02，并且首选 token 一致率 ≥ 93%**，达不到的不上线。测法是在一段固定的中英多轮对话上逐 token 对比（teacher forcing），走 App 自己的 Swift 加载器：`QuantDriftTests`（`NOVA_MLX_TESTS=1`，环境变量 `NOVA_DRIFT_REFERENCE`、`NOVA_DRIFT_MODELS`、`NOVA_DRIFT_KIND` 加 `TEST_RUNNER_` 前缀）。Python 的 mlx-vlm 0.8.1 读不懂 JANG 和 OptiQ 格式，不能拿它的数字；标准 MLX 量化两边结果一致（MiniCPM 8bit：Swift 0.0041，Python 0.0043）。行为另用 `SmallChatEvalTests` 回放。

2026-11-30 实测（Mac M5）：

| 模型 | 版本 | 体积 | KL 均值 | KL p95 | 首选一致 | 结论 |
|---|---|---|---|---|---|---|
| Qwen3.5 0.8B | 4bit | 0.62 GB | 0.178 | 0.442 | 77.8% | 原用，淘汰 |
| Qwen3.5 0.8B | OptiQ 4bit（混合 4/8） | 0.84 GB | 0.078 | 0.207 | 83.8% | 不达标 |
| Qwen3.5 0.8B | 6bit | 0.81 GB | 0.012 | 0.031 | 93.4% | 达标 |
| Qwen3.5 0.8B | 8bit | 0.98 GB | 0.002 | 0.006 | 96.4% | **采用** |
| Qwen3.5 2B | 4bit | 1.72 GB | 0.145 | 0.400 | 78.4% | 原用，淘汰 |
| Qwen3.5 2B | 6bit | 2.19 GB | 0.009 | 0.025 | 95.8% | **采用** |
| Qwen3.5 2B | 8bit | 2.66 GB | 0.002 | 0.005 | 97.0% | 达标，但超出 iOS 3.5 GB 预算的余量 |
| MiniCPM-V 1B | JANG_4M（混合 4/6/8） | 1.69 GB | 0.086 | 0.276 | 85.7% | 原用，淘汰 |
| MiniCPM-V 1B | JANG_8M | 2.17 GB | 0.003 | 0.013 | 95.8% | **采用** |
| MiniCPM-V 1B | mlx-community 8bit | 2.82 GB | 0.004 | 0.012 | 97.8% | 达标，体积更大 |

0.8B 4bit 在真机上的表现：把用户名当成自己的名字、反问用户、把上一条长回答的格式照抄进故事里。同一段对话换成 8bit，再加低温采样（temperature 0.4、top_p 0.8、top_k 20、presence 1.5），系统提示里再给一个“要工具的请求怎么答”的示范，`SmallChatEvalTests` 三个种子全部答对：自称、称呼用户、不假装设提醒、日期。只换采样参数或精简提示都没用。不给示范的话，连 2B 也会答应“明早 8 点提醒你”。
