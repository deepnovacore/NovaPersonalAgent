const rejected = () => new Error('space action rejected')

// The settings page's Devices view (13 §6, board C). Only the actions the page uses pass, each with exactly its own
// fields; the memory worker owns the Space and answers every failure as {error: code}.
const BARE = new Set(['status', 'invite', 'requests', 'join_poll', 'join_cancel', 'sync', 'leave', 'erase', 'recovery_saved'])
const TEXT = {admit: ['device', 200], remove: ['device', 200], join: ['invitation', 4096], owner: ['preference', 200]}

export function createSpaceActions({request}) {
  return {async run(input) {
    if (!input || Object.getPrototypeOf(input) !== Object.prototype || typeof input.action !== 'string') throw rejected()
    const keys = Object.keys(input).sort().join(',')
    const {action} = input
    if (BARE.has(action)) {
      if (keys !== 'action') throw rejected()
      return request({action})
    }
    if (Object.hasOwn(TEXT, action)) {
      const [field, max] = TEXT[action]
      const value = input[field]
      if (keys !== ['action', field].sort().join(',') || typeof value !== 'string' || !value.trim() || value.length > max) throw rejected()
      return request({action, [field]: value.trim()})
    }
    if (action === 'create' || action === 'probe') {
      if (keys !== 'action,hubUrl' || typeof input.hubUrl !== 'string' || input.hubUrl.length > 2048) throw rejected()
      let url
      try { url = new URL(input.hubUrl.trim()) } catch { throw rejected() }
      // A self-hosted hub may be plain http on a home network; credentials (or a token in the query) never ride in the address.
      if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) throw rejected()
      return request({action, hubUrl: url.href.replace(/\/+$/u, '')})
    }
    throw rejected()
  }}
}
