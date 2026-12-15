<!-- Keep in sync with README.en.md -->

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
[![Website](https://img.shields.io/badge/Website-项目主页-222222?logo=github)](https://deepnovacore.github.io/NovaPersonalAgent/)
[![YouTube](https://img.shields.io/badge/YouTube-宣传片-FF0000?logo=youtube&logoColor=white)](https://youtu.be/YHziCK_cKbQ)


**NearSide** 是一个开源、本地优先的个人 Agent。手机端（Flutter · iOS / Android）可以完全在本机跑通 Agent Loop：端侧大模型、离线语音通话、内置 Linux 沙箱、持久化浏览器和长期记忆；桌面端（Electron）与 TypeScript runtime 负责编码、电脑操控和资料来源。多台设备经端到端加密同步共用一个 Space。

**[官网](https://deepnovacore.github.io/NovaPersonalAgent/) · [文档](docs/zh-CN/README.md) · [宣传片](https://youtu.be/YHziCK_cKbQ)**

[快速开始](#3-快速开始) · [核心特性](#1-核心特性) · [画廊](#2-gallery) · [iOS（TestFlight）](https://testflight.apple.com/join/eQrtvXYJ) | [Android](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-android-arm64.apk) | [macOS](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-macos-arm64.dmg)

</div>

<img src="assets/brand/teaser-zh.webp" alt="NearSide：就在你手边。开源的私人 Agent" width="100%">

| 能力 | iOS | Android | 电脑 |
|---|---|---|---|
| **端侧大模型** | ✅ 原生 Apple MLX：Qwen3.5（支持离线读图） | ✅ 原生 llama.cpp：Qwen3.5、Gemma（支持离线读图） | ✅ Mac 本机推理栈（Docker） |
| **离线通话** | ✅ 全端侧 ASR + LLM + TTS，原生前后脑，边聊边干活；随时打断，飞行模式可用 | ✅ 同套全离线语音管线 | ✅ Mac 本机 ASR + LLM + TTS |
| **本地 Agent Loop** | ✅ 完整 Agent Loop 跑在本机：内置 Alpine Linux（iSH）+ Python，本地写代码、跑脚本、出网页/PDF | ✅ 内置 PRoot Linux 沙箱 | ✅ 本机 Shell + 编码 Agent |
| **Browser-Use** | ✅ 持久化 WKWebView：本机登录态不丢，画中画实时可见，登录/支付/提交交你接管 | ✅ 原生持久化 WebView，同样支持人工接管 | ✅ 原生桌面操控 |
| **操控手机** | 🔗 **顺应 iOS**：分享、快捷指令、操作按钮直达 | ✅ **顺应 Android**：无障碍服务 + 自 ADB 虚拟屏受监督 GUI-use；AI 代接电话 🧪 | ✅ 受监督的跨端手机操控 |
| **长期记忆与画像** | ✅ 存在本机，端侧自动沉淀记忆；多设备时加密同步到你的其他设备，用云端模型时相关内容会随请求发给模型服务商；每条带出处、可编辑、可一键遗忘 | ✅ 同套本地记忆引擎 | ✅ 留在你的电脑上 |
| **连接器与 MCP** | ✅ 高德地图、联网搜索、GitHub、Notion、飞书、日历、天气，支持自定义远程 MCP | ✅ 同套连接器与远程 MCP（高德、搜索、GitHub、Notion、飞书、日历、天气） | ✅ 本地文件夹、Apple 邮件/日历、飞书、Google（Composio）、标准 MCP |

## News

- **2026-12 · [v1.2.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.2.0)** — **一个 Space，多台设备；NearSide 学会挑时机开口。** 默认使用官方加密同步服务器，扫码或粘贴邀请链接即可加入（也可自建）；主动消息按早、午、晚时段分组送达；「提醒我」会在空间内的设备上提醒；手机新增朝暮页与 iOS / Android 桌面小组件；桌面端改名 NearSide，命令行改为 `nearside`。[发布说明](docs/releases/v1.2.0.md)。
- **2026-12 · [v1.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.1.0)** — **NearSide：手机端原生实现。** iPhone 独立 Space 原生内置 Alpine Linux（含 Python）、带画中画的持久化浏览器、全离线语音通话（SenseVoice + MLX + Kokoro）、三款可离线读图的端侧模型、端侧记忆抽取与 Apple Vision 相册洞察；Android 同步通过 PRoot、llama.cpp 与无障碍虚拟屏跑通同套端侧运行时。[发布说明](docs/releases/v1.1.0.md)。
- **2026-11-19 · [v1.0.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.0.0)** — **端侧原生闭环，边干活边聊天，越聊越懂你：** 支持单设备多空间、手机电脑互联、手机原生任务执行、重写 Workbench、加入更多执行器（coding、computer-use、mobile-use）。[发布说明](docs/releases/v1.0.0.md)。
- **2026-08-31 · [v0.1.0](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v0.1.0)** — **常驻语音助手，前后双脑协作：** 前台持续对话，后台 Agent 执行，途中随时补充需求。

## 1. 核心特性

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/architecture/nova-overview.zh-CN.dark.svg">
  <img src="assets/architecture/nova-overview.zh-CN.light.svg" alt="NearSide 架构：设备、Space、对话、任务协调与专长执行器" width="100%">
</picture>

你的上下文驱动对话，前脑负责实时陪你聊，后脑在后台默默把活干完。NearSide 主动但克制，只在真正值得开口时提醒你。

- **主动而克制。** 识别真正重要的信号并主动开口，邮件与回复只落草稿箱，绝不越权代发。
- **可审计的长期记忆。** 时间线、个人画像与日记随对话持续生长；每条记忆自带原文出处，随时可查、可改、可一键遗忘。
- **全双工语音优先。** 前后双脑解耦：边打电话聊天、边在后台推进复杂任务，途中随时插话改需求。
- **真正的本地优先。** 手机端即可独立完成运行时闭环；想让手机和电脑共用一个 Space，每台设备都保存完整数据，经端到端加密同步服务器保持一致：服务器读不到内容，只能看到设备数、记录大小、上传时间等元数据（默认用官方服务器，也可自建）。Mac 端同样支持一条 Docker 命令本地跑起 ASR、LLM 与 TTS（[部署说明](docs/zh-CN/deployment/mac-local-voice.md)）。

### v1.2 新增

- **多设备共用一个 Space。** 每台设备保存完整数据，经端到端加密同步服务器保持一致，服务器读不到内容（能看到的元数据见[隐私政策](PRIVACY.md)）；扫码或邀请链接加入，合并冲突逐项确认。后台工作、定时任务和「@设备」请求指定一台设备执行，任务可以在手机和电脑之间交接，审批在任一设备上完成。
- **主动消息统一出口。** 每条都带来源和开口理由；按早、午、晚三个时段成组送达，不打断进行中的文字或语音对话，长按可反馈是否有用。
- **提醒。** 「提醒我」是带提醒时间的待办，到点时 Space 内的设备发出提醒（需允许通知）：Android 用闹钟，App 关闭也会响，系统不允许精确闹钟时可能晚几分钟；iOS 用系统本地通知；电脑只在桌面 App 运行时提醒，睡眠或关机时错过的不补响。详见[提醒](docs/zh-CN/reminders.md)。
- **朝暮页与小组件。** 按天排列计划和时间线卡片；iOS（含锁屏）与 Android 桌面小组件。
- **时间线与画像增量更新。** 只重写有新来源的话题组；共享 Space 里由一台设备负责生成，其他设备只同步结果。
- **模型与无头服务。** 订阅账号登录、每个模型单独的思考档位；`nearside-server` 提供 onboard、后台服务（launchd / `systemd --user`），可在无界面主机上创建 Space 并邀请手机加入。

完整变更见 [v1.2.0 发布说明](docs/releases/v1.2.0.md)。

## 2. Gallery

<a href="assets/gallery/launch/zh/poster.webp"><img src="assets/gallery/launch/zh/poster.webp" alt="手机上的 NearSide：定制伙伴、边聊边干活、替你上网、离线通话、有出处的画像、作品、定时任务、时间线、日记和你的模型" width="100%"></a>

**桌面端：**

<table>
  <tr>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-computer-use.webp"><img src="assets/gallery/stills/pc-computer-use.webp" alt="NearSide 在 Mac 上搜索视频并点赞" width="100%"></a><br><b>操作你的电脑</b><br><sub>搜索视频并点赞，全程可见、随时接管。</sub></td>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-timeline-cited.webp"><img src="assets/gallery/stills/pc-timeline-cited.webp" alt="带 Timeline 出处的回答" width="100%"></a><br><b>有出处的长期记忆</b><br><sub>回答直接关联时间线证据，可溯源、可遗忘。</sub></td>
    <td width="33%" valign="top"><a href="assets/gallery/stills/pc-draft-unsent.webp"><img src="assets/gallery/stills/pc-draft-unsent.webp" alt="回复存入草稿箱，未发送" width="100%"></a><br><b>只起草，不替你发</b><br><sub>邮件回复落进草稿箱，发不发由你拍板。</sub></td>
  </tr>
</table>


## 3. 快速开始

### 3.1 安装与启动

**v1.2.0 下载** — [发布说明与 SHA-256 校验文件](https://github.com/deepnovacore/NovaPersonalAgent/releases/tag/v1.2.0) · [全部版本](https://github.com/deepnovacore/NovaPersonalAgent/releases/latest)

| 平台 | 下载 |
| --- | --- |
| macOS · Apple Silicon（arm64） | [DMG（未签名）](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-macos-arm64.dmg) |
| Windows · x64 | [EXE（未签名）](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-windows-x64.exe) |
| Linux · x64（Ubuntu 22.04+） | [AppImage](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-linux-x64.AppImage) · [deb](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-linux-x64.deb)（未签名） |
| iOS 17+ · NearSide | [TestFlight](https://testflight.apple.com/join/eQrtvXYJ) |
| Android · arm64 · NearSide | [APK](https://github.com/deepnovacore/NovaPersonalAgent/releases/download/v1.2.0/nearside-1.2.0-android-arm64.apk) |

**手机端上手：** 加入 TestFlight（iOS）或安装 APK（Android），新建独立 Space 后选一个大脑即可开聊——支持零配置端侧模型包，或直接接入 ChatGPT、OpenRouter 与你自己的 API Key。Android 如需开启 GUI 手机操控，按应用内引导打开无障碍服务并完成配对即可。

**桌面端 CLI（npm 安装）**（1.2.0，需要 Node.js 22.13+；npm 包名仍是 `nova-personal-agent`，安装后的命令是 `nearside`）：

```bash
# 全局安装
npm install --global nova-personal-agent@latest
# 启动客户端；语音功能需在设置中配置服务商
nearside
# 打开设置面板
nearside config
# 查看当前语音管线需要哪些密钥；加 --online 在线验证
nearside doctor
```

如需运行桌面端编码任务，请提前安装并登录所选编码 Agent（默认 Codex；仅在使用 Codex 后端时需要安装）。

**无头服务（不装桌面 App，跑在服务器或常开的电脑上）**，支持 Ubuntu 22.04+ x64 与 Apple 芯片 macOS：

```bash
npm install --global nova-personal-agent-server@latest
# 配置语音与密钥，注册后台服务（launchd / systemd --user）
nearside-server onboard
# 查看服务状态；改配置后用 gateway restart
nearside-server gateway status
# 开启同步并显示一次恢复码（onboard 时跳过了同步才需要；地址换成你的同步服务器）
nearside-server space create https://your-hub.example
# 显示二维码，手机扫码加入同一个 Space
nearside-server space invite
```

更多命令见 [server-cli/README.md](server-cli/README.md)。

**升级与数据目录：** 退出 NearSide 后重新执行安装命令即可升级，设置和数据都会保留。新安装的数据存放在 `~/.nova-personal-agent`；已有的 `~/.nova-audio-agent` 会继续使用，可选用 `nearside migrate-data [--dry-run]` 迁移（[详情](docs/zh-CN/configuration.md#本地数据位置)）。要固定某个版本，安装 `nova-personal-agent@1.2.0`。状态文件带版本号，降级前请先备份并运行 `nearside reset-state`。从 1.2.0 起不再提供 `npa`、`novapersonal` 和 `novaaudio` 命令，请改用 `nearside`。

**多设备空间：** 手机与电脑默认各自独立运行。想让几台设备共用一个空间，在「设置 › 设备」点「添加设备」，另一台设备扫码或粘贴邀请链接加入。默认使用官方加密同步服务器（读不到内容），也可以在设备页的「同步服务器」一行换成自建服务器（先换服务器，再添加设备）。详见[多设备](docs/zh-CN/multi-device.md)与[自建同步服务器](docs/zh-CN/deployment/self-hosted-hub.md)。

### 3.2 从源码开发

**桌面端与 Runtime（源码运行）：**

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
npm ci && cp .env.example .env
# 在 .env 中填入 DASHSCOPE_API_KEY
```

获取 [DashScope](https://platform.qianwenai.com) API Key 并填入 `DASHSCOPE_API_KEY`——这一把 Key 即可跑通语音、记忆与联网搜索（默认走百炼搜索，配置 [Tavily](https://docs.tavily.com) 的 `TAVILY_API_KEY` 后可切换至 Tavily）。

启动桌面应用：
```bash
npm run start:client
# 本次直接打开 Workbench，覆盖已保存的启动偏好
npm run start:workbench
```

桌面客户端内置麦克风、音频、设置与外部 MCP 面板。

**手机端（源码编译）：**

```bash
cd clients/flutter && flutter pub get
# Android：先编译 Linux 运行时（需要 Docker 与 Android NDK），再打 arm64 包侧载安装
python3 tool/linux/android/build_runtime.py --session-root "$HOME/build/nearside/android" --ndk "$ANDROID_SDK_ROOT/ndk/<版本>"
export NOVA_ANDROID_LINUX_RUNTIME="$HOME/build/nearside/android/android/linux-runtime"
flutter build apk --release --target-platform android-arm64
open ios/Runner.xcworkspace        # iOS：先编译 iSH 运行时并选好签名团队
```

Android 与 iOS 的完整步骤（Docker 固定镜像、Linux / iSH 运行时、Metal 工具链、签名）见[移动端文档 · 从源码构建](docs/zh-CN/iphone.md#从源码构建)。

### 3.3 支持矩阵

| 平台 | 桌面应用 | 无头服务（`nearside-server`） | 手机 |
|---|---|---|---|
| macOS arm64 | ✅ 原生回声消除 | ✅ npm 包 | 加入同一个 Space，或单机使用 |
| Windows x64 | ✅ | ❌ | 加入同一个 Space，或单机使用 |
| Ubuntu 22.04+ x64 | ✅ | ✅ npm 包 | 加入同一个 Space，或单机使用 |

| 层 | 可选服务 |
|---|---|
| 集成语音 | Qwen realtime、OpenAI realtime、Gemini Live、StepFun（预览） |
| 级联 ASR / TTS | 火山语音、Gemini、自托管（参考实现：Whisper / Breeze）；[Mac 本地推理栈（Docker）](docs/zh-CN/deployment/mac-local-voice.md) |
| 级联 LLM | DeepSeek、Qwen / DashScope、火山方舟、OpenAI、Gemini、自托管 |
| 视觉 | Qwen-VL 系列、Doubao Seed |
| 编码 Agent | Codex、OpenCode、CodeBuddy、Pi、DeepSeek Harness |
| 数据源 | 本地文件夹、Google（经 Composio）、Apple 邮件与日历（macOS）、飞书 |

各模型、凭据与服务商限制见[支持矩阵](docs/zh-CN/support-matrix.md)；火山语音、高德等 Key 的申请步骤见[资料来源与连接器](docs/zh-CN/sources-and-connectors.md#自己申请-key火山语音高德)。

## 4. 文档

| 读这篇 | 目的 |
|---|---|
| [文档首页](docs/zh-CN/README.md) | 完整文档地图 |
| [上手指南](docs/zh-CN/getting-started.md) | 安装、凭据配置与源码运行 |
| [多设备](docs/zh-CN/multi-device.md) · [自建同步服务器](docs/zh-CN/deployment/self-hosted-hub.md) · [NearSide 手机端](docs/zh-CN/iphone.md) | 多设备空间与同步服务器 |
| [朝暮与小组件](docs/zh-CN/days-and-widgets.md) · [主动消息](docs/zh-CN/proactive-messages.md) · [提醒](docs/zh-CN/reminders.md) | 1.2.0 新功能 |
| [Workbench](docs/zh-CN/workbench.md) · [任务](docs/zh-CN/tasks.md) · [个人记忆](docs/zh-CN/personal-memory.md) | 主窗口、交办的任务与记忆管理 |
| [执行器](docs/zh-CN/executors/overview.md) · [编码 Agent](docs/zh-CN/executors/coding.md) · [资料来源与连接器](docs/zh-CN/sources-and-connectors.md) | NearSide 能做什么、能读取哪些资料 |
| [支持矩阵](docs/zh-CN/support-matrix.md) · [设置](docs/zh-CN/settings.md) | 服务商、模型与配置 |
| [架构](docs/zh-CN/architecture.md) · [安全与隐私](docs/zh-CN/security.md) · [术语表](docs/zh-CN/glossary.md) | 工作原理与系统保证 |
| [语音助手什么时候该开口？](docs/zh-CN/blog/2026-08-proactive-voice-agent-design-space.md) | 语音交互设计 |

## 5. 贡献

```bash
npm ci && npm run check && npm run build && npm test
# 手机端
cd clients/flutter && flutter analyze && flutter test
```

公开分支与内部分支、角色素材发布的规则见 [AGENTS.md](AGENTS.md)。安全问题见 [SECURITY.md](SECURITY.md)，贡献规则见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 6. 许可证

版权所有 2026 DeepNovaCore，[GNU GPL v3 或更高版本](LICENSE)。

## 7. 致谢

NearSide 建立在多个开源项目之上，包括 OpenMinis（GPL-3.0）与 Mika（Apache-2.0）。第三方声明见 [LICENSES](LICENSES)。
