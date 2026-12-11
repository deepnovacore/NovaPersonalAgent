# 手机端用量与费用计量（方案 · 12-11）

范围：只做手机端（`clients/flutter`）。桌面端已有 `runtime/src/usage/`，本次不动。

## 1. 目标与边界

- 记录用户**自配 API Key** 的每一次云端调用，覆盖 LLM、ASR、TTS 和实时语音，并按厂商、模块、功能汇总成本。
- **不记**：
  - 体验码（`isExperienceGateway`，以及 `experience_voice.dart` 里的语音路径）。
  - 端侧模型（`isLocal`）。
- **只记次数、不算钱**：ChatGPT 订阅（`chatgptResponses`）和自建 ASR/TTS（`selfHosted`）。它们没有按次单价。
- 账本**只存本机**，不进 telemetry，也不同步到 PC。PC 自己有账本，两端各记各的调用，所以不会重复计数。
- 计量只是旁路：宁可计量失败或不准，也不影响调用本身。规则见 3.1。

## 2. 记录格式

字段沿用桌面端 `UsageReport`，以后要合并或导出时口径一致。

```dart
class UsageRecord {
  String id;            // 本地 uuid
  DateTime at;
  String provider;      // ModelPreset.id / SpeechProvider.name / 'custom'
  String? keyLabel;     // 自定义端点由用户命名；不存 key 本身
  UsageService service; // llm | asr | tts | realtime | embedding
  String model;
  UsageFeature feature; // chat | call | dictation | read_aloud | profile | diary | timeline | probe | other
  UsageOutcome outcome; // success | error | cancelled（失败/取消也可能计费）
  UsageMeterSource source; // reported（厂商返回）| measured（本地计量）| missing
  // 计量值，按服务取用
  int? inputTokens, outputTokens, cachedTokens, reasoningTokens;
  int? inputAudioTokens, outputAudioTokens, inputTextTokens, outputTextTokens;
  int? audioMs, characters;
  double? reportedCostUsd; // 仅 OpenRouter
  int durationMs;
}
```

- **金额不入库，查看时按价格表现算。** 价格表更新后，历史金额自动按新价格重算；页面上标注「按 YYYY-MM-DD 价格估算」。

## 3. 接入点

| 路径 | 文件 | 做法 |
|---|---|---|
| 所有 LLM（主对话、画像、日记、时间线、语音里的 LLM、连接测试） | `agent_core/model_client.dart` 的 `_stream` | 在 `finally` 里结算一次。新写一个宽松的 `UsageMeter`：累积 SSE 里的 `usage` 帧，不要求 stop。现有严格版 `ChatCompletionUsage` 仍只给画像预算用 |
| iOS 原生中转 | `agent_core/ios_model_client.dart:120` | 响应是整包返回的，从 `value['usage']` 读用量。**要先核实 Swift 侧是否把 usage 原样带回** |
| Responses 协议（Ark 语音 LLM、OpenAI Responses） | `voice/cascaded/ark_llm.dart`，`model_client.dart` 的 responses 分支 | 从 `response.completed.response.usage` 读 |
| 级联 ASR | `voice_provider_factory.dart` 的 `createVoiceAsr` | 用 `MeteredAsr(inner)` 装饰：输入 PCM 字节数换算时长，16 kHz s16 mono 下字节数/32 即毫秒 |
| 级联 TTS | `createVoiceTts` | 用 `MeteredTts(inner)` 装饰：按 Unicode 码点数计字符，并记输出音频时长 |
| 听写、朗读 | 同上两个工厂（`dictation: true`、`auto_read.dart`） | 自动覆盖，只需传入 feature |
| Qwen Realtime | `voice/providers/qwen_realtime_voice_provider.dart:541` 的 `response.done` | 读 `response.usage`，拆分 text/audio 输入输出 token，口径对齐 `runtime/src/realtime/qwen.ts` |
| Gemini Live | `voice/providers/gemini_live_voice_provider.dart` | 读 `usageMetadata`，口径对齐 `runtime/src/realtime/gemini.ts` |

功能归因：创建客户端的地方显式传 `usageFeature`（`ModelClient(usageFeature: …)`、`createVoiceTts(feature: …)`），没标的记为 `other`。比 Zone 传值直观，调用点也只有七八处。

### `include_usage` 的风险

目前只有画像任务开 `stream_options.include_usage`（`collectUsage`）。要做计量就得对更多调用开启，但部分自定义或兼容端点会因此返回 400（`model_probe.dart:425` 已把它列为可能被拒的参数）。处理方式：

- **只对实测接受该参数的内置预设开启**，名单写死在代码里。
- 自定义端点和不在名单里的预设一律不发，也不做「失败后去掉参数重试」：重试会让一次失败的请求变慢。这些调用记为 `missing`，页面上显示「未返回用量」。
- 名单里的预设如果出现因 `stream_options` 被拒的情况，按 bug 处理：把它移出名单。

## 3.1 不影响主功能（硬约束）

**宁可计量失败或不准，也不能影响调用。** 具体规则：

- 计量代码只读不写：不改请求（除上面名单内的 `include_usage`）、不改流的内容和时序、不加等待。
- ASR/TTS 装饰器只在数据经过时累加计数，原样转发；结算放在 `finally`，不阻塞流关闭。
- 记录、写盘、定价全部异步并用 try/catch 兜住，任何异常只丢弃这一条记录，不上抛、不打日志刷屏。
- 写盘队列满了（例如磁盘异常）直接丢弃，不做内存堆积。
- 解析不出用量就记 `missing`，不猜测，也不为了拿用量去多发请求。
- 测试里加一条：计量器内部抛异常时，调用结果和 cancel 行为与未接入计量时一致。

## 4. 各厂商的数据来源

厂商的响应里都**不给金额**（OpenRouter 除外），金额 = 用量 × 本地价格表。

| 厂商 | LLM | ASR | TTS | 实时 | 状态 |
|---|---|---|---|---|---|
| OpenRouter | 返回 token 和 `usage.cost`（美元） | — | — | — | 已确认（桌面端已用） |
| DeepSeek / Qwen / Ark / Moonshot / 智谱 / SiliconFlow / StepFun / MiniMax / 混元 / OpenAI / xAI | `include_usage` 返回 token，缓存命中字段因厂商而异 | SiliconFlow 等 OpenAI 兼容 ASR：本地计时长 | OpenAI 兼容 TTS：本地计字符 | — | token 已确认；缓存字段待逐家实测 |
| Anthropic / Gemini | 各自协议的 usage 字段 | Gemini：`usageMetadata` 加本地时长 | Gemini：`usageMetadata` 加本地字符 | Gemini Live：`usageMetadata` | 桌面端已解析，手机端照搬 |
| 火山引擎 | Ark：token | 本地计时长（大模型流式和极速版） | 本地计字符 | — | 实测时顺带核实响应里是否带时长 |
| Qwen 实时 | — | — | — | `response.done` 带分模态 token | 桌面端已解析 |
| ElevenLabs | — | — | 本地计字符 | — | 实测时核实响应头是否带字符数 |
| Groq / Together / Mistral | token | 本地计时长 | 本地计字符 | — | 同 OpenAI 兼容 |

余额对账（可选，不在第一期）：OpenRouter（已接 `openrouter_account.dart`），DeepSeek、Moonshot、SiliconFlow 可能有余额接口，需实测。火山和阿里的账单接口要 AK/SK，手机端用不了。

## 5. 价格表

- 用 Dart 写，打包进 App，按「厂商 + 地域 + 模型 + 服务」定价，支持阶梯价和缓存价。
- 第一期把 `runtime/src/usage/pricing.ts` 里的全部条目移植过来，再补上每个预设的默认模型。每条都附官方价格页链接，**实施时逐条核价，不凭记忆填**。
- 不在表里的模型显示用量，金额标「未定价」，不估算。
- 人民币和美元分开显示，不做汇率换算，和桌面端一致。
- 以后可以经官方 hub 下发价格表，这次不做。

## 6. 存储

- `getApplicationSupportDirectory()/usage/YYYY-MM.jsonl`，按月追加写，写入走单一串行队列；未写盘的记录最多缓冲 500 条，超出直接丢弃。
- 明细保留 12 个月，打开时删除更早的月份文件（每条约 200 字节，一年也只有几 MB，不再做按天汇总）。
- 清空是把目录移到 `usage.cleared`，撤销时搬回来；下次启动时删除。
- 读取失败时页面显示「历史用量读取失败」，不影响 App 其他功能。
- 「隐私与数据」里加两个操作：清空用量、导出 CSV。

## 7. 界面

UI 见 board：`docs/design/mobile-usage-1211-board.html`，评审通过后再写界面代码。

- 入口放在设置的「模型」分组，新增一行「用量与费用」，右侧显示本月估算金额。没配过自有 Key 时不出现。
- 页面第一层：本月合计、按厂商分列，可切换按功能。
- 第二层（点进厂商）：按模块和模型拆开，显示原始用量。
- 第三层：最近调用和导出。

## 8. 测试

- 单元测试：
  - `UsageMeter` 对各家 SSE 样本的解析，包括 DeepSeek 在终止 choice 上带 usage、流被取消、缺 usage。
  - ASR/TTS 装饰器的计量。
  - 价格表每一条的样例。
  - 体验码不入账。
- 集成测试：每个 provider 用录制的响应回放跑一遍，不跑真模型（遵循「付费实验断点续跑」的约定）。
- 实测：用自己的 Key 各打一次，对照厂商控制台的用量。

## 9. 分期与估时

| 阶段 | 内容 | 估时 |
|---|---|---|
| 1 | `UsageRecord`、存储、Zone 归因；LLM（Chat Completions、iOS 原生）；ASR/TTS 装饰器；体验码排除；`include_usage` 白名单；测试 | 3–4 天 |
| 2 | Responses 协议、Qwen Realtime、Gemini Live；各厂商缓存字段实测 | 2 天 |
| 3 | 价格表移植与核价；用量页（board 评审后）；导出与清空 | 3–4 天 |

第 1、2 阶段不涉及界面，board 评审期间可以先做。

## 10. 实现后的实测（12-11，用 `.env` 里的现有 key）

`test/usage_live_test.dart`（`@Tags(['live'])`，默认跳过）：

| 路径 | 结果 |
|---|---|
| DeepSeek deepseek-flash | 厂商返回 token，已定价 |
| 百炼 qwen-flash | 厂商返回 token，已定价 |
| 方舟 doubao-seed-2-0-pro | 接受 `include_usage`，已定价 |
| Kimi kimi-k2.6 | 接受 `include_usage`，返回缓存命中，已定价（官方 ¥6.5/¥27，缓存 ¥1.1 每百万） |
| OpenAI gpt-4.1-mini | 接受 `include_usage`，美元定价 |
| 智谱 glm-4.5-air（不在白名单） | 请求未改动，对方仍主动返回用量 |
| 豆包 TTS seed-tts-2.0 / 流式 ASR | 本地计量字符和时长，已定价 |
| OpenRouter | `.env` 里的 key 返回 401，未验证 |
| MiniMax-M3.1-Flash | 默认不返回用量，带 `include_usage` 后返回（含缓存命中）；已加入白名单 |
| Gemini（OpenAI 兼容端点） | 同上，curl 验证后加入白名单；Dart 测试在本机不走代理，未跑通 |
| 智谱 glm-4.5 / GLM-TTS / GLM-ASR | 已定价（glm-4.5 官网已下架，用 OpenRouter 价） |
| OpenAI tts-1 / whisper-1 | 已定价 |
| 硅基流动 CosyVoice2 / SenseVoice | key 余额不足（402），未实测；CosyVoice2 按 UTF-8 字节计价 |

### 价格来源（12-11 补齐）

- 官网价：Kimi（国内人民币/国际美元）、Claude Sonnet/Haiku 5.5、Gemini 3.5 Flash-Lite 与 3.8 Live、Mistral Small、MiniMax M4/M3.1-Flash/M3（国内）、阶跃 step-3.5/3.7-flash/step-5 与语音、qwen-plus（思考/非思考分档）、Qwen 实时 3.1 plus、火山语音（复核）、智谱语音、OpenAI whisper-1/tts-1/实时 2.1、Groq/Together 语音、ElevenLabs Flash/Multilingual、硅基 CosyVoice2/SenseVoice。
- 官网已下架或不公开、用 OpenRouter 价兜底（美元）：gemini-3.5-flash、grok-4.x、glm-4.5、硅基 Qwen3-235B-A22B-Instruct-2507、MiniMax 国际站。
- 仍未定价：Agnes（官网不公开价格）、step-2-mini 与 stepaudio-3-realtime-preview（官网未列）、voxtral-mini-latest（已弃用，无官方价）、Orpheus TTS（官方页未列）、Gemini TTS 与 gpt-4o-mini-tts（按 token 计费，本地只量得到字符）、阶跃实时（按会话分钟计费，记录里没有时长）。
- 实时语音的缓存命中按全价计（略高估）。

未实测：Qwen 实时语音、Gemini Live、iOS 原生中转（Swift 解析器有离线检查）。

## 11. 待定

- 自建 ASR/TTS 是否允许用户填单价？默认不做，只记用量。
- 是否需要「本月超过 ¥X 提醒」？默认不做，作为后续可选项。
