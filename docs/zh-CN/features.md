# 功能概览

NearSide 1.2 里，NearSide 目前能做什么。每一节都链接到包含细节与限制的指南。

## 对话

- **实时语音。** 直接说出需求，也可以在 NearSide 说话时打断。可用集成模型（默认 Qwen；另有 OpenAI、Gemini Live 与预览版 StepFun），也可自行配置级联的 ASR、LLM、TTS，包括你自己运行的模型。见[支持矩阵](support-matrix.md)、[OpenAI 与 Gemini](global-providers.md)和 [Mac 本地语音栈](deployment/mac-local-voice.md)。
- **文字对话。** Workbench 对话提供 Chat、Plan 与 Build 三种模式，见 [Workbench](workbench.md)。
- **本地唤醒词**为可选功能，默认关闭；主动静音优先于唤醒。见[上手指南](getting-started.md#使用唤醒词)。
- **声纹校验**可以将语音指令限定给已注册的说话人。

## NearSide 替你做的事

- **任务。** 交办的工作成为可持久跟踪的 Task，带有 NearSide 会核验的验收标准。你可以查看进度、接管、交还，也可以设为定时运行。见 [Tasks](tasks.md)。
- **编码。** Codex、OpenCode、CodeBuddy、Pi 或 DeepSeek Harness 在你批准的项目中工作；只需安装你选用的那一个。见 [Coding](executors/coding.md)。
- **Computer Use。** 在审批下操作桌面应用，按 Build 对话单独开启，支持 macOS 与 Windows。见 [Build 中的 Computer Use](executors/computer-use-build.md)。
- **Mobile Use。** 通过 Midscene SDK 受监督地操作手机（`mobile.run`），需要用环境变量配置，不是一键功能。见 [Mobile Use](../guides/mobile.md)（英文）。
- **审批。** 执行器在敏感操作前会先询问；识别失败不会被当作同意。断开手机连接不会取消正在运行的任务。见[执行器](executors/overview.md)。

Loop Camera（独立摄像头监控）在桌面应用中暂不提供；运行时中保留的部分见 [Loop Camera](executors/loop-camera.md)。

## 记忆与你的数据

- **Workbench** 是桌面主窗口：Timeline、Ideas、Goals、Feeds、Tasks、Profile 页签，旁边是 NearSide 对话。Ideas 与 Goals 是需要你确认、编辑或跳过的候选；NearSide 不会自动生成待办，你仍可自己维护。见 [Workbench](workbench.md)。
- **个人记忆。** 有出处的本地账本，可在 Profile 页纠正或忘记条目；mem0 是显式可选项，管理功能较少。见[个人记忆](personal-memory.md)。
- **知识库。** 导入的文件与个人记忆分别检索。见[知识库](knowledge-base.md)。
- **信息来源与连接器。** 本地文件夹、经 Composio 的 Google、Apple 邮件与日历（macOS）和飞书，都需先经你授权。见[信息来源与连接器](sources-and-connectors.md)。
- **搜索与 MCP。** 搜索使用你配置的服务；外部 MCP 服务只开放你选择的工具。见[设置](settings.md)。
- **主动消息。** NearSide 会提示值得你关注的事并起草回复，但不会替你发送。不急的事攒到早上、午间、晚上的时段一起说，你可以标记有用或没用。见[主动消息](proactive-messages.md)。
- **提醒。** 说「提醒我……」会建一条带提醒时间的待办，到点时每台设备都会响，App 关着也一样。见[提醒](reminders.md)。

## 手机与其他设备

- **一个空间，几台设备。** 手机和电脑各自保存完整空间，默认经官方加密同步服务器同步，也可以换成自建服务器；服务器只存密文，不能冒充设备。添加设备时扫码或粘贴邀请链接，核对 6 位数字即可加入。见[多设备](multi-device.md)。
- **手机上的 NearSide（iOS 与 Android）** 在手机上直接运行 NearSide，界面支持中英文：对话、听写、实时语音、离线端侧模型、内置 Linux 与浏览器、任务、记忆与定时任务。见[手机使用指南](iphone.md)。
- **朝暮与小组件。** 朝暮页按天汇总时间线、待办和提醒；iOS 与 Android 都有桌面小组件。见[朝暮与小组件](days-and-widgets.md)。
- **体验码。** 没有自己的模型或语音服务时，用体验码也能聊天、打电话、听写，并可进行数字人视频通话。见[体验码](experience-code.md)。
- **无头服务**支持 Ubuntu 22.04+ x64 与 macOS（Apple 芯片），npm 包 `nova-personal-agent-server`，命令 `nearside-server`。见 [NearSide 服务端](../../server-cli/README.md)。

## 使用限制

模型与搜索服务需要相应凭据；本地记忆和知识库仍可能把文本发送给你配置的远程模型。桌面支持 macOS arm64、Windows x64 和 Ubuntu 22.04+ x64；服务商与模型见[支持矩阵](support-matrix.md)，哪些数据留在本地见[安全与隐私](security.md)。

[开始使用](getting-started.md) · [连接手机](iphone.md) · [工作原理](architecture.md)
