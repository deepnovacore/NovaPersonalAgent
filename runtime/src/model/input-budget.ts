/**
 * Hard ceiling on what one background model call may send. Output budgets alone let a prompt grow with stored state
 * (each call re-sending everything published so far), so input is bounded too. Over the ceiling the call is refused
 * before it reaches the provider: an error with a stable code, never a silent truncation.
 */
export class InputBudgetError extends Error {
  readonly code = 'input_too_large'
  constructor(readonly operation: string, readonly chars: number, readonly limit: number) {
    super(`input_too_large:${operation}`)
    this.name = 'InputBudgetError'
  }
}

/** Refuses a call whose system and prompt together exceed `limit` characters, and records why. */
export function assertInputBudget(operation: string, system: string, prompt: string, limit: number): void {
  const chars = system.length + prompt.length
  if (chars <= limit) return
  // Sizes only: the prompt itself never enters a log line.
  try { process.stderr.write(`[model-diagnostic] background_input_rejected code=input_too_large operation=${operation} chars=${chars} limit=${limit}\n`) } catch { /* diagnostics never fail the caller */ }
  throw new InputBudgetError(operation, chars, limit)
}
