# 委派任务与定时任务的沙盒：设计

## Context

手机（或另一台设备）派给电脑的任务，以前只靠工具调用层的审批来限制权限。`auto` 模式下普通命令不弹卡，可一旦运行，就能读写用户能碰到的任何地方，比如 `cat ~/.ssh/...`、写项目外的文件。定时任务则完全没有文件和 shell 工具，也就谈不上有自己的文件夹。

目标是参考 Codex CLI 的 `workspace-write` + `on-request` 和 Claude Code 的 sandbox，在不增加卡片的前提下，把“能碰什么”交给操作系统来约束。

已拍板（12-09）：
- 默认 workspace-write 挂载：命令在沙盒里运行，只能写工作区。普通命令不弹卡，危险命令照旧弹卡。
- 越界走申请：`shell_execute` 带 `escalate`（理由）时，在沙盒外运行，必须经过关键审批卡。写工作区外的文件（`file_write` / `file_edit`）本来就会弹关键卡，保持不变。
- 网络默认放开（npm install、git pull 要用）。收紧网络作为以后的选项。
- 只作用于**其他设备派来的任务**和**定时任务**。用户在电脑上自己开的 Build 保持原样。
- 每个定时任务有自己的文件夹，开放文件工具和沙盒内的 shell。要审批的操作一律拒绝。

## 现状（已核对代码）

- 委派任务：`SpaceTasks.#start`（`runtime/src/personal-agent/space-tasks.ts`）→ `BuildTaskExecutor`（`space-task-executor.ts`）→ `host.beginSpaceBuild`（`host.ts`）。它跑一个 Build，cwd 是工作区：默认 `~/.nova-personal-agent/workspaces/default`，具名工作区为 `workspaces/<slug>-<id>`。工作区**按名字共享**，不是每个任务一个目录。
- 审批：`task.mode` 有三档，每一步都会重新读取。`auto` 只有关键步骤才问；`confirm` 每步都问；`read_only` 以前一律拒绝，连 `ls` 也拒。关键步骤由 `spaceCritical`（`workbench-runtime.ts`）判定：rm、sudo、改写 git 历史，以及路径在项目外。
- 定时任务：`kind:'schedule'` 对话，工具由 `restrictedToolView('scheduled')`（`run-policy.ts`）过滤，只有 App 上下文、记忆和只读搜索。
- 以前唯一的 OS 沙盒在 Codex 自己的 launch profile 里，Build 用不到。

## 方案

### 沙盒（macOS seatbelt）

`runtime/src/personal-agent/space-sandbox.ts` 负责生成 profile；`local-shell.ts` 在 darwin 上把 zsh 改成 `/usr/bin/sandbox-exec -p <profile> /bin/zsh …` 来启动。`sandbox-exec` 会原地 exec 成 zsh，pid 和进程组都不变，原有的进程树管理（超时、取消、重启后清理）照常工作。

Profile 的规则按顺序如下（后出现的规则优先）：

1. `(allow default)`，然后 `(deny file-write*)`。
2. 允许写入：工作区、临时目录（`$TMPDIR`、`/private/tmp`、`/private/var/tmp`）、具名的包管理缓存（`~/.npm`、`~/.cache`、`~/.pnpm-store`、`~/.yarn`、`~/.bun/install/cache`、`~/.cargo/registry`、`~/go/pkg/mod`，以及 `~/Library/Caches` 下的 pnpm、Yarn、pip、go-build、node-gyp、ms-playwright、Homebrew、CocoaPods、org.swift.swiftpm），以及 `/dev`。`~/Library/Caches` 的其余部分不可写，包括其他应用和本机的 `nova-builds`。
3. 禁止读写敏感目录：`~/.ssh`、`~/.aws`、`~/.gnupg`、`~/.kube`、`~/.docker`、`~/.config/gh`、`~/.config/gcloud`、`~/.netrc`、`~/.git-credentials`、`~/Library/Keychains`，以及 NearSide 自己的数据：`~/.nova-personal-agent`、`~/.nova-audio-agent`、`~/.nearside-server`，桌面端的 `~/Library/Application Support/{Nova Personal Agent, @nova-personal-agent/desktop, Nova Audio Agent Ambient Orb, @nova-audio-agent/ambient-orb}`，以及 runtime 实际使用的数据根目录 `dirname(host.options.path)`（用 `--home` 或自定义 dataDir 时会移走）。如果数据根目录就是家目录或在它之上，就不加这一条，由上面这些具名目录兜底。
4. 工作区重新放开：可读；workspace-write 下也可写。工作区本身就在 NearSide 数据目录下，所以这一步不能省。
5. 只读模式：没有缓存目录。工作区最后再拒写一次，这样即使工作区恰好位于临时目录里，也仍然不可写。

运行结果里会多一个 `sandbox` 字段，取值为 `project_write`、`read_only` 或 `unavailable`。

### 三档任务模式

| 模式 | 普通命令 | 危险命令 / 越界申请 / 写工作区外 | 沙盒 |
|---|---|---|---|
| `auto`（默认） | 不弹卡 | 关键卡 | workspace-write |
| `confirm` | 每步弹卡（可“这个任务里都允许”） | 关键卡 | workspace-write |
| `read_only` | shell 不弹卡，直接跑 | 一律拒绝（危险命令仍然走 `ask`，由 SpaceTasks 拒绝） | 只读 |

- `read_only` 通过 `TaskRunInput.readOnly()` 逐步传给 Build（`host.spaceBuildReadOnly`）。只有**普通**命令能进只读沙盒、跳过审批直接运行。危险命令（`spaceCritical`）照常走 `ask`，由 read_only 拒绝：只读沙盒仍有网络、临时目录也可写，`git push --force` 或 `sudo` 这类命令它挡不住。其他写操作和越界申请仍由 `approve` 拒绝。
- 命令的 `cwd` 在工作区外不再算关键步骤，因为在沙盒里它照样只能写工作区。只有越界申请或没有沙盒时，才按原规则判为关键。
- 越界申请的卡片标题是“在沙盒外运行命令”，详情里附上模型给出的理由。

### 定时任务各自的文件夹

- 路径为 `<数据目录>/schedules/<schedule_id>/`（`scheduled-local-tools.ts`）。id 不是简单字符时改用哈希，权限为 0700。
- 定时运行能看到 `file_read`、`file_write`、`file_edit`，以及 `shell_execute`（只在 macOS 上开放，因为没有沙盒就没有无人值守的 shell）。描述里都写明：只在自己的文件夹里工作。
- 这些工具只在 `scheduledContext` 下编译进核心工具集（`compileToolSchema` 的 `scheduledLocalTools`，绑定为 `schedule.local.<name>`）。provider 的工具视图仍然必须是核心工具集的子集；`restrictedToolView` 只放行带这个绑定的同名工具，再由 `ScheduledToolRuntime` 执行。
- 由于没有人能审批，下面这些情况直接拒绝，并把拒绝码作为工具结果返回：
  - 文件路径或 cwd 越出文件夹：`outside_schedule_folder`
  - 危险命令：`dangerous_command_unattended`
  - 越界申请：`escalation_unattended`
  - 没有沙盒：`sandbox_unavailable`
- 提示词（`cascaded-text-provider.ts` 的 `scheduledTaskInstructions`）改为说明有自己的文件夹，被拒绝的调用不要重试。
- 在 Space 里，定时任务由抢到时段的那台电脑执行，文件夹也在那台电脑上，不跨设备同步。

### 平台降级

- Windows 或没有 `sandbox-exec` 时：委派任务的 shell 退回到原来的审批逻辑，结果里标 `sandbox:'unavailable'`；`read_only` 照旧拒绝 shell（fail-closed）；定时任务不开放 shell。
- 按 AGENTS.md 的要求，沙盒不可用只会让对应功能降级，不影响启动。

## 已知局限 / 后续

- `file_*` 工具仍在进程内执行，不经过 seatbelt。委派任务写工作区外靠关键卡兜底；定时任务靠路径检查拒绝。
- 定时任务里的 shell 进程不像 Build 那样写入 checkpoint，进程崩溃后不会去回收残留的子进程。目前只靠超时和取消来清理。
- 网络没有限制。如果要做到 Codex 那样默认断网，可以用 `(deny network*)` 加越界申请来放行。
- 桌面端的 `spaceDelegate` 还不会透传 `workspace`，所以从桌面委派出去的任务总是落在默认工作区。
- `sandbox-exec` 被 Apple 标为 deprecated，但 Codex 和 Claude Code 仍在使用。如果以后被移除，会走上面的降级路径。

## 验证

- `runtime/test/space-sandbox.test.ts`：生成 profile 的单测；在真实 seatbelt 下验证工作区可写、外部不可写、`~/.ssh` 不可读、只读模式改不了工作区、超时后进程树能清掉；定时任务的文件夹隔离和各类拒绝码。
- `runtime/test/workbench-runtime.test.ts`：委派 Build 在只读模式下不弹卡且写不进去；越界申请必须经过关键卡，批准后才能写到外面。
- `runtime/test/space-tasks.test.ts`：`readOnly()` 随模式变化。
