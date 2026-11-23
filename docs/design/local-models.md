# 本地模型（端侧 ASR / LLM / TTS）

状态：1.0.2 进行中。macOS 桌面端的任务执行已接通本地 LLM，下面「实现状态」列出已完成和未完成的部分。

## 目标与边界

用户可以把「模型服务」切换到本地，按需下载开源模型在设备上运行，并在折叠的高级配置里逐环节选择本地模型或已有的云端服务。中文是第一优先级。

- **平台**：macOS（仅 Apple 芯片）和 iOS 17+ 的 Flutter 客户端优先；Android、Windows 只保证模型目录和接口可移植。
- **引擎**：LLM 统一用 llama.cpp（GGUF，带 mmproj 视觉投影），ASR/TTS 统一用 sherpa-onnx。
- **交付顺序**：任务执行 → mobile-use 任务执行 → 语音级联管线。
- **不做**：Apple 系统模型、全双工语音、声音克隆、本地 embedding、自定义 GGUF 导入、iOS 后台推理（iOS 不允许后台使用 GPU）、iOS 上的 mobile-use（沙盒不允许操作其他 App）、旧的原生 iOS 客户端。

## 模型目录

`clients/desktop/src/main/local-models/catalog.json` 是唯一来源。每个文件都固定了字节数和 sha256，下载源按顺序尝试：LLM 先走 ModelScope（国内可直连），再走固定 commit 的 Hugging Face；sherpa-onnx 模型目前只有 GitHub release。`npm run verify:local-models --workspace @nova-personal-agent/desktop` 会对每个下载源发一个 1 字节的 Range 请求，确认文件大小与目录一致，并确认支持断点续传。

| 环节 | 模型 | 下载大小 | 说明 |
|---|---|---|---|
| LLM | Qwen3.5 0.8B | 0.7 GB | 最省资源 |
| LLM | MiniCPM-V 4.7 1B | 1.8 GB | 中文和视觉较强 |
| LLM | Qwen3.5 2B | 1.9 GB | 8 GB 内存 Mac 的默认档 |
| LLM | Gemma 4 E2B | 3.4 GB | 备选，中文偏弱 |
| LLM | Qwen3.5 4B | 3.4 GB | 16 GB 及以上 Mac 的默认档 |
| ASR | SenseVoice Small / Paraformer 中英流式 / Qwen3-ASR 0.6B | 0.17–0.88 GB | 默认 SenseVoice |
| TTS | Kokoro 中英 v1.1 / Matcha 中英 | 0.13–0.15 GB | 默认 Kokoro |

设备适配只看物理内存：低于最低要求时不可下载，介于最低和建议之间时可下载但提示，达到建议值时标为「推荐」。

## 桌面端架构

- `local-models/manager.mjs`：下载管理。下载中的文件放在 `userData/local-models/.partial/<id>/`，用 HTTP Range 断点续传；每个文件校验 sha256 后，压缩包只解出白名单内的条目，最后整体 rename 到 `userData/local-models/<id>/` 并写入安装标记。镜像失败时换下一个源；下载前检查磁盘空间。
- `local-models/llama-server.mjs`：同一时间只运行一个 llama-server，监听 `127.0.0.1` 随机端口，每次启动生成随机 bearer key。key 通过 `--api-key-file` 传入（文件权限 0600，服务就绪后删除），不会出现在进程列表里。参数带 `--jinja`（模型原生工具调用模板）和 `--mmproj`。同一模型在后台重启时复用已经加载好的进程；退出应用或发起新的启动时，仍在加载的旧启动会被放弃，不会拖住退出流程。
- `local-models/settings.mjs`：设置项 `modelService: cloud|local` 和 `localModels {llm, asr, tts, stages}`。启动后台时，把选为本地的环节改走 runtime 现有的 `self-hosted` 通道（`SELF_HOSTED_LLM_BASE_URL` + `MODEL_ROUTES`），runtime 本身不改。本地引擎不可用时仍然选 self-hosted 并给空地址，让 runtime 明确报错，而不是悄悄改用用户已经切走的付费云端服务。
  - Host Space：路由原本保存在 Space 自己的配置文件里。本地模式下会读取这些路由，把本地环节合并进去，再通过 `MODEL_ROUTES` 传给 runtime。因此本地模式开启期间，Space 的模型路由编辑器是只读的。
  - self-hosted 只有一组连接配置（`SELF_HOSTED_LLM_*`）。如果某个仍走云端的环节用的是远程自建服务，就无法同时接本地模型。这种情况下不启动本地引擎，设置页提示冲突，runtime 报配置错误。
- 设置页「模型 → 本地模型」：云端/本地开关、模型卡片（大小、内存要求、适配标签、许可证、下载/暂停/删除）、折叠的「高级配置」（逐环节选择本地或云端）。

环节对应关系：「任务执行与对话」对应 `conversationText` 和 `CASCADE_LLM_*`；「信息整理与后台」对应 `support`、`fast`、`compressor`。`watch`（视觉监控）和 `embedding` 继续使用云端配置。

## 实现状态

已完成（`feat/local-models` 分支）：
- 模型目录、下载管理、设备适配，以及设置数据模型和启动环境映射，均有单元测试。
- llama-server 进程管理，以及设置页的本地模型面板。
- Mac 打包：llama-server 和它依赖的 dylib 已纳入 extraResources、原生资源清单和签名流程。
- 端到端验证：在 M5 / 32 GB 上用 Qwen3.5 4B Q4（带 mmproj）测试，模型 3.4 秒内加载完成，不带 key 的请求返回 401；两个中文工具调用（创建提醒、检索记忆）都选对了工具，参数是合法 JSON；生成速度约 26–33 tok/s。runtime 自带的流式 chat-completions 客户端也能和它完成两轮工具调用。

未完成：
- **打包验证**：`package:mac*` 会先运行 `npm run fetch:llama-server`，下载固定版本 `b12400` 并校验 sha256，只保留 llama-server 和它链接的 10 个 dylib（约 32 MB，全部是普通文件）。这些文件装进 `Resources/native/llama.cpp/`，原生资源清单把 llama-server 登记为 `llama_server`，dylib 会被自动扫描进清单，再由签名钩子逐个签名。还没有用正式证书打包、公证并在干净机器上验证启动。
- **工具调用评测**：`runtime/eval/local-tools/` 中文任务集，用来给每个档位定 `taskExecution`（目前全部是 experimental）。如果评测发现参数格式问题，再在 runtime 里加一次修复重试。
- **本地视觉**：runtime 的模型目录把 `self-hosted` 标为纯文本，需要按本地模型的能力放开图片输入。
- **mobile-use**：桌面执行器的 `EXECUTOR_BASE_URL/MODEL/MODEL_FAMILY` 指向本地 VLM。
- **语音级联**：基于 sherpa-onnx、兼容现有 self-hosted ASR/TTS 协议的本地语音服务，加上设置页的 ASR/TTS 卡片。
- **iOS**：`clients/flutter/packages/nova_local_ai`（llama.cpp xcframework + sherpa-onnx），`ModelProtocol.local`、`SpeechProvider.local`，后台下载，以及 increased-memory-limit entitlement。
- sherpa-onnx 模型的国内镜像。
