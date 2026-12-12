# 主动消息仲裁：PC 与 Android 并存

## 背景

主动消息的仲裁现在全在 TS runtime 的 `PersonalAgentHost` 里：分档、三个时段（早间、13:30、晚间）的汇总、早晚报、模型发现、去重、反馈降级和唯一出口。只有桌面端（NearSide.app、nearside-server）会跑。手机只投递自己产生的定时任务结果、委派任务结果和代打电话结果。

目标：Android 成为 Space 的后台 owner 时，自己跑完整仲裁，行为和 PC 一致；PC 是 owner 时什么都不变。iOS 不跑仲裁。

## 已拍板（12-09）

1. 要支持只有 Android、没有 PC 的用户，Android 跑**完整**仲裁，不做精简版。前提是用户把电池策略设成「无限制」，由系统负责引导。
2. 不做时段级的自动接手。仲裁者就是现有的 `all` owner：手动指定，或者原设备 2 天没有心跳才换人。笔记本合盖错过的时段不补。
3. Android 发出的主动消息不推送给 iOS。
4. iOS 维持现状，不跑仲裁。

## 现状要点（已核对代码）

- **owner 规则两端已经对称实现**：`clients/flutter/lib/sync/background_owner.dart` 和 `runtime/src/ledger-v2/background-owner.ts`。`auto` 模式优先选桌面；每台设备从 hub 数据算出同一个结果；`OFFLINE_GRACE` 为 30 分钟。手机当 owner 时已经在本地跑新闻、日记、画像和定时任务（`BackgroundGate.allows(BackgroundWork.all)`）。
- **work log 两端对称**：`work_log.dart` 和 `ledger-v2/work-log.ts`（16-work-log-spec）。每个 key 按 hub 顺序，第一个认领的设备胜出。定时任务槽位已经用 `schedule.claim` 防重。key 只允许 `[A-Za-z0-9_.:-]`。
- **跨端同步的部分**：chat:main 里的消息、主动消息信封、点赞/点踩，经 conversations 日志同步（`personal-agent/conversation-sync.ts`）；简报和发现的设置经 settings-sync 同步。`feedbackSignals` 主要读 chat:main 的反馈。
- **只存在本机的部分**：feed、`dedupe`（含时段认领 `digest:<时区>:<日期>:<时段>`）、`proactive_said`、`brief_runs`、`arbitration_resets`，都在各自 host 的 PersonalStore 里。
- **手机已有的数据源**：飞书连接器（`connectors/feishu/`）、时间线（`context/timeline_brief.dart` 照桌面规则写）、本地记忆、画像、新闻、待办。
- **Android 后台能力**：JobScheduler 每 15 分钟一次的周期任务；精确闹钟 `setExactAndAllowWhileIdle`（提醒已在用）；无头 Flutter 引擎 `novaScheduleMain` 每次上限 8 分钟。`PhoneBridge.kt` 已经能读 `isIgnoringBatteryOptimizations`。
- **iOS**：`BGAppRefreshTask` 由系统决定触发时机，每次约 25 秒，不能保证准点。
- **两端共用测试用例的先例**：`tests/fixtures/realtime/session/v1/*`（`voice_shared_contract_test.dart`）。

### 现存问题（12-09 已复现）

`scheduledTick` 里的发现、汇总和早晚报都没有按 `backgroundAllowed('all')` 门控，相关设置又是跨端同步的。最小复现：两个 host，一个 `backgroundAllowed` 恒为 true，一个恒为 false，各放一条 digest 档事项，时钟拨到 08:30。结果两个 host 都发出了「今日前瞻」和各自的汇总；`backgroundAllowed('all')` 只被新闻和定时任务问到。所以同一个 Space 里有两台桌面时，每个时段会各发一份，两份都进同步的 chat:main。

当前测试环境没有踩到：NearSide.app 的设备 id 不在 nearside-server 那个 Space 的成员里，两边各自是单成员。两台 Mac，或者 App 和 server 作为两个成员加入同一个 Space 时，才会出现。这个问题由下面第 1 阶段修掉。

## 方案

### 1. 谁来仲裁

同一时刻每个 Space 只有一个仲裁者，就是 `all` 的 owner。

- PC 端：`scheduledTick` 开头检查 `backgroundAllowed('all')`，不是 owner 就跳过发现、时段汇总、早晚报和目标跟进。只有一台设备的 Space 和纯本地 Space 照旧，什么都允许。
- Android 端：`BackgroundGate.allows(BackgroundWork.all)` 为真时才跑仲裁。
- iOS 端：永远不跑。iOS 被选成 owner 时（没有桌面，也没有 Android），主动消息就不发，和现在一样。

### 2. 防止重复说：时段认领进 work log

换 owner 时最多有 `OFFLINE_GRACE`（30 分钟）的重叠，单靠 owner 规则挡不住，所以每个时段再认领一次：

- 新增 op `proactive.claim {slot, at}`。`slot` 取 `digest.morning`、`digest.afternoon`、`digest.evening`，`at` 是该时段的 UTC 时刻（ISO，与 `schedule.claim` 同一种写法），key 为 `proactive:<slot>|<at>`。用 UTC 时刻而不用时区名，是因为时区名里有 `/`，不符合 key 的字符集。
- 早晚报跟随所在时段的认领，不单独认领。
- 结果为 `won` 才发；`pending` 时等下一次 tick；`lost` 就把本机的时段标记为已认领，不发。
- 纯本地 Space 和只有一台设备的 Space 不写 work log，仍用本地 `dedupe`。
- 两端 work log 模型同步加这个 op，规则走 16-work-log-spec 现有的「第一个认领的胜出」。

> 也可以复用 `schedule.claim`，用保留的 schedule id 来认领，这样不用新增 op；代价是定时任务那条路径要认得并忽略这些 id。倾向新增 op，语义更清楚。

### 3. 「已经说过」改成从 chat:main 推导

新 owner 接手时，本机没有对方的 `proactive_said`。把判断「已经说过」需要的信息放进信封，跨端就能推导出来：

- 信封新增两个可选字段：`dedupe_key`（原来写进 `dedupe` 的那个 key）和 `subject_key`（加上 `evidence_refs` 的前几项，供 `overlaps` 使用）。
- 仲裁时，把 chat:main 里 24 小时内（`COVERAGE_WINDOW_MS`）带这些字段的主动消息也算作「已经说过」，与本机记录取并集。
- 两端的信封解析都是严格校验的，需要同时升级。beta 阶段直接改格式，不做兼容。

feed（待说的候选事项）不迁移，新 owner 从空的候选池开始。换 owner 是低频路径，够用就行。

### 4. 规则不漂移

- **一比一移植纯规则**到 `clients/flutter/lib/conversation/proactive/`，文件头沿用「Mirrors runtime/src/personal-agent/…」的惯例：
  - `arbitration.ts`：分档、时段、分组、避开对话、反馈降级、清理
  - `daily-brief.ts`：时段、静默时段、早晚报落在哪个时段
  - `deadline-triage.ts`、`timeline-digest.ts`、`goal-checkin.ts`、`discovery-window.ts`
  - 常量（`DIGEST_MIDDAY`、`DIGEST_MAX_ITEMS`、各个窗口时长）两端保持同名同值
- **共享测试用例**放在 `tests/fixtures/proactive/v1/<case>/{input,expected}.json`，vitest 和 flutter test 都跑。至少覆盖：
  - `decideTier`：每条规则命中一次，加上降级
  - `dueDigestSlots`：静默时段、跨午夜、错过窗口、夏令时
  - `digestGroups`：传递式合并、上限截断、排序
  - `feedbackSignals` 和 `downgradedClasses`：重置、窗口、正向反馈恢复
  - `conversing`、`avoidsConversation`
  - 信封新字段的往返（TS 序列化，Dart 解析，再序列化回 TS）
- **提示词**：简报、发现、目标跟进的提示词移到一份共享文本，两端在构建时读取，避免各抄一份；做不到的地方，用测试比对两端文本的哈希。
- CI 规则：改了任意一端的规则文件，另一端的共享用例必须同时通过。

### 5. Android 仲裁主流程

- 新建 `ProactiveArbiter`，挂在 `LifeHost` 下，状态（feed、本地已认领时段、`brief_runs`、重置记录）存在 Space 目录，和其他本地状态放在一起。
- **唤醒**：
  - 每个时段到点用精确闹钟唤醒，复用 `NovaReminders` 的精确闹钟权限流程，唤醒后进 `novaScheduleMain`；
  - 模型发现跟着现有每 15 分钟一次的周期任务跑，间隔沿用 `discovery_interval_minutes`；
  - 无头引擎 8 分钟的上限足够：简报的模型调用最多 30 秒，时段等待数据源最多 5 分钟（`SOURCES_HOLD_MS`）。
- **电池策略**：Android 成为 `all` owner、并且打开了主动消息时，检测 `isIgnoringBatteryOptimizations`。没开就在设备页和主动消息设置里提示一次，并给出一键跳转。不开也照样跑，只是可能延迟，状态里写明原因码 `battery_restricted`。
- **送达**：写入 chat:main（带信封），同时发本地通知；其他设备通过对话同步看到，不发 hub 推送。
- **模型提供方失败**只影响对应功能：简报或发现报告不可用，加原因码，下一次 tick 重试，不影响 App 和其他后台工作。

### 6. 每日上限与时段

时段和每日上限算在认领到该时段的设备头上。三个时段互相独立地认领，每个时段最多 `DIGEST_MAX_ITEMS` 条，所以每日总量天然有上限，不需要跨设备累计。`now` 档的即时消息只由当前 owner 产生，避开对话的判断读同步的 chat:main，两端结果一致。

## 分阶段

> 12-09 进展：第 1 阶段的 owner 门控已在 `fix/proactive-owner-gate`（e7dee4f84）实现，未合入 dev。中途接手时，用同步信封里已有的 `group` 字段认定前任已发的时段和早报，没有新增 op。仍未覆盖的只有「旧 owner 断网、30 分钟宽限内与新 owner 同时在跑」这一种情况；12-09 拍板不加 work log 认领，接受这个低频重叠。下文第 2 节和第 1 阶段里的 `proactive.claim` 作废。

1. **PC 修复（不依赖 Android）**：`scheduledTick` 按 owner 门控；新增 `proactive.claim`，两端 work log 模型都要加；信封加 `dedupe_key` 和 `subject_key`，「已经说过」从 chat:main 推导。验收：两台桌面加一部手机同在一个 Space，13:30 只出一份汇总；手动把 owner 切到另一台桌面，同一时段不重复。
2. **Dart 规则移植**：纯规则和常量移植过去，共享用例两端都通过。
3. **Android 仲裁主流程**：三个时段的汇总、早晚报、闹钟唤醒、电池策略引导、送达。验收：只有一部 Android 的 Space，电池设为无限制、锁屏放一晚，第二天早间汇总和早报准时到。
4. **Android 补齐其余**：模型发现、目标提议和跟进、截止事项分诊。

## 待定

1. 用户把主动消息的主通道设成飞书时，Android 要不要也发到飞书？建议第一版只发 NearSide，飞书后补。
2. 时段认领新增 `proactive.claim`，还是复用 `schedule.claim`（见第 2 节）。
