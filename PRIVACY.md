# Privacy Policy · 隐私政策

NearSide（Nova Personal Agent 的手机和电脑客户端）· 生效日期 / Effective: 2026-12-07

[中文](#中文) · [English](#english)

---

## 中文

NearSide 的设计原则是**数据留在你的设备上**：只用一台设备时，你的内容只在这台设备上；在多台设备之间同步时，内容在设备上加密后才离开，我们的服务器只保存读不了的密文。我们没有用户账号系统，App 里没有广告，也没有任何第三方分析、统计或崩溃上报 SDK。我们自己只收两样匿名统计，见下文「匿名统计」，都可以关掉。

### 存在你设备上的内容

以下内容保存在本机。没有添加其他设备时，它们不会离开这台设备；添加之后，按下一节「在你的设备之间同步」加密传递：

- 对话、长期记忆和画像、日记、时间线、待办和定时任务；
- 你和 Agent 生成的文件，以及本机 Linux 工作区（`/workspace`）；
- 内置浏览器的登录状态和 Cookie；
- 照片的标签（由 Apple Vision 在本机生成，照片像素不会离开手机）；
- 你填写的 API Key 和账号登录凭据（保存在系统钥匙串）。

下面这些始终只在本机，不参与同步：你和 Agent 生成的文件、本机 Linux 工作区、内置浏览器的登录状态和 Cookie、照片本身和单张照片的标签，以及系统权限本身（相册、日历、定位等授权）。

日历、提醒事项、照片、麦克风、位置等权限都由 iOS 系统授权，只在你允许后读取，用于在本机完成你要求的任务。

### 在你的设备之间同步

在「设置 › 设备」里添加另一台手机或电脑后，这些设备组成一个 Space，经同步服务器保持一致。默认使用我们运营的加密服务器（`api.deepnovacore.com`），也可以在设备页的「同步服务器」里换成你自己部署的服务器。

- **同步什么**：对话、长期记忆和画像、日记、时间线、待办、定时任务和执行记录、同步类设置，以及模型 API Key、ChatGPT 账号令牌和连接器令牌。
- **手机交给电脑整理的原文**：Space 里有电脑时，手机还会把最近 30 天里你在对话中说的话、日历事件和提醒事项、相册的每日摘要（只有文字，不含照片）加密同步过去，由负责后台工作的电脑用它自己的模型整理成记忆、时间线和画像，再把整理结果同步回来。其中日历、提醒事项和相册摘要只进时间线和记忆，不进画像；这些原文里只有你在对话中说的话会用于画像。电脑上的这些原文在取得 30 天后清除；手机上删掉一条或关掉这个来源，电脑上也会删掉；移除这台手机后，电脑删掉它发来的全部原文。
- **怎么保护**：内容密钥在你的设备上生成，只交给这个 Space 里的设备，服务器拿不到。每条内容先在设备上加密（AES-256-GCM）、用这台设备的密钥签名，再上传。服务器只做验签、排序和存储，读不到内容，也不能冒充你的设备写入。
- **服务器保存什么**：上面这些内容的密文和快照（让新加入的设备、以及用恢复码找回的设备能取回内容），以及每台设备的公钥和成员记录。
- **服务器能看到什么**：一个 Space 有几台设备、它们何时加入或被移除，每台是手机还是电脑、最后一次在线的时间、此刻是否在线；每条记录属于哪一类（账本、对话、设置、任务、凭据、来源、派生结果）、大小和上传时间；连接时的 IP 地址（访问日志约两周后删除）。它看不到对话、记忆、密钥或任何内容。
- **通知**：开启同步的手机会经我们的推送网关接收"有新数据"的唤醒和加密通知。网关拿到的是推送令牌（Apple 或 Google）、推送环境、一次性的注册凭证、通知密文和一个用来替换同一件事旧通知的标签，以及连接时的 IP 地址；它不知道你是谁、属于哪个 Space，通知内容在手机上解密。
- **移除设备**：被移除的设备收不到之后的新内容，但它之前已经拿到的内容和密钥仍在它那里，所以移除后建议更换模型密钥和连接器授权。

### 匿名统计

官方发布的版本会发送两种统计，内容只有计数和分类，从不包含对话、记忆、文件、照片、联系人或任何你写的文字。自己从源码编译的版本不配置统计地址，什么都不发。

- **每日活跃信号（默认开启）**：每天第一次打开时发一次，只含一个随机编号、App 版本、平台（iOS、Android、macOS…）、系统主版本号、界面语言、设备类型（手机、平板、电脑）和日期。我们用它统计每天有多少台设备在用。
- **使用统计与错误报告（默认关闭）**：第一次进入 App 时会问你一次，你同意后才开启。每天汇总一次，第二天发送，包括：各页面打开次数、发消息和语音会话的次数、内置工具的调用次数（第三方和 MCP 工具只记为一类，不记名字）、模型请求失败的类别（例如超时、限流、HTTP 5xx）和所用服务商的预设名（自定义地址只记为 `custom`，不记地址和模型名）、首字响应耗时的分档、语音会话结束原因和时长分档、同步失败的类别、崩溃的错误类型和本项目代码中的出错位置（不含错误信息）、当天使用的服务商和语音方式类别。
- **随机编号**：安装时随机生成，和你的 Space、设备密钥、体验码都没有关联；卸载重装会换一个新的。
- **服务器保存什么**：上面这些计数，时间只精确到天。统计接口不记录 IP 地址。因为数据不能对应到人，我们无法、也不需要按人删除。
- **可以核实**：在「设置 › 隐私与数据」里可以关掉任一项，也可以原样查看今天待发和上次已发送的内容。每个字段的取值范围写在 [docs/telemetry.md](docs/telemetry.md)，客户端和服务器都按同一份 schema（[docs/telemetry/schema.json](docs/telemetry/schema.json)）校验，字段之外的内容发不出去，也存不进去。

### 什么时候数据会离开手机

只有在你使用下面这些功能时，相关内容才会发送出去：

| 功能 | 发给谁 | 发送什么 |
|---|---|---|
| 云端对话模型（自填 API Key、ChatGPT、OpenRouter 等） | 你选择的模型服务商 | 当前对话以及完成任务所需的上下文（可能包含记忆、文件内容或你发送的图片） |
| 体验码 | 我们的网关 `api.deepnovacore.com`，再转发给模型服务商 | 体验期间的对话内容 |
| 体验码的语音（你没有配置可用的语音服务、也没有选离线语音时） | 我们的网关 `api.deepnovacore.com`，再转发给阿里云百炼（Model Studio） | 通话和听写的录音、朗读的文字，以及通话指令和最近的对话（可能包含画像摘要和工具结果）。网关只记录时长和字数，不记录录音或文字 |
| 天气 | Apple WeatherKit | 大致位置 |
| 内置浏览器 | 你访问的网站 | 和普通浏览器一样的网页请求 |
| 连接器、远程 MCP、网页搜索 | 你配置的对应服务 | 完成任务所需的查询内容 |
| 在多台设备之间同步 | 同步服务器（默认 `api.deepnovacore.com`，可换成自建）；推送网关 | 只有加密后的内容和公钥，见上一节「在你的设备之间同步」 |
| 每日活跃信号（默认开，可关） | 我们的统计接口 `api.deepnovacore.com` | 随机编号、版本、平台、系统主版本、语言、设备类型、日期，见「匿名统计」 |
| 使用统计与错误报告（默认关，你同意后才开） | 我们的统计接口 `api.deepnovacore.com` | 计数和分类，不含任何内容，见「匿名统计」 |
| 下载端侧模型、Linux 组件、资讯、灵感卡片 | Hugging Face、ModelScope、GitHub、软件包镜像、你订阅的新闻源、`api.deepnovacore.com` | 只是下载，对方能看到你的 IP 地址 |

使用端侧模型和离线语音时，对话、语音识别和语音合成都在手机上完成，不会发送出去。

第三方服务（模型服务商、Apple、网站等）如何处理你的数据，以它们各自的隐私政策为准。

### 删除数据

在 App 里删除一个 Space，会删除这个 Space 在本机的全部数据。卸载 App 会删除所有本机数据。同步过的 Space，其他设备上的副本不受影响。要删除加密服务器上的密文，先在「设置 › 设备」里移除其他设备，再在设备页的「同步服务器」里点「删除服务器上的数据」：服务器上这个 Space 的全部内容和快照会立即删除，同步随之关闭，本机内容保留。服务器只保留成员记录（设备公钥和包好的密钥，不含任何内容），恢复码因此仍能找回成员资格，但找不回内容。已经发送给第三方服务的内容，需要按对方的规则删除。

### 儿童

NearSide 不面向 13 岁以下儿童。

### 开源与联系方式

NearSide 以 GPLv3 开源，上面描述的行为都可以在源码中核实：<https://github.com/deepnovacore/NovaPersonalAgent>。

有隐私方面的问题，请在 GitHub 提 issue；涉及安全漏洞请按 [SECURITY.md](SECURITY.md) 私下报告。本政策更新时，会在这个文件里修改生效日期。

---

## English

NearSide is built so that **your data stays on your devices**: with one device, your content stays on it; when you sync several devices, content is encrypted on the device before it leaves, and our server keeps only ciphertext it cannot read. There are no user accounts, no ads, and no third-party analytics, tracking or crash-reporting SDKs. We collect only two kinds of anonymous statistics ourselves, described under "Anonymous statistics", and you can turn both off.

### What stays on your devices

These are stored on the device. Until you add another device they never leave it; after that they are encrypted and passed on as described in "Syncing between your devices" below:

- chats, long-term memory and profile, diary, timeline, to-dos and schedules;
- files you and the agent create, and the on-device Linux workspace (`/workspace`);
- logins and cookies of the in-app browser;
- photo labels (made on the device by Apple Vision; photo pixels never leave the phone);
- API keys and account sign-ins you enter (kept in the system Keychain).

These always stay on the device and are never synced: files you and the agent create, the on-device Linux workspace, in-app browser logins and cookies, the photos themselves and per-photo labels, and system permissions themselves (Photos, Calendar, location and so on).

Calendar, Reminders, Photos, microphone and location are granted through iOS permissions and read only after you allow them, to carry out what you asked on the device.

### Syncing between your devices

When you add another phone or computer in Settings › Devices, your devices form a Space and stay in step through a sync server. By default this is the encrypted server we run (`api.deepnovacore.com`); on the Devices page, **Sync server** lets you use a server you host yourself.

- **What syncs**: chats, long-term memory and profile, diary, timeline, to-dos, schedules and activity, synced settings, and model API keys, ChatGPT account tokens and connector tokens.
- **What a phone hands to a computer to process**: when the Space has a computer, the phone also syncs, encrypted, what you said in chats, calendar events and reminders, and the daily photo summaries (text only, no photos) from the last 30 days. The computer that does the background work turns them into memories, the timeline and the profile with its own model, and the results sync back. Calendar events, reminders and photo summaries go only into the timeline and memories, never the profile; of this text, only what you said in chats feeds the profile. The computer clears this text 30 days after it got it; deleting an item or turning the source off on the phone deletes it on the computer too; removing the phone deletes everything it sent.
- **How it is protected**: content keys are created on your devices and shared only with devices in the Space; the server never gets them. Each item is encrypted on the device (AES-256-GCM) and signed with that device's key before upload. The server checks signatures, orders and stores items; it cannot read them or write as one of your devices.
- **What the server keeps**: the ciphertext of the items above and snapshots of it (so a newly added device, or one restored with the recovery code, can catch up), plus each device's public key and membership records.
- **What the server can see**: how many devices a Space has, when they joined or were removed, whether each is a phone or a computer, when each was last online and whether it is online now; which kind of log each item belongs to (ledger, chats, settings, tasks, credentials, sources, derived results), its size and upload time; the IP address you connect from (access logs are deleted after about two weeks). It cannot see chats, memories, keys or any content.
- **Notifications**: a phone that syncs receives "new data" wake-ups and encrypted notifications through our push gateway. The gateway gets the push token (Apple or Google), the push environment, a short-lived registration grant, the notification ciphertext, a tag that lets a newer notice replace an older one about the same thing, and the IP address it connects from. It does not know who you are or which Space you are in; the notification is decrypted on the phone.
- **Removing a device**: a removed device gets nothing new, but it keeps what it already had, including keys, so change your model keys and connector authorizations afterwards.

### Anonymous statistics

Official release builds send two kinds of statistics. They hold only counts and categories, never conversations, memories, files, photos, contacts or anything you wrote. A build you compile from source has no statistics address and sends nothing.

- **Daily active signal (on by default)**: sent once a day, the first time you open the app, with only a random ID, the app version, the platform (iOS, Android, macOS…), the OS major version, the interface language, the device form (phone, tablet, computer) and the date. We use it to count how many devices are in use each day.
- **Usage stats and error reports (off by default)**: you are asked once, the first time you open the app, and they turn on only if you agree. Counted per day and sent the next day: how often each page is opened; how many messages and voice sessions; how often each built-in tool is called (third-party and MCP tools are counted as one kind, without names); the category of failed model requests (such as timeout, rate limit, HTTP 5xx) and the provider's preset name (a custom address is recorded only as `custom`, never the address or model name); time to the first reply in ranges; why voice sessions ended and their length in ranges; the category of sync failures; for crashes, the error type and where in this project's code it happened (never the error message); and which kind of provider and voice path was in use that day.
- **The random ID** is created on install and has no link to your Space, device keys or experience code; reinstalling gives a new one.
- **What the server keeps**: these counts, dated to the day. The statistics endpoint does not log IP addresses. Because the data cannot be tied to a person, we cannot, and need not, delete it per person.
- **Check it yourself**: in Settings › Privacy and data you can turn either off and see, exactly as sent, what is pending today and what was last sent. Every field and its allowed values are listed in [docs/telemetry.md](docs/telemetry.md); the clients and the server check against the same schema ([docs/telemetry/schema.json](docs/telemetry/schema.json)), so nothing outside it can be sent or stored.

### When data leaves your phone

Only when you use one of these features:

| Feature | Sent to | What is sent |
|---|---|---|
| Cloud chat models (your API key, ChatGPT, OpenRouter, …) | The provider you chose | The conversation and the context the task needs (which may include memories, file contents or images you send) |
| Experience code | Our gateway `api.deepnovacore.com`, which forwards to a model provider | Conversations during the trial |
| Voice with an experience code (when you have no working voice service of your own and have not chosen offline voice) | Our gateway `api.deepnovacore.com`, which forwards to Alibaba Cloud Model Studio | Call and dictation audio, text read aloud, and call instructions with recent conversation (which can include your profile summary and tool results). The gateway records durations and character counts only, not audio or text |
| Weather | Apple WeatherKit | Approximate location |
| In-app browser | The sites you visit | Ordinary web requests, as in any browser |
| Connectors, remote MCP, web search | The services you configured | The queries the task needs |
| Syncing between devices | Sync server (`api.deepnovacore.com` by default, or your own); push gateway | Only encrypted content and public keys; see "Syncing between your devices" |
| Daily active signal (on by default, can be turned off) | Our statistics endpoint `api.deepnovacore.com` | Random ID, version, platform, OS major version, language, device form, date; see "Anonymous statistics" |
| Usage stats and error reports (off until you agree) | Our statistics endpoint `api.deepnovacore.com` | Counts and categories, no content; see "Anonymous statistics" |
| Downloading on-device models, Linux components, news, idea cards | Hugging Face, ModelScope, GitHub, package mirrors, news feeds you follow, `api.deepnovacore.com` | Downloads only; the server sees your IP address |

With on-device models and offline voice, the conversation, speech recognition and speech synthesis all run on the phone and nothing is sent.

How third parties (model providers, Apple, websites) handle data is governed by their own privacy policies.

### Deleting data

Deleting a Space in the app deletes all of that Space's data on the device. Uninstalling the app deletes all local data. For a synced Space, copies on your other devices are not affected. To delete the ciphertext on our encrypted server, remove your other devices in Settings › Devices, then tap "Delete data on the server" under **Sync server** on the Devices page: all of the Space's content and snapshots on the server are deleted at once, sync turns off, and the content on your device stays. The server keeps only the membership records (device public keys and wrapped keys, no content), so the recovery code can still restore membership but no content. Content already sent to a third party must be deleted under that party's rules.

### Children

NearSide is not directed at children under 13.

### Open source and contact

NearSide is open source under GPLv3, and everything above can be checked in the source: <https://github.com/deepnovacore/NovaPersonalAgent>.

For privacy questions, open a GitHub issue; report security problems privately as described in [SECURITY.md](SECURITY.md). When this policy changes, the effective date above is updated.
