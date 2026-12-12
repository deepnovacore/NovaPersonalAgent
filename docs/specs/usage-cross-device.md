# 用量与费用：手机与电脑打通

12-12 定稿。两端各记各的账，彼此看不到，价格表也各写一份。这一版让任一端都能看到「这个月一共花了多少」，并把两份价格表对齐。

## 1. 原则

- 每台设备只记自己发出的调用，用自己的价格表算好金额。手机经 peerTools 让电脑干活时，模型是电脑调的，只记在电脑上，所以合并后不会重复。
- 只同步每月汇总，不同步明细。逐次调用、提示词、对话内容都不离开本机。
- 计量是旁路：发布失败、对方版本旧、数据不合法，都只是合并视图里少一台设备，不影响本机记账和主功能。
- 体验码和端侧调用两端本来就不记。
- 人民币和美元分开相加，不换算汇率。

## 2. 通道：设置日志 `device.<id>.usage`

和 `device.<id>.push` 一样，是每台设备只写自己的键。设置日志端到端加密；对方离线时，仍能看到上次同步的值。不认识这个键的旧版本会把它当作无效操作丢弃。

```json
{
  "v": 1,
  "updatedAt": "2026-12-12T10:00:00.000Z",
  "priceDate": "2026-12-11",
  "months": [
    {
      "month": "2026-12",
      "cny": 12.3456, "usd": 0.1, "calls": 120, "unpriced": 3,
      "vendors": [
        {"id": "deepseek", "cny": 4.1, "usd": 0, "calls": 80, "unpriced": 0,
         "models": [{"id": "deepseek-flash", "cny": 4.1, "usd": 0, "calls": 80, "unpriced": 0}]}
      ],
      "features": [{"id": "chat", "cny": 4.1, "usd": 0, "calls": 80, "unpriced": 0}]
    }
  ]
}
```

校验（两端必须一致，任何一条不满足就整份丢弃）：

- `v` 为 1；`updatedAt`、`priceDate` 是不超过 40 字符的字符串，`updatedAt` 必须能解析成时间。
- `months` 最多 3 个，按月份从新到旧排列；`month` 匹配 `^\d{4}-(0[1-9]|1[0-2])$`，不能重复。
- 金额是有限且非负的数字。次数是非负整数（`3.0` 也算），不超过 2^53−1。
- `id` 是 1–128 字符的字符串。每月最多 40 个 `vendors`，每个厂商最多 20 个 `models`，最多 12 个 `features`。
- 只有厂商行可以带 `models`，而且必须是对象数组（可以为空或省略）；功能行和型号行带 `models` 视为无效。
- 不认识的功能 id 照收，界面上归到「其他」。
- 整份 JSON 序列化后不超过 8192 字节。

发布：

- 由本地账本算出当月和前两个自然月（按设备本地时间），更早的不发。三个月都发，没有调用的月份发零值（`vendors`、`features` 为空）；汇总里没有的月份（窗口外或因 8 KB 被裁掉）读取方一律视为「该月未同步」，不按自己的时钟推算。金额保留 6 位小数，超过 128 字符的 id 截断。
- 本地账本读取失败时这一轮不发布，以免用不完整的数据覆盖已有汇总。手机上，日志里已有调用的月份若本机读不出或读成零（文件丢失），沿用已发布的值；只有用户清空记录后才发零值。清空会在账本目录留下 `share.cleared` 标记，直到汇总发布（或日志已是清空后的样子）才删除，所以清空后马上重启也照样发出零值。
- 发布在后台计算，不拖慢同步。节流以日志里上次写入的 `updatedAt` 为准，重启后照样生效。
- 内容变了才写，距上次写入不到 30 分钟时延后再写。内容没变时每 12 小时重写一次 `updatedAt`，让在线的设备不会被对方标成「超过一天没同步」。
- 超过 8 KB 时，先去掉各厂商的 `models`，再去掉最旧的月份。

## 3. 统一口径

厂商 id：

| id | 包含 |
|---|---|
| `deepseek` | DeepSeek（含账户预设） |
| `qwen` | 百炼、DashScope、百炼 Coding |
| `volcengine` | 方舟、方舟 Coding、豆包语音 |
| `moonshot` | Kimi 国内、国际、Kimi Coding |
| `zhipu` | 智谱、Z.ai、智谱 Coding |
| `minimax` | MiniMax 国内、国际 |
| `agnes` | Agnes AI |

`openai`、`gemini`、`anthropic`、`openrouter`、`stepfun`、`siliconflow`、`xai`、`mistral`、`groq`、`together`、`elevenlabs`、`hunyuan`、`qianfan` 用同名 id。自定义服务记为 `custom:<host>`；不知道 host 时记为 `custom`。电脑上外部 agent 的用量（`codex`、`acp`）没有计价，不放进汇总。

功能 id：

| id | 显示 | 手机 | 电脑 |
|---|---|---|---|
| `chat` | 对话 | chat | conversation, agent, vision |
| `call` | 语音通话 | call | voice |
| `speech` | 听写与朗读 | dictation, readAloud | — |
| `memory` | 画像与记忆 | profile, diary | profile, timeline, digest, embedding, recall, memory, compression, understanding, context, verification |
| `background` | 定时与后台 | — | scheduled, proactivity, news, source_processing |
| `other` | 其他 | probe, other | other, legacy |

## 4. 价格表对齐

- 两端价格日期统一为 2026-12-11。
- [`fixtures/usage-price-cases.json`](fixtures/usage-price-cases.json) 是共用样例：`runtime/test` 和 `clients/flutter/test` 各自读它，用自己的价格表算出同样的金额。哪一端改了价格，就同时改样例，让另一端的测试失败、跟着改。
- 规则要一致的几处：
  - DeepSeek 北京时间工作日 9–12、14–18 是高峰价，其余半价。
  - qwen-plus 按思考或非思考计输出价：显式开启思考，或返回了推理 token，都算思考。缓存命中按输入价的 20% 计。
  - qwen3.7-plus 官网没有缓存价，缓存命中按输入价计。
  - 实时语音的缓存命中：Qwen 不支持缓存，有缓存的调用不定价；其他家按全价计，略微高估。
  - SiliconFlow 合成按 UTF-8 字节计价，Groq 识别每次至少按 10 秒计。
  - 缓存命中数大于输入 token 数的报告不定价。
  - 套餐（coding plan）计入次数，不计价，也不算「未定价」。远端自定义网关计入次数，算「未定价」。
  - 本机、局域网地址（loopback、10/8、172.16/12、192.168/16、169.254/16、`.local`、IPv6 内网与链路本地）上的模型和端侧模型一样，不进汇总。
  - 官网已下架的模型用 OpenRouter 的美元价兜底。

## 5. 界面

两端用量页顶部加「全部设备 / 本机 / 其他设备名」切换。只有本机有数据时不出现切换。

- **全部设备**：总额是各设备之和，并按设备列出各自金额；厂商、功能行标出来自哪台设备。
- **其他设备**：只读，只显示到厂商、型号、功能的汇总，没有逐次调用和导出。
- **同步时间**：显示「x 分钟前同步」，超过 24 小时用琥珀色提示，说明那段时间的花费还没算进来。
- 设备已经加入 Space、但没有发布用量（旧版本），列为「未开启用量记录」。已移出 Space 的设备不显示。

## 6. 已知限制

- 电脑账本原来只有累计数，按月汇总从升级后开始累计；升级前的花费只在累计里。
- 设置日志会为每次写入留一条记录，所以最多 30 分钟写一次，空闲时每天两次。
- 设置快照恢复时不逐键核对写入者，和 `device.<id>`、`.push` 一样。Space 成员都是同一用户的设备，暂不处理。
- Gemini Live 只回报总 token 数、不分模态，按模态计价的 Live 调用记为「未定价」。
