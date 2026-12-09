// 15 §P5: answering a cross-device approval card from this computer. One tap, no Touch ID: a critical operation
// (deleting, sudo, rewriting git history) asks every time and is never covered by "allow for this task".

const ID = /^[A-Za-z0-9_.:-]{1,128}$/u

export function createSpaceApproval({request}) {
  return {async answer(input) {
    if (!input || Object.getPrototypeOf(input) !== Object.prototype) return {error: 'invalid'}
    const {approval, decision, forTask} = input
    if (typeof approval !== 'string' || !ID.test(approval) || (decision !== 'approve' && decision !== 'deny')
      || (forTask !== undefined && typeof forTask !== 'boolean')) return {error: 'invalid'}
    return request({approval, decision, ...(forTask ? {for_task: true} : {})})
  }}
}
