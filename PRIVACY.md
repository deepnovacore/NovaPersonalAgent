# Privacy Policy · 隐私政策

NearSide（Nova Personal Agent 的手机端）· 生效日期 / Effective: 2026-12-01

[中文](#中文) · [English](#english)

---

## 中文

NearSide 的设计原则是**数据留在你的手机上**。我们没有用户账号系统，App 里没有广告，也没有分析、统计或崩溃上报 SDK。

### 存在你手机上的内容

以下内容只保存在本机，不会上传到我们的服务器：

- 对话、长期记忆和画像、日记、时间线、待办和定时任务；
- 你和 Agent 生成的文件，以及本机 Linux 工作区（`/workspace`）；
- 内置浏览器的登录状态和 Cookie；
- 照片的标签（由 Apple Vision 在本机生成，照片像素不会离开手机）；
- 你填写的 API Key 和账号登录凭据（保存在系统钥匙串）。

日历、提醒事项、照片、麦克风、位置等权限都由 iOS 系统授权，只在你允许后读取，用于在本机完成你要求的任务。

### 什么时候数据会离开手机

只有在你使用下面这些功能时，相关内容才会发送出去：

| 功能 | 发给谁 | 发送什么 |
|---|---|---|
| 云端对话模型（自填 API Key、ChatGPT、OpenRouter 等） | 你选择的模型服务商 | 当前对话以及完成任务所需的上下文（可能包含记忆、文件内容或你发送的图片） |
| 体验码 | 我们的网关 `api.deepnovacore.com`，再转发给模型服务商 | 体验期间的对话内容 |
| 天气 | Apple WeatherKit | 大致位置 |
| 内置浏览器 | 你访问的网站 | 和普通浏览器一样的网页请求 |
| 连接器、远程 MCP、网页搜索 | 你配置的对应服务 | 完成任务所需的查询内容 |
| 和电脑上的 Host 配对 | Relay 中转服务器；推送网关 | Relay 只转发端到端加密的密文；推送网关只收到设备推送令牌和密文，看不到通知内容 |
| 下载端侧模型、Linux 组件、资讯、灵感卡片 | Hugging Face、ModelScope、GitHub、软件包镜像、你订阅的新闻源、`api.deepnovacore.com` | 只是下载，对方能看到你的 IP 地址 |

使用端侧模型和离线语音时，对话、语音识别和语音合成都在手机上完成，不会发送出去。

第三方服务（模型服务商、Apple、网站等）如何处理你的数据，以它们各自的隐私政策为准。

### 删除数据

在 App 里删除一个 Space，会删除这个 Space 在本机的全部数据。卸载 App 会删除所有本机数据。已经发送给第三方服务的内容，需要按对方的规则删除。

### 儿童

NearSide 不面向 13 岁以下儿童。

### 开源与联系方式

NearSide 以 GPLv3 开源，上面描述的行为都可以在源码中核实：<https://github.com/deepnovacore/NovaPersonalAgent>。

有隐私方面的问题，请在 GitHub 提 issue；涉及安全漏洞请按 [SECURITY.md](SECURITY.md) 私下报告。本政策更新时，会在这个文件里修改生效日期。

---

## English

NearSide is built so that **your data stays on your phone**. There are no user accounts, no ads, and no analytics, tracking or crash-reporting SDKs.

### What stays on your phone

These are stored only on the device and are never uploaded to our servers:

- chats, long-term memory and profile, diary, timeline, to-dos and schedules;
- files you and the agent create, and the on-device Linux workspace (`/workspace`);
- logins and cookies of the in-app browser;
- photo labels (made on the device by Apple Vision; photo pixels never leave the phone);
- API keys and account sign-ins you enter (kept in the system Keychain).

Calendar, Reminders, Photos, microphone and location are granted through iOS permissions and read only after you allow them, to carry out what you asked on the device.

### When data leaves your phone

Only when you use one of these features:

| Feature | Sent to | What is sent |
|---|---|---|
| Cloud chat models (your API key, ChatGPT, OpenRouter, …) | The provider you chose | The conversation and the context the task needs (which may include memories, file contents or images you send) |
| Experience code | Our gateway `api.deepnovacore.com`, which forwards to a model provider | Conversations during the trial |
| Weather | Apple WeatherKit | Approximate location |
| In-app browser | The sites you visit | Ordinary web requests, as in any browser |
| Connectors, remote MCP, web search | The services you configured | The queries the task needs |
| Pairing with a desktop Host | Relay server; push gateway | The relay only forwards end-to-end encrypted ciphertext; the push gateway receives a device push token and ciphertext, never notification content |
| Downloading on-device models, Linux components, news, idea cards | Hugging Face, ModelScope, GitHub, package mirrors, news feeds you follow, `api.deepnovacore.com` | Downloads only; the server sees your IP address |

With on-device models and offline voice, the conversation, speech recognition and speech synthesis all run on the phone and nothing is sent.

How third parties (model providers, Apple, websites) handle data is governed by their own privacy policies.

### Deleting data

Deleting a Space in the app deletes all of that Space's data on the device. Uninstalling the app deletes all local data. Content already sent to a third party must be deleted under that party's rules.

### Children

NearSide is not directed at children under 13.

### Open source and contact

NearSide is open source under GPLv3, and everything above can be checked in the source: <https://github.com/deepnovacore/NovaPersonalAgent>.

For privacy questions, open a GitHub issue; report security problems privately as described in [SECURITY.md](SECURITY.md). When this policy changes, the effective date above is updated.
