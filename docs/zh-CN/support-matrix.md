# 支持矩阵

按当前代码中的适配器和能力白名单整理。这里的“支持”表示已接入，不代表所有模型、设备和平台组合都通过了实机验收。

## 语音管线

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../../assets/architecture/voice-pipeline.zh-CN.dark.svg">
  <img src="../../assets/architecture/voice-pipeline.zh-CN.light.svg" alt="双模式语音管线（集成 vs 级联）" width="100%">
</picture>

| 能力 | 集成管线 Integrated | 级联管线 Cascaded |
|---|---|---|
| 处理方式 | 一个实时模型直接处理语音 | 语音识别 → 语言模型 → 语音合成 |
| 默认组合 | Qwen `qwen-audio-3.0-realtime-plus` | 火山 ASR → DeepSeek `deepseek-flash` → 火山 TTS |
| 语音打断 | 已接入 | 已接入 |
| 编码任务、搜索和记忆工具 | 根据已启用能力提供 | 根据已启用能力提供 |
| 对话中的摄像头画面 | 不支持 | 当前版本未接入 |
| Loop Camera 独立监控 | v1.0 桌面应用暂不提供，仅运行时 | v1.0 桌面应用暂不提供，仅运行时 |
| iPhone 文字输入 | 不提供可编辑输入 | 主机支持可编辑输入时可用 |

选择集成管线时配置较少；需要更换语言模型时，使用级联管线。两者都需要相应模型服务的凭据。

集成模式也可选择 OpenAI（`INTEGRATED_PROVIDER=openai`，默认 `gpt-realtime-2.1-mini`，需 `OPENAI_API_KEY`）或 Gemini Live（`INTEGRATED_PROVIDER=gemini`，默认 `gemini-3.8-live`，需 `GEMINI_API_KEY`），详见 [OpenAI 与 Gemini 服务商](global-providers.md)。StepFun（`INTEGRATED_PROVIDER=stepfun`，预览特性）需配置 `STEPFUN_API_KEY`；Qwen 模型可切换为 `qwen-audio-3.1-realtime-plus`（通过 `QWEN_REALTIME_MODEL`）。PersonaPlex（`INTEGRATED_PROVIDER=personaplex`，桌面设置中标为实验性）连接你自己运行的原生全双工语音服务（`NATIVE_REALTIME_URL`，需 `wss://` 或本机 `ws://`），不需要云端凭据。

## 级联语言模型

| 服务商 | 默认模型 | 看图（见下方视觉模型） | 凭据 |
|---|---|---|---|
| DeepSeek | `deepseek-flash` | 支持 | `DEEPSEEK_API_KEY` |
| Qwen / 百炼 | `qwen-plus` | 默认模型不支持；可换用下列 Qwen 视觉模型 | `DASHSCOPE_API_KEY` |
| 火山方舟 Ark | `doubao-seed-2-0-pro-260215` | 支持 | `ARK_API_KEY` |
| OpenAI | `gpt-6-luna` | 当前 NearSide 适配器不开放 | `OPENAI_API_KEY` |
| Gemini | `gemini-3.5-flash-lite` | 当前 NearSide 适配器不开放 | `GEMINI_API_KEY` |
| OpenAI 兼容 API | 无默认值；需设置 `CASCADE_LLM_MODEL` | 仅 `gpt-6-sol` | `OPENAI_COMPATIBLE_API_KEY` |
| 自托管（OpenAI 兼容端点） | 无默认值；需设置 `CASCADE_LLM_MODEL` | 当前 NearSide 适配器不开放 | 可选 `SELF_HOSTED_LLM_API_KEY` |

OpenAI 兼容 API 指任意云端兼容服务（`OPENAI_COMPATIBLE_BASE_URL`，协议可选 `chat-completions` 或 `responses`）；桌面设置预置了 OpenAI、OpenRouter、SiliconFlow、Moonshot 的地址，可用模型取决于你的账号。

桌面端还可以在对话模型设置里登录 ChatGPT 账号（官方登录）：登录后从账号可用模型中选一个，分别开关“主对话与辅助推理”和“Codex 执行器”是否走该账号；语音识别与合成仍用各自的服务。

可覆盖模型名称，但填写一个自定义名称不会自动获得图像能力。模型本身能否看图，与 NearSide 是否已为它接通图像输入，是两件事。工具调用也需所选模型兼容当前适配器的结构化工具协议。

## 视觉模型

| 服务商 | NearSide 当前识别的模型 |
|---|---|
| DeepSeek | `deepseek-flash` |
| Qwen / 百炼 | `qwen3-vl-plus`、`qwen3-vl-flash`、`qwen-vl-max`、`qwen-vl-plus` |
| 火山方舟 Ark | `doubao-seed-2-0-pro-260215` |
| StepFun | `step-3.7-flash` |
| OpenAI 兼容 API | `gpt-6-sol` |

Build 的电脑操作直接看屏幕时，要求当前对话模型在此表内。Loop Camera 使用独立的监控模型连接（`WATCH_MODEL`，DeepSeek、StepFun、Qwen 或 Ark 的表内模型），因此前台用纯音频模型对话时，仍可由单独的视觉模型执行监控。未知模型不会自动降级到其他模型。

## 语音识别与合成

| 阶段 | 当前适配器 | 默认资源 / 音色 |
|---|---|---|
| 识别 ASR | 火山语音（默认；桌面英文界面默认 Gemini）；Gemini（`CASCADE_ASR_PROVIDER=gemini`）；OpenAI 兼容 API（`openai-compatible`）；自托管流式 ASR（`self-hosted`） | `volc.seedasr.sauc.duration`；Gemini `gemini-3.5-flash`；兼容 API `whisper-1` |
| 合成 TTS | 火山语音（默认）；Gemini（`CASCADE_TTS_PROVIDER=gemini`）；OpenAI 兼容 API（`openai-compatible`）；自托管 TTS（`self-hosted`） | `seed-tts-2.0` / `zh_female_vv_uranus_bigtts`；Gemini `gemini-3.8-flash-tts` / `Kore`；兼容 API `tts-1` / `alloy` |
| 集成语音音色 | Qwen 实时语音 | `longanqian` |

自托管阶段连接你自己运行的端点（`SELF_HOSTED_ASR_URL`、`SELF_HOSTED_LLM_BASE_URL`、`SELF_HOSTED_TTS_URL`），只使用各自专用的可选凭据；仓库提供了流式 Whisper ASR、vLLM LLM 和 Breeze TTS 的参考启动器。云端与自托管阶段可在同一条管线中混用。详见[自托管语音与预设](deployment/self-hosted-voice.md)。

OpenAI 兼容的 ASR / TTS 使用 `COMPATIBLE_ASR_BASE_URL`、`COMPATIBLE_ASR_API_KEY`、`COMPATIBLE_ASR_MODEL` 与对应的 `COMPATIBLE_TTS_*`；桌面设置预置了 OpenAI、OpenRouter、SiliconFlow、StepFun、Together AI、智谱，以及仅 ASR 的 Groq、Mistral 的地址和模型。

使用火山语音时，ASR 与 TTS 共用 `DOUBAO_BIGMODEL_API_KEY`。辅助模型与个人记忆可能仍需要百炼凭据，详见[核心配置](configuration.md)。

## 本地与端侧模型

| 设备 | 推理引擎 | 对话模型 | 语音识别 / 合成 |
|---|---|---|---|
| 桌面（仅 macOS Apple silicon） | llama.cpp | Qwen3.5 0.8B / 2B / 4B（GGUF），可读图；用于主对话和辅助推理，2B、4B 可实验性执行任务 | 不提供本地模型，仍用云端或自托管 |
| iPhone | MLX | Qwen3.5 2B（默认）/ 0.8B，可读图，不调用工具 | sherpa-onnx：SenseVoice Small / Kokoro |
| Android | llama.cpp | Qwen3.5 0.8B，可读图 | sherpa-onnx：SenseVoice Small / Kokoro |

模型按需下载，按设备内存判断能否运行。

## 手机端

| 层 | 可选服务 |
|---|---|
| 集成语音 | Qwen、StepFun、OpenAI、Gemini（只连各家官方端点） |
| 语音识别 / 合成 | 火山语音、Gemini、OpenAI 兼容 API（预置 Groq、OpenRouter、SiliconFlow、StepFun、Together AI、Mistral、智谱）、自托管、端侧模型；ElevenLabs 仅合成 |
| 对话模型 | 预置 OpenAI、Anthropic、Gemini、xAI、DeepSeek、百炼、Moonshot Kimi、智谱、火山方舟、SiliconFlow、StepFun、MiniMax、OpenRouter、Mistral、Groq 等及多家 Coding Plan；也可填自定义端点 |
| 账号登录 | ChatGPT、OpenRouter、Kimi Code、DeepSeek 开放平台 |
| 思考档位 | 每个模型单独设置：自动、关闭、低、中、高 |

详见 [NearSide 手机端](iphone.md)。

## 声纹校验

| 设置 | 行为 |
|---|---|
| 默认关闭 | 通过 `DOUBAO_ASR_VOICEPRINT_ENABLED` 开启 |
| 注册说话人 | `DOUBAO_ASR_VOICEPRINT_ID` 与 `DOUBAO_ASR_VOICEPRINT_NAME` 标识已注册的声纹 |
| 健康检查兜底 | 当 `DOUBAO_ASR_VOICEPRINT_HEALTH_URL` 不可达时，校验会自动关闭（失败即放行） |

实现依据：[voiceprint](../../clients/desktop/src/main/voiceprint.mjs)。

## 连接器

| 连接器 | 权限 | 平台 |
|---|---|---|
| 本机文件夹 | 只读 | 桌面端 |
| Google（Gmail、Calendar） | 只读，经 Composio | 跨平台 |
| macOS 日历 | 只读 | 仅 macOS |
| Apple Mail | 只读 | 仅 macOS |
| 飞书 Feishu | 只读 | 跨平台 |
| GitHub（与你相关的 issue 和 PR） | 只读，直连 | 桌面端 |

配置与授权范围详见[信息来源与连接器](sources-and-connectors.md)。

实现依据：[默认配置](../../runtime/src/config/config.ts)、[语音服务商与凭据](../../runtime/src/config/voice-credentials.ts)、[级联适配器选择](../../runtime/src/config/cascaded-realtime-config.ts)、[视觉模型白名单](../../runtime/src/model/vision-capability.ts)、[兼容服务预置](../../clients/desktop/src/renderer/compatible-providers.mjs)、[本地模型目录](../../clients/desktop/src/main/local-models/catalog.json)、[手机模型预置](../../clients/flutter/lib/agent_core/model_presets.dart)。
