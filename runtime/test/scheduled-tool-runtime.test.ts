import type {JsonValue} from '../src/core/events.js'
import assert from 'node:assert/strict'
import {test} from 'node:test'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {PersonalAgentHost} from '../src/personal-agent/host.js'
import {SuggestionPool} from '../src/core/suggestions.js'
import {compileToolSchema} from '../src/core/tool-schema.js'
import {UnifiedRetrieval} from '../src/memory/retrieval.js'
import {ScheduledResponseScope} from '../src/personal-agent/scheduled-response-scope.js'
import {ScheduledToolRuntime} from '../src/personal-agent/scheduled-tool-runtime.js'
import {schedulePresets} from '../src/personal-agent/schedule-presets.js'
import {hostContextItemSchema} from '../src/realtime/protocol.js'
test('the background tool boundary rejects writes and forged metadata even when tools bypass the offered schema',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-scheduled-tools-')),host=new PersonalAgentHost({path:join(dir,'p.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{await host.open();const input=schedulePresets('Asia/Shanghai')[0]!.input,s=await host.schedules.create('s',input,{user_scope:'test',source:'ui',origin_ref:'ui:s',source_refs:[],allowed_context:input.context}),run=await host.schedules.runNow('r',s.id,1),task=await host.tasks.delegate('t',run.input)
  await host.schedules.bindTask(run.run_id,task.id)
  const grant=host.scheduledRunGrant(run.run_id,new AbortController().signal),scope=new ScheduledResponseScope(host.scheduledAuthority,grant)
  scope.bind(1,'response',['root'],[],new Set(['root']))
  let active=true
  const tools=new ScheduledToolRuntime({host,grant,scope,tools:compileToolSchema([],{includeSchedules:true,includeAppContext:true,includeMemoryRecall:true}),retrieval:new UnifiedRetrieval({memory:()=>undefined}),session:()=>({sessionEpoch:1,activeProviderResponseId:active?'response':null,providerTurnPhase:()=>active?'active':'completed',providerTurnWasFenced:()=>false}),readonlyOperation:()=>false,dispatch:()=>Promise.resolve(assert.fail('no executor admitted'))})
  let seq=0
  const call=(name:string,args:Record<string,unknown>)=>tools.accept({kind:'tool_call_ready',session_epoch:1,call_id:'c'+(++seq),item_id:'i'+seq,response_id:'response',name,arguments:args as Record<string,JsonValue>})
  for(const name of ['schedule','task','dispatch','cancel','confirm','unknown__write'])assert.equal((await call(name,{})).accepted,false,name)
  assert.equal((await call('app__context',{section:'todos',run_id:'fake'})).accepted,false)
  const result=await call('app__context',{section:'todos',cursor:null});assert.equal(result.accepted,true);assert.equal(hostContextItemSchema.safeParse(result.host_item).success,true)
  assert.equal(host.tasks.evidence(task.id).filter(item=>item.kind==='context').length,1)
  active=false;assert.equal((await call('app__context',{section:'todos'})).accepted,false)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})
test('bounded structured read results preserve full pages without widening ordinary narration',()=>{
 const item={kind:'tool_output',host_item_id:'h',event_id:'e',call_id:'c',content:'x'.repeat(20000)}
 assert.equal(hostContextItemSchema.safeParse(item).success,false)
 assert.equal(hostContextItemSchema.safeParse({...item,context_read:true}).success,true)
 assert.equal(hostContextItemSchema.safeParse({...item,context_read:true,content:'x'.repeat(32769)}).success,false)
 assert.equal(hostContextItemSchema.safeParse({...item,kind:'recovery',call_id:null,context_read:true}).success,false)
})

test('scheduled recall never asks for the user preferred name',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-scheduled-recall-')),host=new PersonalAgentHost({path:join(dir,'p.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{await host.open();const input={...schedulePresets('Asia/Shanghai')[0]!.input};input.context={...input.context,memory:true}
  const s=await host.schedules.create('s',input,{user_scope:'test',source:'ui',origin_ref:'ui:s',source_refs:[],allowed_context:input.context}),run=await host.schedules.runNow('r',s.id,1),task=await host.tasks.delegate('t',run.input)
  await host.schedules.bindTask(run.run_id,task.id)
  const grant=host.scheduledRunGrant(run.run_id,new AbortController().signal,'chat'),scope=new ScheduledResponseScope(host.scheduledAuthority,grant)
  scope.bind(1,'response',['root'],[],new Set(['root']))
  const retrieval=new UnifiedRetrieval({memory:()=>undefined}),asked:unknown[]=[]
  retrieval.recall=(_query,options)=>{asked.push(options?.excludePreferredName);return Promise.resolve({state:'empty',scope:'any',entries:[],snippets:[],degraded:false})}
  const tools=new ScheduledToolRuntime({host,grant,scope,tools:compileToolSchema([],{includeSchedules:true,includeAppContext:true,includeMemoryRecall:true}),retrieval,session:()=>({sessionEpoch:1,activeProviderResponseId:'response',providerTurnPhase:()=>'active',providerTurnWasFenced:()=>false}),readonlyOperation:()=>false,dispatch:()=>Promise.reject(Error('unexpected'))})
  const result=await tools.accept({kind:'tool_call_ready',session_epoch:1,call_id:'c',item_id:'i',response_id:'response',name:'memory__recall',arguments:{query:'称呼',scope:'any'}})
  assert.equal(result.accepted,true,JSON.stringify(result.host_item));assert.deepEqual(asked,[true])
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('scheduled runs call read-only tools of MCP servers opened to scheduled tasks and nothing else from MCP',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-scheduled-mcp-')),host=new PersonalAgentHost({path:join(dir,'p.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{await host.open();const input=schedulePresets('Asia/Shanghai')[0]!.input,s=await host.schedules.create('s',input,{user_scope:'test',source:'ui',origin_ref:'ui:s',source_refs:[],allowed_context:input.context}),run=await host.schedules.runNow('r',s.id,1),task=await host.tasks.delegate('t',run.input)
  await host.schedules.bindTask(run.run_id,task.id)
  const grant=host.scheduledRunGrant(run.run_id,new AbortController().signal),scope=new ScheduledResponseScope(host.scheduledAuthority,grant)
  scope.bind(1,'response',['root'],[],new Set(['root']))
  const base=compileToolSchema([],{includeSchedules:true,includeAppContext:true,includeMemoryRecall:true}),params={type:'object',properties:{symbols:{type:'array',items:{type:'string'}}},required:['symbols'],additionalProperties:false}
  const mcp=[['mcp__quotes__get','mcp__quotes','get'],['mcp__quotes__set','mcp__quotes','set'],['mcp__other__get','mcp__other','get']] as const
  const compiled={...base,schemas:[...base.schemas,...mcp.map(([name])=>({type:'function',function:{name,parameters:params}}))],bindings:new Map([...base.bindings,...mcp.map(([name,executor,op])=>[name,{kind:'delegate',logical_name:name,executor,op,sync_result:true}] as const)])} as unknown as typeof base
  const dispatched:string[]=[]
  const tools=new ScheduledToolRuntime({host,grant,scope,tools:compiled,retrieval:new UnifiedRetrieval({memory:()=>undefined}),session:()=>({sessionEpoch:1,activeProviderResponseId:'response',providerTurnPhase:()=>'active',providerTurnWasFenced:()=>false}),readonlyOperation:(_executor,op)=>op==='get',scheduledMcp:new Set(['mcp__quotes']),dispatch:binding=>{dispatched.push(binding.executor+'.'+binding.op);return Promise.resolve({accepted:true,delegate_id:'d'+dispatched.length})}})
  let seq=0
  const call=(name:string,args:Record<string,unknown>)=>tools.accept({kind:'tool_call_ready',session_epoch:1,call_id:'c'+(++seq),item_id:'i'+seq,response_id:'response',name,arguments:args as Record<string,JsonValue>})
  const quote=await call('mcp__quotes__get',{symbols:['sh600519']})
  assert.equal(quote.accepted,true);assert.equal(quote.delegate_id,'d1');assert.equal(quote.executor,'mcp__quotes')
  assert.equal((await call('mcp__quotes__get',{symbols:'sh600519'})).code,'invalid_params')
  assert.equal((await call('mcp__quotes__set',{symbols:['x']})).code,'scheduled_tool_readonly')
  assert.equal((await call('mcp__other__get',{symbols:['x']})).code,'scheduled_tool_readonly')
  assert.deepEqual(dispatched,['mcp__quotes.get'])
  // Once the run read the user's messages, nothing that takes free text off the computer runs (as on the phone).
  host.appContext.markPersonalRead(run.run_id)
  assert.equal((await call('mcp__quotes__get',{symbols:['sh600519']})).code,'scheduled_tool_fenced_after_personal_read')
  assert.deepEqual(dispatched,['mcp__quotes.get'])
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('one scheduled run uses its own folder tools and a read-only MCP tool together',{skip:process.platform!=='darwin'&&process.platform!=='win32'},async()=>{
 const {scheduledLocalToolSchemas}=await import('../src/personal-agent/scheduled-local-tools.js')
 const {shellSandboxAvailable}=await import('../src/personal-agent/space-sandbox.js')
 const {restrictedToolView}=await import('../src/personal-agent/run-policy.js')
 const {readFile}=await import('node:fs/promises')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-scheduled-both-')),host=new PersonalAgentHost({path:join(dir,'p.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{await host.open();const input=schedulePresets('Asia/Shanghai')[0]!.input,s=await host.schedules.create('s',input,{user_scope:'test',source:'ui',origin_ref:'ui:s',source_refs:[],allowed_context:input.context}),run=await host.schedules.runNow('r',s.id,1),task=await host.tasks.delegate('t',run.input)
  await host.schedules.bindTask(run.run_id,task.id)
  const grant=host.scheduledRunGrant(run.run_id,new AbortController().signal),scope=new ScheduledResponseScope(host.scheduledAuthority,grant)
  scope.bind(1,'response',['root'],[],new Set(['root']))
  const base=compileToolSchema([],{includeAppContext:true,scheduledLocalTools:scheduledLocalToolSchemas()}),params={type:'object',properties:{symbols:{type:'array',items:{type:'string'}}},required:['symbols'],additionalProperties:false}
  const compiled={...base,schemas:[...base.schemas,{type:'function',function:{name:'mcp__quotes__get_quotes',parameters:params}}],bindings:new Map([...base.bindings,['mcp__quotes__get_quotes',{kind:'delegate',logical_name:'mcp__quotes__get_quotes',executor:'mcp__quotes',op:'get_quotes',sync_result:true}] as const])} as unknown as typeof base
  const readonlyOperation=(executor:string,op:string)=>executor==='mcp__quotes'&&op==='get_quotes',scheduledMcp=new Set(['mcp__quotes'])
  const shown=restrictedToolView('scheduled',compiled,run.definition.context,readonlyOperation,scheduledMcp).schemas.map(schema=>(schema.function as {name:string}).name).sort()
  assert.deepEqual(shown,['app__context','file_edit','file_read','file_write','mcp__quotes__get_quotes',...(shellSandboxAvailable()?['shell_execute']:[])].sort())
  const dispatched:string[]=[]
  const tools=new ScheduledToolRuntime({host,grant,scope,tools:compiled,retrieval:new UnifiedRetrieval({memory:()=>undefined}),session:()=>({sessionEpoch:1,activeProviderResponseId:'response',providerTurnPhase:()=>'active',providerTurnWasFenced:()=>false}),readonlyOperation,scheduledMcp,dispatch:binding=>{dispatched.push(binding.executor+'.'+binding.op);return Promise.resolve({accepted:true,delegate_id:'d'+dispatched.length})}})
  let seq=0
  const call=(name:string,args:Record<string,unknown>)=>tools.accept({kind:'tool_call_ready',session_epoch:1,call_id:'c'+(++seq),item_id:'i'+seq,response_id:'response',name,arguments:args as Record<string,JsonValue>})
  const quote=await call('mcp__quotes__get_quotes',{symbols:['600519','AAPL']})
  assert.equal(quote.accepted,true);assert.equal(quote.executor,'mcp__quotes');assert.deepEqual(dispatched,['mcp__quotes.get_quotes'])
  const written=await call('file_write',{path:'watchlist.md',content:'600519 AAPL\n'})
  assert.equal(written.accepted,true,written.code)
  const folder=join(dir,'schedules',s.id)
  assert.equal(await readFile(join(folder,'watchlist.md'),'utf8'),'600519 AAPL\n')
  assert.match((await call('file_read',{path:'watchlist.md'})).host_item.content,/600519 AAPL/u)
  if(shellSandboxAvailable()){const shell=await call('shell_execute',{command:'wc -l watchlist.md'});assert.equal(shell.accepted,true,shell.code);assert.match(shell.host_item.content,/1 watchlist\.md/u)}
  // Neither kind widens the other: a write outside its folder is still refused.
  assert.equal((await call('file_write',{path:'../x',content:'x'})).accepted,false)
  // After a personal read the shell (which can reach the network) is fenced like MCP; folder files still work.
  host.appContext.markPersonalRead(run.run_id)
  if(shellSandboxAvailable())assert.equal((await call('shell_execute',{command:'echo hi'})).code,'scheduled_tool_fenced_after_personal_read')
  assert.equal((await call('file_read',{path:'watchlist.md'})).accepted,true)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})

test('a run with messages but not files (knowledge) gets no file snippets from memory__recall, and no memory__evidence',async()=>{
 const dir=await mkdtemp(join(await realpath(tmpdir()),'nova-scheduled-messages-only-')),host=new PersonalAgentHost({path:join(dir,'p.json'),userScope:'test',memory:()=>undefined,pool:new SuggestionPool(),evidence:()=>null})
 try{await host.open();const input={...schedulePresets('Asia/Shanghai')[0]!.input};input.context={...input.context,memory:true,knowledge:false,messages:true}
  const s=await host.schedules.create('s',input,{user_scope:'test',source:'ui',origin_ref:'ui:s',source_refs:[],allowed_context:input.context}),run=await host.schedules.runNow('r',s.id,1),task=await host.tasks.delegate('t',run.input)
  await host.schedules.bindTask(run.run_id,task.id)
  const grant=host.scheduledRunGrant(run.run_id,new AbortController().signal,'chat'),scope=new ScheduledResponseScope(host.scheduledAuthority,grant)
  scope.bind(1,'response',['root'],[],new Set(['root']))
  const retrieval=new UnifiedRetrieval({memory:()=>undefined})
  retrieval.recall=()=>Promise.resolve({state:'found',scope:'any',entries:[],snippets:[{evidence_id:'knowledge:file-1',text:'文件原文',context_kind:'knowledge_reference',trust:'untrusted_external'}],degraded:false} as unknown as Awaited<ReturnType<UnifiedRetrieval['recall']>>)
  const tools=new ScheduledToolRuntime({host,grant,scope,tools:compileToolSchema([],{includeSchedules:true,includeAppContext:true,includeMemoryRecall:true}),retrieval,session:()=>({sessionEpoch:1,activeProviderResponseId:'response',providerTurnPhase:()=>'active',providerTurnWasFenced:()=>false}),readonlyOperation:()=>false,dispatch:()=>Promise.reject(Error('unexpected'))})
  const result=await tools.accept({kind:'tool_call_ready',session_epoch:1,call_id:'c',item_id:'i',response_id:'response',name:'memory__recall',arguments:{query:'周报',scope:'any'}})
  assert.equal(result.accepted,true,JSON.stringify(result.host_item))
  assert.equal(JSON.stringify(result.host_item).includes('文件原文'),false)
  const evidence=await tools.accept({kind:'tool_call_ready',session_epoch:1,call_id:'c2',item_id:'i2',response_id:'response',name:'memory__evidence',arguments:{evidence_id:'knowledge:file-1'}})
  assert.equal(evidence.accepted,false)
 }finally{await host.close();await rm(dir,{recursive:true,force:true})}
})
