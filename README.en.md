<!-- Keep in sync with README.md -->

<div align="center">

<img src="assets/brand/npa-header.svg" alt="NearSide — Always on your nearside. Never goes beyond your nearside." width="100%">

<a href="README.md"><ins>简体中文</ins></a> | <a href="README.en.md"><ins>English</ins></a>

[![CI](https://github.com/deepnovacore/NovaPersonalAgent/actions/workflows/ci.yml/badge.svg)](https://github.com/deepnovacore/NovaPersonalAgent/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/License-GPL-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/deepnovacore/NovaPersonalAgent?label=Release)](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)
[![iOS](https://img.shields.io/badge/iOS-17%2B%20·%20TestFlight-000000?logo=apple)](https://testflight.apple.com/join/eQrtvXYJ)
[![Android](https://img.shields.io/badge/Android-arm64%20APK-3DDC84?logo=android&logoColor=white)](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)<br>
[![Node.js](https://img.shields.io/badge/Node.js-22.13%2B-339933.svg)](package.json)
[![NPM](https://img.shields.io/npm/d18m/nova-personal-agent?logo=npm&label=NPM)](https://npm-stat.com/charts.html?package=nova-personal-agent)
[![Website](https://img.shields.io/badge/Website-Project-222222?logo=github)](https://deepnovacore.github.io/NovaPersonalAgent/)
[![YouTube](https://img.shields.io/badge/YouTube-Video-FF0000?logo=youtube&logoColor=white)](https://youtu.be/3qyZupBgOEs)

**NearSide App Updates: the first fully on-device Personal Agent on a phone.**

Local-first (full on-device runtime), voice-first (realtime calls), dual-brain (talks while it works), and personal over time (timeline & long-term memory). No cloud computer required, with optional cross-device handoff.

**[Website](https://deepnovacore.github.io/NovaPersonalAgent/) · [Documentation](docs/en/README.md) · [Product film](https://youtu.be/3qyZupBgOEs)**

[Quickstart](#3-quickstart) · [Highlights](#1-highlights) · [Gallery](#2-gallery) · [iOS (TestFlight)](https://testflight.apple.com/join/eQrtvXYJ) | [Android](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-android-arm64.apk) | [macOS](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-macos-arm64.dmg)

</div>

<img src="assets/brand/teaser-en.webp" alt="NearSide: a fully on-device Personal Agent" width="100%">

| Capability | NearSide · iOS | NearSide · Android | NearSide · PC | Phone AI apps | Cloud agents |
|---|---|---|---|---|---|
| **On-device LLM** | ✅ Native Apple MLX: Qwen3.5 (offline vision) | ✅ Native llama.cpp: Qwen3.5, Gemma (offline vision) | ✅ Local stack on Mac (Docker) | ☁️ Mostly flagship cloud models (some local-only apps run on device) | ☁️ Flagship cloud models with higher reasoning ceiling |
| **Offline call** | ✅ 100% on-device ASR + LLM + TTS with native dual-brain: talks while it works; barge-in, airplane-mode ready | ✅ Same fully offline pipeline | ✅ Local Mac ASR + LLM + TTS | ☁️ Polished realtime voice, online only | ⚠️ Mostly text & async tasks; rarely voice calls |
| **Local agent loop** | ✅ Full agent loop on device: embedded Alpine (iSH) + Python runs shell, builds pages & PDFs locally | ✅ Embedded PRoot Linux sandbox | ✅ Native shell & coding agents | ☁️ Some offer cloud code interpreters, no local Linux | ☁️ High-compute cloud containers / VMs (online) |
| **Browser-use** | ✅ Persistent WKWebView: keeps your logins on device, live PiP, hands sensitive steps back to you | ✅ Native persistent WebView with human takeover | ✅ Native computer use | ☁️ Mostly web search & page summaries | ☁️ Cloud browser automation (isolated sessions, no local logins) |
| **Drive the phone** | 🔗 **Native to iOS:** Share sheet, Shortcuts & Action Button | ✅ **Native to Android:** Accessibility + self-ADB virtual screen for supervised GUI-use; call answering 🧪 | ✅ Supervised mobile use | 🔗 Some integrate with Shortcuts & system entrypoints | ☁️ Cloud-hosted (needs a cloud phone or local bridge) |
| **Memory and profile** | ✅ 100% on-device with local memory extraction; every entry cited, editable & forgettable | ✅ Same local memory engine | ✅ Stays on your computer | ☁️ Long-term memory widely supported, stored in the cloud | ☁️ Persistent cloud memory & workspaces |
| **Connectors & MCP** | ✅ Amap, web search, GitHub, Notion, Feishu, Calendar, Weather + custom remote MCP | ✅ Same connectors & remote MCP (Amap, web search, GitHub, Notion, Feishu, Calendar, Weather) | ✅ Local folders, Apple Mail/Calendar, Feishu, Google (Composio), standard MCP | ✅ Very rich ecosystem (broad official plugins, connectors & remote MCP) | ✅ Very rich ecosystem (broad native SaaS & MCP integrations) |


## News

- **2026-12 · [v1.2.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.2.0)** — **One Space on all your devices, and a NearSide that picks its moments.** Our encrypted sync server is the default — scan a code or paste an invitation link to join (or host your own); proactive messages arrive grouped in morning, midday and evening slots; "remind me" rings on every device; Days and home-screen widgets on iOS and Android; experience codes now cover calls, dictation and avatar video calls; the desktop app is renamed NearSide and the command is `nearside`. [Release notes](docs/releases/v1.2.0.md).
- **2026-12 · [v1.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0)** — **NearSide: native on-device runtime for mobile.** A standalone iPhone Space with embedded Alpine Linux (Python included), a persistent browser with picture-in-picture, fully offline voice calls (SenseVoice + MLX + Kokoro), three on-device models that read images offline, local memory extraction, and Apple Vision photo insight. Android runs the same runtime via PRoot, llama.cpp, and accessibility-driven GUI use. [Release notes](docs/releases/v1.1.0.md).
- **2026-11 · [v1.0.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.0.0)** — **Talks while it works, understands you over time, stays on your devices:** Space / Host / Client with end-to-end encrypted sync, a unified iOS and Android companion, a rebuilt Workbench, and specialist executors (coding, computer use, supervised mobile use). [Release notes](docs/releases/v1.0.0.md).
- **2026-08-31 · [v0.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.1.0)** — **Always-on voice assistant with dual brains:** responsive frontend conversation and background agent execution, with live steering.

## 1. Highlights

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/architecture/nova-overview.en.dark.svg">
  <img src="assets/architecture/nova-overview.en.light.svg" alt="NearSide architecture: devices, Space, conversation, task coordination and specialist executors" width="100%">
</picture>

Your context shapes the conversation; the front brain talks with you in real time while the back brain executes in the background. NearSide speaks up only when it matters.

- **Proactive, never pushy.** Surfaces what deserves attention and saves replies to Drafts — it never sends without you.
- **Auditable personal memory.** A source-backed Timeline, Profile, and Diary grow as you talk; every memory is traceable, editable, and forgettable.
- **Voice-first, dual-brain.** Full-duplex voice interaction with live steering: keep talking while background work runs.
- **Local-first across phone and desktop.** Run completely standalone on the phone, or share one Space between phone and desktop: every device keeps the whole Space, synced through an end-to-end encrypted server that stores only ciphertext (ours by default, or your own). Mac also supports a one-command Docker local voice stack for ASR, LLM, and TTS ([guide](docs/en/deployment/mac-local-voice.md)).


## 2. Gallery

<a href="assets/gallery/launch/en/poster.webp"><img src="assets/gallery/launch/en/poster.webp" alt="NearSide on iPhone: meet a companion, chat with tools, browse for you, offline call, profile with sources, artifacts, schedules, timeline, diary and your models" width="100%"></a>

**Desktop:**

<table>
  <tr>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-computer-use.webp"><img src="assets/gallery/stills/pc-computer-use.webp" alt="NearSide searching a video and liking it on a Mac" width="100%"></a><br><b>Works your computer</b><br><sub>Searches and likes a video in plain view — stop anytime.</sub></td>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-timeline-cited.webp"><img src="assets/gallery/stills/pc-timeline-cited.webp" alt="An answer with citations from the Timeline" width="100%"></a><br><b>Source-backed memory</b><br><sub>Answers cite your Timeline directly; edit or forget anytime.</sub></td>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-draft-unsent.webp"><img src="assets/gallery/stills/pc-draft-unsent.webp" alt="A reply saved to Drafts and not sent" width="100%"></a><br><b>Drafts, never sends</b><br><sub>Replies land in Drafts — sending is always your call.</sub></td>
  </tr>
</table>

## 3. Quickstart

### 3.1 Install and run

**v1.2.0 downloads** — [Release notes and SHA-256 checksums](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.2.0) · [All releases](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

| Platform | Download |
| --- | --- |
| macOS · Apple Silicon (arm64) | [DMG (unsigned)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-macos-arm64.dmg) |
| Windows · x64 | [EXE (unsigned)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-windows-x64.exe) |
| Linux · x64 (Ubuntu 22.04+) | [AppImage](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-linux-x64.AppImage) · [deb](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-linux-x64.deb) (unsigned) |
| iOS 17+ · NearSide | [TestFlight](https://testflight.apple.com/join/eQrtvXYJ) |
| Android · arm64 · NearSide | [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-android-arm64.apk) |

**On mobile:** Join the iOS TestFlight (or install the Android APK), create a standalone Space, and pick your brain — download the zero-key on-device pack, or connect ChatGPT, OpenRouter, or your own API key. Android GUI automation walks you through enabling Accessibility and in-app helper pairing.

**Or install the desktop CLI via npm** (1.2.0; Node.js 22.13+ · the package is still `nova-personal-agent`, the command is `nearside`):

```bash
npm install --global nova-personal-agent@latest
# open the shipped app; configure a provider to enable voice
nearside
# open the settings panel in the app
nearside config
# list the keys your voice pipeline needs; --online tests them
nearside doctor
```

For desktop coding tasks, install and sign in to your preferred coding agent (Codex by default — only needed when using the Codex backend).

**Upgrading & data directory:** Quit NearSide and rerun the install command; settings and data carry over. Fresh installs store data in `~/.nova-personal-agent`; an existing `~/.nova-audio-agent` continues to work, with optional migration via `nearside migrate-data [--dry-run]` ([details](docs/en/configuration.md#local-data-location)). Pin a specific release with `nova-personal-agent@1.2.0`. State files are versioned, so back up and run `nearside reset-state` before downgrading. From 1.2.0 the `npa`, `novapersonal` and `novaaudio` commands are gone; use `nearside`.

**Multi-device Space:** Phone and desktop run standalone out of the box. To share one Space, tap **Add device** in Settings › Devices and scan the code or paste the invitation link on the other device. Our encrypted sync server (ciphertext only) is the default; the **Sync server** row on the Devices page switches to a server you host (switch first, then add a device). See [Multiple devices](docs/en/multi-device.md) and [Self-hosted sync server](docs/en/deployment/self-hosted-hub.md).

### 3.2 Develop from source

**Desktop & Runtime (from source):**

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git nova-personal-agent
cd nova-personal-agent
npm ci && cp .env.example .env
```

Grab a [DashScope](https://platform.qianwenai.com) API key and set `DASHSCOPE_API_KEY` — one key powers voice, memory, and web search out of the box (search defaults to Bailian until you add a [Tavily](https://docs.tavily.com) `TAVILY_API_KEY`).

```bash
npm run start:client
# Open Workbench for this launch, overriding the saved startup preference
npm run start:workbench
# Build, diagnose or run the local demos
npm run build --workspace @nova-personal-agent/runtime
node runtime/dist/src/cli.js diagnose --json
node runtime/dist/src/cli.js demo all
```

The desktop client includes microphone, audio, settings, and external MCP controls.

**NearSide for iPhone (from source):**

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
xcodebuild -downloadComponent MetalToolchain        # MLX needs the Metal toolchain
export NOVA_LINUX_ROOT="$HOME/build/nearside/ios"   # keep build outputs on internal storage
python3 clients/flutter/tool/linux/ios/build_runtime.py --output-root "$NOVA_LINUX_ROOT" --sdk iphoneos
cd clients/flutter && flutter pub get
open ios/Runner.xcworkspace                         # set your team, pass NOVA_LINUX_ROOT, run on an iOS 17+ device
```

Building the iSH runtime requires Meson, Ninja, `ld.lld`, and libarchive ([details](clients/flutter/tool/linux/ios/README.md)). TestFlight Release archives use `tool/ios/archive_testflight.sh`. See [mobile docs](docs/en/iphone.md) for signing, Android builds, and device tests.

### 3.3 Support matrix

| Platform | Desktop app | Headless server (`nearside-server`) | Phone |
|---|---|---|---|
| macOS arm64 | ✅ Native echo cancellation | ✅ npm package | Joins the same Space, or runs standalone |
| Windows x64 | ✅ | ❌ | Joins the same Space, or runs standalone |
| Ubuntu 22.04+ x64 | ✅ | ✅ npm package | Joins the same Space, or runs standalone |

| Layer | Providers |
|---|---|
| Integrated voice | Qwen realtime, OpenAI realtime, Gemini Live, StepFun (preview) |
| Cascaded ASR / TTS | Volcengine Speech, Gemini, self-hosted (reference: Whisper / Breeze); [Mac local stack (Docker)](docs/en/deployment/mac-local-voice.md) |
| Cascaded LLM | DeepSeek, Qwen / DashScope, Volcengine Ark, OpenAI, Gemini, self-hosted |
| Vision | Qwen-VL family, Doubao Seed |
| Coding agent | Codex, OpenCode, CodeBuddy, Pi, DeepSeek Harness |
| Sources | Local folders, Google via Composio, Apple Mail and Calendar (macOS), Feishu |

Models, credentials and per-provider limits: [support matrix](docs/en/support-matrix.md).


### 3.4 Getting your own keys

**Volcengine speech (recommended recognition for Chinese)**: in the Volcengine Doubao speech console, enable the streaming speech recognition 2.0 and speech synthesis 2.0 models, plus the [big-model recording-file recognition flash edition](https://www.volcengine.com/docs/6561/1631584) if you want more accurate dictation, then create a key under API Key management. Recognition, synthesis and flash dictation all use that one key (`DOUBAO_BIGMODEL_API_KEY` on desktop; on the phone pick Volcengine in voice settings and paste it). Without the flash edition, dictation simply streams.

**Amap (the phone's Connectors → Amap with your own key)**:

1. Sign in to the [Amap console](https://console.amap.com/dev/key/app) and choose Create App under My Apps; any name and type.
2. On that app, choose Add Key.
3. Switch the platform to **Web Service**. The form starts on Android. Don't pick Web (JS API) next to it either: it sounds alike but is a key for web maps and does not work here (Android and iOS also ask for a SHA1 or Bundle ID). In the key list, the bound service should read Web服务 (Web Service); Web端 means the wrong platform.
4. Name the key, leave the IP allowlist empty, accept the terms, submit, and paste the key into the app. The app tries it once before saving, and tells you if you pasted a key for another platform by mistake.

## 4. Documentation

| Read this | For |
|---|---|
| [Documentation home](docs/en/README.md) | The full documentation map |
| [Getting started](docs/en/getting-started.md) | Install, credentials and running from source |
| [Multiple devices](docs/en/multi-device.md) · [Self-hosted sync server](docs/en/deployment/self-hosted-hub.md) · [NearSide mobile](docs/en/iphone.md) | Multi-device Spaces and the sync server |
| [Days and widgets](docs/en/days-and-widgets.md) · [Proactive messages](docs/en/proactive-messages.md) · [Reminders](docs/en/reminders.md) · [Experience code](docs/en/experience-code.md) | New in 1.2.0 |
| [Workbench](docs/en/workbench.md) · [Tasks](docs/en/tasks.md) · [Personal memory](docs/en/personal-memory.md) | The main window, delegated work and memory controls |
| [Executors](docs/en/executors/overview.md) · [Coding agents](docs/en/executors/coding.md) · [Sources and connectors](docs/en/sources-and-connectors.md) | What NearSide can do and what it may read |
| [Support matrix](docs/en/support-matrix.md) · [Settings](docs/en/settings.md) | Providers, models and configuration |
| [Architecture](docs/en/architecture.md) · [Security and privacy](docs/en/security.md) · [Glossary](docs/en/glossary.md) | How NearSide works and what it guarantees |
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

NearSide builds on open-source work including OpenMinis (GPL-3.0) and Mika (Apache-2.0). See [LICENSES](LICENSES) for third-party notices.
