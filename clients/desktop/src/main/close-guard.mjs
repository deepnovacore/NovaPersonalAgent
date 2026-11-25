// Asks before a settings window with unsaved edits closes, whether by its own close button or by quitting the app.
export const SAVE_TIMEOUT_MS = 10_000

/**
 * @param {object} deps
 * @param {() => 'save' | 'discard' | 'cancel' | Promise<'save' | 'discard' | 'cancel'>} deps.ask
 * @param {(id: number) => void} deps.requestSave asks the renderer to save; its answer arrives through `saved` with the same id
 */
export function createCloseGuard({ask, requestSave, enabled = () => true, timeoutMs = SAVE_TIMEOUT_MS, setTimer = setTimeout, clearTimer = clearTimeout}) {
  let dirty = false
  let asking = null
  let generation = 0
  let settleSave = null
  let saveId = 0

  function reset() {
    dirty = false
    generation += 1
    settleSave?.(false)
  }

  function save() {
    const id = ++saveId
    return new Promise(resolve => {
      const timer = setTimer(() => settleSave?.(false), timeoutMs)
      settleSave = saved => { clearTimer(timer); settleSave = null; resolve(saved === true) }
      try { requestSave(id) } catch { settleSave(false) }
    })
  }

  return Object.freeze({
    markDirty(value) { dirty = value === true },
    /** An answer to an earlier, timed-out request says nothing about this one. */
    saved(id, value) { if (id === saveId) settleSave?.(value === true) },
    /** The renderer is gone or navigated away: nothing is left to save. */
    reset,
    get asking() { return asking !== null },
    blocks() { return enabled() && dirty },
    /** Resolves true when the window may close. Concurrent callers share one question. */
    confirm() {
      if (!enabled() || !dirty) return Promise.resolve(true)
      if (asking) return asking
      const owner = generation
      asking = (async () => {
        let answer
        try { answer = await ask() } catch { answer = 'cancel' }
        // The window went away while the question was open.
        if (owner !== generation) return true
        if (answer === 'discard') { dirty = false; return true }
        if (answer !== 'save') return false
        const saved = await save()
        if (owner !== generation) return true
        if (saved) dirty = false
        return saved
      })().finally(() => { asking = null })
      return asking
    },
  })
}
