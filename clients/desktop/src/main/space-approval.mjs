// 15 §P5, Q15: answering a cross-device approval card from this computer. A critical operation is approved only after
// Touch ID here; the runtime refuses one without it (`local_auth_required`), so the renderer cannot skip the prompt.
// A Mac without Touch ID (and Windows, Linux) cannot approve critical operations: the card points to the phone.

const ID = /^[A-Za-z0-9_.:-]{1,128}$/u

/** Whether this computer can approve a critical operation. */
export function touchIdAvailable(systemPreferences, platform = process.platform) {
  try { return platform === 'darwin' && systemPreferences?.canPromptTouchID?.() === true } catch { return false }
}

export function createSpaceApproval({request, touchId}) {
  return {async answer(input) {
    if (!input || Object.getPrototypeOf(input) !== Object.prototype) return {error: 'invalid'}
    const {approval, decision, forTask, summary} = input
    if (typeof approval !== 'string' || !ID.test(approval) || (decision !== 'approve' && decision !== 'deny')
      || (forTask !== undefined && typeof forTask !== 'boolean') || (summary !== undefined && typeof summary !== 'string')) return {error: 'invalid'}
    const params = {approval, decision, ...(forTask ? {for_task: true} : {})}
    const first = await request(params)
    if (first?.error !== 'local_auth_required') return first
    if (!touchId.available()) return {error: 'local_auth_unavailable'}
    // The runtime names the operation as the log holds it; the renderer's words are not trusted for the prompt.
    const what = (typeof first.summary === 'string' ? first.summary : '').trim().slice(0, 120)
    try { await touchId.prompt(what ? `允许：${what}` : '允许另一台设备上的操作') } catch { return {error: 'local_auth_failed'} }
    // Bound to the Space the prompt was for: if it changed meanwhile, the runtime asks again instead of approving.
    return request({...params, verified: true, binding: first.binding})
  }}
}
