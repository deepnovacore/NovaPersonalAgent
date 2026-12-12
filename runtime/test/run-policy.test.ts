import assert from 'node:assert/strict'
import test from 'node:test'
import type {CompiledTools} from '../src/core/tool-schema.js'
import {runPolicy,restrictedToolView,scheduledRefsAdmitted} from '../src/personal-agent/run-policy.js'

const base={mode:'text' as const,chatMode:false,scheduleMode:false,workbenchVoice:false,execution:false}
test('each run kind carries its own tools, instructions and usage feature',()=>{
 const chat=runPolicy({...base,chatMode:true,scheduleMode:true})
 assert.equal(chat.kind,'chat');assert.equal(chat.unattended,false);assert.equal(chat.usageFeature,'conversation')
 assert.deepEqual(chat.assembly,{taskHost:true,includeSchedules:true,scheduledContext:false})
 assert.deepEqual(chat.instructions,{schedules:true,schedulesInChat:false,scheduledTask:false,chatToolPolicy:true})
 // Integrated voice Chat keeps the Chat tool policy but cannot schedule.
 const voice=runPolicy({...base,mode:'voice',chatMode:true})
 assert.equal(voice.kind,'chat');assert.equal(voice.usageFeature,'voice');assert.equal(voice.assembly.includeSchedules,false);assert.equal(voice.instructions.schedulesInChat,true)
 const plan=runPolicy(base)
 assert.equal(plan.kind,'conversation');assert.equal(plan.assembly.includeSchedules,false);assert.equal(plan.instructions.schedulesInChat,true)
 assert.equal(runPolicy({...base,mode:'voice',workbenchVoice:true}).kind,'workbench_voice')
 const scheduled=runPolicy({...base,execution:true})
 assert.equal(scheduled.kind,'scheduled');assert.equal(scheduled.unattended,true);assert.equal(scheduled.usageFeature,'scheduled')
 assert.deepEqual(scheduled.assembly,{taskHost:false,includeSchedules:false,scheduledContext:true})
 assert.deepEqual(scheduled.instructions,{schedules:false,schedulesInChat:false,scheduledTask:true,chatToolPolicy:false})
})

test('restricted tool views show only what the run kind may call',()=>{
 const names=['app__context','memory__recall','memory__evidence','search__search','search__write','source__process','dispatch','mcp__quotes__get','mcp__quotes__set','mcp__other__get']
 const tools={schemas:names.map(name=>({type:'function',function:{name}})),bindings:new Map([['search__search',{kind:'delegate',logical_name:'s',executor:'search',op:'search',sync_result:false}],['search__write',{kind:'delegate',logical_name:'s',executor:'search',op:'write',sync_result:false}],['mcp__quotes__get',{kind:'delegate',logical_name:'q',executor:'mcp__quotes',op:'get',sync_result:true}],['mcp__quotes__set',{kind:'delegate',logical_name:'q',executor:'mcp__quotes',op:'set',sync_result:true}],['mcp__other__get',{kind:'delegate',logical_name:'o',executor:'mcp__other',op:'get',sync_result:true}]]),hidden:new Set<string>()} as unknown as CompiledTools
 const view=(kind:Parameters<typeof restrictedToolView>[0],context?:Parameters<typeof restrictedToolView>[2],mcp:ReadonlySet<string>=new Set())=>restrictedToolView(kind,tools,context,(_executor,op)=>op==='search'||op==='get',mcp).schemas.map(schema=>(schema.function as {name:string}).name)
 const none={todos:true,goals:true,tasks:true,memory:false,knowledge:false,messages:false,search:false}
 assert.deepEqual(view('scheduled',none),['app__context'])
 assert.deepEqual(view('scheduled',{...none,knowledge:true}),['app__context','memory__recall','memory__evidence'])
 // Connected messages open the messages section of app__context only, not file recall.
 assert.deepEqual(view('scheduled',{...none,messages:true}),['app__context'])
 assert.deepEqual(view('scheduled',{...none,search:true}),['app__context','search__search'])
 assert.deepEqual(view('scheduled',undefined),[])
 // Only read-only tools of MCP servers opened to scheduled tasks, whatever the context flags.
 assert.deepEqual(view('scheduled',none,new Set(['mcp__quotes'])),['app__context','mcp__quotes__get'])
 assert.deepEqual(view('scheduled',{...none,search:true},new Set(['mcp__search'])),['app__context','search__search'])
 assert.deepEqual(view('workbench_voice',none,new Set(['mcp__quotes'])),[])
 assert.deepEqual(view('workbench_voice'),[])
})

test('an earlier report is reused only when this run may read every source it cites',async()=>{
 const kinds:Record<string,string>={im:'im',mail:'mail',file:'file',talk:'conversation'}
 const lookup=(ref:string)=>Promise.resolve(kinds[ref]??null)
 const base={todos:true,goals:false,tasks:false,memory:false,knowledge:false,messages:false,search:false}
 assert.equal(await scheduledRefsAdmitted(['app:todos:v1'],base,lookup),true)
 assert.equal(await scheduledRefsAdmitted(['app:goals:v1'],base,lookup),false)
 // A report that quoted a file is not reused once knowledge is off, memory or not.
 assert.equal(await scheduledRefsAdmitted(['file'],{...base,memory:true},lookup),false)
 assert.equal(await scheduledRefsAdmitted(['file'],{...base,knowledge:true},lookup),true)
 assert.equal(await scheduledRefsAdmitted(['im'],{...base,knowledge:true,memory:true},lookup),false)
 assert.equal(await scheduledRefsAdmitted(['im','mail'],{...base,messages:true},lookup),true)
 assert.equal(await scheduledRefsAdmitted(['talk'],{...base,memory:true},lookup),true)
 assert.equal(await scheduledRefsAdmitted(['talk'],{...base,messages:true},lookup),false)
 assert.equal(await scheduledRefsAdmitted(['gone'],{...base,memory:true,knowledge:true,messages:true},lookup),false)
})
