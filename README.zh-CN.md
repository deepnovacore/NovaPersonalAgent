<!-- Keep in sync with README.md -->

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
[![Website](https://img.shields.io/badge/Website-项目主页-222222?logo=github)](https://deepnovacore.github.io/NovaPersonalAgent/)
[![YouTube](https://img.shields.io/badge/YouTube-宣传片-FF0000?logo=youtube&logoColor=white)](https://youtu.be/YHziCK_cKbQ)

**能打电话、边干活边聊天的端侧开源个人助理。越聊越懂你，你的伙伴，你的助手。**


**实时交互**（前后脑架构），边干活边聊天；**端侧闭环**，手机原生执行任务，手机原生快慢脑；多设备通过你自己的 Space 同步（自托管 relay，或基于 Tailscale 自动配置），无需云电脑。多连接器，生成时间线与画像。越聊越懂你，**主动但克制。**

**1.1 新增 · NearSide。** 整个 Agent 运行时都可以住进手机：iPhone 和 Android 上有真 Linux、持久化浏览器和离线语音通话，不需要云电脑。[加入 TestFlight](https://testflight.apple.com/join/eQrtvXYJ)。

**[官网](https://deepnovacore.github.io/NovaPersonalAgent/) · [文档](docs/zh-CN/README.md) · [宣传片](https://youtu.be/YHziCK_cKbQ)**

[快速开始](#3-快速开始) · [核心特性](#1-核心特性) · [画廊](#2-画廊) · [iOS（TestFlight）](https://testflight.apple.com/join/eQrtvXYJ) | [Android](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk) | [macOS](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-macos-arm64.dmg)

</div>

---

https://github.com/user-attachments/assets/f03208a6-7042-41fc-b12b-4869351703b0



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

## 1. 核心特性

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/architecture/nova-overview.zh-CN.dark.svg">
  <img src="assets/architecture/nova-overview.zh-CN.light.svg" alt="Nova 架构：设备、Space、对话、任务协调与专长执行器" width="100%">
</picture>

你的上下文帮助 Nova 理解需求，前脑通过对话协调后脑执行。Nova 主动但克制，只在值得开口的时候开口。

- **主动。** Nova 判断什么值得说、何时开口，只起草，不替你发。
- **记忆。** 结构化的个人长期记忆，记得你的偏好，每天写日记，每条记忆都可追溯、编辑或遗忘。
- **语音优先。** 全双工语音：前脑负责说，后脑负责做。
- **本地优先。** 手机原生可跑（事件抽取、任务执行、快慢脑），Space 保存在你掌控的 Host 上，设备通过端到端加密的 relay 同步（自托管，或经 Tailscale 自动配置）。语音管线也能留在本机：一条 Docker 命令在 Mac 上跑起 ASR、LLM 和 TTS（[部署说明](docs/zh-CN/deployment/mac-local-voice.md)）。

[工作原理](docs/zh-CN/architecture.md) · [任务控制](docs/zh-CN/tasks.md) · [执行器](docs/zh-CN/executors/overview.md) · [资料授权](docs/zh-CN/sources-and-connectors.md)

### 1.1 手机上的 NearSide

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

每一行对应的源码位置见 [NearSide 技术拆解](docs/zh-CN/iphone.md#nearside-技术拆解)。

## 2. 画廊

手机上的 NearSide，用 Release 包和演示人设录制。点任意一屏可以看原图。

<table>
  <tr>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a1-meet.webp"><img src="assets/gallery/launch/zh/a1-meet.webp" alt="认识" width="100%"></a><br><b>认识</b><br><sub>选一个伙伴</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a2-chat-tools.webp"><img src="assets/gallery/launch/zh/a2-chat-tools.webp" alt="聊天 + 工具" width="100%"></a><br><b>聊天 + 工具</b><br><sub>在手机上真调工具</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a3-spaces.webp"><img src="assets/gallery/launch/zh/a3-spaces.webp" alt="Spaces" width="100%"></a><br><b>Spaces</b><br><sub>全在这台手机上</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a4-offline-call.webp"><img src="assets/gallery/launch/zh/a4-offline-call.webp" alt="离线通话 ✈" width="100%"></a><br><b>离线通话 ✈</b><br><sub>SenseVoice · Kokoro · MLX</sub></td>
    <td width="20%" align="center" valign="top"><a href="assets/gallery/launch/zh/a5-profile.webp"><img src="assets/gallery/launch/zh/a5-profile.webp" alt="懂你" width="100%"></a><br><b>懂你</b><br><sub>有出处、可编辑、可遗忘</sub></td>
  </tr>
</table>

<table>
  <tr>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/zh/b1-browser.webp"><img src="assets/gallery/launch/zh/b1-browser.webp" alt="替你上网" width="100%"></a><br><b>替你上网</b><br><sub>WKWebView · 画中画围观</sub></td>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/zh/b1-takeover.webp"><img src="assets/gallery/launch/zh/b1-takeover.webp" alt="关键一步交给你" width="100%"></a><br><b>关键一步交给你</b><br><sub>你输入的内容不会交给 Nova</sub></td>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/zh/b3-artifacts.webp"><img src="assets/gallery/launch/zh/b3-artifacts.webp" alt="作品" width="100%"></a><br><b>作品</b><br><sub><code>/workspace/outputs</code></sub></td>
  </tr>
  <tr>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/zh/b4-schedules.webp"><img src="assets/gallery/launch/zh/b4-schedules.webp" alt="定时执行" width="100%"></a><br><b>定时执行</b><br><sub>后台刷新</sub></td>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/zh/b5-timeline.webp"><img src="assets/gallery/launch/zh/b5-timeline.webp" alt="时间线" width="100%"></a><br><b>时间线</b><br><sub>每条都有出处</sub></td>
    <td width="33%" align="center" valign="top"><a href="assets/gallery/launch/zh/b6-diary.webp"><img src="assets/gallery/launch/zh/b6-diary.webp" alt="日记" width="100%"></a><br><b>日记</b><br><sub>从你的一天写起</sub></td>
  </tr>
</table>

**桌面上的 Nova（v1.0）。** 更多短片与宣传片见[官网](https://deepnovacore.github.io/NovaPersonalAgent/zh/#gallery)。

<table>
  <tr>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-computer-use.webp"><img src="assets/gallery/stills/pc-computer-use.webp" alt="Nova 在 Mac 上搜索视频并点赞" width="100%"></a><br><b>操作你的电脑</b><br>搜索视频并点赞，全程可见。</td>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-timeline-cited.webp"><img src="assets/gallery/stills/pc-timeline-cited.webp" alt="带 Timeline 出处的回答" width="100%"></a><br><b>越聊越懂你</b><br>回答带着出处。</td>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-draft-unsent.webp"><img src="assets/gallery/stills/pc-draft-unsent.webp" alt="回复存入草稿箱，未发送" width="100%"></a><br><b>只起草，不替你发</b><br>回复存进草稿箱，发不发由你决定。</td>
  </tr>
  <tr>
    <td width="33%" valign="top" align="center"><a href="assets/gallery/stills/phone-mobile-result.webp"><img src="assets/gallery/stills/phone-mobile-result.webp" alt="Nova 在虚拟手机屏幕上浏览应用" height="400"></a><br><b>在手机上办事</b><br>在虚拟屏幕里浏览，不经你同意不下单。</td>
    <td width="33%" valign="top" align="center"><a href="assets/gallery/stills/phone-voice-site.webp"><img src="assets/gallery/stills/phone-voice-site.webp" alt="手机上用语音描述并生成网站" height="400"></a><br><b>边干活边聊天</b><br>语音描述网站，边聊边做。</td>
    <td width="33%" valign="top" align="center"><a href="assets/gallery/stills/iphone-feed.webp"><img src="assets/gallery/stills/iphone-feed.webp" alt="Nova 判断值得推送的 iPhone 通知" height="400"></a><br><b>主动</b><br>值得看的才推。</td>
  </tr>
</table>

## 3. 快速开始

### 3.1 iPhone 与 Android

1. 加入 [TestFlight 测试](https://testflight.apple.com/join/eQrtvXYJ)。
2. 新建一个 Space，选一个伙伴。
3. 选大脑：可以下载端侧模型包（聊天模型、SenseVoice、Kokoro），也可以登录 ChatGPT / OpenRouter，或者直接填 API Key。几种方式可以混用：离线聊天和通话用本机模型，干活用你自己的 Key。

我们只通过 TestFlight 和源码分发，这是有意的选择：App Store 审核不会放行一个同时带着 Linux、持久化 Agent 浏览器和端侧 MLX 的应用。

**Android（arm64）**

安装 [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk)。操控手机需要开启无障碍服务，并完成应用内的 helper 配对，App 里会一步步引导你。

### 3.2 安装与启动

**v1.1.0 下载** — [发布说明与 SHA-256 校验文件](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0) · [全部版本](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

| 平台 | 下载 |
| --- | --- |
| macOS · Apple Silicon（arm64） | [DMG（未签名）](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-macos-arm64.dmg) |
| Windows · x64 | [EXE（未签名）](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-windows-x64.exe) |
| Linux · x64（Ubuntu 22.04+） | [AppImage](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.AppImage) · [deb](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-linux-x64.deb)（未签名） |
| iOS · NearSide | [TestFlight](https://testflight.apple.com/join/eQrtvXYJ) |
| Android · arm64 · NearSide | [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.1.0/nova-personal-agent-1.1.0-android-arm64.apk) |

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

### 3.3 从源码开发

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

**编译 iPhone 版 NearSide。**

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

### 3.4 支持矩阵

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

## 4. 文档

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

## 5. 路线图

- [x] **v0.4.0 — 持续上下文与专长 Agent。** 持续主会话与 Timeline、定时任务、增量画像及多编码后端；GUI/设备执行继续作为实验能力。
- [x] **v1.0.0 — 语音优先，本地优先。** Space / Host / Client、统一的手机伙伴应用、重做的 Workbench、更多执行器与可审计的记忆账本。
- [x] **v1.1.0 — Agent 搬进手机。** iPhone 与 Android 上的 NearSide 独立 Space：内置 Linux、持久化浏览器、离线语音通话、端侧记忆。
- [ ] **下一步。** 扩大平台验收（Windows、Linux、Android 录屏）、把本地语音栈扩展到 macOS 以外，并深化手机操作。

未列入发布说明的接入不等于正式版支持；各项能力完成对应配置的验收后再发布。

## 6. 贡献

```bash
npm ci && npm run check && npm run build && npm test
```

安全问题见 [SECURITY.md](SECURITY.md)，贡献规则见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 7. 许可证

版权所有 2026 DeepNovaCore，[GNU GPL v3 或更高版本](LICENSE)。

## 8. 致谢

Nova 建立在多个开源项目之上，包括 OpenMinis（GPL-3.0）与 Mika（Apache-2.0）。第三方声明见 [LICENSES](LICENSES)。
