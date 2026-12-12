# 手机原始输入同步到电脑：`sources` 日志

## 决定

- **取代 D10「本机原文不出本机」**。手机把三类原文经 Space 的加密 `sources` 日志同步给 Space 里的电脑，由后台工作的 owner（D14）整理：
  - 对话里你说的话；
  - 日历事件和提醒事项；
  - 相册的每日摘要（只有文字，照片像素和照片本身不同步）。
- **同步即同意**。电脑收到原料后用自己当前的模型处理，不要求和手机用的服务商一致，电脑换模型也不需要重新授权。
- 记忆、日记、待办已经经账本同步，不再从 `sources` 重复发送。
- 结果回传走另一条 `derived` 日志（Phase 3），按 D13 只带展示摘要和出处 id，不带原文引文。

## 日志

`sources` 和 `derived` 是 Space 的两条新日志，和 `conversations`、`work` 等一样在设备上加密（12 §2.1），hub 只看得到类别、大小和时间。三处名单一起改：

- hub：`relay/src/protocol.ts` 的 `LOG_NAMES`；
- 电脑：`runtime/src/ledger-v2/space-sync.ts` 的 `HUB_LOGS`；
- 手机：`clients/flutter/lib/sync/space_sync.dart` 的 `SpaceSync.hubLogs`。

发布顺序是先 relay，再电脑，最后手机。还没升级的 hub 对这两条日志回 `invalid_log`：两端都把它当成「这项功能暂不可用」，不算这一轮同步失败（电脑的 `SpaceLogs` 不记进 `lastError`，`eraseHub` 跳过它们）。

## Op

手机写，电脑读。每个 op 带 `id`（uuid）和 `type`，以及日志引擎加的 `n`、`at`。

| type | 字段 | 说明 |
|---|---|---|
| `source.grant` | `source_id, revision` | `source_id` 是 `chat`、`calendar` 或 `photos` 加 `-<epoch>`。同步即同意，grant 总是同时允许上传和处理。 |
| `source.fact` | `source_id, grant_revision, resource_id, source_version, source_kind, group?, text, relation, occurred_at, fetched_at?, event_at?` | `source_kind` 为 `im`、`calendar` 或 `photo`；`resource_id` 是手机的 evidence id；`source_version` 是 sha256(text) 的前 16 位；`text` 最长 4000 字；`relation` 为 `self` 或 `unknown`。`occurred_at = min(created_at, now)`，未来事件的真实时间放 `event_at`。 |
| `source.delete_fact` | `source_id, resource_id` | 手机上这条没了（仍在窗口内但这次读不到）。 |
| `source.delete_source` | `source_id` | 关掉这个来源。之后同一个 `source_id` 不能再用，重新打开要换新的 epoch。 |

## 电脑上怎么处理

`runtime/src/ledger-v2/sources-log.ts` 的 `SourcesLogModel` 只读：

- 跳过本机写的 op，其余按发送设备分组，一组一次交给 `PersonalAgentHost.receiveSourceInputs`，在记忆账本里一次事务写完（`space_source_inputs`）。
- 账本按 op id 记回执，重放同一个 op 不会重复写入。账本拒收的 op（过期的 grant、已删来源的 fact、格式不对）记一条诊断后跳过；记忆没打开时整轮回滚，下一轮重试。
- 每条 fact 是一条 `untrusted_external` 证据，`source_metadata.provider` 为 `nova_phone`，`chat_id` 为 `group`；`relation:'self'` 的发送者和接收者都记成 `self`，所以画像把它当本人说的话。
- 同一个 `resource_id` 来了新版本，或收到 `delete_fact`：旧证据的推断失效，原文清空。
- 成员被移除后，电脑删掉它发来的全部来源（`space_source_forget_sender`）。

## 保留期

- 手机只发最近 30 天的内容；电脑上的证据保留到取得时间后 30 天，到期清掉原文。
- 回执保留 31 天，每个发送设备最多 10000 条未过期回执。
- 电脑写的快照只带 30 天内仍有效的 fact（连同 op id），新设备恢复快照时重新灌入，靠回执去重。
- hub 只接受自报 `x-nova-device-kind: desktop` 的设备写 `sources` 快照（连同按 cursor 删历史），其他设备回 403 `snapshot_not_allowed`，挡住旧版手机写空快照。客户端收到后记一行日志、本进程内不再尝试压缩这条日志，同步照常。
- 快照（`format: 2`）带 `complete`、写入时的保留截止 `cutoff` 和条目数 `entries`。离线期间 hub 把删除压缩掉的电脑从快照恢复时，先把快照全部灌入（分片），再做差集：本机有、完整快照里没有的来源发 `delete_source`，没有的 fact 只要比 `cutoff` 新就发 `delete_fact`（比它旧的只是过期）。效果与收到手机的删除一样，证据撤回、从 Timeline 撤下。
- 快照不认识的格式、`complete` 不为真、缺字段或条目不对、条目数对不上时不做差集，一条也不删，记 `[sources] reconcile_skipped reason=unknown_format|partial|malformed|truncated`；本机原有的条目记在不发布的 `held` 里（自己的快照不带，防止已删原文回到 hub），等下一份完整快照再对。
- 本机状态可能缺 fact 的电脑（从不完整快照恢复，或状态来自这个格式之前）在 31 天内写的快照标 `complete: false`。grant 不会过期，所以它之后的快照一直标 `sources_complete: false`（直到从一份来源齐全的快照恢复），收到的电脑不按缺来源发 `delete_source`。
- 差集对的是快照写入时的内容，不按本机时钟再裁剪；恢复过快照的电脑之后写的 `cutoff` 不早于那份快照的。恢复开始前就把快照条目记进本机状态，中途失败后从更新的快照重试时也能删掉第一次已灌入的条目。

## 处理授权

`space-source` 来源的处理授权记的是电脑收到 grant 时的模型。同步即同意（12-11）：`allowsProcessing` 对这类来源放宽，只要授权没被撤回（`extraction_provider` 不为空），电脑当前用的任何模型都可以做 extraction，也可以在对话和定时任务里读原文（含经 `source_read` 回给手机）。embedding 不放宽。手机撤回处理授权后两者一起失效。连接器来源的规则不变，仍然要求授权里写的模型。
