# NearSide iOS 演示数据生成、极客人设与即插即用方案（含 Handoff）

> **规划日期**：2026-11-29  
> **关联文档**：`IOS_LAUNCH_ROADMAP.md`、`IOS_LAUNCH_BOARD.svg`、`HANDOFF-2026-11-29.md`  
> **提交前提醒**：本文件为工作规划与 Handoff 文档，未提交，**严禁进入公开 PR**（遵循 `AGENTS.md`）。

> **2026-11-30 更新**：路线图 v2（`IOS_LAUNCH_ROADMAP.md`）已把「4 幕故事」换成 **T0 5 张 + T1 7 张**截图梯队（见路线图 §3）。本文的 seed 与人设继续沿用，用来支撑 A5 画像、B5 时间线、B6 日记和 B2 PDF→docx；下文的「第 N 幕」请按下表对照：第 1 幕 → A4 离线通话，第 2 幕 → A5、B5、B6，第 3 幕 → A2、B2、B3，第 4 幕 → B1 浏览器（日历确认不再单独成图）。App 名称统一为 **NearSide**。

---

## 1. 背景与目标

对照本周 iOS 7 天发版冲刺计划（`IOS_LAUNCH_ROADMAP.md`），Day 4 需要基于新版真机包拍摄**中英两套 × 4 幕串联故事（`Talk → Know → Build → Act`）**的高清截图与两条 35–42 秒 Hero 视频，面向 **GitHub / HN / X / 技术社区 Geek** 受众进行核心叙事与分发。

当前直接用全新安装包拍摄或手造传统测试数据，会遇到三个核心痛点：

1. **新装空壳感**：空白账号打开 App，没有长期记忆、没有时间线卡片、没有「照片里的你」气泡与日记，无法体现 Personal Agent "越用越懂你" 的长期沉淀。
2. **个人隐私风险**：直接拿团队成员真实主力机录屏，极易泄露真实人名、公司项目、位置或敏感相册。
3. **AI 味与画风错位**：传统 AI 生成的假数据往往客服腔严重、时间戳均匀、人设像“生活方式博主”（手冲/打卡），与硬核极客社区调性不符。

因此本方案确立 **3 条核心原则**：

- **Geek 底色，但首先是活生生的人**：80% 的真实生活噪点（猫、手腕酸、退货、晚饭纠结、加班拖延）+ 20% 跨天散落的硬核技术暗线（N100/ThinkPad Homelab、分体键盘、Alpine 工具链、本地开源小聚）。
- **彻底去 AI 味 + 双语独立肌理**：零隐私泄露、零大模型套话；中英两套独立创作，绝不直译或生硬互译。
- **本周零入侵生产代码 + 即插即用**：不改动本周冲刺期 TestFlight / Release 包的业务逻辑，用轻量级外部 Seed Pack + 注入脚本实现几分钟内中英双语切换，并在发版后可复用于回归测试。

---

## 2. 技术架构与存储拓扑（基于源码实证）

### 2.1 为什么不能用现有的 `ExperiencePersona`（体验 Space）？

检查 `clients/flutter/lib/experience/persona.dart`（L15–L34）可知，`experiencePersonaToolNames` 明确**禁用了 `web` 与 `shell` 工具**，且体验 Space 走的是静态只读快照（`experience-profile-v1.json`），不运行真实的 `ProfileAgent`、`LocalDiary` 与 `PhotoIndex`。  
要真实跑通并录制第 3 幕（内置 Alpine Linux 沙箱现场写网页/PDF）与第 4 幕（持久化 `WKWebView` Browser-Use + 日历确认），**必须在标准的 Standalone Space 中构造真实状态**。

### 2.2 核心架构决策：**只灌原始事实层，让真引擎派生记忆 / 画像 / 时间线 / 日记**

不要手写复杂的 Profile / Timeline 投影 JSON。只要把底层原始事实灌入独立新建的 Standalone Space，再用真实引擎运行一遍生成，所有**出处引用、证据指纹、时间线卡片与 Nova 评语（`ProfileRemark`）**都会 100% 真实生成——录屏时任意点击卡片查看原文溯源，都不会穿帮。

| 数据层 | 实际存储位置 | 源码与 Schema 依据 | 本方案造数策略 |
|---|---|---|---|
| **① 对话历史** | `<SpaceDir>/local-conversations-v1.json` | `clients/flutter/lib/conversation/local_conversation_store.dart`<br>(`schema_version: 1`, `id: "chat:main"`, `backend: "local"`) | **直接灌入**（横跨过去 14–21 天碎片日常 + 暗线） |
| **② 本地记忆** | `<SpaceDir>/local_memory.json` | `clients/flutter/lib/memory/local_memory_store.dart`<br>(`schema_version: 1`, `kind: fact \| preference`) | **灌入 explicit 记忆**；新 `observed` 记忆留给第 1 幕飞行模式现场产出 |
| **③ 待办 / 目标 / 想法** | `<SpaceDir>/local-life-v2.json` | `clients/flutter/lib/personal/local_life.dart`<br>(`schema_version: 2`, `reduceLife` 状态与 `receipts`) | **直接灌入**（3–4 条待办、1–2 个目标、2–3 条随手想法） |
| **④ 画像 / 时间线 / 日记 / 评语** | Keychain `nova.profile.local.v1.space.<id>`<br>与 `<SpaceDir>/local-diary.json` | `clients/flutter/lib/context/profile_agent.dart` (L443–L450)<br>`profile_repository.dart` (L446–L460)<br>`clients/flutter/lib/personal/local_diary.dart` | **不手写**——灌完 ①②③ 后，在真机上用云端模型真实跑一遍生成 |
| **⑤ Apple Vision 相册气泡** | `<SpaceDir>/photo-index-v1.json` | `clients/flutter/lib/photos/photo_index.dart`<br>`clients/flutter/ios/Runner/PhotoInsight.swift` | **不灌假 ID**——准备 25–40 张无版权图写上过去 30 天 EXIF → AirDrop → 授「选定照片（Limited）」权限真跑 Vision |
| **⑥ 系统日历 / 提醒** | iOS EventKit | `clients/flutter/lib/context/local_evidence_sources.dart` (L141–L250) | **真机系统日历**新建独立 `Demo` 日历并建 2–3 条脱敏日程；拍完直接删除该日历即可复原 |

---

## 3. 已实证的 5 个源码级暗坑与规避策略（Self-Challenge Findings）

通过核对客户端与 iOS 原生代码，提前识别出以下 5 个会在 Day 4 现场踩爆的坑：

### 坑 1：`xcrun devicectl appDataContainer` 在 Release 签名包上会被 iOS 拒绝
- **原因**：`HANDOFF-2026-11-29.md` 显示真机运行通常使用 Release 签名包（性能与 MLX 帧率最好），但苹果的 `devicectl device copy ... --domain-type appDataContainer` **强制要求目标 App 拥有 `get-task-allow=true`**，Distribution / Release 签名包会直接报错拒绝读写沙箱容器。
- **规避策略**：
  1. 拍摄专用的本地装机包采用 **Development 签名 + Flutter `--release`（或 `--profile`）** 编译——既有 `get-task-allow=true` 允许 `devicectl` 写入，又保留 Release 级推理与 UI 帧率；
  2. 或者保持同一 Bundle ID：先装 Development 包跑脚本灌入数据，再覆盖安装 Release 包（iOS 同 Bundle ID 覆盖安装会保留 `Application Support` 与 Keychain）；
  3. **提前验证**：不要等到 Day 4，需在 Day 1/Day 2 先用一条 `devicectl device copy from` 实测沙箱读写是否畅通。

### 坑 2：`LocalDiary` 仅覆盖「最近 3 个已结束自然日」，且篇间冷却 1 分钟
- **源码依据**：`clients/flutter/lib/personal/local_diary.dart`（L130–L165）中固定了 `static const days = 3`（即昨天、前天、大前天）与 `_betweenEntries = Duration(minutes: 1)`。
- **会踩的坑**：如果为了"留白"把最近三天设成无对话，日记页将完全空白；如果灌完数据没等够 3–4 分钟就截图，日记只来得及写出第一篇。
- **规避策略**：`seed.json` 必须确保 `days_ago` 为 `-3`、`-2`、`-1` 的每一天都有至少 2–3 条具体信息量的用户发言，且注入后预留约 5 分钟让 Profile 与 3 篇 Diary 全部写完。

### 坑 3：`PhotoInsight` 的权限联动、`Limited` 标签与进程内地理缓存
- **禁止灌假 `photo-index-v1.json`**：`clients/flutter/lib/ui/app.dart`（L1816–L1834）在 `_readablePhotos()` 返回空时会直接隐藏整个「照片里的你」模块；而一旦授权开启相册，`clients/flutter/lib/photos/photo_insight.dart`（L241）的 `PhotoIndexer._go()` 会将不在真实 PhotoKit `inWindow` 里的所有伪造 ID **全量删除**。
- **`limited: true` 的 UI 表现**：`clients/flutter/lib/ui/profile/profile_page.dart`（L947–L948）在 Limited 权限下会在区块右上角显示小字 `仅部分照片` / `Selected photos only`。面向 Geek 受众，这反而是**"只授最小相册权限、不交出全盘隐私"**的真实加分项，无需隐藏。
- **中英文切语言时的地理编码缓存污染**：`clients/flutter/ios/Runner/PhotoInsight.swift`（L21）在进程内存中用 `places: [String: String]` 按坐标缓存反向地理编码地名。**如果拍完中文 Space 直接在同进程内切英文 Space 重扫同一批照片，英文气泡里的地名会直接复用中文缓存**。
  - **规避策略**：中英两套切换扫描前**必须彻底杀掉 App 进程重启**；且 AirDrop 传输写好 EXIF 的测试图到测试机时，务必打开分享菜单的**「选项 → 所有照片数据（All Photos Data）」**，防止 iOS 自动剥离拍摄时间与 GPS 坐标。

### 坑 4：云端跑完 Profile 后，被引用的 `observed` 记忆会自动退场
- **源码依据**：`clients/flutter/lib/memory/local_memory_observer.dart`（L146–L159）明确实现了在云端模型就绪并发布画像后，自动将已被 Profile / Timeline 引用的 `observed` 记忆 `retireObserved` 退场。
- **会踩的坑**：如果事先在 `seed.json` 里放了一堆 `observed` 记忆，跑完真实 Profile 生成后它们全消失了，导致第 2 幕想展示"端侧自动抽取带原文引用的 observed memory + 遗忘按钮"时找不到条目。
- **规避策略**：`seed.json` 里只放长期稳定的 **explicit** 记忆（`origin: null`）。先跑完云端 Profile / Diary 生成；然后开启**飞行模式**拍摄第 1 幕离线通话（或补发一条本地离线消息），让端侧 `LocalMemoryObserver` 在空闲时**现场新鲜抽出 1–2 条 `observed` 记忆**，刚好接上第 2 幕的展示。

### 坑 5：防 "输出端 AI 味" 与 "刻意装糙的塑料感"
- **输出端也需验收**：第 2 幕占比最大的是云端模型实时产出的 Profile、Timeline 与 `ProfileRemark`。如果源对话偏抒情或自我剖析（"我是一个喜欢……的开发者"），云端模型极易总结出"你是一位热爱生活与技术的探索者"等浓重 AI 味文案。因此源对话**只提供具体事件、物品、数字、硬件型号和日常吐槽**，跑完 Profile 后要把输出文案当验收产物审查，反向微调触发 AI 味的源句子。
- **拒绝塑料假口语**：单纯靠黑名单 + "对了/哈哈" 会让人一眼看出是 AI 在扮演人类。真正的活人感来自**计划变更与拖延**（周二说修脚本，周四说算了先凑合跑着周末再弄）、**硬核技术与生活琐事混杂在同一个对话框**、以及**隐含前文的残缺指代**（"上次那个退货单号帮我翻一下"）。

---

## 4. 人设与 4 幕故事蓝图（「活生生的 Geek」中英双轨）

### 4.1 中英双轨独立人设矩阵（严禁互译）

| 维度 | 中文版（`ios-launch-zh`） | 英文版（`ios-launch-en`） |
|---|---|---|
| **活人底色** | 独立开发者 / 系统工具作者；养了一只爱趴在光猫上取暖的橘猫「大饼」；久敲代码右手腕发酸刚换了分体键盘；平时吃楼下拌面、喝浅烘手冲（胃受不了冰美式） | Seattle systems engineer / weekend tinkerer; tabby cat named Miso who sleeps on the router; mild wrist strain after switching to a split keyboard; bike commuter, likes Vietnamese iced coffee |
| **极客暗线（不生硬）** | 家里塞了台 N100 小主机跑家庭相册与自建服务，昨晚硬盘 SMART 报了个警告；想把一个开源小工具文档收尾；答应老陈周六帮忙看台二手 ThinkPad + 去本地开源小聚 | Old ThinkPad running a home server in the closet, UPS battery alert chirped last night; polishing a small CLI side project; promised Sam to grab lunch and check a local indie hardware meetup Saturday |
| **生活噪点（80% 真实感）** | 买错 2.5G 网卡忘了寄退货、物业停水通知、猫粮剩最后半袋、晚上纠结吃啥、下周出差坐早班机 | Forgot to drop off a return parcel, bike chain needs lube, dentist reschedule, debating ramen vs tacos at 10pm, early morning flight |
| **30 张脱敏相册（Vision 气泡）** | 分体键盘桌面、橘猫、小主机与网线、咖啡杯、拌面、夜跑街景、ThinkPad → 气泡：`猫 · 键盘 · 咖啡 · 电脑 · 美食 · 街景` | Split keyboard desk, tabby cat, router/cables, bike rack, coffee, ramen, cloudy street → `Cat · Keyboard · Coffee · Laptop · Bike · Food` |

### 4.2 4 幕故事联动表（`Talk → Know → Build → Act`）

> **外观与语音提示**：所有录屏与截图中的 Nova 角色统一使用当前 `dev` 分支的 **v5-1 Nova**（替换路线图旧文中提到的 Soft-vinyl Nova）。第 1 幕台词按 `HANDOFF-2026-11-29.md` D3 规避 Kokoro 词典外英文专有名词（如 `iPhone`、`GitHub`）。

| 幕次 | 场景与核心动作 | 中文台词 / 画面要点 | 英文台词 / 画面要点 |
|---|---|---|---|
| **01 · Talk**<br>`01-talk-offline` | 刚登机开启**✈ 飞行模式**，突然想起昨晚家里主机报警，离线实时语音通话（SenseVoice + MLX Qwen3.5-2B + Kokoro） | **语音**：「刚上飞机开了飞行模式，突然想起家里那台小主机昨晚硬盘报警了，帮我记一下落地先查一下，顺便说下这周末还欠了哪几件事？」<br>**回复**：1–2 句短口语，不带 Markdown，现场抽出新 `observed` 记忆 | **Voice**: `"Just switched on airplane mode for my flight. Remember my home server battery alert went off last night? Remind me to check it when I land, and what else is on my plate this weekend?"`<br>**Reply**: Concise 1–2 spoken sentences, no lists; triggers fresh `observed` memory |
| **02 · Know**<br>`02-know-memory` | 展示本机长期沉淀的私有上下文 | **同框展示**：飞行模式刚抽出的 `observed` 记忆（带原话引用与遗忘按钮）+ 两周沉淀的 Profile/Timeline（大饼、分体键盘、手腕、老陈）+「照片里的你」极客气泡云 | **Same frame**: Fresh `observed` memory from Act 1 + grounded Profile/Timeline (Miso, split keyboard, Sam, ThinkPad server) + Apple Vision "You in photos" bubbles |
| **03 · Build**<br>`03-build-sandbox` | 结合第 2 幕记忆，在内置 **Alpine Linux** 沙箱现场写代码并当场预览成品 | **指令**：「把我这两周聊到的家里主机排查项、手腕休息提醒和周六要办的事，在本地写成一个深色极客风的周末 Checklist 网页，能直接打勾、算进度，还能一键复制成 Markdown」<br>（或辅以硬件折腾账单中文 PDF） | **Prompt**: `"Pull my home server checks, wrist-break reminders, and Saturday errands from my memory, and build a dark terminal-style interactive weekend dashboard locally — checkable, works offline, exports Markdown."` |
| **04 · Act**<br>`04-act-browser-ios` | 用内置持久化 **WKWebView** 跑真实网页 + 画中画围观 + 人工接管 + 落盘系统日历 | 查周六本地开源小聚 / Meetup 时间与报名页 → 登录/提交前弹出**人工接管** → 底部弹出**「确认写入 iOS 日历」**卡片（`周六 14:30 · 查主机硬盘 & 本地开源小聚`） | Check local indie hardware meetup schedule in persistent WKWebView PiP → pause for **human takeover** on signup → **Confirm adding to iOS Calendar** sheet (`Sat 2:30 PM · Check UPS & hardware meetup`) |

### 4.3 强制去 AI 味 5 条书写红线

1. **用户侧必须是手机拇指打字感**：单条 6–25 字（英文 4–14 words），允许省略主语、少用句号、偶发口语连词（"对了""算了先不管""大概三点吧" / `gonna`、`prob`、`skip the steep ones`）。
2. **助手侧严格对齐 `feat/ios-appearance` 安静风格**：**严禁**出现「太棒了！」「很高兴能帮到你」「这是一个很不错的想法」「以下是为你整理的 3 点建议：✨」「祝你周末愉快！」、`Sure thing!`、`Here are 3 tips:` 等客服腔与 Emoji 列表；回复控制在 1–3 句干脆短话。
3. **时间戳遵循真人作息节律**：早通勤（08:10–08:50）、午休（12:15–13:10）、晚间（21:20–23:10）扎堆，中间夹杂 1–2 天完全静默的空白（注意保留 `-3, -2, -1` 三天有内容供 `LocalDiary` 生成），严禁等距均匀分布。
4. **必须包含真人的摩擦与拖延**：如买错线忘退货、说好今晚备份结果拖到周末、上一句问终端命令下一句问楼下猫砂打折。
5. **中英独立创作**：地名、食物、社交称呼、软件梗各自符合中文/北美技术圈语境，绝不逐句翻译。

---

## 5. 即插即用 Infra 设计（本周轻量化三件套 + 后续演进）

### 5.1 本周极简目录结构（私有/未追踪，不进公开 PR）

```text
demo-packs/                         # 场景素材库（相对天数，永不过期）
├── ios-launch-zh/
│   ├── seed.json                   # 对话 / 记忆 / 待办 / 相对天数 (days_ago)
│   ├── exif-plan.json              # 30 张脱敏图的目标日期与脱敏地点
│   └── photos/                     # 30 张 CC0 / 合成极客生活照
└── ios-launch-en/
    ├── seed.json
    ├── exif-plan.json
    └── photos/

scripts/seed-ios-demo.mjs           # 相对日期展开 + 去 AI 味与 Schema 校验 + devicectl 注入
scripts/prepare-demo-photos.py      # 基于 exiftool 批量写入 EXIF 时间与 GPS 坐标
```

### 5.2 `seed.json` 声明式核心结构示意

使用 `days_ago` + `clock` 代替写死日期，确保任意一天编译注入，App 里都呈现"刚刚连续用了两周的今天"：

```json
{
  "pack_id": "ios-launch-zh",
  "language": "zh",
  "span_days": 14,
  "conversations": [
    {
      "days_ago": -14,
      "clock": "08:23",
      "user": "手腕最近老酸，换了个分体键盘还在适应键位",
      "assistant": "前几天打字慢很正常，先别硬撑着调太高键程。"
    },
    {
      "days_ago": -1,
      "clock": "23:12",
      "user": "家里N100小主机刚才SMART报了个盘警告，太晚了明天再看",
      "assistant": "先记下来，明天有空第一时间看下 smartctl 报错和备份状态。"
    }
  ],
  "memories": [
    {
      "id": "mem_coffee_pref",
      "kind": "preference",
      "text": "喝浅烘手冲咖啡，不喝深烘和冰美式（胃受不了）",
      "quote": "帮我记下，我喝不了深烘和冰美式，胃受不了",
      "days_ago": -7,
      "clock": "12:18"
    }
  ],
  "life": {
    "goals": [{ "title": "周末前完成开源 CLI 工具文档收尾" }],
    "ideas": ["给分体键盘加个掌托高度对比测试", "整理 N100 家庭相册自动冷备脚本"],
    "todos": [
      { "title": "寄回买错的 2.5G 网卡", "days_ago": 0, "status": "open" },
      { "title": "周六下午和老陈看二手 ThinkPad", "days_ago": 2, "status": "open" }
    ]
  },
  "calendar_hints": [
    { "title": "牙科复诊改约确认", "days_ago": -2, "clock": "10:00" },
    { "title": "周六本地开源小聚", "days_ago": 2, "clock": "15:00" }
  ]
}
```

### 5.3 真机即插即用 SOP（6 步）

1. **准备脱敏相册（首次一次）**：运行 `prepare-demo-photos.py` 用 `exiftool` 为 30 张极客生活照写入过去 30 天时间与地点 → AirDrop（务必开启「所有照片数据」）到测试机并归入专用相册 `NovaDemoPhotos`。
2. **建空 Space & 杀进程**：在测试机 App 内**新建一个空的 Standalone Space**（如 `Demo ZH`），读取或记录其 `spaceId`，然后**彻底杀掉 App 进程**。
3. **一键编译并灌入**：运行 `node scripts/seed-ios-demo.mjs --pack demo-packs/ios-launch-zh --device <UDID> --space-id <spaceId>`（脚本自动执行去 AI 味校验、Schema 校验、`days_ago` 时间展开，并通过 `xcrun devicectl` 写入目标 Space 目录）。
4. **授有限照片与运行真引擎**：打开 App 进入该 Space → 授予「**选定照片（Limited）**」仅勾选 `NovaDemoPhotos` 的 30 张图 → 确认云端支持模型就绪，触发 `ProfileAgent` + `LocalDiary` + `PhotoIndexer` 真实跑一遍（约等待 4–5 分钟让近 3 天日记全部落地）。
5. **验收与微调**：检查 Profile、Timeline、日记、`ProfileRemark` 与「照片里的你」气泡文案；确认无 AI 味与穿帮引用后，在 `Demo` 系统日历补齐 2 条日程。
6. **拍摄 & 切换双语**：开启**飞行模式**完成 01 → 02 → 03 → 04 录屏与截图；切另一语言时，先**彻底杀掉 App 进程**清掉 `PhotoInsight.swift` 的地理名称内存缓存，切系统语言并新建 `Demo EN` Space 重复第 3–5 步即可。

### 5.4 发版后演进路径（不阻塞本周）

- **团队免 Xcode 一键重置**：复刻 `clients/flutter/lib/agent_core/dev_key_seed.dart` 的模式，新增 `--dart-define=NOVA_DEMO_SEED=true` 开关的内置 Seeder，支持在内部开发包里一键创建隔离 Demo Space；同时在 `clients/flutter/tool/ios/archive_testflight.sh` 中加硬拦截，确保 Release / TestFlight 归档包绝不允许开启。
- **一鱼两吃做黄金回归集**：这批 `seed.json` 与脱敏语料可直接复用于 `ProfileAgent`、`LocalMemoryObserver` 与 `LocalDiary` 的端到端质量回归测试，长期监控提示词改动是否引入客服腔或引用漂移。

---

## 6. 合规与安全红线（对照 `AGENTS.md`）

- `demo-packs/`、原始测试照片、以及本规划/Handoff 文档**均不进入公开 PR**；提交 PR 前检查 `git status` 与公共祖先链（`v1.0.0dev`）。
- 语料中严禁出现公司内部员工姓名、租户标识、内网域名、内部接口或未授权角色资产；所有角色素材统一使用已审批的 **v5-1 Nova**。
- 最终输出的 8 张展示截图、横幅拼图（`story-loop.{light,dark}.webp`）等公开媒体，须将路径与 SHA-256 逐一登记至 `docs/ASSET_PUBLICATION.md`。

---

## 7. Handoff（交接状态、Opus 二审入口与下一步执行清单）

### 7.1 当前状态
- 已完成客户端与 iOS 原生代码全链路存储拓扑核查（对话、本地记忆、Life、Profile/Keychain、LocalDiary、Apple Vision 相册、EventKit 日历），并完成第一轮自检 Challenge。
- 尚未创建或修改任何脚本、Seed JSON 或 App 源码；本文件 `IOS_DEMO_DATA_PLAN.md` 为当前唯一产出交接物。

### 7.2 Opus 独立 Challenge 交接（本机登录阻塞说明）
- 本轮曾尝试调用本机 `claude -p --model opus --permission-mode plan` 做只读交叉 Challenge，因本机 CLI 返回 `Not logged in · Please run /login` 未能完成。
- 在终端完成 `claude /login` 后，可直接运行以下只读命令让 Opus 对照本仓库真实代码做二审：

```bash
claude -p --model opus --permission-mode plan \
  --allowedTools "Read,Grep,Glob" --no-session-persistence \
  "请阅读 IOS_DEMO_DATA_PLAN.md 与 IOS_LAUNCH_ROADMAP.md，并对照 clients/flutter/lib/ 和 clients/flutter/ios/Runner/ 源码重点 challenge：(1) devicectl 写入 appDataContainer 在当前工程签名配置下的可执行性；(2) ProfileAgent 触发的 consent/budget/最小证据门槛边界条件；(3) 第 4 节中英极客人设与台词是否仍有塑料感或 AI 味；(4) Day 4 双语 4 幕拍摄的时间预算与潜在翻车点。"
```

### 7.3 下一步执行清单（按优先级排序）

- [ ] **P1 · 验证沙箱写入通道（5 分钟，Day 1–Day 2 完成）**：用当前真机开发包实测 `xcrun devicectl device copy from/to --domain-type appDataContainer`，确认 `get-task-allow` 与 Space 目录可写，以及覆盖安装 Release 包后数据保留情况。
- [ ] **P2 · 编写并人工审阅双语 `seed.json`（先文字、后脚本）**：分别创作 `demo-packs/ios-launch-zh/seed.json` 与 `demo-packs/ios-launch-en/seed.json`（各 14 天、确保 `-3/-2/-1` 天日记材料充足），人工通读确认具备"活生生的 Geek"质感后再写工具。
- [ ] **P3 · 落地轻量注入脚本与 30 张脱敏照片**：实现 `scripts/seed-ios-demo.mjs` 与 `scripts/prepare-demo-photos.py`，整理 30 张 CC0/合成极客生活图并校验 EXIF。
- [ ] **P4 · Day 3 候选包全链路 Dry-Run**：在 Day 3 提交 TestFlight 前的同源真机包上跑通一次完整灌入 + 云端 Profile/Diary + Vision 扫图，提前锁死第 2 幕输出文案与气泡分布，保证 Day 4 一次拍过。
