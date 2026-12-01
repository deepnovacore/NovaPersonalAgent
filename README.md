<!-- Keep in sync with README.zh-CN.md -->

<div align="center">

<img src="assets/brand/npa-header.svg" alt="Nova Personal Agent — Understands you. Interacts in real time." width="100%">

<a href="README.md"><ins>English</ins></a> | <a href="README.zh-CN.md"><ins>简体中文</ins></a>

[![CI](https://github.com/deepnovacore/NovaPersonalAgent/actions/workflows/ci.yml/badge.svg)](https://github.com/deepnovacore/NovaPersonalAgent/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/License-GPL-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/deepnovacore/NovaPersonalAgent?label=Release)](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)
[![iOS](https://img.shields.io/badge/iOS-17%2B%20·%20TestFlight-000000?logo=apple)](https://testflight.apple.com/join/eQrtvXYJ)
[![Android](https://img.shields.io/badge/Android-arm64%20APK-3DDC84?logo=android&logoColor=white)](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)<br>
[![Node.js](https://img.shields.io/badge/Node.js-22.13%2B-339933.svg)](package.json)
[![NPM](https://img.shields.io/npm/d18m/nova-personal-agent?logo=npm&label=NPM)](https://npm-stat.com/charts.html?package=nova-personal-agent)
[![Website](https://img.shields.io/badge/Website-Project-222222?logo=github)](https://deepnovacore.github.io/NovaPersonalAgent/)
[![YouTube](https://img.shields.io/badge/YouTube-Video-FF0000?logo=youtube&logoColor=white)](https://youtu.be/3qyZupBgOEs)

**Nova Personal Agent (NPA) is a voice-first and local-first open-source personal agent. It talks while it works, understands you over time, runs locally and freely (mobile-native and pc-native, no cloud computer required).**


Nova thinks ahead before you ask, keeps talking while it works, picks up on your phone where your computer left off, and gets to know you better with every conversation. It remembers you, understands the moment, then acts for you on any device. 

**New in 1.1 · NearSide.** The whole agent runtime can now live on your phone: a real Linux, a persistent browser and offline voice calls on iPhone and Android, with no cloud computer. [Join the TestFlight](https://testflight.apple.com/join/eQrtvXYJ).

**[Website](https://deepnovacore.github.io/NovaPersonalAgent/) · [Documentation](docs/en/README.md) · [Product film](https://youtu.be/3qyZupBgOEs)**

[Quickstart](#3-quickstart) · [Highlights](#1-highlights) · [Gallery](#2-gallery) · [iOS (TestFlight)](https://testflight.apple.com/join/eQrtvXYJ) | [Android](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk) | [macOS](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-macos-arm64.dmg)

</div>

---

https://github.com/user-attachments/assets/3a4bfcee-dcb4-4b12-b03c-cdb0133bffa0

<sub>Product film, recorded on persona accounts. More stills in the [gallery](#2-gallery); clips on the [website](https://deepnovacore.github.io/NovaPersonalAgent/#gallery).</sub>

## News

- **2026-12 · [v1.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0)** — **NearSide: the agent moves into your phone.** A standalone iPhone Space with an embedded Alpine Linux (Python included), a persistent browser with picture-in-picture, fully offline voice calls (SenseVoice + Kokoro + on-device MLX), on-device memory and Apple Vision photo insight. Android gets the same runtime through PRoot, llama.cpp and accessibility-driven phone use. [Release notes](docs/releases/v1.1.0.md).
- **2026-11 · [v1.0.2](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.0.2)** — Client Space realtime voice through the Host, executor approvals and dictation on phones, English Client Space, the `nova-personal-agent` data identity with an optional `npa migrate-data`, and many reliability fixes. [Release notes](docs/releases/v1.0.2.md).
- **2026-11 · [v1.0.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.0.0)** — **Talks while it works, understands you over time, stays on your devices:** Space / Host / Client with end-to-end encrypted sync, a unified iOS and Android companion, a rebuilt Workbench, more executors (coding, computer use, supervised mobile use). [Release notes](docs/releases/v1.0.0.md).
- **2026-10-13 · [v0.4.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.4.0)** — **Continuous context, ongoing work:** GUI-use across browser, computer and phone (experimental), Scheduled Agent Tasks, and a full Timeline for context, evidence and task results.
- **2026-10-07 · [v0.3.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.3.0)** — **Your personal agent:** Todos, Ideas, Goals, Feeds and Profile, with source-backed memory and evidence-checked tasks.
- **2026-09-21 · [v0.2.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.2.0)** — **Voice, your way:** configurable ASR / LLM / TTS, personal memory, MCP and an iPhone companion.
- **2026-08-31 · [v0.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.1.0)** — **Always-on voice assistant with dual brains:** responsive frontend conversation and background agent execution, with live steering.

<details>
<summary>Earlier minor releases</summary>

- **2026-10-09 · [v0.3.1](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.3.1)** — **A smoother start:** ready-to-use text chat and easier desktop upgrades.
- **2026-09-24 · [v0.2.3](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.2.3)** — Guided first run with one DashScope API key.
- **2026-09-21 · [v0.2.2](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.2.2)** — Ubuntu desktop and a headless server with QR pairing.

</details>

## 1. Highlights

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/architecture/nova-overview.en.dark.svg">
  <img src="assets/architecture/nova-overview.en.light.svg" alt="Nova architecture: devices, Space, conversation, task coordination and specialist executors" width="100%">
</picture>

Your context informs the conversation; the front brain coordinates work with the back brain. Nova checks results and speaks when it matters.

- **Proactive.** Nova chooses what matters and when to speak, and drafts instead of sending.
- **Memory.** A source-backed Timeline and Profile grow as you talk; every memory can be traced, edited or forgotten.
- **Voice-first.** Full-duplex voice: a front brain that talks and a back brain that works.
- **Local-first.** Your Space lives on a Host you control; devices sync through an end-to-end encrypted relay, either self-hosted or set up automatically over your Tailscale network. Voice can stay local too: one Docker command runs ASR, LLM and TTS on your Mac ([guide](docs/en/deployment/mac-local-voice.md)).

[How Nova works](docs/en/architecture.md) · [Task controls](docs/en/tasks.md) · [Executors](docs/en/executors/overview.md) · [Source permissions](docs/en/sources-and-connectors.md)

### 1.1 NearSide on iPhone and Android

To our knowledge, NearSide is the first agent whose whole runtime (shell, files, browser, memory, voice) runs on the phone itself. You don't need a cloud computer or a remote sandbox. It may also be the most capable local agent on iOS. Judge for yourself:

| Capability | NearSide · iOS | NearSide · Android | Phone AI apps | Cloud agents |
|---|---|---|---|---|
| **On-device LLM** | ✅ Apple MLX: Qwen3.5 0.8B / 2B, MiniCPM-V 4.7 | ✅ llama.cpp GGUF: Qwen3.5, MiniCPM-V (GPU vision), Gemma 4 | ❌ Cloud only | ❌ Cloud only |
| **Offline voice call** | ✅ SenseVoice + Kokoro + Silero VAD + on-device LLM, with barge-in, in airplane mode | ✅ Same sherpa-onnx pipeline | ⚠️ Online only | ❌ |
| **Linux in your phone** | ✅ Alpine on iSH, `/workspace`, Python 3.12, CJK fonts | ✅ PRoot Linux | ❌ | ☁️ Remote container |
| **Browser-use** | ✅ Persistent WKWebView: your logins stay on the phone, live PiP, and Nova hands you the sensitive steps | ✅ Native WebView host with takeover | ❌ | ☁️ Headless, without your logins |
| **Drive the phone** | 🔗 **The iOS way:** Share Extension, App Intents, Shortcuts, Action Button | ✅ **The Android way:** accessibility service plus a self-ADB virtual screen for supervised GUI-use; call answering 🧪 | ❌ | ❌ |
| **Memory and profile** | ✅ On device, every entry cited, editable, forgettable | ✅ Same | ☁️ Vendor cloud | ☁️ Vendor cloud |
| **Photos and vision** | ✅ Apple Vision tags on device; no pixels leave the phone | ✅ On-device VLM | ☁️ Uploaded | ☁️ Uploaded |
| **System and model freedom** | ✅ EventKit, WeatherKit, background schedules; BYOK, ChatGPT, OpenRouter, remote MCP; GPLv3 | ✅ Calendar, weather, share target; same model choices | 🔒 One vendor | 🔒 One vendor |

<sub>On-device models handle chat and offline calls. Tool work runs on the brain you pick: a local model for chat, or your own API key, ChatGPT or OpenRouter for tasks. The runtime always stays on the phone. 🧪 = experimental.</sub>

**Same agent, two OS philosophies.** On iOS, the system invites Nova in through Share, Intents and Shortcuts. On Android, Nova can do the tapping for you, on a virtual screen you can watch and stop.

Which code implements each row: [NearSide under the hood](docs/en/iphone.md#nearside-under-the-hood).

## 2. Gallery

NearSide on iPhone, recorded on a Release build with a demo persona. Tap any screen to open it at full size.

<table>
  <tr>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a1-meet.webp"><img src="assets/gallery/launch/en/a1-meet.webp" alt="Meet" width="100%"></a><br><b>Meet</b><br><sub>Pick a companion</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a2-chat-tools.webp"><img src="assets/gallery/launch/en/a2-chat-tools.webp" alt="Chat + tools" width="100%"></a><br><b>Chat + tools</b><br><sub>Real tool calls on the phone</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a3-spaces.webp"><img src="assets/gallery/launch/en/a3-spaces.webp" alt="Spaces" width="100%"></a><br><b>Spaces</b><br><sub>All on this phone</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a4-offline-call.webp"><img src="assets/gallery/launch/en/a4-offline-call.webp" alt="Offline call ✈" width="100%"></a><br><b>Offline call ✈</b><br><sub>SenseVoice · Kokoro · MLX</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a5-profile.webp"><img src="assets/gallery/launch/en/a5-profile.webp" alt="Knows you" width="100%"></a><br><b>Knows you</b><br><sub>Cited, editable, forgettable</sub></td>
  </tr>
</table>

<table>
  <tr>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/en/b1-browser.webp"><img src="assets/gallery/launch/en/b1-browser.webp" alt="Browses for you" width="100%"></a><br><b>Browses for you</b><br><sub>WKWebView · live PiP</sub></td>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/en/b1-takeover.webp"><img src="assets/gallery/launch/en/b1-takeover.webp" alt="Hands you the step" width="100%"></a><br><b>Hands you the step</b><br><sub>Your input never reaches Nova</sub></td>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/en/b3-artifacts.webp"><img src="assets/gallery/launch/en/b3-artifacts.webp" alt="Artifacts" width="100%"></a><br><b>Artifacts</b><br><sub><code>/workspace/outputs</code></sub></td>
  </tr>
  <tr>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/en/b4-schedules.webp"><img src="assets/gallery/launch/en/b4-schedules.webp" alt="Runs on a schedule" width="100%"></a><br><b>Runs on a schedule</b><br><sub>Background refresh</sub></td>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/en/b5-timeline.webp"><img src="assets/gallery/launch/en/b5-timeline.webp" alt="Timeline" width="100%"></a><br><b>Timeline</b><br><sub>Every entry has a source</sub></td>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/en/b6-diary.webp"><img src="assets/gallery/launch/en/b6-diary.webp" alt="Diary" width="100%"></a><br><b>Diary</b><br><sub>Written from your day</sub></td>
  </tr>
</table>

**Nova on your desktop (v1.0).** Real recordings on persona accounts. Clips and the film are on the [website gallery](https://deepnovacore.github.io/NovaPersonalAgent/#gallery).

<table>
  <tr>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-computer-use.webp"><img src="assets/gallery/stills/pc-computer-use.webp" alt="Nova searching a video and liking it on a Mac" width="100%"></a><br><b>Works your computer</b><br>Searches a video and likes it, in plain view.</td>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-timeline-cited.webp"><img src="assets/gallery/stills/pc-timeline-cited.webp" alt="An answer with citations from the Timeline" width="100%"></a><br><b>Learns you over time</b><br>Answers come with sources.</td>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-draft-unsent.webp"><img src="assets/gallery/stills/pc-draft-unsent.webp" alt="A reply saved to Drafts and not sent" width="100%"></a><br><b>Drafts, never sends</b><br>The reply lands in Drafts. Sending is your call.</td>
  </tr>
  <tr>
    <td width="33%" valign="top" align="center"><a href="assets/gallery/stills/phone-mobile-result.webp"><img src="assets/gallery/stills/phone-mobile-result.webp" alt="Nova browsing apps on a virtual phone screen" height="400"></a><br><b>Works your phone</b><br>Browses on a virtual screen. Nothing is ordered without you.</td>
    <td width="33%" valign="top" align="center"><a href="assets/gallery/stills/phone-voice-site.webp"><img src="assets/gallery/stills/phone-voice-site.webp" alt="A website requested by voice on a phone" height="400"></a><br><b>Chat while it works</b><br>Describe a site by voice; keep talking while it builds.</td>
    <td width="33%" valign="top" align="center"><a href="assets/gallery/stills/iphone-feed.webp"><img src="assets/gallery/stills/iphone-feed.webp" alt="iPhone notifications that Nova judged worth sending" height="400"></a><br><b>Proactive</b><br>Only what is worth a nudge.</td>
  </tr>
</table>

## 3. Quickstart

### 3.1 iPhone and Android

1. Join the [TestFlight beta](https://testflight.apple.com/join/eQrtvXYJ).
2. Create a Space and pick a companion.
3. Choose a brain. Download the on-device pack (chat model, SenseVoice, Kokoro), or sign in with ChatGPT or OpenRouter, or paste an API key. You can mix them: the local model for offline chat and calls, your own key for tool work.

We distribute through TestFlight and source on purpose. App Review would not let an app ship an embedded Linux, a persistent agent browser and an on-device MLX stack together.

**Android (arm64)**

Install the [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk). Phone GUI-use needs the accessibility service and the in-app helper pairing. The app walks you through both.

### 3.2 Install and run

**v1.1.0 downloads** — [Release notes and SHA-256 checksums](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0) · [All releases](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

| Platform | Download |
| --- | --- |
| macOS · Apple Silicon (arm64) | [DMG (unsigned)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-macos-arm64.dmg) |
| Windows · x64 | [EXE (unsigned)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-windows-x64.exe) |
| Linux · x64 (Ubuntu 22.04+) | [AppImage](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.AppImage) · [deb](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.deb) (unsigned) |
| iOS · NearSide | [TestFlight](https://testflight.apple.com/join/eQrtvXYJ) |
| Android · arm64 · NearSide | [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk) |

**Or install the CLI with npm** (1.1.0; Node.js 22.13+). The command is `npa`; `novapersonal` still works:

```bash
npm install --global nova-personal-agent@latest
# open the shipped app; configure a provider to enable voice
npa
# open the settings panel in the app
npa config
# list the keys your voice pipeline needs; --online tests them
npa doctor
```

For coding tasks, install and sign in to the coding agent you choose (Codex by default). Only the selected agent is required; Codex is needed only for the Codex backend.

**Upgrading.** Quit Nova and rerun the install command; settings and data carry over. New installs keep data in `~/.nova-personal-agent`; an existing `~/.nova-audio-agent` stays in use, and moving it with `npa migrate-data [--dry-run]` is optional ([details](docs/en/configuration.md#local-data-location)). Pin a version with `nova-personal-agent@1.1.0`. State files are versioned, so an older build may refuse a newer file: back up, then run `npa reset-state` before downgrading.

**Set up your Space.** A Host (your desktop or a headless server) keeps the runtime, keys and memory. Clients (another desktop, iOS, Android) reach it through an end-to-end encrypted relay: self-hosted, or created automatically by the desktop and exposed over Tailscale Serve (both devices must be on the same Tailscale network). The relay only forwards ciphertext. A standalone Space runs locally with no relay. See the [Space setup guide](docs/en/space-host-client.md) and the [relay guide](relay/README.md).

> A Client Space needs its Host online to chat; a standalone phone Space does not. Losing the Host loses its Space, and switching modes creates a new Space without migrating data. Upgrading from v0.4? Read the [upgrade notes](docs/releases/v1.0.0.md).

### 3.3 Develop from source

For development from source:

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git nova-personal-agent
cd nova-personal-agent
npm ci && cp .env.example .env
```

Get an API key from [DashScope](https://platform.qianwenai.com) and set `DASHSCOPE_API_KEY`. That one key runs voice, memory and web search. Search goes through Bailian until you add a [Tavily](https://docs.tavily.com) `TAVILY_API_KEY`.

```bash
npm run start:client
# Open Workbench for this launch, overriding the saved startup preference
npm run start:workbench
# Build, diagnose or run the local demos
npm run build --workspace @nova-personal-agent/runtime
node runtime/dist/src/cli.js diagnose --json
node runtime/dist/src/cli.js demo all
```

The client includes microphone, sound, settings and external MCP controls.

**NearSide for iPhone.**

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
xcodebuild -downloadComponent MetalToolchain        # MLX needs the Metal toolchain
export NOVA_LINUX_ROOT="$HOME/build/nearside/ios"   # keep build outputs on internal storage
python3 clients/flutter/tool/linux/ios/build_runtime.py --output-root "$NOVA_LINUX_ROOT" --sdk iphoneos
cd clients/flutter && flutter pub get
open ios/Runner.xcworkspace                         # set your team, pass NOVA_LINUX_ROOT, run on an iOS 17+ device
```

The iSH runtime needs Meson, Ninja, `ld.lld` and libarchive ([details](clients/flutter/tool/linux/ios/README.md)). Release archives for TestFlight go through `tool/ios/archive_testflight.sh`. See [mobile docs](docs/en/iphone.md) for signing, the Android build and device tests.

### 3.4 Support matrix

| Platform | Desktop app (Host or standalone) | Headless server | Mobile Client |
|---|---|---|---|
| macOS arm64 | ✅ Native echo cancellation | ✅ From source | Pairs to a Host via relay, or runs standalone |
| Windows x64 | ✅ | ❌ | Pairs to a Host via relay, or runs standalone |
| Ubuntu 22.04+ x64 | ✅ | ✅ npm package | Pairs to a Host via relay, or runs standalone |

| Layer | Providers |
|---|---|
| Integrated voice | Qwen realtime, OpenAI realtime, Gemini Live, StepFun (preview) |
| Cascaded ASR / TTS | Volcengine Speech, Gemini, self-hosted (reference: Whisper / Breeze); [Mac local stack (Docker)](docs/en/deployment/mac-local-voice.md) |
| Cascaded LLM | DeepSeek, Qwen / DashScope, Volcengine Ark, OpenAI, Gemini, self-hosted |
| Vision | Qwen-VL family, Doubao Seed |
| Coding agent | Codex, OpenCode, CodeBuddy, Pi, DeepSeek Harness |
| Sources | Local folders, Google via Composio, Apple Mail and Calendar (macOS), Feishu |

Models, credentials and per-provider limits: [support matrix](docs/en/support-matrix.md).

## 4. Documentation

| Read this | For |
|---|---|
| [Documentation home](docs/en/README.md) | The full documentation map |
| [Getting started](docs/en/getting-started.md) | Install, credentials and running from source |
| [Space / Host / Client](docs/en/space-host-client.md) · [Relay](relay/README.md) · [NearSide mobile](docs/en/iphone.md) | Pairing devices and running a Host |
| [Workbench](docs/en/workbench.md) · [Tasks](docs/en/tasks.md) · [Personal memory](docs/en/personal-memory.md) | The main window, delegated work and memory controls |
| [Executors](docs/en/executors/overview.md) · [Coding agents](docs/en/executors/coding.md) · [Sources and connectors](docs/en/sources-and-connectors.md) | What Nova can do and what it may read |
| [Support matrix](docs/en/support-matrix.md) · [Settings](docs/en/settings.md) | Providers, models and configuration |
| [Architecture](docs/en/architecture.md) · [Security and privacy](docs/en/security.md) · [Glossary](docs/en/glossary.md) | How Nova works and what it guarantees |
| [When should a voice agent speak?](docs/en/blog/2026-08-proactive-voice-agent-design-space.md) | Voice interaction design |

## 5. Roadmap

- [x] **v0.4.0 — Ongoing context and specialist agents.** Persistent home and Timeline, scheduled tasks, incremental Profile updates and multiple coding backends. GUI/device execution remains experimental.
- [x] **v1.0.0 — Voice-first, local-first.** Space / Host / Client, a unified mobile companion, the rebuilt Workbench, more executors and an auditable memory ledger.
- [x] **v1.1.0 — The agent moves into your phone.** NearSide standalone on iPhone and Android: embedded Linux, persistent browser, offline voice calls and on-device memory.
- [ ] **Next.** Broader platform acceptance (Windows, Linux and Android recordings), the local voice stack beyond macOS, and deeper mobile use.

Development integrations are not release guarantees. Features ship after their supported configurations pass acceptance.

## 6. Contribution

```bash
npm ci && npm run check && npm run build && npm test
```

Live integrations are credential- and hardware-dependent and never substitute for the
deterministic tests. Security reports: [SECURITY.md](SECURITY.md); contribution rules and
invariants: [CONTRIBUTING.md](CONTRIBUTING.md).

## 7. License

Copyright 2026 DeepNovaCore, [GNU GPL v3 or later](LICENSE).

## 8. Acknowledgements

Nova builds on open-source work including OpenMinis (GPL-3.0) and Mika (Apache-2.0). See [LICENSES](LICENSES) for third-party notices.
