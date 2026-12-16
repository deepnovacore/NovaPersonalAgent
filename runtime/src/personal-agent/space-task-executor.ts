import {randomUUID} from 'node:crypto'
import {ApprovalReleased, type TaskExecutor, type TaskRunInput, type TaskRunResult, type TaskSpec, type TaskStepInput} from './space-tasks.js'

// 15 §P4 on the desktop: a task delegated here runs as a Build (the desktop's own multi-step agent in a workspace),
// not selected and not voiced, with its approvals routed to the Space's devices (Q16/Q18).

/** What the executor needs from the host (PersonalAgentHost implements it). */
export interface SpaceBuildHost {
  beginSpaceBuild(input: {id: string, title: string, text: string, workspace?: string | undefined, approve: (ask: {summary: string, detail?: string}, critical: boolean) => Promise<boolean>, progress?: ((step: TaskStepInput) => void) | undefined, readOnly?: (() => boolean) | undefined}): Promise<void>
  spaceBuildView(id: string): {active: boolean, status: string, reason: string | null, reply: string} | null
  endSpaceBuild(id: string): void
  stopLocalBuild(id: string): Promise<void>
  activeLocalBuild(): unknown
  subscribe(listener: () => void): () => void
}

/** The confirmed task as the Build's first message: no re-planning (Q17, 05). */
export function buildPrompt(spec: TaskSpec): string {
  const acceptance = spec.acceptance.length ? `\n\n验收标准：\n${spec.acceptance.map(a => `- ${a}`).join('\n')}` : ''
  return `${spec.goal}${acceptance}\n\n这是用户在另一台设备上交给这台电脑的任务，已经确认过，不要重新规划，也不要等用户回复。做完并验证后调用 finish_build。摘要会原样发给用户：直接交付用户要的成果本身（答案、内容、文件或改动），不写过程、核对步骤或执行日志；做不到时只用一两句说明原因和用户能怎么办。`
}

export class BuildTaskExecutor implements TaskExecutor {
  constructor(readonly host: SpaceBuildHost) {}

  /** One Build at a time on this desktop: a task waits (unclaimed) while one runs. */
  canRun(): boolean { return this.host.activeLocalBuild() === undefined }

  async run({spec, signal, approve, progress, readOnly}: TaskRunInput): Promise<TaskRunResult> {
    const id = randomUUID()
    let released: ApprovalReleased | undefined
    // Before admission there is no Build to stop; the check after admission stops it then.
    let admitted = false, stopping = false
    const halt = () => {
      if (stopping) return
      stopping = true
      // Synchronously revokes the Build's authority and aborts its run; not awaited, since it waits for that run.
      void this.host.stopLocalBuild(id).catch(() => { /* the run is gone either way */ })
    }
    const stop = () => { if (admitted) halt() }
    // Registered before the Build is admitted, so a cancel during admission still stops it.
    signal.addEventListener('abort', stop, {once: true})
    try {
      await this.host.beginSpaceBuild({
        id, title: spec.title, text: buildPrompt(spec), workspace: spec.workspace?.name, progress, readOnly,
        approve: async (ask, critical) => {
          try {
            return await approve(ask, critical)
          } catch (error) {
            // Nobody answered within the hold: let the workspace go (Q18).
            // An approval is asked from inside the running Build, so it is stopped even before admission returned:
            // the denial returned below must not let it carry on.
            if (error instanceof ApprovalReleased) {
              released = error
              halt()
            }
            return false
          }
        },
      })
      admitted = true
      if (signal.aborted || released) stop()
      // Until the Build is no longer running or waiting (stopped ones too), so its approvals keep their route.
      await new Promise<void>(resolve => {
        let off: () => void = () => { /* not subscribed yet */ }
        const check = () => {
          const view = this.host.spaceBuildView(id)
          if (view?.active) return
          off()
          resolve()
        }
        off = this.host.subscribe(check)
        check()
      })
      if (released) throw released
      if (signal.aborted) throw new Error('aborted')
      const view = this.host.spaceBuildView(id)
      if (view === null) return {status: 'failed', text: ''}
      if (view.status === 'finished' || view.status === 'completed') return {status: 'done', text: view.reply}
      return {status: 'failed', text: view.reply || (view.reason ?? '')}
    } finally {
      signal.removeEventListener('abort', stop)
      this.host.endSpaceBuild(id)
    }
  }
}
