import QRCode from 'qrcode'
import type {DeviceInfo} from '../personal-agent/settings-sync.js'

// The desktop settings page's Devices view (13 §6, board C). The memory worker owns the Space; this adds what the page
// shows beside its answer: each member's name from the settings log, this computer's own, and the invitation's QR code.

export const SPACE_METHOD = 'space.action'
/** 15 §P5: answer a cross-device approval card; only the main process calls it, after Touch ID when needed. */
export const SPACE_APPROVAL_METHOD = 'space.approval.answer'
/** 15 §P4: a delegated task card's buttons (cancel, "换一台", redo, start or not after a long wait). */
export const SPACE_TASK_METHOD = 'space.task'

export interface SpaceControl {
  space(input: Readonly<Record<string, unknown>>): Promise<Record<string, unknown>>
  /** Members' names from the settings log; empty before its first round. */
  deviceNames(): Record<string, DeviceInfo>
  self: DeviceInfo
  answerApproval?(input: Readonly<Record<string, unknown>>): Record<string, unknown>
  task?(input: Readonly<Record<string, unknown>>): Record<string, unknown> | Promise<Record<string, unknown>>
}

/** The QR code's modules, row by row, as '0'/'1'; the page draws them (no markup crosses the bridge). */
export function qrModules(text: string): {size: number, cells: string} {
  const {modules} = QRCode.create(text, {errorCorrectionLevel: 'M'})
  return {size: modules.size, cells: Array.from(modules.data, bit => bit ? '1' : '0').join('')}
}

export async function handleSpace(control: SpaceControl | undefined, params: unknown): Promise<unknown> {
  if (control === undefined) return {error: 'space_unavailable'}
  if (params === null || typeof params !== 'object' || Array.isArray(params)) return {error: 'invalid_action'}
  const result = await control.space(params as Record<string, unknown>)
  if (typeof result.error === 'string') return result
  if (typeof result.invitation === 'string') return {...result, qr: qrModules(result.invitation)}
  if (result.mode !== 'synced' || typeof result.device !== 'string') return result
  return {...result, names: {...control.deviceNames(), [result.device]: control.self}}
}

export function handleSpaceApproval(control: SpaceControl | undefined, params: unknown): unknown {
  if (control?.answerApproval === undefined) return {error: 'unavailable'}
  if (params === null || typeof params !== 'object' || Array.isArray(params)) return {error: 'invalid'}
  return control.answerApproval(params as Record<string, unknown>)
}

export function handleSpaceTask(control: SpaceControl | undefined, params: unknown): unknown {
  if (control?.task === undefined) return {error: 'unavailable'}
  if (params === null || typeof params !== 'object' || Array.isArray(params)) return {error: 'invalid'}
  return control.task(params as Record<string, unknown>)
}
