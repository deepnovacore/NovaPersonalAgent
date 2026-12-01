<!-- Keep in sync with README.md -->
<!-- 1.1.0 草稿（feat/ios-launch）：assets/gallery/launch/ 下的图片路径是占位，等发版截图落地后替换；标 TBD 的数字来自真机实测。 -->

<div align="center">

<img src="assets/brand/npa-header.svg" alt="NearSide by Nova Personal Agent" width="100%">

<a href="README.md"><ins>English</ins></a> | <a href="README.zh-CN.md"><ins>简体中文</ins></a>

[![CI](https://github.com/deepnovacore/NovaPersonalAgent/actions/workflows/ci.yml/badge.svg)](https://github.com/deepnovacore/NovaPersonalAgent/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/License-GPL-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/deepnovacore/NovaPersonalAgent?label=Release)](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)
[![iOS](https://img.shields.io/badge/iOS-17%2B%20·%20TestFlight-000000?logo=apple)](https://testflight.apple.com/join/eQrtvXYJ)
[![Android](https://img.shields.io/badge/Android-arm64%20APK-3DDC84?logo=android&logoColor=white)](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

## 第一个完整住在手机里的 AI Agent。

**NearSide** 往你的 iPhone 里装了一台真 Linux、一个真浏览器，外加一副离线的嗓子。<br>
开着飞行模式，Nova 也照样能聊天、记事、干活。开源，不为过审阉割能力。

[**TestFlight（iOS）**](https://testflight.apple.com/join/eQrtvXYJ) · [**Android APK**](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk) · [从源码编译](#33-从源码编译) · [技术拆解](#4-技术拆解)

</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/gallery/launch/zh/t0-hero.dark.webp">
  <img src="assets/gallery/launch/zh/t0-hero.light.webp" alt="iPhone 上的 NearSide：选伙伴、边聊边跑真实工具、手机上的多个 Space、飞行模式离线通话、带出处的个人画像" width="100%">
</picture>

<details>
<summary>展开 5 张原图</summary>

<table>
  <tr>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a1-meet.webp"><img src="assets/gallery/launch/zh/a1-meet.webp" alt="新建 Space 时选伙伴" width="100%"></a><br><b>01 · 认识</b><br><sub>选一个伙伴</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a2-chat-tools.webp"><img src="assets/gallery/launch/zh/a2-chat-tools.webp" alt="对话里可以看到 shell.execute 步骤" width="100%"></a><br><b>02 · 边聊边干</b><br><sub>手机上跑 <code>shell.execute</code></sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a3-spaces.webp"><img src="assets/gallery/launch/zh/a3-spaces.webp" alt="侧边栏里的多个 Space 都在这台手机上" width="100%"></a><br><b>03 · 多个 Space</b><br><sub>都在这台手机上</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a4-offline-call.webp"><img src="assets/gallery/launch/zh/a4-offline-call.webp" alt="飞行模式下的离线语音通话" width="100%"></a><br><b>04 · 离线通话 ✈</b><br><sub>SenseVoice · Kokoro · MLX</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a5-profile.webp"><img src="assets/gallery/launch/zh/a5-profile.webp" alt="画像条目带出处，可以遗忘" width="100%"></a><br><b>05 · 懂你</b><br><sub>有出处、可编辑、可遗忘</sub></td>
  </tr>
</table>

</details>

## News

- **2026-12 · [v1.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0)** — **NearSide：Agent 搬进手机。** iPhone 独立 Space 内置 Alpine Linux（带 Python）、带画中画的持久化浏览器、全离线语音通话（SenseVoice + Kokoro + 端侧 MLX），记忆留在本机，相册用 Apple Vision 在本机理解。Android 用 PRoot、llama.cpp 和无障碍操控跑同一套运行时。[发布说明](docs/releases/v1.1.0.md)。
- **2026-11 · [v1.0.2](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.0.2)** — 手机 Client Space 支持经 Host 的实时语音、执行器审批与听写，Client Space 支持英文界面，数据目录迁到 `nova-personal-agent`（可选 `npa migrate-data`），并修复了大量稳定性问题。[发布说明](docs/releases/v1.0.2.md)。
- **2026-11-19 · [v1.0.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.0.0)** — **端侧原生闭环，边干活边聊天，越聊越懂你：** 支持单设备多空间、手机电脑互联、手机原生任务执行、重写 Workbench、加入更多执行器（coding, computer-use、mobile-use）[发布说明](docs/releases/v1.0.0.md)。
- **2026-10-13 · [v0.4.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.4.0)** — **持续理解，持续行动：** 浏览器、电脑与手机的 GUI-use（实验能力）、定时 Agent 任务，以及保留上下文、证据和任务结果的完整 Timeline。
- **2026-10-07 · [v0.3.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.3.0)** — **你的个人 Agent：** 待办、想法、目标、资讯和 Profile，配合有出处的记忆与按证据核验的任务。
- **2026-09-21 · [v0.2.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.2.0)** — **按你的方式对话：** 可配置 ASR / LLM / TTS、个人记忆、MCP 与 iPhone 客户端。
- **2026-08-31 · [v0.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.1.0)** — **常驻语音助手，前后双脑协作：** 前台持续对话，后台 Agent 执行，途中随时补充需求。

<details>
<summary>其他小版本更新</summary>

- **2026-10-09 · [v0.3.1](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.3.1)** — **上手更顺畅：** 文字对话开箱即用，桌面端升级更省心。
- **2026-09-24 · [v0.2.3](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.2.3)** — 首次启动引导，一个 DashScope API Key 即可开始对话。
- **2026-09-21 · [v0.2.2](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.2.2)** — Ubuntu 桌面端与支持扫码配对的无头服务。

</details>

## 1. 住在手机里的是什么

据我们所知，NearSide 是第一个**把整套运行时都放在手机上**的 Agent：shell、文件、浏览器、记忆、语音都在本机。不需要云电脑，也不需要远程沙箱。它也可能是 iOS 上最能打的本地 Agent，你自己对照看：

| 能力 | NearSide · iOS | NearSide · Android | 手机 AI App | 云 Agent |
|---|---|---|---|---|
| **端侧大模型** | ✅ Apple MLX：Qwen3.5 0.8B / 2B、MiniCPM-V 4.7 | ✅ llama.cpp GGUF：Qwen3.5、MiniCPM-V（GPU 读图）、Gemma 4 | ❌ 只走云端 | ❌ 只走云端 |
| **离线实时通话** | ✅ SenseVoice + Kokoro + Silero VAD + 端侧 LLM，可以打断，飞行模式下可用 | ✅ 同一套 sherpa-onnx 管线 | ⚠️ 必须联网 | ❌ |
| **手机里的 Linux** | ✅ iSH 跑 Alpine，有 `/workspace`、Python 3.12 和中文字体 | ✅ PRoot Linux | ❌ | ☁️ 远程容器 |
| **Browser-Use** | ✅ 持久化 WKWebView：登录态留在本机，画中画实时围观，敏感步骤交还给你 | ✅ 原生 WebView 宿主，同样可以接管 | ❌ | ☁️ 无头浏览器，没有你的登录态 |
| **操控手机** | 🔗 **iOS 的方式**：Share Extension、App Intents、快捷指令、操作按钮 | ✅ **Android 的方式**：无障碍服务 + 自 ADB 虚拟屏，在你监督下做 GUI-use；代接电话 🧪 | ❌ | ❌ |
| **长期记忆与画像** | ✅ 存在本机，每条都有出处，可编辑、可遗忘 | ✅ 同一套 | ☁️ 存在厂商云端 | ☁️ 存在厂商云端 |
| **相册与视觉** | ✅ Apple Vision 在本机打标签，像素不出手机 | ✅ 端侧 VLM 读图 | ☁️ 上传 | ☁️ 上传 |
| **系统融入与模型自由** | ✅ EventKit、WeatherKit、后台定时；BYOK、ChatGPT、OpenRouter、远程 MCP；GPLv3 | ✅ 日历、天气、分享入口；模型选项与 iOS 相同 | 🔒 绑定单一厂商 | 🔒 绑定单一厂商 |

<sub>端侧模型负责聊天和离线通话。工具任务由你选的大脑驱动：聊天可以用本机模型，任务可以用你自己的 API Key、ChatGPT 或 OpenRouter。无论用哪个大脑，运行时都始终在手机上。🧪 表示实验中。</sub>

**同一个 Agent，两种系统哲学。** 在 iOS 上，系统通过分享、Intents 和快捷指令把 Nova 请进来；在 Android 上，Nova 可以直接替你点，整个过程在虚拟屏上进行，你看得见，随时能叫停。

<table>
  <tr>
    <td width="33%" align="center" valign="top"><img src="assets/gallery/launch/zh/d1-android-a11y.webp" alt="Android 在虚拟屏上受监督地操作手机" width="100%"><br><b>受监督的 GUI-use</b><br><sub>AccessibilityService</sub></td>
    <td width="33%" align="center" valign="top"><img src="assets/gallery/launch/zh/d2-android-proot.webp" alt="Android 上的 PRoot Linux shell" width="100%"><br><b>Linux shell</b><br><sub>PRoot · /workspace</sub></td>
    <td width="33%" align="center" valign="top"><img src="assets/gallery/launch/zh/d3-android-call.webp" alt="Android 离线语音通话" width="100%"><br><b>离线通话</b><br><sub>sherpa-onnx · llama.cpp</sub></td>
  </tr>
</table>

## 2. 画廊

以下截图都用 Release 包和演示人设拍摄，点开可以看原图。

<table>
  <tr>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/zh/b1-browser.webp"><img src="assets/gallery/launch/zh/b1-browser.webp" alt="Agent 在持久化 WKWebView 中浏览招聘网站，带画中画" width="100%"></a><br><b>替你浏览</b><br><sub>WKWebView · 画中画 · 接管</sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/zh/b2-pdf-docx.webp"><img src="assets/gallery/launch/zh/b2-pdf-docx.webp" alt="在手机里用 Python 读 PDF、写 docx" width="100%"></a><br><b>读 PDF，交回 .docx</b><br><sub>iSH Alpine 上的 Python</sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/zh/b3-artifacts.webp"><img src="assets/gallery/launch/zh/b3-artifacts.webp" alt="Artifacts 里的生成文件" width="100%"></a><br><b>Artifacts</b><br><sub><code>/workspace/outputs</code></sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/zh/b4-schedules.webp"><img src="assets/gallery/launch/zh/b4-schedules.webp" alt="定时 Agent 任务" width="100%"></a><br><b>定时自己跑</b><br><sub>后台刷新</sub></td>
  </tr>
  <tr>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/zh/b5-timeline.webp"><img src="assets/gallery/launch/zh/b5-timeline.webp" alt="每条都有出处的时间线" width="100%"></a><br><b>时间线</b><br><sub>每条都有出处</sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/zh/b6-diary.webp"><img src="assets/gallery/launch/zh/b6-diary.webp" alt="根据你的一天写成的日记" width="100%"></a><br><b>日记</b><br><sub>从你的一天写起</sub></td>
    <td width="25%" align="center" valign="top"><a href="assets/gallery/launch/zh/b7-settings.webp"><img src="assets/gallery/launch/zh/b7-settings.webp" alt="设置：端侧模型、服务商、MCP" width="100%"></a><br><b>你的模型，你的 Key</b><br><sub>端侧 · BYOK · MCP</sub></td>
    <td width="25%" valign="top">
      <b>什么跑在哪</b><br><br>
      <sub>
      聊天大脑：<code>MLX</code> / <code>llama.cpp</code> · 手机上<br>
      语音：<code>sherpa-onnx</code> · 手机上<br>
      Shell：<code>iSH Alpine</code> / <code>PRoot</code> · 手机上<br>
      浏览器：<code>WKWebView</code> · 手机上<br>
      相册：<code>Apple Vision</code> · 手机上<br>
      记忆：本机存储 · 手机上<br>
      工具大脑：<b>你来选</b>
      </sub>
    </td>
  </tr>
</table>

## 3. 快速开始

### 3.1 iPhone（iOS 17+）

1. 加入 [TestFlight 测试](https://testflight.apple.com/join/eQrtvXYJ)。
2. 新建一个 Space，选一个伙伴。
3. 选大脑：可以下载端侧模型包（聊天模型、SenseVoice、Kokoro），也可以登录 ChatGPT / OpenRouter，或者直接填 API Key。几种方式可以混用：离线聊天和通话用本机模型，干活用你自己的 Key。

我们只通过 TestFlight 和源码分发，这是有意的选择：App Store 审核不会放行一个同时带着 Linux、持久化 Agent 浏览器和端侧 MLX 的应用。

### 3.2 Android（arm64）

安装 [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk)。操控手机需要开启无障碍服务，并完成应用内的 helper 配对，App 里会一步步引导你。

### 3.3 从源码编译

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
xcodebuild -downloadComponent MetalToolchain        # MLX 需要 Metal 工具链
export NOVA_LINUX_ROOT="$HOME/build/nearside/ios"   # 构建产物放在本机内置存储
python3 clients/flutter/tool/linux/ios/build_runtime.py --output-root "$NOVA_LINUX_ROOT" --sdk iphoneos
cd clients/flutter && flutter pub get
open ios/Runner.xcworkspace                         # 选你的 team，传入 NOVA_LINUX_ROOT，装到 iOS 17+ 真机
```

编译 iSH 运行时需要 Meson、Ninja、`ld.lld` 和 libarchive（[详情](clients/flutter/tool/linux/ios/README.md)）。TestFlight 用的 Release 归档由 `tool/ios/archive_testflight.sh` 生成。签名、Android 构建和真机测试见[移动端文档](docs/zh-CN/iphone.md)。

## 4. 技术拆解

下表给出每条 claim 对应的源码位置，路径都相对于 `clients/flutter/`。

| 模块 | iOS | Android / 两端共用 |
|---|---|---|
| 端侧 LLM | `packages/nova_local_ai/ios/…/QwenLoader.swift`、`MiniCPMV/` | `packages/nova_local_ai/android/…/LlmEngine.kt` |
| 模型目录 | `assets/local_models/catalog.json`（13 个模型，按平台标注最低内存） | 共用 |
| 离线通话 | `lib/voice/cascaded/cascaded_voice_provider.dart`、`vad_endpointing.dart` | `packages/nova_local_ai/lib/src/{speech,vad}.dart` |
| Linux | `ios/Runner/NovaWorkspaceBridge.swift`、`ios/Vendor/OpenMinis/` | `android/…/LinuxWorkspaceHost.kt`（PRoot） |
| 浏览器 | `ios/Runner/BrowserWebHost.swift`、`lib/ui/browser_pip.dart` | `android/…/BrowserWebHost.kt` |
| 操控手机 | `ios/Runner/SendToNovaIntent.swift`、`ios/NovaShareExtension/` | `android/…/phone/a11y/`、`calls/NovaInCallService.kt` |
| 记忆 | `lib/memory/local_memory_observer.dart`、`lib/context/` | 共用 |
| 相册 | `ios/Runner/PhotoInsight.swift` | 端侧 VLM |

<!-- TODO(1.1.0)：发布前用真机实测数据填满；没测的行删掉。 -->
| 实测 | iPhone（TBD） | Android（Xiaomi 14） |
|---|---|---|
| Qwen3.5-2B 解码速度 | TBD tok/s | TBD tok/s |
| 离线通话：说完到出声 | TBD ms | TBD ms |
| 通话时内存峰值 | TBD | TBD |
| 沙箱里跑 `python3 make_docx.py` | TBD s（iSH） | TBD s（PRoot） |

**代价也说清楚。** iSH 在用户态模拟 x86，没有 JIT，所以 shell 很慢，每一步要按秒算，不是毫秒。MLX 只能在 App 处于前台时运行。端侧模型只负责聊天，不调用工具。

## 5. 手机之外：桌面端、Host 与 CLI

NearSide 可以独立运行。桌面 Host 是可选项，加上它可以获得电脑操控、编码 Agent，以及通过端到端加密 relay 跨设备共享的 Space。

### 5.1 安装与启动

**v1.1.0 下载** — [发布说明与 SHA-256 校验文件](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0) · [全部版本](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

| 平台 | 下载 |
| --- | --- |
| macOS · Apple Silicon（arm64） | [DMG（未签名）](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-macos-arm64.dmg) |
| Windows · x64 | [EXE（未签名）](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-windows-x64.exe) |
| Linux · x64（Ubuntu 22.04+） | [AppImage](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.AppImage) · [deb](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.deb)（未签名） |

**也可以用 npm 安装命令行版**（1.1.0，需要 Node.js 22.13+）。命令为 `npa`，`novapersonal` 仍可用：

```bash
# 全局安装
npm install --global nova-personal-agent@latest
# 启动客户端；语音功能需在设置中配置服务商
npa
# 打开设置面板
npa config
# 查看当前语音管线需要哪些密钥；加 --online 在线验证
npa doctor
```

编码任务需要先安装并登录你选用的编码 Agent（默认 Codex）。只需安装所选的那一个；只有选用 Codex 后端时才需要 Codex。

**升级与数据目录。** 新安装的数据在 `~/.nova-personal-agent`；已有的 `~/.nova-audio-agent` 会继续沿用，是否用 `npa migrate-data [--dry-run]` 迁移（需先退出 Nova）由你决定，[详情](docs/zh-CN/configuration.md#本地数据位置)。

**配置你的 Space。** Host（你的桌面电脑或无头服务器）保存 runtime、密钥和记忆；Client（另一台电脑、iOS、Android）通过端到端加密的 relay 连接 Host：可自托管，也可由桌面端自动创建并经 Tailscale Serve 暴露（两台设备需登录同一 Tailscale 网络）。relay 只转发密文。独立 Space 在本机运行，无需 relay。详见 [Space 设置指南](docs/zh-CN/space-host-client.md)与 [relay 部署说明](relay/README.md)。

> 配对到 Host 的 Client Space 聊天需要 Host 在线；手机独立 Space 不需要。Host 丢失即该 Space 丢失；切换模式会新建 Space，旧数据不迁移。从 v0.4 升级请先看[升级说明](docs/releases/v1.0.0.md)。

### 5.2 从源码开发

从源码开发时：

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git nova-personal-agent
cd nova-personal-agent
npm ci && cp .env.example .env
# 在 .env 中填入 DASHSCOPE_API_KEY
```

从 [DashScope](https://platform.qianwenai.com) 获取 API Key 并配置 `DASHSCOPE_API_KEY`。这一把密钥就能用语音、记忆和联网搜索；搜索默认走百炼，配置 [Tavily](https://docs.tavily.com) 的 `TAVILY_API_KEY` 后改用 Tavily。

启动桌面应用：
```bash
npm run start:client
# 本次直接打开 Workbench，覆盖已保存的启动偏好
npm run start:workbench
# 构建、诊断或运行本地演示
npm run build --workspace @nova-personal-agent/runtime
node runtime/dist/src/cli.js diagnose --json
node runtime/dist/src/cli.js demo all
```

客户端提供麦克风、声音、设置和外部 MCP 控件。

### 5.3 支持矩阵

| 平台 | 桌面应用（Host 或独立） | 无头服务 | 手机 Client |
|---|---|---|---|
| macOS arm64 | ✅ 原生回声消除 | ✅ 源码运行 | 通过 relay 配对 Host，或独立运行 |
| Windows x64 | ✅ | ❌ | 通过 relay 配对 Host，或独立运行 |
| Ubuntu 22.04+ x64 | ✅ | ✅ npm 包 | 通过 relay 配对 Host，或独立运行 |

| 层 | 可选服务 |
|---|---|
| 集成语音 | Qwen realtime、OpenAI realtime、Gemini Live、StepFun（预览） |
| 级联 ASR / TTS | 火山语音、Gemini、自托管（参考实现：Whisper / Breeze）；[Mac 本地推理栈（Docker）](docs/zh-CN/deployment/mac-local-voice.md) |
| 级联 LLM | DeepSeek、Qwen / DashScope、火山方舟、OpenAI、Gemini、自托管 |
| 视觉 | Qwen-VL 系列、Doubao Seed |
| 编码 Agent | Codex、OpenCode、CodeBuddy、Pi、DeepSeek Harness |
| 数据源 | 本地文件夹、Google（经 Composio）、Apple 邮件与日历（macOS）、飞书 |

各模型、凭据与服务商限制见[支持矩阵](docs/zh-CN/support-matrix.md)。

## 6. 文档

| 读这篇 | 目的 |
|---|---|
| [文档首页](docs/zh-CN/README.md) | 完整文档地图 |
| [上手指南](docs/zh-CN/getting-started.md) | 安装、凭据配置与源码运行 |
| [Space / Host / Client](docs/zh-CN/space-host-client.md) · [Relay](relay/README.md) · [NearSide 手机端](docs/zh-CN/iphone.md) | 设备配对与 Host 部署 |
| [Workbench](docs/zh-CN/workbench.md) · [任务](docs/zh-CN/tasks.md) · [个人记忆](docs/zh-CN/personal-memory.md) | 主窗口、交办的任务与记忆管理 |
| [执行器](docs/zh-CN/executors/overview.md) · [编码 Agent](docs/zh-CN/executors/coding.md) · [资料来源与连接器](docs/zh-CN/sources-and-connectors.md) | Nova 能做什么、能读取哪些资料 |
| [支持矩阵](docs/zh-CN/support-matrix.md) · [设置](docs/zh-CN/settings.md) | 服务商、模型与配置 |
| [架构](docs/zh-CN/architecture.md) · [安全与隐私](docs/zh-CN/security.md) · [术语表](docs/zh-CN/glossary.md) | 工作原理与系统保证 |
| [语音助手什么时候该开口？](docs/zh-CN/blog/2026-08-proactive-voice-agent-design-space.md) | 语音交互设计 |

## 7. 路线图

- [x] **v0.4.0 — 持续上下文与专长 Agent。** 持续主会话与 Timeline、定时任务、增量画像及多编码后端；GUI/设备执行继续作为实验能力。
- [x] **v1.0.0 — 语音优先，本地优先。** Space / Host / Client、统一的手机伙伴应用、重做的 Workbench、更多执行器与可审计的记忆账本。
- [x] **v1.1.0 — Agent 搬进手机。** iPhone 与 Android 上的 NearSide 独立 Space：内置 Linux、持久化浏览器、离线语音通话、端侧记忆。
- [ ] **下一步。** 扩大平台验收（Windows、Linux、Android 录屏）、把本地语音栈扩展到 macOS 以外，并深化手机操作。

未列入发布说明的接入不等于正式版支持；各项能力完成对应配置的验收后再发布。

## 8. 贡献

```bash
npm ci && npm run check && npm run build && npm test
```

安全问题见 [SECURITY.md](SECURITY.md)，贡献规则见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 9. 许可证

版权所有 2026 DeepNovaCore，[GNU GPL v3 或更高版本](LICENSE)。

## 10. 致谢

Nova 建立在多个开源项目之上，包括 OpenMinis（GPL-3.0）与 Mika（Apache-2.0）。第三方声明见 [LICENSES](LICENSES)。
