# Features

What NearSide does today in NearSide 1.2. Each section links to the guide with the details and limits.

## Conversation

- **Realtime voice.** Speak naturally and interrupt NearSide's reply. Integrated models (Qwen by default; OpenAI, Gemini Live and StepFun preview) or a cascaded ASR, LLM and TTS pipeline you configure, including models you host yourself. See the [support matrix](support-matrix.md), [OpenAI and Gemini](global-providers.md) and the [Mac local voice stack](deployment/mac-local-voice.md).
- **Text chat.** The Workbench conversation has Chat, Plan and Build modes. See [Workbench](workbench.md).
- **Local wake word** is optional and off by default; explicit mute always wins. See [Getting started](getting-started.md#enable-a-wake-word).
- **Voiceprint verification** can restrict voice commands to a registered speaker.

## Work NearSide does for you

- **Tasks.** Delegated work becomes a durable Task with acceptance criteria that NearSide verifies. You can follow it, take over, hand it back, or schedule it. See [Tasks](tasks.md).
- **Coding.** Codex, OpenCode, CodeBuddy, Pi or DeepSeek Harness work in an approved project; only the agent you select must be installed. See [Coding](executors/coding.md).
- **Computer Use.** Operates desktop apps under approval, per Build conversation, on macOS and Windows. See [Computer Use in Build](executors/computer-use-build.md).
- **Mobile Use.** Supervised phone automation (`mobile.run`) through the Midscene SDK; it is configured with environment variables and is not a one-click feature. See [Mobile Use](../guides/mobile.md).
- **Approvals.** Executors ask before sensitive operations, and a failed recognition is never treated as approval. Disconnecting a phone does not cancel a running task. See [Executors](executors/overview.md).

Loop Camera (independent camera monitoring) is not offered in the desktop app; see [Loop Camera](executors/loop-camera.md) for what remains in the runtime.

## Memory and your own data

- **Workbench** is the desktop main window: Timeline, Ideas, Goals, Feeds, Tasks and Profile beside the NearSide conversation. Ideas and Goals are candidates you confirm, edit or skip; NearSide does not generate Todos, but you can keep your own. See [Workbench](workbench.md).
- **Personal memory.** A source-backed local ledger that can be corrected or forgotten from the Profile page; mem0 is an explicit alternative with fewer controls. See [Personal memory](personal-memory.md).
- **Knowledge base.** Imported files are searched separately from memory. See [Knowledge base](knowledge-base.md).
- **Sources and connectors.** Local folders, Google through Composio, Apple Mail and Calendar (macOS) and Feishu, each only after you authorize it. See [Sources and connectors](sources-and-connectors.md).
- **Search and MCP.** Web search uses your configured service; external MCP servers expose only the tools you select. See [Settings](settings.md).
- **Proactive messages.** NearSide surfaces what deserves attention and drafts replies, but never sends one for you. What can wait is gathered into morning, midday and evening slots, and you can mark each message useful or not. See [Proactive messages](proactive-messages.md).
- **Reminders.** "Remind me…" becomes a to-do with a reminder time that rings on every device, even with the app closed. See [Reminders](reminders.md).

## Phones and other devices

- **One Space, several devices.** Phones and computers each keep the whole Space and sync through our encrypted sync server by default, or one you host; the server stores only ciphertext and cannot impersonate a device. Add a device by scanning its code or pasting the invitation link, then compare six digits. See [Multiple devices](multi-device.md).
- **NearSide on iOS and Android** runs NearSide on the phone itself, in English or Chinese: chat, dictation, realtime voice, offline on-device models, a built-in Linux and browser, tasks, memory and schedules. See the [mobile guide](iphone.md).
- **Days and widgets.** The Days page gathers your timeline, to-dos and reminders by day; iOS and Android both have home-screen widgets. See [Days and widgets](days-and-widgets.md).
- **Experience code.** Without your own model or voice service, an experience code still gets you chat, calls and dictation, plus avatar video calls. See [Experience code](experience-code.md).
- **Headless server** on Ubuntu 22.04+ x64 and macOS (Apple silicon): npm package `nova-personal-agent-server`, command `nearside-server`. See [NearSide server](../../server-cli/README.md).

## Limits

Model and search services need credentials, and local memory or knowledge can still send text to remote models you configure. Desktop targets macOS arm64, Windows x64 and Ubuntu 22.04+ x64; see the [support matrix](support-matrix.md) for providers and models, and [Security and privacy](security.md) for what stays local.

[Get started](getting-started.md) · [Connect a phone](iphone.md) · [Architecture](architecture.md)
