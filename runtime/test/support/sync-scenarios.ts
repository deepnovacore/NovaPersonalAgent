import {SyncLedger, type SyncFile} from '../../src/ledger-v2/sync.js'
import type {Json, LedgerState} from '../../src/ledger-v2/index.js'
import {FakeHub, FakeIdentity, Keyring, MemoryCounters, NetworkError} from './sync-fake-hub.js'

// Runs the shared sync scenarios (tests/fixtures/.../contract/sync/scenarios.json).
// The Dart runner in clients/flutter/test/ledger_sync_test.dart follows the same steps.

export type Step =
  | {do: 'write', dev: string, op: {by: 'user' | 'model' | 'system', type: string, body: Json, at: string}}
  | {do: 'sync', dev: string}
  | {do: 'settle', rounds: number}
  | {do: 'offline', dev: string, on: boolean}
  | {do: 'dropAck', dev: string}
  | {do: 'join', dev: string, options?: DeviceOptions}
  | {do: 'disable', dev: string}
  | {do: 'epoch', grant: string[]}
  | {do: 'grant', dev: string}

export interface DeviceOptions {owner?: boolean, snapshotEvery?: number, foldAt?: number}

export interface Scenario {
  name: string
  hub?: {maxEntryBytes?: number, quota?: number, grace?: number}
  creator: {dev: string, options?: DeviceOptions}
  steps: Step[]
  expect?: {state: unknown, genesis: Record<string, string>}
}

export interface Outcome {
  state: unknown
  genesis: Record<string, string>
  files: Record<string, SyncFile>
  hubPlaintext: string
  pending: Record<string, number>
  broken: Record<string, string | null>
}

interface Dev {ledger: SyncLedger, saved: SyncFile | null, hub: ReturnType<FakeHub['as']>}

export async function runScenario(scenario: Scenario): Promise<Outcome> {
  const space = 's1'
  const hub = new FakeHub(space, scenario.hub ?? {})
  const keys = new Keyring()
  const devices = new Map<string, Dev>()
  const make = (name: string, mode: 'create' | 'join', options: DeviceOptions = {}): void => {
    const dev = {saved: null, hub: hub.as(name)} as unknown as Dev
    const config = {
      identity: new FakeIdentity(name, keys), counters: new MemoryCounters(), maxEntryBytes: hub.maxEntryBytes,
      save: (file: SyncFile) => {
        dev.saved = file
      },
      ...options,
    }
    dev.ledger = mode === 'create' ? SyncLedger.create(space, config) : SyncLedger.join(space, config)
    devices.set(name, dev)
  }
  const sync = async (dev: Dev): Promise<void> => {
    try {
      await dev.ledger.sync(dev.hub)
    } catch (error) {
      if (!(error instanceof NetworkError)) throw error
    }
  }
  make(scenario.creator.dev, 'create', scenario.creator.options)
  for (const step of scenario.steps) {
    switch (step.do) {
      case 'write':
        devices.get(step.dev)!.ledger.write(step.op)
        break
      case 'sync':
        await sync(devices.get(step.dev)!)
        break
      case 'settle':
        for (let round = 0; round < step.rounds; round += 1) for (const dev of devices.values()) await sync(dev)
        break
      case 'offline':
        if (step.on) hub.offline.add(step.dev)
        else hub.offline.delete(step.dev)
        break
      case 'dropAck':
        hub.dropAck.add(step.dev)
        break
      case 'join':
        make(step.dev, 'join', step.options)
        break
      case 'disable':
        devices.get(step.dev)!.ledger.disable()
        break
      case 'epoch':
        keys.epoch += 1
        for (const name of step.grant) keys.grant(name, keys.epoch)
        break
      case 'grant':
        keys.grant(step.dev, keys.epoch)
        break
    }
  }
  const first = devices.get(scenario.creator.dev)!
  const strip = (state: LedgerState): unknown => ({...state, dropped: 0})
  const out: Outcome = {state: strip(first.ledger.state()), genesis: {}, files: {}, hubPlaintext: hub.plaintext(), pending: {}, broken: {}}
  for (const [name, dev] of devices) {
    out.genesis[name] = dev.saved?.genesis.state ?? 'none'
    out.files[name] = dev.saved!
    out.pending[name] = dev.ledger.snapshotFile().pending.length
    out.broken[name] = dev.ledger.broken
  }
  // Every device must show the same state.
  for (const [name, dev] of devices) {
    if (JSON.stringify(strip(dev.ledger.state())) !== JSON.stringify(out.state)) throw new Error(`${scenario.name}: ${name} diverged`)
  }
  return out
}
