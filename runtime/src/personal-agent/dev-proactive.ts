import {DeviceCallError} from '../ledger-v2/device-calls.js'
import type {JsonValue} from '../core/events.js'

// Development only: a phone's developer page asks the device that owns background work to bring a proactive message,
// a digest slot or a brief now (`PersonalAgentHost.devProactive`). Served only by a process started with
// NEARSIDE_DEV_PROACTIVE=1; any other answers `unknown_method`, as before.
// The desktop's background service (handoff.env) does not inherit it: with the app closed the call answers `unknown_method`.

/** What a phone's developer page may force. */
export const devProactiveActions = ['message', 'digest:morning', 'digest:afternoon', 'digest:evening', 'brief:outlook', 'brief:review'] as const
export type DevProactiveAction = typeof devProactiveActions[number]
export interface DevProactiveStatus {action: DevProactiveAction, state: 'running' | 'done' | 'failed', started_at: string, sent: number, items: number, generated?: number, brief?: string, group?: string, note?: string}

export const devProactiveServed = (): boolean => process.env.NEARSIDE_DEV_PROACTIVE === '1'

export interface DevProactiveHost {
  devProactive(action: DevProactiveAction): {run: string}
  devProactiveStatus(run: string): DevProactiveStatus | null
}

/** `{action}` starts a run and answers `{run}`; `{run}` answers its status. */
export function devProactiveCall(host: DevProactiveHost, params: JsonValue): JsonValue {
  const p = params !== null && typeof params === 'object' && !Array.isArray(params) ? params : {}
  if (typeof p.run === 'string') {
    const status = host.devProactiveStatus(p.run)
    if (!status) throw new DeviceCallError('unknown_run')
    return status as unknown as JsonValue
  }
  const action = p.action
  if (typeof action !== 'string' || !(devProactiveActions as readonly string[]).includes(action)) throw new DeviceCallError('invalid_params')
  try {
    return host.devProactive(action as DevProactiveAction)
  } catch (error) {
    throw new DeviceCallError(error instanceof Error && error.message === 'not_background_owner' ? 'not_background_owner' : 'unavailable')
  }
}
