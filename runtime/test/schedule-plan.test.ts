import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import {resolve} from 'node:path'
import {planSlot, type PlanInput} from '../src/ledger-v2/schedule-plan.js'

// 15 §3.2–3.3 on the desktop: the shared planner vectors (the phone runs the same file).
const path = resolve(import.meta.dirname, '../../../tests/fixtures/schedules/v1/plan.json')

test('shared vectors: who claims which slot, and when', async () => {
  const {cases} = JSON.parse(await readFile(path, 'utf8')) as {cases: {name: string, input: PlanInput, expect: string}[]}
  assert.ok(cases.length >= 15)
  for (const c of cases) assert.equal(planSlot(c.input), c.expect, c.name)
})
