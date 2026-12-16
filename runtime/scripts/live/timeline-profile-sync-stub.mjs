/** Self-test fixtures for timeline-profile-sync.mjs: a fictional lark-cli, a Mail reader without permission and a synthetic copy. No network, no personal data. */
import {createHash} from 'node:crypto'
import {appendFileSync} from 'node:fs'
import {join} from 'node:path'
import {pathToFileURL} from 'node:url'
import {feishuEvidenceInput} from './timeline-profile-common.mjs'

const sha = value => createHash('sha256').update(value).digest('hex')
export const SYNC_SYNTHETIC = {userId: 'synthetic-tp-live', fingerprint: 'synthetic-tp-extraction', app: 'cli_synthetic', tenant: 'synthetic-tenant', self: 'ou_synthetic_self', chat: 'oc_synthetic_chat'}
export const SYNTHETIC_ACCOUNT = sha(JSON.stringify([SYNC_SYNTHETIC.app, SYNC_SYNTHETIC.tenant, SYNC_SYNTHETIC.self]))
const sourceId = `feishu:${SYNTHETIC_ACCOUNT}:0:${SYNC_SYNTHETIC.chat}`
const hoursAgo = hours => Date.now() - hours * 3600_000
// The seeded message is re-delivered unchanged (skipped); the second one is new.
const messages = () => [
  {id: 'om_synthetic_seed', text: '合成兰花展的布置方案已确认。', at: hoursAgo(48)},
  {id: 'om_synthetic_new', text: '合成兰花展的灯光明早再确认一次。', at: hoursAgo(1)},
]

export async function createTestConnectors({dist}) {
  const log = process.env.NOVA_TP_SYNC_COMMAND_LOG
  // The synthetic user granted whatever the connector asks for today.
  const {FEISHU_SCOPES} = await import(pathToFileURL(join(dist, 'src/connectors/feishu/index.js')).href)
  return {
    identity: {userId: SYNC_SYNTHETIC.userId, fingerprint: SYNC_SYNTHETIC.fingerprint, conversationProviders: []},
    async run(args) {
      if (log) appendFileSync(log, JSON.stringify(args) + '\n')
      if (args[0] === '--version') return 'lark-cli version 1.0.97\n'
      if (args[0] === 'auth') return JSON.stringify({appId: SYNC_SYNTHETIC.app, identities: {user: {openId: SYNC_SYNTHETIC.self, tenantKey: SYNC_SYNTHETIC.tenant, status: 'authenticated', tokenStatus: 'valid', verified: true,
        userName: '合成用户', scope: FEISHU_SCOPES.join(' ')}}})
      if (args[1] === '+chat-messages-list') return JSON.stringify({data: {has_more: false, items: messages().map(message => ({message_id: message.id, chat_id: SYNC_SYNTHETIC.chat, msg_type: 'text', content: message.text,
        sender: {id: 'ou_synthetic_colleague', sender_type: 'user'}, create_time: String(message.at), mentions: []}))}})
      throw Error('stub_unhandled_command')
    },
    mail: {request: async () => ({status: 'not_determined'}), page: async () => { throw Error('unexpected_mail_page') }},
  }
}

/** A copy holding one Feishu chat whose consent was revoked, plus a paused macOS Mail connection, written through the production resource. */
export async function seedSyncDataRoot(directory, dist) {
  const load = name => import(pathToFileURL(join(dist, 'src', name + '.js')).href)
  const [{MemoryLedgerClient}, {SubstrateMemoryResource}] = await Promise.all([load('memory-ledger/store-client'), load('memory-substrate/resource')])
  const reject = {async *stream() { throw Error('unexpected model call') }, complete() { return Promise.reject(Error('unexpected model call')) }}
  const memory = new SubstrateMemoryResource({client: new MemoryLedgerClient(join(directory, 'workspace-graph.sqlite')), userId: SYNC_SYNTHETIC.userId, gateway: reject,
    model: 'synthetic-stub', extractionFingerprint: SYNC_SYNTHETIC.fingerprint, inputConsent: true, personalMemoryEnabled: false, consolidation: {enabled: false}})
  await memory.open({deferBackground: true})
  try {
    const revoked = memory.processingGrant(false, 1), seed = messages()[0]
    await memory.ingestEvidenceBatch([feishuEvidenceInput({source_id: sourceId, locator: `feishu://message/${seed.id}`, raw_text: seed.text, observed_at: new Date(seed.at).toISOString(),
      retention_until: new Date(Date.now() + 30 * 86400_000).toISOString(), sender_type: 'user', sender_id: 'ou_synthetic_colleague', account_id: SYNTHETIC_ACCOUNT,
      message_id: seed.id, chat_id: SYNC_SYNTHETIC.chat, recipient_id: SYNC_SYNTHETIC.self, sender_name: '', mention_ids: [], mention: 'none', auto_capture: false, processing_consent: revoked})])
    await memory.setProcessingConsent(memory.prefix + sourceId, revoked)
    const id = memory.prefix + 'connector:macos-mail:synthetic'
    const created = await memory.options.client.memory('source_connection', {action: 'create', id, namespace: id})
    await memory.options.client.memory('source_connection', {action: 'scope', id, expected_scope_revision: created.fence.scope_revision,
      scope: {provider: 'macos_mail', toolkit: 'macos_mail', userId: 'synthetic', authConfigId: 'local', accountId: 'local', identity: 'Apple Mail', selection: {kind: 'macos_mail', mailboxes: ['synthetic-box'], pastDays: 7}}})
  } finally { await memory.close() }
}

// CLI for the contract test (a child process, so the ledger worker never inherits test-runner flags):
//   node timeline-profile-sync-stub.mjs <owner-only data dir> <runtime dist>
if (process.argv[1] === import.meta.filename) {
  const [directory, dist] = process.argv.slice(2)
  if (!directory || !dist) throw Error('usage: timeline-profile-sync-stub.mjs <data-dir> <dist>')
  await seedSyncDataRoot(directory, dist)
}
