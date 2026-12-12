import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp, readFile, realpath, rm, writeFile} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {ScheduleService,definitionHashMatches,scheduleHash} from '../src/personal-agent/scheduled-tasks.js'

const context={todos:true,goals:false,tasks:false,memory:false,knowledge:false,messages:false,search:false}
const input={title:'Review',goal:'Report',acceptance:['Report'],rule:{kind:'daily' as const,timezone:'UTC',time:'09:00'},context}
const authority={user_scope:'test',source:'ui' as const,origin_ref:'ui:create',source_refs:[],allowed_context:context}

test('state an older version stored for source processing opens and is removed, with the user\'s own rules kept', async () => {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'schedule-compat-')), path = join(dir, 'schedules.json')
  const service = new ScheduleService(path), reopened = new ScheduleService(path)
  try {
    await service.open()
    const mine = await service.create('create', input, authority), run = await service.runNow('run', mine.id, 1)
    await service.close()
    // What the built-in rule and one of its runs looked like on disk.
    const state = JSON.parse(await readFile(path, 'utf8')) as {items: Record<string, unknown>[], runs: Record<string, unknown>[]}
    const rule = {...state.items[0]!, id: 'builtin-source-0123', title: '资料增量整理', next_slot: null, authority: {...authority, source: 'builtin', origin_ref: 'builtin:source-processing'}, processing: {failures: 2, next_attempt: new Date().toISOString()}}
    const legacy = {...state.runs[0]!, run_id: 'legacy-run', schedule_id: rule.id, task_id: 'legacy-task', stage: 'bound', processing: {batch_id: 'batch', recipe: 'recipe', attempts: [], exhausted: false, calls: [], model_calls: 4, reserved_output_tokens: 29288}}
    state.items.push(rule);state.runs.push(legacy)
    await writeFile(path, JSON.stringify(state))

    await reopened.open()
    assert.equal(reopened.list().length, 2)
    await reopened.dropLegacyProcessing();await reopened.dropLegacyProcessing()
    assert.deepEqual(reopened.list().map(item => item.id), [mine.id])
    assert.deepEqual(reopened.activeRuns().map(item => item.run_id), [run.run_id])
    assert.ok(!(await readFile(path, 'utf8')).includes('builtin-source-'))

    // Reading the old fields must not turn strict persistence into an open bag.
    for (const invalid of [{model_calls: -1}, {reserved_output_tokens: '29288'}, {unknown_field: true}]) {
      const malformed = structuredClone(state)
      Object.assign(malformed.runs[1]!.processing as object, invalid)
      await writeFile(path, JSON.stringify(malformed))
      const rejected = new ScheduleService(path)
      await assert.rejects(rejected.open(), {name: 'ZodError'})
      await rejected.close()
    }
  } finally {
    await Promise.all([service.close(), reopened.close()])
    await rm(dir, {recursive: true, force: true})
  }
})

for (const origin of [undefined, 'non_product'] as const) test(`scheduled summary provenance is optional and bounded (${origin ?? 'legacy'})`, async () => {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'schedule-origin-')), path = join(dir, 'schedules.json')
  const service = new ScheduleService(path), recovered = new ScheduleService(path)
  try {
    await service.open()
    const schedule = await service.create('create', input, authority), run = await service.runNow('run', schedule.id, 1)
    await service.markFinished(run.run_id, {...(origin ? {memory_origin: origin} : {}), outcome: 'completed', text: 'done', evidence_refs: [], published: false})
    await service.close();await recovered.open()
    assert.equal(recovered.getRun(run.run_id).terminal_summary?.memory_origin, origin)
    await recovered.markPublished(run.run_id);await recovered.close()
    const state = JSON.parse(await readFile(path, 'utf8')) as {runs: {terminal_summary: {memory_origin?: unknown}}[]}
    for (const invalid of ['product', '', {}, ['non_product']]) {
      state.runs[0]!.terminal_summary.memory_origin = invalid
      await writeFile(path, JSON.stringify(state))
      const rejected = new ScheduleService(path)
      await assert.rejects(rejected.open(), {name: 'ZodError'});await rejected.close()
    }
  } finally {
    await Promise.all([service.close(), recovered.close()]);await rm(dir, {recursive: true, force: true})
  }
})

for(const origin of [undefined,'non_product'] as const)test(`withholding preserves provenance through retries, acknowledgement and restart (${origin??'legacy'})`,async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'schedule-withheld-')),path=join(dir,'schedules.json')
 const service=new ScheduleService(path),reopened=new ScheduleService(path)
 try{
  await service.open()
  const schedule=await service.create('create',input,authority),run=await service.runNow('run',schedule.id,1)
  const summary={...(origin?{memory_origin:origin}:{}),outcome:'completed' as const,text:'Private original report',evidence_refs:['private:evidence'],consumer:'producer',published:false}
  await service.markFinished(run.run_id,summary)
  await service.markFinished(run.run_id,summary)
  // Withholding stays unpublished until the host has told the user; the acknowledgement then publishes it.
  assert.equal((await service.markWithheld(run.run_id)).terminal_summary?.published,false)
  await service.markPublished(run.run_id)
  const withheld=service.getRun(run.run_id).terminal_summary!
  assert.equal(withheld.memory_origin,origin)
  assert.equal(withheld.outcome,'failed');assert.equal(withheld.published,true)
  assert.deepEqual(withheld.evidence_refs,[]);assert.ok(!JSON.stringify(withheld).includes('Private original report'))
  await service.markWithheld(run.run_id);await service.markPublished(run.run_id)
  await service.update('edit',schedule.id,1,{...input,title:'Edited review'})
  assert.deepEqual(service.getRun(run.run_id).terminal_summary,withheld)
  await service.markFinished(run.run_id,withheld)
  await assert.rejects(service.markFinished(run.run_id,summary),/run_result_conflict/)
  await service.close();await reopened.open()
  assert.deepEqual(reopened.getRun(run.run_id).terminal_summary,withheld)
 }finally{await service.close();await reopened.close();await rm(dir,{recursive:true,force:true})}
})

test('schedules saved before the messages scope open as not reading messages', async () => {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'schedule-messages-')), path = join(dir, 'schedules.json')
  const service = new ScheduleService(path), reopened = new ScheduleService(path)
  try {
    await service.open()
    const mine = await service.create('create', input, authority)
    await service.close()
    const state = JSON.parse(await readFile(path, 'utf8')) as {items: {context: Record<string, unknown>, authority: {allowed_context: Record<string, unknown>}}[]}
    for (const item of state.items) {delete item.context.messages;delete item.authority.allowed_context.messages}
    await writeFile(path, JSON.stringify(state))
    await reopened.open()
    assert.equal(reopened.get(mine.id).context.messages, false)
  } finally {await service.close();await reopened.close();await rm(dir, {recursive: true, force: true})}
})

test('a run saved before the messages scope still matches the hash it was bound under', async () => {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'schedule-messages-run-')), path = join(dir, 'schedules.json')
  const service = new ScheduleService(path), reopened = new ScheduleService(path)
  try {
    await service.open()
    const mine = await service.create('create', input, authority), run = await service.runNow('run', mine.id, 1)
    await service.close()
    const state = JSON.parse(await readFile(path, 'utf8')) as {runs: {definition: {context: Record<string, unknown>}, definition_hash: string, authority: {allowed_context: Record<string, unknown>}}[]}
    for (const saved of state.runs) {delete saved.definition.context.messages;delete saved.authority.allowed_context.messages;saved.definition_hash = scheduleHash(saved.definition)}
    const older = state.runs[0]!.definition_hash
    await writeFile(path, JSON.stringify(state))
    await reopened.open()
    const loaded = reopened.getRun(run.run_id)
    assert.equal(loaded.definition.context.messages, false)
    assert.equal(loaded.definition_hash, older)
    assert.equal(definitionHashMatches(loaded.definition, loaded.definition_hash), true)
    // Reading messages is not an older shape: no hash without it matches.
    assert.equal(definitionHashMatches({...loaded.definition, context: {...loaded.definition.context, messages: true}}, older), false)
  } finally {await service.close();await reopened.close();await rm(dir, {recursive: true, force: true})}
})
