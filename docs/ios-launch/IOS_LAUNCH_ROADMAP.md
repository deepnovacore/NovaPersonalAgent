# NearSide 1.1.0 · iOS 发版路线图（v2）

> 改写于 2026-11-30。基线：`feat/ios-launch`（从 `dev` @ `b816db6c` 切出）。版本号：**1.1.0**
> 本文件是内部工作笔记，开公开 PR 前要决定是否剔除（见 `AGENTS.md`）。v1（11-27）为什么被替换，见 §8。

---

## 0. 一句话

**这次只发一件事：NearSide 是第一个完整住在手机里的 AI Agent。** iPhone 里有真 Linux、真浏览器、离线语音和本机记忆，飞行模式下照样能用。Android 用另一套平台范式做到同一件事。

吸取两条教训：

1. **只讲手机，只讲一个故事。** 桌面端、Host/Relay、CLI 全部挪到 README 末尾的「进阶」。
2. **受众是开发者和 geek。** 标题可以喊得响，但每条 claim 都要能点进源码，或者能看到实测数字。

---

## 1. 命名与定位（已锁定）

| 项 | 决定 |
|---|---|
| App 名 | **NearSide**（dev 包显示为 NearSideDev，**不能用来截图**） |
| 助手名 | **Nova** / 诺诺。伙伴形象只用已批准的 Nova v5-1、芽芽、棉棉、啾啾 |
| 仓库 | `deepnovacore/NovaPersonalAgent`，不改名。README 首屏写 “NearSide — by Nova Personal Agent” |
| 版本 | 1.1.0：iOS 为 `1.1.0 (6)`，npm 包和桌面端同步升 |
| 分发 | TestFlight 公开链接 `https://testflight.apple.com/join/eQrtvXYJ`、GitHub Release 发 Android APK、附源码编译指引。**不上 App Store / Google Play，这本身就是卖点** |

### 1.1 Hook

- **EN 主标题**：**The first AI agent that lives entirely in your phone.**
- **EN 副标题**：A real Linux, a real browser and an offline voice — inside your iPhone. Airplane mode? Still working.
- **中文主标题**：**第一个完整住在手机里的 AI Agent。**
- **中文副标题**：iPhone 里装了一台真 Linux、一个真浏览器、一副离线的嗓子，飞行模式下照样干活。
- **第二主张**（用于帖子和视频）：*Possibly the most capable local agent on iOS.* / 可能是 iOS 上最能打的本地 Agent。
- **反 App Store 叙事**：*Not neutered for the App Store.* / 不为过审阉割。正因为不上架，才能把 Alpine、持久化浏览器和 MLX 一起塞进 iPhone。

### 1.2 Claim 规则：标题放大，脚注兜底

| Claim | 可以喊到什么程度 | 脚注（README 里必须有） |
|---|---|---|
| 第一个住在手机里的 Agent | 标题直接喊，加 “to our knowledge” / “据我们所知” | “住在手机里”指的是**运行时**：shell、文件、浏览器、记忆都在本机，**不需要云电脑或远程沙箱**。大脑可以是本机模型，也可以是你自选的 API |
| 飞行模式全离线通话 | “Zero cloud” | 离线通话只聊天，不派发工具任务；需要 App 在前台 |
| iPhone 里的真 Linux | “A real Linux in your iPhone” | iSH 是 x86 用户态模拟，没有 JIT，所以慢；新装用户自带 Python 3.12 和文档类库 |
| 端侧大模型 | “Runs Qwen3.5 / MiniCPM-V on device” | 端侧模型负责聊天，工具链由你选的大脑驱动 |
| 像素不出手机 | “0 pixels leave your phone” | 只针对 Apple Vision 打标签这一步。如果你把图发给云端模型，那张图会离开手机 |

**红线**：
- 不写“2B 模型自己写代码、自己操作浏览器”；
- 拍摄时不要让离线通话处于 PiP 状态（handoff D1）；
- 不点名具体竞品。

---

## 2. 主表格（放在 README 首屏下方；8 行能力 × 5 列）

列：**能力 | NearSide on iOS | NearSide on Android | 手机 AI App（品类） | 云 Agent（品类）**

| 能力 | NearSide · iOS | NearSide · Android | 手机 AI App | 云 Agent |
|---|---|---|---|---|
| **端侧大模型** | ✅ Apple MLX：Qwen3.5 0.8B / 2B、MiniCPM-V 4.7 | ✅ llama.cpp GGUF：Qwen3.5、MiniCPM-V（GPU 读图）、Gemma 4 | ❌ 只走云端 | ❌ 只走云端 |
| **离线实时通话** | ✅ SenseVoice + Kokoro + Silero VAD + 端侧 LLM，可打断，飞行模式可用 | ✅ 同一套 sherpa-onnx 管线 | ⚠️ 必须联网 | ❌ |
| **手机里的 Linux** | ✅ iSH 跑 Alpine，`/workspace`，Python 3.12，带中文字体 | ✅ PRoot Linux | ❌ | ☁️ 远程容器 |
| **Browser-Use** | ✅ 持久化 WKWebView：登录态留在本机，PiP 实时围观，敏感步骤交回给你 | ✅ 原生 WebView 宿主，同样可接管 | ❌ | ☁️ 无头浏览器，没有你的登录态 |
| **操控手机 / 系统** | 🔗 **iOS 范式**：Share Extension、App Intents、快捷指令、Action Button | ✅ **Android 范式**：无障碍服务加自 ADB 虚拟屏，在监督下 GUI-use；代接电话 🧪 | ❌ | ❌ |
| **长期记忆与画像** | ✅ 存在本机，每条都有出处，可编辑、可遗忘 | ✅ 同一套 | ☁️ 存在厂商云端 | ☁️ 存在厂商云端 |
| **相册与视觉** | ✅ Apple Vision 端侧打标签，像素不出机 | ✅ 端侧 VLM 读图 | ☁️ 上传 | ☁️ 上传 |
| **系统融入与模型自由** | ✅ EventKit、WeatherKit、后台定时任务；BYOK、ChatGPT、OpenRouter、远程 MCP；GPLv3 | ✅ 日历、天气、分享入口；模型选择同 iOS | 🔒 绑定单一厂商 | 🔒 绑定单一厂商 |

> 表格下方加一行脚注：*On-device models chat; tools run on the brain you pick. The runtime — shell, browser, memory, files — always stays on the phone.* / 端侧模型负责聊天，工具链由你选的大脑驱动；运行时（shell、浏览器、记忆、文件）始终在手机上。

**“操控手机”是这张表的高光行。** 同一个 Agent，在 iOS 上走“被系统邀请进来”的路，在 Android 上走“替你动手”的路。旁边配一张 2×2 象限图（见 board）：
- 横轴：App 内沙箱 ↔ 驱动系统；纵轴：端侧大脑 ↔ 自选大脑。
- iOS 占左侧两格（沙箱、分享/快捷指令）；Android 延伸到右侧（无障碍、通话）。

### 2.1 源码证据（有人扒源码时直接贴）

| 能力 | iOS | Android / 两端共用 |
|---|---|---|
| 端侧 LLM | `packages/nova_local_ai/ios/.../QwenLoader.swift`、`MiniCPMV/` | `packages/nova_local_ai/android/.../LlmEngine.kt`、`LlamaNative.kt` |
| 模型目录 | `assets/local_models/catalog.json`（13 个模型，含各平台的最低内存要求） | 同左 |
| 离线通话 | `lib/voice/cascaded/cascaded_voice_provider.dart`、`vad_endpointing.dart` | `packages/nova_local_ai/lib/src/{speech,vad}.dart` |
| Linux | `ios/Runner/NovaWorkspaceBridge.swift`、`ios/Vendor/OpenMinis/` | `android/.../LinuxWorkspaceHost.kt`（PRoot） |
| 浏览器 | `ios/Runner/BrowserWebHost.swift`、`lib/ui/browser_pip.dart` | `android/.../BrowserWebHost.kt` |
| 操控 | `ios/Runner/SendToNovaIntent.swift`、`ios/NovaShareExtension/` | `android/.../phone/a11y/`、`calls/NovaInCallService.kt` |
| 记忆 | `lib/memory/local_memory_observer.dart`、`lib/context/` | 两端共用 |
| 视觉 | `ios/Runner/PhotoInsight.swift` | `lib/local_models/local_runtime.dart`（`androidVisionGpuLlmIds`） |

（以上路径都相对于 `clients/flutter/`。）

### 2.2 实测数字（只填真机实测值，没测的留 TBD）

| 指标 | iPhone（机型 TBD） | Android（Xiaomi 14） |
|---|---|---|
| Qwen3.5-2B 解码速度（tok/s） | TBD | TBD |
| 离线通话首音延迟（说完到出声） | TBD | TBD |
| 通话中内存峰值 | TBD | TBD |
| Kokoro RTF | ≈1.05（13 Pro，待复测） | TBD |
| `python3 make_docx.py` 执行耗时 | iSH：TBD | PRoot：TBD |

这些数字是 HN 帖子和技术长文的主体，**最晚 12-02 测完**。

---

## 3. 截图梯队

### 3.1 梯队与可行性

| # | 梯队 | 页面（组件） | 前置条件 | 难度 | 风险 / 要求 |
|---|---|---|---|---|---|
| A1 | T0 | 创建 Space、选伙伴（`experience/meet_assistant.dart`） | 新建一个 Space | 低 | 只能出现已批准的形象 |
| A2 | T0 | 主对话（`local_chat_panel` + `tool_timeline`） | 用 seed 数据跑一次真实任务 | 中 | **必须看得到 `shell.execute` 工具步骤**，让首图本身就是证据，而不是一张普通聊天截图 |
| A3 | T0 | 主对话 + 展开侧边栏（`NovaDrawer`） | 2–3 个 Space，标“在这台手机上” | 低 | Space 名要脱敏 |
| A4 | T0 | 实时通话（`call/call_sheet.dart`） | 飞行模式 + 离线模型包 | 中 | ✈ 状态栏要入镜；需要转写字幕；**不能在 PiP 下拍** |
| A5 | T0 | Profile / 我的（`my_overview` + `ui/profile/`） | 灌入 seed 后用云端模型真跑一遍 | **高** | 链路最长，**最先开拍**；出处标签要可见 |
| B1 | T1 | 主对话 + WKWebView 浏览器（PiP） | 浏览器任务 | 中高 | 中文版用 BOSS 直聘**未登录的公开页**，HR 姓名和公司名打码；英文版换中立的公开站点 |
| B2 | T1 | 读 PDF、写 docx（任务完成态） | 全新安装的 rootfs，自带 python-docx | 中 | iSH 慢，静态图截完成态，视频加速播放。**这张是全场最硬的证据，用作帖子 ① 的头图** |
| B3 | T1 | Artifacts（`ui/artifacts_page.dart`） | B2 的产物 | 低 | 和 B2 连拍 |
| B4 | T1 | 定时任务（`ui/local_schedules_page.dart`） | 手动建 2–3 条 | 低 | — |
| B5 | T1 | 时间线（`ui/timeline_page.dart`） | 和 A5 同一轮生成，再加日历 | 中 | 照片已改为“只作证据”，拍前先确认画面 |
| B6 | T1 | 日记（`ui/diary_page.dart`） | 和 A5 同一轮 | 中 | — |
| B7 | T1 | 设置（`ui/settings_page.dart`） | Release 包 | 低 | 不能出现 Developer 入口或 dev 字样 |
| C* | T2 | 设置子页、目标页等 | — | 低 | 优先 `LocalChatModelsPage`（模型、大小、内存门槛，开发者最买账）、`ProviderSetupPage`、`McpPage`、`GoalsPage` |
| D1–3 | Android | 无障碍 GUI-use、PRoot shell、离线通话 | Xiaomi 14 | 中 | 只拍和 iOS 不同的部分 |

### 3.2 拍摄顺序（中英文各拍一轮，切换系统语言）

1. 灌入 seed（见 `IOS_DEMO_DATA_PLAN.md`），用云端模型生成画像、日记和时间线，拍 A5、B5、B6。
2. 在同一个会话里跑 PDF → docx 任务，按 B2 → B3 → A2 的顺序拍。
3. 浏览器任务 B1，然后依次拍 A3、A1、B4、B7、T2。
4. 打开飞行模式拍 A4，同时录通话视频。
5. Android 的 D1–3。

### 3.3 拍摄规范

- 用 **Release 包**拍。机型统一，建议 iPhone 15 Pro 或同代机型。状态栏时间统一为 9:41，只有 A4 开飞行模式。
- 浅色、深色各一套；时间不够时先保证浅色。
- 原图保存为 PNG，导出时转成 webp。
- 所有素材在 `docs/ASSET_PUBLICATION.md` 新增「1.1.0 launch media」一节，逐张登记路径、SHA-256 和审批人。

---

## 4. 拼接与布局（GitHub 正文宽 896px，2× 导出即 1792px）

统一视觉：
- 用真机原屏，不加假机身，只加统一的圆角和 1px 描边；
- 机身上方放编号药丸和不超过 22 个字符的标题，下方放一行等宽技术注脚（如 `iSH Alpine · Python 3.12`）；
- 浅色、深色各一张，用 `<picture>` 切换；
- 每格等宽，缩放比例一致。

### 4.1 T0 Hero：1 行 5 列（每格约 165px）

```
 01 Meet          02 Chat + tools   03 Spaces          04 Offline call ✈   05 Knows you
[选伙伴]          [主对话·工具步骤]  [侧边栏·多 Space]  [飞行模式通话]       [我的·出处]
 approved preset  shell.execute     on this phone      SenseVoice·Kokoro   cited · forgettable
```

- 叙事顺序：认识 → 交谈并干活 → 多个 Space → 断网也能说话 → 懂你。
- 格子小，这一屏看的是整体观感；细节放在 `<details>` 里的 5 张原图。
- 文件命名：`assets/gallery/launch/{en,zh}/t0-hero.{light,dark}.webp`，每张不超过 350 KB。

### 4.2 T1 Gallery：2 行 4 列，7 张截图 + 1 张信息卡（每格约 210px）

```
行 A · Works on the phone    [B1 浏览器 PiP] [B2 PDF→docx] [B3 Artifacts] [B4 定时任务]
行 B · Knows you, you own it [B5 时间线]     [B6 日记]     [B7 设置]      [信息卡 What runs where]
```

- 信息卡不放截图，做成 “What runs where”：MLX、sherpa-onnx、iSH Alpine、WKWebView、Apple Vision、本机存储，每项一行加 ✅。它补满第 8 格，也直接回答了开发者最先会问的问题。
- README 里直接用 HTML `<table>` 排这 8 格，不再拼成一张大图。这样单张可以点开放大，后续换图也方便。

### 4.3 Android 条：1 行 3 列，放在主表下方

`[D1 无障碍 GUI-use] [D2 PRoot shell] [D3 离线通话]`，标题为 “Same agent, Android's way”。

### 4.4 社媒复用

| 渠道 | 规则 | 用法 |
|---|---|---|
| X / Twitter | 每条最多 4 张图 | 每条帖子 4 张：1 张头图 + 3 张证据 |
| HN | 不放图 | 标题加链接，正文用实测数字 |
| 即刻 / 小红书 | 九宫格 | T0 的 5 张 + B1、B2、B5 + 信息卡 |
| V2EX / 少数派 | 长文 | 主表 + T1 gallery |

---

## 5. 发帖计划（一帖一个 claim）

| # | 钩子（EN / 中文） | 头图 | 证据 |
|---|---|---|---|
| ① | **We put a real Linux in iPhone — and it writes your .docx.** / **我们在 iPhone 里塞了一台真 Linux** | B2 | 录屏：shell 步骤 → 在 Artifacts 里打开 docx；附 iSH 耗时 |
| ② | **Airplane mode. Full voice call. Zero cloud.** / **飞行模式，全离线语音通话** | A4 | 15 秒带声音的录屏，附首音延迟和内存峰值 |
| ③ | **Same agent, two OS philosophies.** / **同一个 Agent，两种系统哲学** | 主表 + 象限图 | iOS 的 Share / App Intents 对比 Android 的无障碍 GUI-use，各附一段录屏 |
| ④ | **How we crammed iSH + MLX + sherpa-onnx into one iOS app**（HN / 技术长文） | 架构图 | §2.1 源码表 + §2.2 实测表，代价写透 |
| ⑤ | **Your agent's memory lives on your phone, with receipts.** / **记忆住在手机里，条条有出处** | A5 | 出处溯源 + 遗忘按钮 |

节奏：PR 合入当天发 ①（和 README、Release 同时上线）。② 和 ③ 隔天发。④ 投 HN，选工作日上午（美西时间）。⑤ 留作长尾。

---

## 6. README 1.1.0 结构（草稿已在本分支的 `README.md` / `README.zh-CN.md`）

1. 标题、Hook、按钮行（TestFlight · Android APK · Build from source · 40s video）
2. T0 Hero 横幅
3. 主表格 + 诚实边界脚注 + Android 条
4. T1 Gallery（2×4）
5. Quickstart：iOS 优先（TestFlight + 首次启动 3 步），其次 Android APK，最后源码编译（含 `xcodebuild -downloadComponent MetalToolchain`）
6. Under the hood：源码证据表 + 实测表
7. 进阶：桌面端、Host 与 E2EE Relay、CLI（原 README 的内容收到这里）
8. News · Docs · Roadmap · License · Acknowledgements

---

## 7. 排期（从 11-30 周一开始；TestFlight 是第一阻塞）

| 日期 | 任务 | 完成标志 |
|---|---|---|
| **11-30 周一** | 版本号 1.1.0 ✅；路线图、board、README 草稿 ✅；合入 dev（含 ChatGPT 流修复、demo seed）✅；`archive_testflight.sh` 导出 `NearSide.ipa` ✅，没有内嵌 `NOVA_DEV_KEYS` 和 dev seed ✅ | 本分支已提交，见 §7.1 |
| **12-01 周二** | **上传 TestFlight，提交外部测试审核**；真机跑通 5 条链路，排查 handoff D1–D6 | Build 进入审核队列 |
| **12-02 周三** | 测完 §2.2 的数字；灌 seed、生成画像；拍 T0、T1 中文版 | 数字表填满 |
| **12-03 周四** | 拍英文版和 Android D1–3；录 ①、② 的视频；在 `ASSET_PUBLICATION.md` 登记 | 素材齐全，哈希已登记 |
| **12-04 周五** | README 定稿、换掉占位图；写 Release notes（`docs/releases/v1.1.0.md`）；Android APK 签名；确认 TestFlight 已过审 → 合入 PR、发 Release、发帖 ① | 链接可用，版本号一致 |
| 12-05 周六 | 缓冲日；发帖 ② | — |
| 12-07 起 | 发帖 ③；④ 投 HN（周二上午，美西时间）；⑤ | — |

### 7.1 发版 checklist（11-30 晚更新）

**已完成**
- [x] dev 合入本分支，`HEAD..dev = 0`；`flutter analyze` 0 issue，全量 `flutter test` 3675 个通过、25 个跳过
- [x] 版本一致：npm 包、CLI 产物名、pubspec `1.1.0+6`、iOS `MARKETING_VERSION`；两个扩展跟随 Flutter build 号（上一版 build 是 5）
- [x] `release-publish.yml` 已经没有 nova-audio-agent 的发布步骤
- [x] 归档：`archive_testflight.sh`（不带 `--upload`）导出 `NearSide.ipa`（约 103 MB）。主 App 和两个扩展都是 `com.nova.novaMobile*` / `1.1.0 (6)`，显示名 NearSide；`dev_seeds/` 为空，二进制里没有 `NOVA_DEV_KEYS`

**12-01 周二**
- [ ] 上传：在本分支 HEAD 上重新跑 `archive_testflight.sh --upload`，再在 App Store Connect 提交外部测试审核（What to Test 写离线通话、Linux、浏览器三条）
- [ ] 真机 5 条黄金链路：①飞行模式下的 MLX 对话、离线通话和朗读 ②`shell.execute` 生成 docx 或 PDF 并预览 ③WKWebView 浏览器 + PiP + 接管确认 ④时间线、画像出处、遗忘 + Apple Vision 相册 ⑤Share Extension → EventKit 写入 + 天气；附加：全新安装后 3 分钟内跑通首条任务
- [ ] ChatGPT 登录走 `/v1/responses` 流式回复（本次 Swift 修复）
- [ ] handoff D1–D6：D1 PiP 下的离线通话、D2 Kokoro 首音延迟、D3 英文专名读音、D4 6 GB 机型三模型同时驻留、D5 KV cache 跨人设、D6 短回答被当填充词吞掉
- [ ] 端侧权重换成 6/8-bit 后（`902de5bb`），2B 下载为 2.21 GB：确认已装旧版的用户能看到「需要更新」并能重新下载

**公开 PR 之前**
- [ ] 决定 `docs/ios-launch/` 是否留在公开分支（目前被 Git 跟踪）
- [ ] 本地 dev 比 origin/dev 多约 360 个提交：按 `AGENTS.md` 审计 outgoing commits 和最终文件树（内部角色、组织标识、私有 seed）
- [ ] 在 `docs/ASSET_PUBLICATION.md` 新增「1.1.0 launch media」一节，登记截图和视频

**Non-Goals（本周冻结）**：端侧模型的工具调用、Android 新特性（包括 llama.cpp spike）、新连接器、Live Activities、桌面端新功能。

---

## 8. 和 v1 相比改了什么（review 结论）

1. **定位回到开发者**：删掉“4 幕生活故事”和“手冲咖啡 / 西湖”人设，删掉“杀器”“化学反应”这类措辞。对比表从打 ❌ 立靶子，改成写清楚每一方的实现方式，并补上源码证据和实测数字。
2. **补上 claim 的缺口**：代码里端侧模型不提供工具（`local_model_client.dart`），所以“纯本地”改成“运行时住在手机里”的口径。
3. **修正过时事实**：
   - 基线：`feat/ios-round3` → `dev`
   - 形象：Soft-vinyl → v5-1 Nova
   - 命名：NovaCore → NearSide
   - 2B 模型内存门槛：按 catalog 写 iOS 最低 8 GB。原文说 6 GB 能跑，需要实测后再统一口径
   - 补上 0.8B、MiniCPM-V、Gemma 4、Qwen3.5 4B
   - 照片改为“只作证据”
   - 补上离线通话在 PiP 下的风险
4. **新增 Android 列**，用“操控手机”这一行突出两个平台的范式差异。
5. **素材组织**：从 4 幕改成 T0 5 张 + T1 7 张，按 claim 在各渠道复用。旧的 V2、V3 board 由 `IOS_LAUNCH_BOARD.svg` 取代。
