# 主动语音消息与音色试听：设计


## Context

NearSide 的主动消息目前只有文字。目标：配置了 TTS 后，主动消息有一定概率以语音气泡出现，桌面右键 / 手机长按可「转文本」；同时让音色配置能试听。

已拍板：
- 桌面、手机都做语音消息；手机用自己的 TTS 配置本地合成（Space 中继单条上限 16KB，不传音频）。
- TTS 独立成配置，端到端（integrated，默认）和级联模式都能用。
- 念稿由小模型改写成 1–3 句口语，失败则念原文；「转文本」显示实际念稿。
- 频率：从不 / 偶尔 20% / 经常 50% / 总是，默认偶尔。
- UI：**A 独立语音气泡**；音色设置 **B 紧凑下拉 + 试听按钮**；转文本**只放右键 / 长按**（保留 Shift+F10、ContextMenu 键，供键盘使用）。

## 现状要点（已核对代码）

- 所有主动消息汇到 `runtime/src/personal-agent/host.ts` 的 `#presentNotification`（696 起），写入 `origin:'proactive'` 的消息。
- `conversationMessageSchema`（`personal-agent/conversations.ts:23`）是 strict，没有媒体字段。
- TTS 只作为级联通话的一段；工厂 `selectedTtsFactory`（`composition/cascaded-realtime-assembly.ts:774`）可复用，统一输出 24kHz s16le 单声道 PCM。
- integrated 模式下 `clients/desktop/src/main/backend.mjs` 的 TTS 环境变量（286 起）和密钥（681 起）都不下发。
- 桌面 CSP 不允许 blob/data 媒体，改走分页命令 + Web Audio，CSP 不动。
- 手机投影 `runtime/src/space-host/projection.ts:74` 只挑固定字段；手机端 `_replaceSnapshot` 会保留额外字段。

## 设计

### 1. Runtime

新文件 `runtime/src/speech/`（小而独立）：
- `synthesize.ts`：`synthesizeSpeech(factory, text, signal): Promise<Uint8Array>`，封装 open → sendText → finish → 收集 PCM → close；限长 60s、超时 20s；失败抛出脱敏错误码。
- `config.ts`：`resolveSpeech(settings): TtsFactory | undefined`。从 `cascaded-realtime-config.ts` 导出 `requireSelectedTtsConfig`（对称于现有 `requireSelectedCascadedAsrConfig`），自行取当前服务商密钥；`ConfigurationError` → `undefined`。**不依赖 pipeline_mode，缺配置不得阻塞启动。** 计量沿用 `conversation-voice-provider.ts` 的 metering。
- `voice-script.ts`：经 `ModelGateway.complete` 用 support 模型改写（usage `feature:'proactivity'`, `operation:'voice_script'`）。输入内容按不可信数据处理、不给工具；输出 ≤160 字，空或超长则回退 `prepareForSpeech(原文)`。
- `voice-store.ts`：`<store path>.voice/` 下按消息 id 哈希命名存 PCM，原子写，权限 0600；提供写、分页读、清扫孤儿文件。

`host.ts`：
- 在 `#presentNotification` 进入 `#serial` **之前**决定并合成，不占锁。条件全部满足才发语音：
  - 频率随机命中（随机源可注入）且已配置 TTS；
  - kind 为 `brief | suggestion | news`，`priority < 100`，非审批/确认，原文 ≤600 字；
  - 非 orb 实时语音状态（否则 `#pool` 会把同一条再念一遍）；
  - 该消息 id 尚不存在（重试不重复合成）。
- 只要尝试过合成（无论成败），写入前都在 `#serial` 内重跑 `notificationValidity` 并检查过期；不再有效则交回通知服务重试或丢弃。任何改写/合成/落盘错误都回退文字，不影响投递。
- 投递是逐条的：有不念的通知（任务结果等）在排队时，待合成的消息直接发文字，不拖住它。
- 消息新增可选字段 `voice: {script, duration_ms}`，`text` 原样保留，所以 OS 通知、推送、飞书、旧客户端和模型上下文都不变。文本被更新（`previous.text=text`）时删除 `voice`。
- `#commit` 后若有语音消息消失（清空、删除、512 截断、记忆清除）即删文件；启动时清扫孤儿。
- 新命令 `voice_messages.audio {conversation_id, message_id, offset}` → `{data(base64, 每页 ≤192KB 原始), next_offset}`，仿 `build.details` 分页，加入 `#bypassRead`；不进 MOBILE_METHODS 和 experience 白名单。
- 设置 `voice_message_frequency: 'never'|'sometimes'|'often'|'always'`（可选，读时默认 `sometimes`），加进 `personalSettingsSchema`，经现有 `discovery.configure` 写入；`host-admin.ts` 的 `settingsView` pick 加上。快照 `capabilities.voice_messages` 表示 TTS 可用。
- `projection.ts` chat 行加 `voice`（只有 script、duration_ms）。
- `composition/realtime-assembly.ts:397` 注入 `speech` 选项；只有本地 host 路径注入。
- `desktop.ts` 导出 `previewSpeech({environment, text, signal})`，供桌面主进程试听。

### 2. 桌面：TTS 独立配置与试听

- `backend.mjs`：抽出 `ttsEnvironment(settings)`，两种模式都下发；`capabilityEnvironment` 两种模式都激活当前 TTS 密钥。`requiredVoiceCredentials` 不变（integrated 下 TTS 缺密钥不算缺失）；`cli/src/runtime.mjs` 同步核对。
- 设置页：把「语音合成」卡片从 `cascaded-pipeline` 移出为独立「语音合成与音色」区块，两种模式都显示，说明「用于级联通话和语音消息」。改 `react/settings/layout.ts`、`react/settings.tsx`，同步 `settings.html`/`settings.mjs`；`secretUsage` 文案同步。
- 布局 B：服务 / 音色下拉 / **试听**（播放中变停止）；自定义 ID 在选「自定义」时出现；旁边显示状态与可读错误（缺密钥、密钥被拒、音色不可用、超时）。OpenAI 兼容的音色改为输入框 + 常用建议（datalist），补充火山/Gemini 公开音色并标注语言性别。音色 ID 上限统一到 256。
- 试听 IPC `nova:settings:preview-voice(draft, text)`：仅设置窗口可调；支持未保存的草稿；主进程解密密钥、调 `previewSpeech`、回传 PCM，渲染端 Web Audio 播放。固定试听文案随界面语言。**草稿地址与已保存地址不同时，绝不使用已保存的密钥。** 设置与密钥在同一次凭据读取里取出；环境变量继承来的 TTS 密钥只用于它自己的地址（启动后端时同样）。限流：一次一个，新请求取消旧的。
- 主动消息设置（`react/settings/live.tsx`，在「每日主动消息上限」旁）新增「语音消息」四档卡片；TTS 未配置时置灰并给「去配置」链接；说明内容会发给语音服务并产生费用。

### 3. 桌面：语音气泡

- 新 `react/chat/voice-message.tsx`：播放/暂停、波形（由 PCM 峰值生成，未加载时用占位）、时长、未听红点、转写区；全局同一时刻只播一条，实时语音进行中禁止播放并提示。
- `chat.tsx` 的 `Message`：有 `message.voice` 时气泡替代正文；`FeedCard` 的操作按钮仍保留在气泡下（抽出 actions 部分复用）。
- 右键菜单：抽出 `SourceArticle`（`react/pages/shared.tsx:21`）里的菜单为通用 `ContextMenu`，两处共用。菜单项：转文本/收起文本、复制文本、重新播放。
- 展开后显示念稿，再显示原卡片内容（标题、链接），信息不丢。
- 未听状态存 `localStorage`（先例 `nova:viewed-task-results`），封顶 512。
- i18n：新 `t()` 文案手动补 `messages.en.mjs`（`.tsx` 不在覆盖扫描内）。

### 4. 手机（`clients/flutter`）

- `lib/voice/speech_player.dart`：取当前 `VoiceConfiguration` 的 TTS → `CascadeTts.synthesize` → 经 `OwnedAudioPort`（`audio_owner.dart`，`capture:false`）播放；通话或听写占用时提示；支持停止；播放结束依据原生播放事件，缺失则用时长兜底。从 `createVoiceProvider` 抽出 `createVoiceTts(config)`（对称于 `createVoiceAsr`），只校验 TTS 部分。
- `SpaceChatMessage`：有 `voice` 且手机 TTS 可用 → 语音气泡（时长显示「约」）；否则直接显示文字。点按合成并播放，内存缓存最近 5 条；失败自动展开文字。长按底部面板：转文本、复制文本。未听状态存 shared_preferences。
- 音色：`voice_settings_sheet.dart` 保持下拉，旁加试听按钮，走同一播放器，使用表单草稿；密钥按现有 credential 按 endpoint 解析，不跨地址使用。
- `host_panel.dart` 加「语音消息」频率项。
- 配对 Space 的设置里有「语音播放」，只配置这部手机的 TTS；独立语音设置在两种模式下都显示 TTS。念稿按 ≤256 字分段合成。
- 本机独立聊天没有主动消息链路，本次不加。

## 不做

音色克隆、语速/情绪、压缩编码、音频经中继传输、仅靠手机 TTS 触发（主机未配 TTS 则不发语音）。

## 关键风险

- 旧版本打开含 `voice` 字段的存档会因 strict schema 拒读（与以往新增字段一致）；`STATE_SCHEMA_VERSION` 不变。
- 公共分支：只放服务商公开音色 ID，不加角色音色或音频样本；提交前按 `AGENTS.md` 审计待推送提交。

## 验证

- Runtime（`test:runtime:isolated`）：概率 0/1 与默认、各 kind 排除、合成失败回退、改写失败与超长、合成后失效、重试不重复、orb 状态不发、清空/删除/截断删文件、孤儿清扫、分页读、schema 兼容旧存档、integrated 缺 TTS 仍能启动、投影只带 script/duration。现有 proactive/notification/space 测试全绿。
- 桌面：`typecheck:renderer`、`test:react`、`node --test test/*.test.mjs`。新增：气泡、右键与键盘菜单、转文本、单实例播放、设置试听、草稿地址不带旧密钥、integrated 下环境变量下发。
- 手机：`flutter analyze --no-pub`、`flutter test --no-pub --exclude-tags live,golden`。新增：气泡、长按、回退文字、试听、音频占用。
- 端到端：本地假 OpenAI 兼容 TTS 服务 + 隔离数据目录启动桌面端，频率设「总是」，触发一条建议，截图气泡 / 右键转文本 / 设置试听；iOS 模拟器查看手机气泡与音色面板。真实服务商需要你的密钥，默认不跑，会如实标注未验证。
