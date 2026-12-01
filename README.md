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

## NearSide: the agent lives in your phone

To our knowledge, NearSide is the first agent whose whole runtime (shell, files, browser, memory, voice) runs on the phone itself. You don't need a cloud computer or a remote sandbox. It may also be the most capable local agent on iOS. Judge for yourself:

| Capability | NearSide · iOS | NearSide · Android | Nova · PC | Phone AI apps | Cloud agents |
|---|---|---|---|---|---|
| **On-device LLM** | ✅ Apple MLX: Qwen, MiniCPM-V | ✅ llama.cpp: Qwen, MiniCPM-V, Gemma | ✅ Local stack on Mac (Docker) | ❌ Cloud only | ❌ Cloud only |
| **Offline voice call** | ✅ On-device ASR + TTS + LLM, with barge-in, in airplane mode | ✅ Same pipeline | ✅ Mac local ASR + LLM + TTS | ⚠️ Online only | ❌ |
| **Linux in your phone** | ✅ Alpine on iSH, `/workspace`, Python | ✅ PRoot Linux | ✅ Your own shell, coding agents | ❌ | ☁️ Remote container |
| **Browser-use** | ✅ Persistent WKWebView: your logins stay on the phone, live PiP, and Nova hands you the sensitive steps | ✅ Native WebView host with takeover | ✅ Computer use | ❌ | ☁️ Headless, without your logins |
| **Drive the phone** | 🔗 **The iOS way:** Share Extension, App Intents, Shortcuts, Action Button | ✅ **The Android way:** accessibility service plus a self-ADB virtual screen for supervised GUI-use; call answering 🧪 | ✅ Supervised mobile use | ❌ | ❌ |
| **Memory and profile** | ✅ On device, every entry cited, editable, forgettable | ✅ Same | ✅ On your Host | ☁️ Vendor cloud | ☁️ Vendor cloud |
| **Photos and vision** | ✅ Apple Vision tags on device; no pixels leave the phone | ✅ On-device VLM | ✅ VLM, cloud or local | ☁️ Uploaded | ☁️ Uploaded |
| **System and model freedom** | ✅ Calendar, weather, background schedules; your own key or ChatGPT, remote MCP; GPLv3 | ✅ Calendar, weather, share target; same model choices | ✅ Many providers, coding agents; GPLv3 | 🔒 One vendor | 🔒 One vendor |

<sub>On-device models handle chat and offline calls. Tool work runs on the brain you pick: a local model for chat, or your own API key, ChatGPT or OpenRouter for tasks. The runtime always stays on the phone. 🧪 = experimental.</sub>

**Same agent, two OS philosophies.** On iOS, the system invites Nova in through Share, Intents and Shortcuts. On Android, Nova can do the tapping for you, on a virtual screen you can watch and stop.

Which code implements each row: [NearSide under the hood](docs/en/iphone.md#nearside-under-the-hood).

## News

- **2026-12 · [v1.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0)** — **NearSide: the agent moves into your phone.** A standalone iPhone Space with an embedded Alpine Linux (Python included), a persistent browser with picture-in-picture, fully offline voice calls (SenseVoice + Kokoro + on-device MLX), on-device memory and Apple Vision photo insight. Android gets the same runtime through PRoot, llama.cpp and accessibility-driven phone use. [Release notes](docs/releases/v1.1.0.md).
- **2026-11 · [v1.0.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.0.0)** — **Talks while it works, understands you over time, stays on your devices:** Space / Host / Client with end-to-end encrypted sync, a unified iOS and Android companion, a rebuilt Workbench, more executors (coding, computer use, supervised mobile use). [Release notes](docs/releases/v1.0.0.md).
- **2026-08-31 · [v0.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.1.0)** — **Always-on voice assistant with dual brains:** responsive frontend conversation and background agent execution, with live steering.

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

## 2. Gallery

NearSide on a real iPhone, with demo personas.

<a href="assets/gallery/launch/en/poster.webp"><img src="assets/gallery/launch/en/poster.webp" alt="NearSide on iPhone: meet a companion, chat with tools, browse for you, offline call, profile with sources, artifacts, schedules, timeline, diary and your models" width="100%"></a>

<details>
<summary>Open each screen at full size</summary>

<table>
  <tr>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a1-meet.webp"><img src="assets/gallery/launch/en/a1-meet.webp" alt="Meet" width="100%"></a><br><sub>Meet</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a2-chat-tools.webp"><img src="assets/gallery/launch/en/a2-chat-tools.webp" alt="Chat + tools" width="100%"></a><br><sub>Chat + tools</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/b1-browser.webp"><img src="assets/gallery/launch/en/b1-browser.webp" alt="Browses for you" width="100%"></a><br><sub>Browses for you</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a4-offline-call.webp"><img src="assets/gallery/launch/en/a4-offline-call.webp" alt="Offline call" width="100%"></a><br><sub>Offline call</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a5-profile.webp"><img src="assets/gallery/launch/en/a5-profile.webp" alt="Knows you" width="100%"></a><br><sub>Knows you</sub></td>
  </tr>
  <tr>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/b3-artifacts.webp"><img src="assets/gallery/launch/en/b3-artifacts.webp" alt="Artifacts" width="100%"></a><br><sub>Artifacts</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/b4-schedules.webp"><img src="assets/gallery/launch/en/b4-schedules.webp" alt="Schedules" width="100%"></a><br><sub>Schedules</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/b5-timeline.webp"><img src="assets/gallery/launch/en/b5-timeline.webp" alt="Timeline" width="100%"></a><br><sub>Timeline</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/b6-diary.webp"><img src="assets/gallery/launch/en/b6-diary.webp" alt="Diary" width="100%"></a><br><sub>Diary</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/t2-models.webp"><img src="assets/gallery/launch/en/t2-models.webp" alt="Your models" width="100%"></a><br><sub>Your models</sub></td>
  </tr>
</table>

</details>

## 3. Quickstart

### 3.1 Install and run

**v1.1.0 downloads** — [Release notes and SHA-256 checksums](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0) · [All releases](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

| Platform | Download |
| --- | --- |
| macOS · Apple Silicon (arm64) | [DMG (unsigned)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-macos-arm64.dmg) |
| Windows · x64 | [EXE (unsigned)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-windows-x64.exe) |
| Linux · x64 (Ubuntu 22.04+) | [AppImage](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.AppImage) · [deb](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.deb) (unsigned) |
| iOS 17+ · NearSide | [TestFlight](https://testflight.apple.com/join/eQrtvXYJ) |
| Android · arm64 · NearSide | [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk) |

**On the phone,** join TestFlight (or install the APK), create a Space and pick a brain: the on-device pack, ChatGPT, OpenRouter or your own API key. Phone GUI-use on Android needs the accessibility service and the in-app helper pairing; the app walks you through it.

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

### 3.2 Develop from source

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

### 3.3 Support matrix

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

## 5. Contribution

```bash
npm ci && npm run check && npm run build && npm test
```

Live integrations are credential- and hardware-dependent and never substitute for the
deterministic tests. Security reports: [SECURITY.md](SECURITY.md); contribution rules and
invariants: [CONTRIBUTING.md](CONTRIBUTING.md).

## 6. License

Copyright 2026 DeepNovaCore, [GNU GPL v3 or later](LICENSE).

## 7. Acknowledgements

Nova builds on open-source work including OpenMinis (GPL-3.0) and Mika (Apache-2.0). See [LICENSES](LICENSES) for third-party notices.
