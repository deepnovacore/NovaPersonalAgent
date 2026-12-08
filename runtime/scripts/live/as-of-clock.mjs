/**
 * Replay clock for the live experiment scripts: `NODE_OPTIONS="--import <this file>" NOVA_AS_OF=2026-10-15T18:00:00`
 * shifts every wall-clock read (Date.now(), new Date()) so the process — and its worker threads, which inherit
 * NODE_OPTIONS — believes it is that moment, while time still advances normally. Retention, 14-day windows and
 * "today" then behave exactly as they would have on that day. Monotonic timers (performance.now, setTimeout) are untouched.
 */
const target = process.env.NOVA_AS_OF
if (target) {
  const at = Date.parse(target)
  if (!Number.isFinite(at)) throw Error('NOVA_AS_OF is not a date')
  const Real = Date, offset = at - Real.now()
  class Shifted extends Real {
    constructor(...args) { if (args.length === 0) super(Real.now() + offset); else super(...args) }
    static now() { return Real.now() + offset }
  }
  globalThis.Date = Shifted
}
