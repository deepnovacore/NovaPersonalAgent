import {useEffect, useRef} from 'react'

/** How long a hidden way in is held before it opens. */
export const HOLD_MS = 5000

/**
 * Pointer props that run `onHold` once the element is held for `ms`, with no cue while held. Releasing, leaving
 * or cancelling first does nothing. A null `onHold` returns no props.
 */
export function useHold(onHold: (() => void) | null | undefined, ms = HOLD_MS) {
 const timer = useRef<ReturnType<typeof setTimeout> | null>(null), latest = useRef(onHold)
 latest.current = onHold
 const clear = () => { if (timer.current !== null) { clearTimeout(timer.current); timer.current = null } }
 useEffect(() => clear, [])
 if (!onHold) return {}
 return {
  onPointerDown: (event: React.PointerEvent) => { if (event.button > 0) return; clear(); timer.current = setTimeout(() => { timer.current = null; latest.current?.() }, ms) },
  onPointerUp: clear, onPointerLeave: clear, onPointerCancel: clear,
 }
}
