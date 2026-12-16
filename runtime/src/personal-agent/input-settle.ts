/**
 * Background syntheses stop when an input they already read is withdrawn, and start over on what remains. While a source is
 * being read again in full (after an upgrade re-recorded two weeks of Feishu history, 2026-12-15) withdrawals arrive every
 * minute for an hour, and a restart a minute after each stop paid for the same batches nineteen times. One stop is an
 * ordinary edit and keeps the caller's own short restart. Once a second run in a row was stopped, the next automatic one
 * waits until no input has been withdrawn for INPUT_SETTLE_MS, and never longer than INPUT_SETTLE_MAX_MS after that stop,
 * so a source that never quiets down still gets a run. A refresh the user asks for does not wait.
 */
export const INPUT_SETTLE_MS=5*60_000
export const INPUT_SETTLE_MAX_MS=30*60_000

export class InputSettle{
 #stoppedAt=0;#withdrawnAt=0;#stops=0
 constructor(private readonly now:()=>number=()=>Date.now()){}
 /** An input the work had read is gone. */
 withdrawn(){this.#withdrawnAt=this.now()}
 /** A run was stopped because its inputs changed. */
 stopped(){this.#stops++;this.#stoppedAt=this.now()}
 /** A run ended on its own (completed or failed): nothing is waiting to settle. */
 finished(){this.#stops=0;this.#stoppedAt=0}
 /** How long the next automatic run still waits; 0 when it may start. */
 wait():number{
  if(this.#stops<2)return 0
  return Math.max(0,Math.min(this.#withdrawnAt+INPUT_SETTLE_MS,this.#stoppedAt+INPUT_SETTLE_MAX_MS)-this.now())
 }
}
