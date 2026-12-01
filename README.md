<!-- Keep in sync with README.zh-CN.md -->
<!-- DRAFT 1.1.0 (feat/ios-launch): image paths under assets/gallery/launch/ are placeholders until the launch capture lands; numbers marked TBD come from device runs. -->

<div align="center">

<img src="assets/brand/npa-header.svg" alt="NearSide by Nova Personal Agent" width="100%">

<a href="README.md"><ins>English</ins></a> | <a href="README.zh-CN.md"><ins>简体中文</ins></a>

[![CI](https://github.com/deepnovacore/NovaPersonalAgent/actions/workflows/ci.yml/badge.svg)](https://github.com/deepnovacore/NovaPersonalAgent/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/License-GPL-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/deepnovacore/NovaPersonalAgent?label=Release)](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)
[![iOS](https://img.shields.io/badge/iOS-17%2B%20·%20TestFlight-000000?logo=apple)](https://testflight.apple.com/join/eQrtvXYJ)
[![Android](https://img.shields.io/badge/Android-arm64%20APK-3DDC84?logo=android&logoColor=white)](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

## The first AI agent that lives entirely in your phone.

**NearSide** puts a real Linux, a real browser and an offline voice inside your iPhone.<br>
Airplane mode? Nova keeps talking, remembering and working. Open source, and not neutered for the App Store.

[**TestFlight (iOS)**](https://testflight.apple.com/join/eQrtvXYJ) · [**Android APK**](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk) · [Build from source](#33-build-from-source) · [Under the hood](#4-under-the-hood)

</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/gallery/launch/en/t0-hero.dark.webp">
  <img src="assets/gallery/launch/en/t0-hero.light.webp" alt="NearSide on iPhone: pick a companion, chat while it runs real tools, Spaces on this phone, an offline voice call in airplane mode, and a profile with sources" width="100%">
</picture>

<details>
<summary>Open the five screens at full size</summary>

<table>
  <tr>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a1-meet.webp"><img src="assets/gallery/launch/en/a1-meet.webp" alt="Pick a companion for a new Space" width="100%"></a><br><b>01 · Meet</b><br><sub>Pick a companion</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a2-chat-tools.webp"><img src="assets/gallery/launch/en/a2-chat-tools.webp" alt="Chat with shell.execute steps visible" width="100%"></a><br><b>02 · Chat + tools</b><br><sub><code>shell.execute</code> on the phone</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a3-spaces.webp"><img src="assets/gallery/launch/en/a3-spaces.webp" alt="Drawer with several Spaces on this phone" width="100%"></a><br><b>03 · Spaces</b><br><sub>All on this phone</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a4-offline-call.webp"><img src="assets/gallery/launch/en/a4-offline-call.webp" alt="Offline voice call in airplane mode" width="100%"></a><br><b>04 · Offline call ✈</b><br><sub>SenseVoice · Kokoro · MLX</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/en/a5-profile.webp"><img src="assets/gallery/launch/en/a5-profile.webp" alt="Profile entries with sources and forget controls" width="100%"></a><br><b>05 · Knows you</b><br><sub>Cited, editable, forgettable</sub></td>
  </tr>
</table>

</details>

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

## 1. What lives on your phone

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

<table>
  <tr>
    <td width="33%" align="center" valign="top"><img src="assets/gallery/launch/en/d1-android-a11y.webp" alt="Android supervised GUI-use on a virtual screen" width="100%"><br><b>Supervised GUI-use</b><br><sub>AccessibilityService</sub></td>
    <td width="33%" align="center" valign="top"><img src="assets/gallery/launch/en/d2-android-proot.webp" alt="Android PRoot Linux shell" width="100%"><br><b>Linux shell</b><br><sub>PRoot · /workspace</sub></td>
    <td width="33%" align="center" valign="top"><img src="assets/gallery/launch/en/d3-android-call.webp" alt="Android offline voice call" width="100%"><br><b>Offline call</b><br><sub>sherpa-onnx · llama.cpp</sub></td>
  </tr>
</table>

## 2. Gallery

Recorded on a Release build with a demo persona. Tap any screen to open it at full size.

<table>
  <tr>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/en/b1-browser.webp"><img src="assets/gallery/launch/en/b1-browser.webp" alt="Agent browsing a job site in a persistent WKWebView with picture-in-picture" width="100%"></a><br><b>Browses for you</b><br><sub>WKWebView · PiP · takeover</sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/en/b2-pdf-docx.webp"><img src="assets/gallery/launch/en/b2-pdf-docx.webp" alt="Reading a PDF and writing a docx with Python inside the phone" width="100%"></a><br><b>PDF in, .docx out</b><br><sub>Python on iSH Alpine</sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/en/b3-artifacts.webp"><img src="assets/gallery/launch/en/b3-artifacts.webp" alt="Generated files in Artifacts" width="100%"></a><br><b>Artifacts</b><br><sub><code>/workspace/outputs</code></sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/en/b4-schedules.webp"><img src="assets/gallery/launch/en/b4-schedules.webp" alt="Scheduled agent tasks" width="100%"></a><br><b>Runs on a schedule</b><br><sub>Background refresh</sub></td>
  </tr>
  <tr>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/en/b5-timeline.webp"><img src="assets/gallery/launch/en/b5-timeline.webp" alt="Timeline with cited entries" width="100%"></a><br><b>Timeline</b><br><sub>Every entry has a source</sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/en/b6-diary.webp"><img src="assets/gallery/launch/en/b6-diary.webp" alt="Diary written from your day" width="100%"></a><br><b>Diary</b><br><sub>Written from your day</sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/en/b7-settings.webp"><img src="assets/gallery/launch/en/b7-settings.webp" alt="Settings: on-device models, providers, MCP" width="100%"></a><br><b>Your models, your keys</b><br><sub>On-device · BYOK · MCP</sub></td>
    <td width="25%" valign="top">
      <b>What runs where</b><br><br>
      <sub>
      Chat brain: <code>MLX</code> / <code>llama.cpp</code> · on phone<br>
      Voice: <code>sherpa-onnx</code> · on phone<br>
      Shell: <code>iSH Alpine</code> / <code>PRoot</code> · on phone<br>
      Browser: <code>WKWebView</code> · on phone<br>
      Photos: <code>Apple Vision</code> · on phone<br>
      Memory: on-device store · on phone<br>
      Tool brain: <b>your pick</b>
      </sub>
    </td>
  </tr>
</table>

## 3. Quickstart

### 3.1 iPhone (iOS 17+)

1. Join the [TestFlight beta](https://testflight.apple.com/join/eQrtvXYJ).
2. Create a Space and pick a companion.
3. Choose a brain. Download the on-device pack (chat model, SenseVoice, Kokoro), or sign in with ChatGPT or OpenRouter, or paste an API key. You can mix them: the local model for offline chat and calls, your own key for tool work.

We distribute through TestFlight and source on purpose. App Review would not let an app ship an embedded Linux, a persistent agent browser and an on-device MLX stack together.

### 3.2 Android (arm64)

Install the [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk). Phone GUI-use needs the accessibility service and the in-app helper pairing. The app walks you through both.

### 3.3 Build from source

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

## 4. Under the hood

The table below maps each claim to the code that implements it. Paths are under `clients/flutter/`.

| Piece | iOS | Android / shared |
|---|---|---|
| On-device LLM | `packages/nova_local_ai/ios/…/QwenLoader.swift`, `MiniCPMV/` | `packages/nova_local_ai/android/…/LlmEngine.kt` |
| Model catalog | `assets/local_models/catalog.json` (13 models, RAM floors per platform) | shared |
| Offline call | `lib/voice/cascaded/cascaded_voice_provider.dart`, `vad_endpointing.dart` | `packages/nova_local_ai/lib/src/{speech,vad}.dart` |
| Linux | `ios/Runner/NovaWorkspaceBridge.swift`, `ios/Vendor/OpenMinis/` | `android/…/LinuxWorkspaceHost.kt` (PRoot) |
| Browser | `ios/Runner/BrowserWebHost.swift`, `lib/ui/browser_pip.dart` | `android/…/BrowserWebHost.kt` |
| Drive the phone | `ios/Runner/SendToNovaIntent.swift`, `ios/NovaShareExtension/` | `android/…/phone/a11y/`, `calls/NovaInCallService.kt` |
| Memory | `lib/memory/local_memory_observer.dart`, `lib/context/` | shared |
| Photos | `ios/Runner/PhotoInsight.swift` | on-device VLM |

<!-- TODO(1.1.0): fill from device runs before publishing; drop rows that are not measured. -->
| Measured | iPhone (TBD) | Android (Xiaomi 14) |
|---|---|---|
| Qwen3.5-2B decode | TBD tok/s | TBD tok/s |
| Offline call, end of speech → first audio | TBD ms | TBD ms |
| Peak memory during a call | TBD | TBD |
| `python3 make_docx.py` in the sandbox | TBD s (iSH) | TBD s (PRoot) |

**The trade-offs, honestly.** iSH emulates x86 in user space without JIT, so the shell is slow. Expect seconds per step, not milliseconds. MLX runs only while the app is in the foreground. The on-device models chat but do not call tools.

## 5. Beyond the phone: desktop, Host and CLI

NearSide runs standalone. A desktop Host is optional and adds computer use, coding agents and a Space shared across devices over an end-to-end encrypted relay.

### 5.1 Install and run

**v1.1.0 downloads** — [Release notes and SHA-256 checksums](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0) · [All releases](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

| Platform | Download |
| --- | --- |
| macOS · Apple Silicon (arm64) | [DMG (unsigned)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-macos-arm64.dmg) |
| Windows · x64 | [EXE (unsigned)](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-windows-x64.exe) |
| Linux · x64 (Ubuntu 22.04+) | [AppImage](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.AppImage) · [deb](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.deb) (unsigned) |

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

### 5.2 Develop from source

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

### 5.3 Support matrix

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

## 6. Documentation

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

## 7. Roadmap

- [x] **v0.4.0 — Ongoing context and specialist agents.** Persistent home and Timeline, scheduled tasks, incremental Profile updates and multiple coding backends. GUI/device execution remains experimental.
- [x] **v1.0.0 — Voice-first, local-first.** Space / Host / Client, a unified mobile companion, the rebuilt Workbench, more executors and an auditable memory ledger.
- [x] **v1.1.0 — The agent moves into your phone.** NearSide standalone on iPhone and Android: embedded Linux, persistent browser, offline voice calls and on-device memory.
- [ ] **Next.** Broader platform acceptance (Windows, Linux and Android recordings), the local voice stack beyond macOS, and deeper mobile use.

Development integrations are not release guarantees. Features ship after their supported configurations pass acceptance.

## 8. Contribution

```bash
npm ci && npm run check && npm run build && npm test
```

Live integrations are credential- and hardware-dependent and never substitute for the
deterministic tests. Security reports: [SECURITY.md](SECURITY.md); contribution rules and
invariants: [CONTRIBUTING.md](CONTRIBUTING.md).

## 9. License

Copyright 2026 DeepNovaCore, [GNU GPL v3 or later](LICENSE).

## 10. Acknowledgements

Nova builds on open-source work including OpenMinis (GPL-3.0) and Mika (Apache-2.0). See [LICENSES](LICENSES) for third-party notices.
