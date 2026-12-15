# Support matrix

This matrix follows the adapters and capability allowlists in the current code. “Supported” means integrated; it does not certify every model, device and platform combination through real-device acceptance.

## Voice pipelines

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../../assets/architecture/voice-pipeline.en.dark.svg">
  <img src="../../assets/architecture/voice-pipeline.en.light.svg" alt="Voice Pipeline Architecture (Integrated vs. Cascaded)" width="100%">
</picture>

| Capability | Integrated | Cascaded |
|---|---|---|
| Processing | One realtime model handles speech directly | Speech recognition → language model → speech synthesis |
| Default combination | Qwen `qwen-audio-3.0-realtime-plus` | Volcengine ASR → DeepSeek `deepseek-flash` → Volcengine TTS |
| Speech interruption | Integrated | Integrated |
| Coding, search and memory tools | Available according to enabled capabilities | Available according to enabled capabilities |
| Camera frames in conversation | Not supported | Not wired in the current release |
| Independent Loop Camera monitoring | Deferred in the v1.0 desktop app; runtime only | Deferred in the v1.0 desktop app; runtime only |
| iPhone text input | No editable input | Available when the host supports editable input |

Integrated mode needs fewer settings. Use cascaded mode to change the language model. Both require credentials for the selected services.

Integrated mode can also use OpenAI (`INTEGRATED_PROVIDER=openai`, default `gpt-realtime-2.1-mini`, `OPENAI_API_KEY`) or Gemini Live (`INTEGRATED_PROVIDER=gemini`, default `gemini-3.8-live`, `GEMINI_API_KEY`); see [OpenAI and Gemini providers](global-providers.md). StepFun (`INTEGRATED_PROVIDER=stepfun`, preview) uses `STEPFUN_API_KEY`, and the Qwen model can be switched to `qwen-audio-3.1-realtime-plus` (`QWEN_REALTIME_MODEL`). PersonaPlex (`INTEGRATED_PROVIDER=personaplex`, marked experimental in desktop settings) connects to a native full-duplex voice service you run (`NATIVE_REALTIME_URL`, `wss://` or a local `ws://`) and needs no cloud credential.

## Cascaded language models

| Provider | Default model | Images (see vision models below) | Credential |
|---|---|---|---|
| DeepSeek | `deepseek-flash` | Supported | `DEEPSEEK_API_KEY` |
| Qwen / DashScope | `qwen-plus` | Not on the default model; select a listed Qwen vision model | `DASHSCOPE_API_KEY` |
| Volcengine Ark | `doubao-seed-2-0-pro-260215` | Supported | `ARK_API_KEY` |
| OpenAI | `gpt-6-luna` | Not exposed by the current NearSide adapter | `OPENAI_API_KEY` |
| Gemini | `gemini-3.5-flash-lite` | Not exposed by the current NearSide adapter | `GEMINI_API_KEY` |
| OpenAI-compatible API | None; set `CASCADE_LLM_MODEL` | `gpt-6-sol` only | `OPENAI_COMPATIBLE_API_KEY` |
| Self-hosted (OpenAI-compatible endpoint) | None; set `CASCADE_LLM_MODEL` | Not exposed by the current NearSide adapter | Optional `SELF_HOSTED_LLM_API_KEY` |

OpenAI-compatible API means any hosted compatible service (`OPENAI_COMPATIBLE_BASE_URL`, protocol `chat-completions` or `responses`); desktop settings include presets for OpenAI, OpenRouter, SiliconFlow and Moonshot. Which models are available depends on your account.

The desktop app can also sign in to a ChatGPT account (official sign-in) from the conversation-model settings: pick one of the account's models, then choose separately whether the main conversation and supporting reasoning, and the Codex executor, use that account. Speech recognition and synthesis keep their own services.

A model-name override does not grant image capability. A model supporting images is separate from NearSide having a verified image-input adapter for it. Tool use also requires compatibility with the adapter's structured tool protocol.

## Vision models

| Provider | Models recognized by NearSide |
|---|---|
| DeepSeek | `deepseek-flash` |
| Qwen / DashScope | `qwen3-vl-plus`, `qwen3-vl-flash`, `qwen-vl-max`, `qwen-vl-plus` |
| Volcengine Ark | `doubao-seed-2-0-pro-260215` |
| StepFun | `step-3.7-flash` |
| OpenAI-compatible API | `gpt-6-sol` |

When Build operates the computer by looking at the screen directly, the current conversation model must be in this table. Loop Camera uses a separate monitor-model connection (`WATCH_MODEL`, a listed DeepSeek, StepFun, Qwen or Ark model), so an audio-only foreground conversation can still delegate monitoring to a vision model. Unknown models do not silently fall back to another model.

## Speech recognition and synthesis

| Stage | Current adapter | Default resource / voice |
|---|---|---|
| ASR | Volcengine Speech (default; Gemini when the desktop app runs in English); Gemini (`CASCADE_ASR_PROVIDER=gemini`); OpenAI-compatible API (`openai-compatible`); self-hosted streaming ASR (`self-hosted`) | `volc.seedasr.sauc.duration`; Gemini `gemini-3.5-flash`; compatible API `whisper-1` |
| TTS | Volcengine Speech (default); Gemini (`CASCADE_TTS_PROVIDER=gemini`); OpenAI-compatible API (`openai-compatible`); self-hosted TTS (`self-hosted`) | `seed-tts-2.0` / `zh_female_vv_uranus_bigtts`; Gemini `gemini-3.8-flash-tts` / `Kore`; compatible API `tts-1` / `alloy` |
| Integrated voice | Qwen realtime | `longanqian` |

Self-hosted stages talk to endpoints you run (`SELF_HOSTED_ASR_URL`, `SELF_HOSTED_LLM_BASE_URL`, `SELF_HOSTED_TTS_URL`) and use only their own optional credentials; the repository ships a reference launcher for a streaming Whisper ASR, a vLLM LLM and a Breeze TTS. Cloud and self-hosted stages can be mixed in one pipeline. See [self-hosted voice and presets](deployment/self-hosted-voice.md).

OpenAI-compatible ASR / TTS use `COMPATIBLE_ASR_BASE_URL`, `COMPATIBLE_ASR_API_KEY`, `COMPATIBLE_ASR_MODEL` and the matching `COMPATIBLE_TTS_*`; desktop settings include presets for OpenAI, OpenRouter, SiliconFlow, StepFun, Together AI and Zhipu, plus Groq and Mistral for ASR only.

For Volcengine, ASR and TTS both use `DOUBAO_BIGMODEL_API_KEY`. Supporting models and personal memory may still require DashScope credentials; see [configuration](configuration.md).

## Local and on-device models

| Device | Engine | Chat model | Speech recognition / synthesis |
|---|---|---|---|
| Desktop (macOS on Apple silicon only) | llama.cpp | Qwen3.5 0.8B / 2B / 4B (GGUF), reads images; used for the main conversation and supporting reasoning, with experimental task execution on 2B and 4B | No local models; uses cloud or self-hosted services |
| iPhone | MLX | Qwen3.5 2B (default) / 0.8B, reads images, no tool calls | sherpa-onnx: SenseVoice Small / Kokoro |
| Android | llama.cpp | Qwen3.5 0.8B, reads images | sherpa-onnx: SenseVoice Small / Kokoro |

Models download on demand; device memory decides whether one can run.

## Phone

| Layer | Options |
|---|---|
| Integrated voice | Qwen, StepFun, OpenAI, Gemini (official endpoints only) |
| Speech recognition / synthesis | Volcengine Speech, Gemini, OpenAI-compatible API (presets: Groq, OpenRouter, SiliconFlow, StepFun, Together AI, Mistral, Zhipu), self-hosted, on-device models; ElevenLabs for synthesis only |
| Chat model | Presets for OpenAI, Anthropic, Gemini, xAI, DeepSeek, DashScope, Moonshot Kimi, Zhipu, Volcengine Ark, SiliconFlow, StepFun, MiniMax, OpenRouter, Mistral, Groq and others, plus several coding plans; or a custom endpoint |
| Account sign-in | ChatGPT, OpenRouter, Kimi Code, DeepSeek Platform |
| Thinking level | Set per model: auto, off, low, medium, high |

See [NearSide mobile](iphone.md).

## Voiceprint verification

| Setting | Behavior |
|---|---|
| Opt-in | Off by default; enable with `DOUBAO_ASR_VOICEPRINT_ENABLED` |
| Registered speaker | `DOUBAO_ASR_VOICEPRINT_ID` and `DOUBAO_ASR_VOICEPRINT_NAME` identify the enrolled voiceprint |
| Health fallback | Verification disables itself (fails open) when `DOUBAO_ASR_VOICEPRINT_HEALTH_URL` is unreachable |

Implementation: [voiceprint](../../clients/desktop/src/main/voiceprint.mjs).

## Connectors

| Connector | Access | Platform |
|---|---|---|
| Local folders | Read | Desktop |
| Google (Gmail, Calendar) | Read, via Composio | Cross-platform |
| macOS Calendar | Read | macOS only |
| Apple Mail | Read | macOS only |
| Feishu | Read-only | Cross-platform |
| GitHub (issues and pull requests that involve you) | Read-only, direct | Desktop |

See [sources and connectors](sources-and-connectors.md) for setup and scopes.

Implementation: [defaults](../../runtime/src/config/config.ts), [voice providers and credentials](../../runtime/src/config/voice-credentials.ts), [cascaded adapter selection](../../runtime/src/config/cascaded-realtime-config.ts), [vision allowlist](../../runtime/src/model/vision-capability.ts), [compatible-service presets](../../clients/desktop/src/renderer/compatible-providers.mjs), [local model catalog](../../clients/desktop/src/main/local-models/catalog.json), [phone model presets](../../clients/flutter/lib/agent_core/model_presets.dart).
