import assert from 'node:assert/strict'
import test from 'node:test'
import type {CompiledTools} from '../src/core/tool-schema.js'
import {runPolicy,restrictedToolView} from '../src/personal-agent/run-policy.js'

const base={mode:'text' as const,chatMode:false,scheduleMode:false,workbenchVoice:false,execution:false,processing:false}
test('each run kind carries its own tools, instructions and usage feature',()=>{
 const chat=runPolicy({...base,chatMode:true,scheduleMode:true})
 assert.equal(chat.kind,'chat');assert.equal(chat.unattended,false);assert.equal(chat.usageFeature,'conversation')
 assert.deepEqual(chat.assembly,{taskHost:true,includeSchedules:true,scheduledContext:false,sourceProcessingContext:false})
 assert.deepEqual(chat.instructions,{schedules:true,schedulesInChat:false,scheduledTask:false,sourceProcessingTask:false,chatToolPolicy:true})
 // Integrated voice Chat keeps the Chat tool policy but cannot schedule.
 const voice=runPolicy({...base,mode:'voice',chatMode:true})
 assert.equal(voice.kind,'chat');assert.equal(voice.usageFeature,'voice');assert.equal(voice.assembly.includeSchedules,false);assert.equal(voice.instructions.schedulesInChat,true)
 const plan=runPolicy(base)
 assert.equal(plan.kind,'conversation');assert.equal(plan.assembly.includeSchedules,false);assert.equal(plan.instructions.schedulesInChat,true)
 assert.equal(runPolicy({...base,mode:'voice',workbenchVoice:true}).kind,'workbench_voice')
 const scheduled=runPolicy({...base,execution:true})
 assert.equal(scheduled.kind,'scheduled');assert.equal(scheduled.unattended,true);assert.equal(scheduled.usageFeature,'scheduled')
 assert.deepEqual(scheduled.assembly,{taskHost:false,includeSchedules:false,scheduledContext:true,sourceProcessingContext:false})
 assert.deepEqual(scheduled.instructions,{schedules:false,schedulesInChat:false,scheduledTask:true,sourceProcessingTask:false,chatToolPolicy:false})
 const processing=runPolicy({...base,execution:true,processing:true})
 assert.equal(processing.kind,'source_processing');assert.equal(processing.usageFeature,'source_processing')
 assert.equal(processing.assembly.sourceProcessingContext,true);assert.equal(processing.instructions.sourceProcessingTask,true)
})

test('restricted tool views show only what the run kind may call',()=>{
 const names=['app__context','memory__recall','memory__evidence','search__search','search__write','source__process','dispatch']
 const tools={schemas:names.map(name=>({type:'function',function:{name}})),bindings:new Map([['search__search',{kind:'delegate',logical_name:'s',executor:'search',op:'search',sync_result:false}],['search__write',{kind:'delegate',logical_name:'s',executor:'search',op:'write',sync_result:false}]]),hidden:new Set<string>()} as unknown as CompiledTools
 const view=(kind:Parameters<typeof restrictedToolView>[0],context?:Parameters<typeof restrictedToolView>[2])=>restrictedToolView(kind,tools,context,op=>op==='search').schemas.map(schema=>(schema.function as {name:string}).name)
 const none={todos:true,goals:true,tasks:true,memory:false,knowledge:false,search:false}
 assert.deepEqual(view('scheduled',none),['app__context'])
 assert.deepEqual(view('scheduled',{...none,knowledge:true}),['app__context','memory__recall','memory__evidence'])
 assert.deepEqual(view('scheduled',{...none,search:true}),['app__context','search__search'])
 assert.deepEqual(view('scheduled',undefined),[])
 assert.deepEqual(view('source_processing',none),['source__process'])
 assert.deepEqual(view('workbench_voice'),[])
})
