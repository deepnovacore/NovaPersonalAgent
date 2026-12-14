import {GatewayProactivity} from '../src/model/proactivity.js'
import {TIMELINE_SCREENING_ROWS} from '../src/personal-agent/timeline-inputs.js'
import {GatewayPersonalWriter,TIMELINE_BATCH_CALLS_MAX,TIMELINE_REFRESH_CALL_BUDGET} from '../src/model/personal-writer.js'
import {GatewayTaskVerifier} from '../src/model/task-verifier.js'
import {NewsService} from '../src/news/service.js'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { resolve,join } from 'node:path'
import {mkdtemp,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import { test } from 'node:test'
import { VirtualClock } from '../src/core/clock.js'
import type { ContextView } from '../src/core/context-view.js'
import type { MemoryItem } from '../src/core/memory.js'
import type {
  CompleteRequest,
  GatewayCompletion,
  GatewayDelta,
  ModelGateway,
  StreamRequest,
} from '../src/model/model-gateway.js'
import {
  GatewayCompressor,
  compressorPrompt,
} from '../src/model/model-adapters.js'

const fixtureRoot = resolve(import.meta.dirname, '../../../tests/fixtures/adapters/v1')

function loadJson<T>(name: string): T {
  return JSON.parse(readFileSync(resolve(fixtureRoot, name), 'utf8')) as T
}

void new VirtualClock()

class ScriptedGateway implements ModelGateway {
  readonly requests: StreamRequest[] = []
  readonly completions: CompleteRequest[] = []
  constructor(
    private readonly deltas: readonly GatewayDelta[] = [],
    private readonly text = '',
  ) {}

  async *stream(request: StreamRequest): AsyncIterable<GatewayDelta> {
    this.requests.push(request)
    for (const delta of this.deltas) {
      // Yield across a real turn so the consumer cannot depend on synchronous delivery.
      await Promise.resolve()
      yield delta
    }
  }

  complete(request: CompleteRequest): Promise<GatewayCompletion> {
    this.completions.push(request)
    return Promise.resolve({text: this.text})
  }
}

class QueuedGateway implements ModelGateway {
  readonly completions: CompleteRequest[] = []
  constructor(private readonly replies: string[], private readonly error?: Error) {}
  async *stream(): AsyncIterable<GatewayDelta> { /* unused */ }
  complete(request: CompleteRequest): Promise<GatewayCompletion> {
    this.completions.push(request)
    if (this.error && this.completions.length === 1) return Promise.reject(this.error)
    const text = this.replies.shift()
    if (text === undefined) return Promise.reject(new Error('no queued reply'))
    return Promise.resolve({text})
  }
}

const emptyView: ContextView = {
  channels: [], in_flight: [], affordances: [], floor: 'idle', now: 0, trigger_kind: null,
}

test('the compressor prompt matches the Python oracle byte for byte', () => {
  const fixture = loadJson<{
    readonly schema_version: number
    readonly scenarios: readonly {readonly id: string, readonly covers: string,
      readonly items: readonly MemoryItem[]}[]
  }>('compressor-items.json')
  const golden = loadJson<{
    readonly schema_version: number
    readonly prompts: Readonly<Record<string, string>>
  }>('compressor-items-expected.json')
  assert.equal(fixture.schema_version, golden.schema_version)
  assert.deepEqual(
    fixture.scenarios.map(scenario => scenario.id).sort(),
    Object.keys(golden.prompts).sort(),
  )
  for (const scenario of fixture.scenarios) {
    assert.equal(
      compressorPrompt(scenario.items),
      golden.prompts[scenario.id],
      `${scenario.id}: ${scenario.covers}`,
    )
  }
  // Guard the premise: the scenario must actually exercise both hazards.
  const sorted = golden.prompts['sorted-keys-and-float-ts']!
  // Code-point key order, which JavaScript would otherwise reorder.
  assert.match(sorted, /"10": "ten", "2": "two"/u)
  // An integral float renders without a decimal point on BOTH sides, because the
  // oracle routes this through prompt_json. json.dumps would have written 1.0 here,
  // which no JavaScript number can express.
  assert.match(sorted, /"ts": 1\}/u)
  assert.doesNotMatch(sorted, /"ts": 1\.0/u)
})

test('the Proactive selector rejects output that is not contract-shaped', async () => {
  const good = new GatewayProactivity({
    gateway: new ScriptedGateway([], '{"speak":true,"suggestion_id":"s-1","progress_class":"milestone","reason":"因为"}'),
    model: 'm',
    proactivityPreset: 'balanced',
  })
  assert.deepEqual(await good.select(emptyView),
    {speak: true, suggestion_id: 's-1', progress_class: 'milestone', reason: '因为'})

  for (const text of ['not json', '{}', '{"speak":"yes","suggestion_id":null,"reason":"r"}',
    '{"speak":true,"suggestion_id":7,"progress_class":"milestone","reason":"r"}',
    '{"speak":true,"suggestion_id":null,"progress_class":null}',
    '{"speak":true,"suggestion_id":"s-1","reason":"missing classification"}']) {
    const bad = new GatewayProactivity({
      gateway: new ScriptedGateway([], text),
      model: 'm',
      proactivityPreset: 'balanced',
    })
    await assert.rejects(bad.select(emptyView), TypeError, text)
  }
})

test('the Proactive selector preserves its structured progress decision', async () => {
  const proactive = new GatewayProactivity({
    gateway: new ScriptedGateway(
      [],
      '{"speak":true,"suggestion_id":"s-1","progress_class":"routine_delta","reason":"file count changed"}',
    ),
    model: 'm',
    proactivityPreset: 'eager',
  })

  assert.deepEqual(await proactive.select(emptyView), {
    speak: true,
    suggestion_id: 's-1',
    progress_class: 'routine_delta',
    reason: 'file count changed',
  })
})

test('the Proactive selector receives the selected proactivity policy at its model boundary', async () => {
  const systems = new Map<string, string>()
  for (const preset of ['conservative', 'balanced', 'eager'] as const) {
    const gateway = new ScriptedGateway(
      [],
      '{"speak":false,"suggestion_id":null,"progress_class":null,"reason":"routine"}',
    )
    const proactive = new GatewayProactivity({gateway, model: 'm', proactivityPreset: preset})

    await proactive.select(emptyView)

    const system = gateway.completions[0]?.system
    assert.ok(system !== undefined)
    assert.match(system, new RegExp(`<proactivity_policy preset="${preset}">`, 'u'))
    systems.set(preset, system)
  }

  assert.equal(new Set(systems.values()).size, 3)
  assert.match(systems.get('conservative') ?? '', /action_required.*blocker.*验证证据.*milestone/u)
  assert.match(systems.get('balanced') ?? '', /改变用户对任务状态理解的 milestone/u)
  assert.match(systems.get('eager') ?? '', /首次出现的具体工作方向/u)
  assert.doesNotMatch(systems.get('eager') ?? '', /开始或完成验证/u)

  for (const system of systems.values()) {
    const policy = /<proactivity_policy[^>]*>([\s\S]*?)<\/proactivity_policy>/u.exec(system)?.[1]
    assert.match(policy ?? '', /trusted_user.*静默/u)
  }
  for (const preset of ['balanced', 'eager'] as const) {
    const system = systems.get(preset) ?? ''
    assert.doesNotMatch(system, /常规调查结论、实现细节、计划、计数和中间解释/u)
    assert.doesNotMatch(system, /只有需要用户行动或决定、出现风险或阻塞/u)
  }
})

test('compressor selects verified source records without accepting generated facts', async () => {
  const items = [{channel:'conversation',seq:1,ts:1,trust:'trusted_user',priority:100,content:{text:'34 fixtures passed; audit pending'},refs:[],outcome:null}] as MemoryItem[]
  const gateway = new ScriptedGateway([], JSON.stringify({refs:['conversation:1']}))
  const summary = await new GatewayCompressor({gateway,model:'qwen-flash'}).compress(items)
  assert.match(summary,/34 fixtures passed; audit pending/)
  assert.match(summary,/conversation:1/)
  assert.ok(gateway.completions[0]?.jsonSchema)
  for (const output of ['39 fixtures passed', '{"refs":["conversation:99"]}', '{"refs":["conversation:1"],"summary":"39 fixtures passed"}', '{"refs":[]}', '{"refs":["conversation:1","conversation:1"]}']) {
    await assert.rejects(new GatewayCompressor({gateway:new ScriptedGateway([],output),model:'qwen-flash'}).compress(items))
  }
})

test('discovery uses bounded Proactive gateway without speech or execution', async () => {
  const gateway=new ScriptedGateway([],JSON.stringify({proposals:[]}))
  const proactive=new GatewayProactivity({gateway,model:'same-model',proactivityPreset:'balanced'})
  const snapshot={user_scope:'local',local_date:'2026-09-11',weekday:'Friday',timezone:'Asia/Shanghai',memory:[],evidence_refs:[],recent_delivery:[]}
  assert.deepEqual(await proactive.discover(snapshot,new AbortController().signal),[])
  assert.match(gateway.completions[0]!.system,/json/i,'JSON mode requires an explicit JSON instruction even when source text has no JSON keyword')
  const conflicted=new GatewayProactivity({gateway:new ScriptedGateway([],JSON.stringify({speak:true,suggestion_id:'s-1',progress_class:null,reason:'bad',proposal:{kind:'question',summary:'Q',why_now:'Now',evidence_refs:['conversation:1'],memory_refs:[]}})),model:'same-model',proactivityPreset:'balanced'})
  await assert.rejects(conflicted.select(emptyView),/契约/)
})

test('discovery treats unusable proposals as silence instead of failing the caller, and still returns valid ones',async()=>{
 // Discovery is optional: a model that returns string memory_refs, an over-long summary or non-JSON text must not
 // throw into the source pipeline that awaits it. A well-formed proposal is returned unchanged.
 const snapshot={user_scope:'local',local_date:'2026-09-11',weekday:'Friday',timezone:'Asia/Shanghai',memory:[],evidence_refs:['conversation:1'],recent_delivery:[]}
 const discover=(text:string)=>new GatewayProactivity({gateway:new ScriptedGateway([],text),model:'m',proactivityPreset:'balanced'}).discover(snapshot,new AbortController().signal)
 const base={kind:'question',summary:'Q',why_now:'Now',evidence_refs:['conversation:1'],memory_refs:[]}
 assert.deepEqual(await discover(JSON.stringify({proposals:[{...base,memory_refs:['entry-1']}]})),[base],'an invalid memory ref does not discard valid mail evidence')
 assert.deepEqual(await discover(JSON.stringify({proposals:[{...base,summary:'x'.repeat(201)}]})),[])
 assert.deepEqual(await discover('not json at all'),[])
 assert.deepEqual(await discover(JSON.stringify({proposals:[{...base,extra:true}]})),[])
 assert.deepEqual(await discover(JSON.stringify({proposal:base})),[],'the single-proposal shape is gone')
 assert.deepEqual(await discover(JSON.stringify({proposals:[base]})),[base])
 const other={...base,summary:'R'}
 assert.deepEqual(await discover(JSON.stringify({proposals:[{...base,extra:true},other]})),[other],'one unusable item does not cost the valid ones')
 const four=['A','B','C','D'].map(summary=>({...base,summary}))
 assert.deepEqual((await discover(JSON.stringify({proposals:four}))).map(p=>p.summary),['A','B','C'],'at most three per window')
})

test('read-only preparation makes one completion and rejects invented or stale snapshot references',async()=>{
 const snapshot={user_scope:'local',local_date:'2026-09-14',weekday:'Monday',timezone:'Asia/Shanghai',memory:[],evidence_refs:['file:allowed'],recent_delivery:[]}
 const proposal={kind:'question' as const,summary:'Review project',why_now:'meeting today',evidence_refs:['file:allowed'],memory_refs:[]}
 const gateway=new ScriptedGateway([],JSON.stringify({text:'A source-grounded outline',evidence_refs:['file:allowed'],memory_refs:[]}))
 const writer=new GatewayPersonalWriter({gateway,model:'same'})
 const prepared=await writer.prepareProposal(snapshot,proposal,new AbortController().signal)
 assert.equal(prepared?.prepared.trust,'untrusted_external')
 assert.equal(prepared?.prepared.text,'A source-grounded outline')
 assert.equal(gateway.completions.length,1)
 assert.equal(Object.hasOwn(gateway.completions[0]!,'tools'),false)
 for(const refs of [{evidence_refs:['file:invented'],memory_refs:[]},{evidence_refs:[],memory_refs:[{entry_id:'missing',version:1}]}]){
  const invalid=new GatewayPersonalWriter({gateway:new ScriptedGateway([],JSON.stringify({text:'Do this',...refs})),model:'same'})
  assert.equal(await invalid.prepareProposal(snapshot,proposal,new AbortController().signal),null)
 }
 const brief=await writer.prepareBrief(snapshot,{kind:'outlook',local_date:'2026-09-14',timezone:'Asia/Shanghai',scheduled_at:'2026-09-14T00:30:00Z',dedupe_key:'brief:test'},new AbortController().signal)
 assert.equal(brief?.action_label,'查看简报')
 assert.equal(gateway.completions.length,2)
 // A proposal's text is NearSide talking to the user: the rules stay rules, never section labels or disclaimers.
 const proposalSystem=gateway.completions[0]!.system,briefSystem=gateway.completions[1]!.system
 assert.match(proposalSystem,/NearSide talking to the user/);assert.match(proposalSystem,/never restate them to the user/)
 assert.match(proposalSystem,/No headings, no bracketed or bold section labels/);assert.match(proposalSystem,/no statement that you will not act/)
 assert.match(proposalSystem,/little to add, keep it to one sentence/)
 assert.doesNotMatch(briefSystem,/NearSide talking to the user/,'a brief keeps its own voice rules')
 assert.match(briefSystem,/mention limited coverage only when it changes what the user should do/)
})


test('preparation rejects a stale active-memory version and skips an empty snapshot',async()=>{
 const memory={id:'m',version:2,content:'Meeting plan',kind:'plan' as const,origin:'stated' as const,source_refs:[{type:'conversation' as const,ref:'conversation:1',observed_at:'2026-09-14T00:00:00Z'}],observed_at:'2026-09-14T00:00:00Z',recorded_at:'2026-09-14T00:00:00Z',topic:'work',status:'active' as const,corrected_to:null,confidence_note:null}
 const snapshot={user_scope:'local',local_date:'2026-09-14',weekday:'Monday',timezone:'Asia/Shanghai',memory:[memory],evidence_refs:[],recent_delivery:[]}
 const proposal={kind:'question' as const,summary:'Meeting',why_now:'today',evidence_refs:[],memory_refs:[{entry_id:'m',version:2}]}
 const gateway=new ScriptedGateway([],JSON.stringify({text:'Prepared',evidence_refs:[],memory_refs:[{entry_id:'m',version:1}]}))
 const writer=new GatewayPersonalWriter({gateway,model:'same'})
 assert.equal(await writer.prepareProposal(snapshot,proposal,new AbortController().signal),null)
 assert.equal(await writer.prepareProposal({...snapshot,memory:[]},proposal,new AbortController().signal),null)
 assert.equal(gateway.completions.length,1)
})


test('Proactive receives the actual progress trigger, not an unlabelled snapshot', async () => {
  const gateway = new ScriptedGateway([], '{"speak":false,"suggestion_id":null,"progress_class":"routine_delta","reason":"counter only"}')
  const proactive = new GatewayProactivity({gateway, model: 'm', proactivityPreset: 'eager'})
  await proactive.select({...emptyView, trigger_kind: 'progress'})
  assert.match(gateway.completions[0]!.prompt, /当前触发事件：progress/u)
})

test('task verifier sends its actual decision schema through the JSON-object gateway and applies a correction',async()=>{
 const {OpenAIModelGateway}=await import('../src/model/model-gateway.js'),{TaskService}=await import('../src/personal-agent/tasks.js'),{taskDecisionSchema}=await import('../src/personal-agent/task-loop.js'),{z}=await import('zod')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'task-verifier-schema-')),tasks=new TaskService(join(dir,'tasks.json'))
 try{
  await tasks.open();const task=await tasks.delegate('declare',{conversation_id:'c',goal:'Three steps',acceptance:['three distinct steps'],origin_ref:'user:1'}),fence={task_id:task.id,control_revision:0,goal_revision:0}
  await tasks.recordDelivery(fence,'first','Step one only');const evidence=tasks.evidence(task.id)
  const decision={kind:'correct' as const,instruction:'Provide all three distinct steps',evidence_refs:[evidence[0]!.ref]};let requests=0,receivedSchema:unknown,receivedFormat:unknown
  const gateway=new OpenAIModelGateway({baseUrl:'https://example.invalid/v1',apiKey:'test',clock:new VirtualClock(),metrics:{record:()=>undefined},fetch:(_url,init)=>{
   assert.ok(typeof init?.body==='string')
   const body=JSON.parse(init.body) as {messages:{role:string;content:string}[];response_format:unknown},prompt=JSON.parse(body.messages.find(message=>message.role==='user')!.content) as {output_schema:unknown}
   requests++;receivedFormat=body.response_format;receivedSchema=prompt.output_schema
   return Promise.resolve(new Response(JSON.stringify({choices:[{message:{content:JSON.stringify(decision)}}]}),{status:200}))
  }})
  const verifier=new GatewayTaskVerifier({gateway,model:'test'}),actual=await verifier.evaluateTask(task,evidence,new AbortController().signal)
  assert.deepEqual(receivedFormat,{type:'json_object'});assert.deepEqual(receivedSchema,z.toJSONSchema(taskDecisionSchema));assert.deepEqual(actual,decision);const corrected=await tasks.applyDecision(fence,actual);assert.equal(corrected.corrections,1);assert.equal(corrected.phase,'queued');assert.equal(requests,1)
 }finally{await tasks.close();await rm(dir,{recursive:true,force:true})}
})

test('task evaluation separates accepted user steering from executor evidence and requests durable reconciliation',async()=>{
 const {TaskService}=await import('../src/personal-agent/tasks.js'),dir=await mkdtemp(join(await realpath(tmpdir()),'task-input-verifier-')),tasks=new TaskService(join(dir,'tasks.json'))
 try{await tasks.open();let task=await tasks.delegate('declare',{conversation_id:'c',goal:'red',acceptance:['red observed'],origin_ref:'user:1'});let fence={task_id:task.id,control_revision:0,goal_revision:0};await tasks.bindWork(fence,'work','session');task=await tasks.controlClient('take',fence,'client','takeover');fence={...fence,control_revision:task.control_revision};await tasks.input('blue',fence,task.controller,'session','Change goal to blue',()=>Promise.resolve('accepted'));task=await tasks.controlClient('return',fence,'client','return')
 const decision={kind:'reconcile',input_refs:['blue'],goal_change:{goal:'blue',acceptance:['blue observed']}},gateway=new ScriptedGateway([],JSON.stringify(decision)),verifier=new GatewayTaskVerifier({gateway,model:'test'})
 const evaluate=verifier.evaluateTask.bind(verifier) as (...args:unknown[])=>Promise<unknown>;assert.deepEqual(await evaluate(task,[],new AbortController().signal,tasks.inputReceipts(task.id)),decision)
 const prompt=JSON.parse(gateway.completions[0]!.prompt) as {accepted_user_inputs:{request_id:string;text:string}[]};assert.deepEqual(prompt.accepted_user_inputs.map(x=>({request_id:x.request_id,text:x.text})),[{request_id:'blue',text:'Change goal to blue'}])
 }finally{await tasks.close();await rm(dir,{recursive:true,force:true})}
})

test('workbench generation includes its schema in the provider-visible prompt',async()=>{
 const gateway=new ScriptedGateway([],JSON.stringify({cards:[]}))
 const writer=new GatewayPersonalWriter({gateway,model:'same'})
 await writer.generateContext([{candidate_id:'c1',id:'c1',version:'v1',content:'A project document',tab:'ideas',primaryFileId:'doc',refs:[{entry_id:'source:doc',version:'v1'}],excerpt:'A project document',reason_code:'document_idea',root:'/project',priority:0,mtime_ms:1}],new AbortController().signal)
 const prompt=JSON.parse(gateway.completions[0]!.prompt) as {output_schema:{properties:{cards:unknown}}}
 assert.ok(prompt.output_schema.properties.cards)
 assert.doesNotMatch(gateway.completions[0]!.prompt,/\/project/u)
 assert.match(gateway.completions[0]!.system,/正文只写一句话/u)
 assert.match(gateway.completions[0]!.system,/每类最多三张/u)
 assert.equal(gateway.completions[0]!.maxTokens,4000,'nine full cards fit under the ceiling')
 const sent=(JSON.parse(gateway.completions[0]!.prompt) as {candidates:Record<string,unknown>[]}).candidates
 assert.deepEqual(sent,[{key:'c1',tab:'ideas',excerpt:'A project document',reason_code:'document_idea'}],'identifiers and refs stay with the adapter')
})
test('context cards cite short keys, and the adapter restores each candidate, its tab and its refs',async()=>{
 const candidate=(id:string,tab:'ideas'|'goals',refs:number)=>({candidate_id:id,id,version:'v1',content:'x',tab,primaryFileId:null,refs:Array.from({length:refs},(_,i)=>({entry_id:'source:'+id+String(i),version:'v'+String(i)})),excerpt:'x',reason_code:tab==='goals'?'project_direction' as const:'document_idea' as const,root:'project:'+id,priority:3,mtime_ms:0})
 const candidates=[candidate('long-idea-a','ideas',6),candidate('long-idea-b','ideas',1),candidate('long-goal','goals',2)]
 const card=(key:string,title:string)=>({key,title,body:'B',why:null,next:null})
 const reply={recap:{text:'近况',keys:['c1']},cards:[card('c1','a'),card('c9','forged'),card('c2','idea'),card('c3','goal'),{...card('c2','no refs'),refs:[]},card('c2','b')]}
 const gateway=new ScriptedGateway([],JSON.stringify(reply))
 const result=await new GatewayPersonalWriter({gateway,model:'m'}).generateContext(candidates,new AbortController().signal)
 assert.deepEqual(result.cards.map(item=>[item.candidate_id,item.tab,item.title]),[['long-idea-a','ideas','a'],['long-idea-b','ideas','idea'],['long-goal','goals','goal'],['long-idea-b','ideas','b']],'a forged key or an unknown field drops only that card')
 assert.deepEqual(result.cards[2]!.refs,candidates[2]!.refs)
 assert.equal('recap' in result,false,'a stray recap from the model is ignored: there is no todo recap any more')
 assert.doesNotMatch(gateway.completions[0]!.system??'',/todos|recap/u,'the prompt no longer asks for todos or a recap')
})
test('a cut-off context reply retries once with half the candidates, and each tab keeps at most three cards',async()=>{
 const candidate=(id:string)=>({candidate_id:id,id,version:'v1',content:'A project document',tab:'goals' as const,primaryFileId:id,refs:[{entry_id:'source:'+id,version:'v1'}],excerpt:'A project document',reason_code:'project_direction' as const,root:'/project',priority:0,mtime_ms:1})
 const card=(key:string)=>({key,title:'T'+key,body:'B',why:null,next:null})
 const replies=['{"recap":null,"cards":[{"key":"c1","title":"cut',JSON.stringify({recap:null,cards:[card('c1'),card('c2'),card('c3'),card('c4'),card('c5')]})]
 const prompts:string[]=[]
 const gateway={complete:(request:CompleteRequest)=>{prompts.push(request.prompt);return Promise.resolve({text:replies.shift()!})}} as unknown as ModelGateway
 const result=await new GatewayPersonalWriter({gateway,model:'m'}).generateContext([...['a','b','c','d'].map(candidate),{...candidate('e'),tab:'ideas' as const}],new AbortController().signal)
 assert.equal(prompts.length,2);assert.equal((JSON.parse(prompts[1]!) as {candidates:unknown[]}).candidates.length,3)
 assert.deepEqual(result.cards.map(item=>item.candidate_id),['a','b','c'],'the retry only knows its own three keys, and each tab keeps at most three')
 const broken={complete:()=>Promise.resolve({text:'{'})} as unknown as ModelGateway
 await assert.rejects(new GatewayPersonalWriter({gateway:broken,model:'m'}).generateContext([candidate('a'),candidate('b')],new AbortController().signal),SyntaxError,'a second failure surfaces for the backoff')
})
test('workbench generation allows no candidates and makes no model call',async()=>{
 const gateway=new ScriptedGateway([],JSON.stringify({cards:[]}))
 const writer=new GatewayPersonalWriter({gateway,model:'same'})
 assert.deepEqual(await writer.generateContext([],new AbortController().signal),{cards:[]})
 assert.equal(gateway.completions.length,0)
})
test('a queued digest batch re-checks consent when it leaves the lane, and never sends after revocation',async()=>{
 class HeldGateway extends ScriptedGateway{release!:()=>void
  override complete(request:CompleteRequest):Promise<GatewayCompletion>{this.completions.push(request);if(this.completions.length>1)return Promise.resolve({text:JSON.stringify({digests:[]})});return new Promise(r=>{this.release=()=>r({text:JSON.stringify({cards:[]})})})}}
 const gateway=new HeldGateway(),writer=new GatewayPersonalWriter({gateway,model:'same'})
 const candidate={candidate_id:'c1',id:'c1',version:'v1',content:'x',tab:'ideas' as const,primaryFileId:'doc',refs:[{entry_id:'source:doc',version:'v1'}],excerpt:'x',reason_code:'document_idea' as const,root:'/p',priority:0,mtime_ms:1}
 const foreground=writer.generateContext([candidate],new AbortController().signal)
 let consented=true
 const digest=writer.generateDigests([{project_key:'k',name:'p',signals:{tier:1,own_commits_30d:0,last_own_commit_days:null,last_modified_days:0},documents:[{entry_id:'source:doc',version:'v1',document:'README.md',excerpt:'x'}]}],new AbortController().signal,()=>{if(!consented)throw Error('processing_consent_required')})
 await new Promise(r=>setImmediate(r));assert.equal(gateway.completions.length,1,'the digest waits behind foreground work')
 consented=false;gateway.release();await foreground
 await assert.rejects(digest,/processing_consent_required/u);assert.equal(gateway.completions.length,1,'no digest request was sent')
})


test('coding evaluator cannot complete from prose, truncated checks, or another work/session',async()=>{
 const {TaskService}=await import('../src/personal-agent/tasks.js'),dir=await mkdtemp(join(await realpath(tmpdir()),'task-proof-')),tasks=new TaskService(join(dir,'tasks.json'))
 try{
  await tasks.open();const task=await tasks.delegate('declare',{conversation_id:'c',execution_route:'codex',goal:'Run checks',acceptance:['actual check output'],origin_ref:'user:1'}),fence={task_id:task.id,control_revision:0,goal_revision:0}
  await tasks.bindWork(fence,'work','session')
  await tasks.appendEvent({task_id:task.id,work_id:'work',session_id:'session',thread_id:'thread',turn_id:'turn',item_id:'check',kind:'tool',stage:'completed',text:JSON.stringify({type:'commandExecution',status:'completed',command:'node --test',output:'1 passed',exit_code:0}),refs:[]},'check')
  await tasks.recordWorkOutcome('work','ok',{worker:'codex',final_message:'All tests and UI passed'})
  const current=tasks.get(task.id),valid=tasks.evidence(task.id),decision={kind:'complete',evidence_refs:[valid[0]!.ref],criteria:[{index:0,evidence_refs:[valid[0]!.ref]}]}
  for(const invalid of [
   {...valid[0]!,observations:[]},
   {...valid[0]!,outcome:'failed'},
   {...valid[0]!,observations:[{...valid[0]!.observations[0]!,text:JSON.stringify({type:'commandExecution',status:'completed',command:'node --test',output:'test failed',exit_code:1})}]},
   {...valid[0]!,observations:[{...valid[0]!.observations[0]!,text_truncated:true}]},
   {...valid[0]!,observations:[{...valid[0]!.observations[0]!,thread_id:undefined}]},
   {...valid[0]!,observations:[{...valid[0]!.observations[0]!,text:JSON.stringify({type:'mcpToolCall',server:'cua_live',tool:'js',status:'completed',is_error:true,readback:'tool failed'})}]},
   {...valid[0]!,observations:[{...valid[0]!.observations[0]!,work_id:'other'}]},
   {...valid[0]!,observations:[{...valid[0]!.observations[0]!,session_id:'other'}]},
   {...valid[0]!,observations:[{...valid[0]!.observations[0]!,text:'commandExecution completed'}]},
  ]){
   const gateway=new ScriptedGateway([],JSON.stringify(decision)),verifier=new GatewayTaskVerifier({gateway,model:'test'})
   assert.equal((await verifier.evaluateTask(current,[invalid],new AbortController().signal)).kind,'wait')
   assert.equal((await verifier.evaluateTask({...current,execution_route:undefined},[invalid],new AbortController().signal)).kind,'wait')
  }
  const gateway=new ScriptedGateway([],JSON.stringify(decision)),verifier=new GatewayTaskVerifier({gateway,model:'test'})
  assert.deepEqual(await verifier.evaluateTask(current,valid,new AbortController().signal),decision)
  assert.deepEqual((JSON.parse(gateway.completions[0]!.prompt) as {evidence:{observations:unknown}[]}).evidence[0]!.observations,valid[0]!.observations)
  const mcp=structuredClone(valid);mcp[0]!.observations[0]!.text=JSON.stringify({type:'mcpToolCall',server:'cua_live',tool:'js',status:'completed',is_error:false,readback:'Counter value: 1'})
  assert.deepEqual(await verifier.evaluateTask(current,mcp,new AbortController().signal),decision)
 }finally{await tasks.close();await rm(dir,{recursive:true,force:true})}
})


test('coding evaluator can use complete later checks despite an unrelated truncated observation',async()=>{
 const {TaskService}=await import('../src/personal-agent/tasks.js'),dir=await mkdtemp(join(await realpath(tmpdir()),'task-partial-proof-')),tasks=new TaskService(join(dir,'tasks.json'))
 try{
  await tasks.open();const task=await tasks.delegate('declare',{conversation_id:'c',execution_route:'codex',goal:'Verify the fix',acceptance:['actual check output'],origin_ref:'user:1'})
  await tasks.bindWork({task_id:task.id,control_revision:0,goal_revision:0},'work','session')
  const identity={task_id:task.id,work_id:'work',session_id:'session',thread_id:'thread',turn_id:'turn',kind:'tool' as const,stage:'completed' as const,refs:[]}
  await tasks.appendEvent({...identity,item_id:'docs',text_truncated:true,text:'Truncated tool documentation'},'docs')
  await tasks.appendEvent({...identity,item_id:'test',text:JSON.stringify({type:'commandExecution',status:'completed',command:'node --test',output:'1 passed',exit_code:0})},'test')
  await tasks.recordWorkOutcome('work','ok',{worker:'codex',final_message:'Done'})
  const current=tasks.get(task.id),evidence=tasks.evidence(task.id),decision={kind:'complete',evidence_refs:[evidence[0]!.ref],criteria:[{index:0,evidence_refs:[evidence[0]!.ref]}]}
  assert.equal(evidence[0]!.observations_truncated,true)
  const gateway=new ScriptedGateway([],JSON.stringify(decision)),verifier=new GatewayTaskVerifier({gateway,model:'test'})
  assert.deepEqual(await verifier.evaluateTask(current,evidence,new AbortController().signal),decision)
  assert.equal((JSON.parse(gateway.completions[0]!.prompt) as {evidence:{observations_truncated:boolean}[]}).evidence[0]!.observations_truncated,true)
  const mcp=structuredClone(evidence);mcp[0]!.observations[1]!.text=JSON.stringify({type:'mcpToolCall',server:'cua_live',tool:'js',status:'completed',is_error:false,readback:'Counter value: 2'})
  assert.deepEqual(await verifier.evaluateTask(current,mcp,new AbortController().signal),decision)
  for(const incomplete of [evidence,mcp]){
   incomplete[0]!.observations[1]!.text_truncated=true
   assert.equal((await verifier.evaluateTask(current,incomplete,new AbortController().signal)).kind,'wait')
  }
 }finally{await tasks.close();await rm(dir,{recursive:true,force:true})}
})

test('a verifier completion must map every criterion to evidence, and listing files is not a check',async()=>{
 const {TaskService}=await import('../src/personal-agent/tasks.js'),dir=await mkdtemp(join(await realpath(tmpdir()),'task-criteria-')),tasks=new TaskService(join(dir,'tasks.json'))
 try{
  await tasks.open();const task=await tasks.delegate('declare',{conversation_id:'c',execution_route:'codex',goal:'Fix and test',acceptance:['bug fixed','tests pass'],origin_ref:'user:1'}),fence={task_id:task.id,control_revision:0,goal_revision:0}
  await tasks.bindWork(fence,'work','session')
  const identity={task_id:task.id,work_id:'work',session_id:'session',thread_id:'thread',turn_id:'turn',kind:'tool' as const,stage:'completed' as const,refs:[]}
  await tasks.appendEvent({...identity,item_id:'ls',text:JSON.stringify({type:'commandExecution',status:'completed',command:"/bin/zsh -lc 'cd app && ls -la'",output:'a b',exit_code:0})},'ls')
  await tasks.recordWorkOutcome('work','ok',{worker:'codex',final_message:'Done'})
  const current=tasks.get(task.id),ref=tasks.evidence(task.id)[0]!.ref,run=async(decision:object)=>new GatewayTaskVerifier({gateway:new ScriptedGateway([],JSON.stringify(decision)),model:'test'}).evaluateTask(current,tasks.evidence(task.id),new AbortController().signal)
  assert.equal((await run({kind:'complete',evidence_refs:[ref],criteria:[{index:0,evidence_refs:[ref]}]})).kind,'wait','criterion 1 has no evidence')
  assert.equal((await run({kind:'complete',evidence_refs:[ref]})).kind,'wait','no mapping at all')
  assert.equal((await run({kind:'complete',evidence_refs:[ref],criteria:[{index:0,evidence_refs:[ref]},{index:1,evidence_refs:[ref]}]})).kind,'wait','ls is not a check')
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('a coding task without criteria completes on a bound check, and wrapped no-ops are not checks',async()=>{
 const {TaskService}=await import('../src/personal-agent/tasks.js')
 const verdict=async(command:string)=>{
  const dir=await mkdtemp(join(await realpath(tmpdir()),'task-check-')),tasks=new TaskService(join(dir,'tasks.json'))
  try{
   await tasks.open();const task=await tasks.delegate('declare',{conversation_id:'c',execution_route:'codex',goal:'Fix and test',acceptance:[],origin_ref:'user:1'}),fence={task_id:task.id,control_revision:0,goal_revision:0}
   await tasks.bindWork(fence,'work','session')
   await tasks.appendEvent({task_id:task.id,work_id:'work',session_id:'session',thread_id:'thread',turn_id:'turn',kind:'tool',stage:'completed',refs:[],item_id:'check',text:JSON.stringify({type:'commandExecution',status:'completed',command,output:'ok',exit_code:0})},'check')
   await tasks.recordWorkOutcome('work','ok',{worker:'codex',final_message:'Done'})
   const ref=tasks.evidence(task.id)[0]!.ref
   return (await new GatewayTaskVerifier({gateway:new ScriptedGateway([],JSON.stringify({kind:'complete',evidence_refs:[ref]})),model:'test'}).evaluateTask(tasks.get(task.id),tasks.evidence(task.id),new AbortController().signal)).kind
  }finally{await rm(dir,{recursive:true,force:true})}
 }
 assert.equal(await verdict('node --test'),'complete')
 assert.equal(await verdict('env CI=1 node --test'),'complete')
 assert.equal(await verdict('cat README.md\nnode --test'),'complete')
 assert.equal(await verdict('command true'),'wait')
 assert.equal(await verdict('env'),'wait')
 assert.equal(await verdict("/bin/zsh -lc 'cd app && ls'"),'wait')
})

test('a check observed in another session of the same task does not prove a work bound to a different session',async()=>{
 const {TaskService}=await import('../src/personal-agent/tasks.js'),dir=await mkdtemp(join(await realpath(tmpdir()),'task-work-session-')),tasks=new TaskService(join(dir,'tasks.json'))
 try{
  await tasks.open();const task=await tasks.delegate('declare',{conversation_id:'c',execution_route:'codex',goal:'Fix and test',acceptance:[],origin_ref:'user:1'}),fence={task_id:task.id,control_revision:0,goal_revision:0}
  await tasks.bindWork(fence,'work','session-a');await tasks.bindWork(fence,'other','session-b')
  await tasks.appendEvent({task_id:task.id,work_id:'work',session_id:'session-b',thread_id:'thread',turn_id:'turn',kind:'tool',stage:'completed',refs:[],item_id:'check',text:JSON.stringify({type:'commandExecution',status:'completed',command:'node --test',output:'ok',exit_code:0})},'check')
  await tasks.recordWorkOutcome('work','ok',{worker:'codex',final_message:'Done'})
  const ref=tasks.evidence(task.id)[0]!.ref
  assert.equal((await new GatewayTaskVerifier({gateway:new ScriptedGateway([],JSON.stringify({kind:'complete',evidence_refs:[ref]})),model:'test'}).evaluateTask(tasks.get(task.id),tasks.evidence(task.id),new AbortController().signal)).kind,'wait')
 }finally{await rm(dir,{recursive:true,force:true})}
})

test('verifier retries once with validation_feedback when the reply is unparsable, schema-invalid, or cites unknown/missing/out-of-range refs',async()=>{
 const {TaskService}=await import('../src/personal-agent/tasks.js'),{TaskCheckError}=await import('../src/personal-agent/task-loop.js'),{GatewayError}=await import('../src/model/model-gateway.js')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'task-verifier-retry-')),tasks=new TaskService(join(dir,'tasks.json'))
 try{
  await tasks.open();const task=await tasks.delegate('declare',{conversation_id:'c',execution_route:'codex',goal:'Fix',acceptance:['tests pass'],origin_ref:'user:1'}),fence={task_id:task.id,control_revision:0,goal_revision:0}
  await tasks.bindWork(fence,'work','session')
  await tasks.appendEvent({task_id:task.id,work_id:'work',session_id:'session',thread_id:'thread',turn_id:'turn',kind:'tool',stage:'completed',refs:[],item_id:'check',text:JSON.stringify({type:'commandExecution',status:'completed',command:'node --test',output:'ok',exit_code:0})},'check')
  await tasks.recordWorkOutcome('work','ok',{worker:'codex',final_message:'Done'})
  const current=tasks.get(task.id),ref=tasks.evidence(task.id)[0]!.ref
  const good=JSON.stringify({kind:'complete',evidence_refs:[ref],criteria:[{index:0,evidence_refs:[ref]}]})
  const cases:[string,string][]=[['not json','json_parse'],[JSON.stringify({kind:'wait',reason:'hold',evidence_refs:[],criteria:[{index:0,evidence_refs:[ref]}]}),'schema'],[JSON.stringify({kind:'correct',instruction:'retry',evidence_refs:['call_00_x']}),'evidence_ref'],[JSON.stringify({kind:'complete',evidence_refs:[],criteria:[{index:0,evidence_refs:[ref]}]}),'evidence_ref'],[JSON.stringify({kind:'complete',evidence_refs:[ref],criteria:[{index:1,evidence_refs:[ref]}]}),'evidence_ref']]
  for(const [bad,stage] of cases){
   const gateway=new QueuedGateway([bad,good]),actual=await new GatewayTaskVerifier({gateway,model:'test'}).evaluateTask(current,tasks.evidence(task.id),new AbortController().signal)
   assert.equal(actual.kind,'complete');assert.equal(gateway.completions.length,2)
   const first=JSON.parse(gateway.completions[0]!.prompt) as {valid_evidence_refs:string[]},second=JSON.parse(gateway.completions[1]!.prompt) as {validation_feedback:{stage:string;valid_evidence_refs:string[];previous_response:string}}
   assert.deepEqual(first.valid_evidence_refs,[ref]);assert.equal(second.validation_feedback.stage,stage);assert.deepEqual(second.validation_feedback.valid_evidence_refs,[ref]);assert.ok(second.validation_feedback.previous_response.length<=2000)
  }
  // Live qwen-max shape: a bare string where an array is required; feedback must name the path and expected type.
  const scalar=new QueuedGateway([JSON.stringify({kind:'complete',evidence_refs:[ref],criteria:[{index:0,evidence_refs:ref}]}),good])
  assert.equal((await new GatewayTaskVerifier({gateway:scalar,model:'test'}).evaluateTask(current,tasks.evidence(task.id),new AbortController().signal)).kind,'complete')
  const repair=(JSON.parse(scalar.completions[1]!.prompt) as {validation_feedback:{issues:{path:string;message:string}[]}}).validation_feedback
  assert.equal(repair.issues[0]?.path,'criteria.0.evidence_refs');assert.match(repair.issues[0]?.message ?? '',/array/)
  const indexed=new QueuedGateway([JSON.stringify({kind:'complete',evidence_refs:[ref],criteria:[{index:3,evidence_refs:[ref]}]}),good])
  await new GatewayTaskVerifier({gateway:indexed,model:'test'}).evaluateTask(current,tasks.evidence(task.id),new AbortController().signal)
  assert.match((JSON.parse(indexed.completions[1]!.prompt) as {validation_feedback:{hint:string}}).validation_feedback.hint,/\[0, 1\)/)
  const twice=new QueuedGateway([JSON.stringify({kind:'complete',evidence_refs:[ref],criteria:[{index:1,evidence_refs:[ref]}]}),JSON.stringify({kind:'complete',evidence_refs:[ref],criteria:[{index:2,evidence_refs:[ref]}]})])
  await assert.rejects(new GatewayTaskVerifier({gateway:twice,model:'test'}).evaluateTask(current,tasks.evidence(task.id),new AbortController().signal),error=>error instanceof TaskCheckError&&error.stage==='evidence_ref'&&error.code==='criterion_index')
  assert.equal(twice.completions.length,2)
  // First reply unknown ref retries; second has valid refs but only inspect-only observations so bound check fails.
  const inspectDir=await mkdtemp(join(await realpath(tmpdir()),'task-verifier-nocheck-')),inspectTasks=new TaskService(join(inspectDir,'tasks.json'))
  await inspectTasks.open();const inspectTask=await inspectTasks.delegate('declare',{conversation_id:'c',execution_route:'codex',goal:'Fix',acceptance:['tests pass'],origin_ref:'user:1'}),inspectFence={task_id:inspectTask.id,control_revision:0,goal_revision:0}
  await inspectTasks.bindWork(inspectFence,'work','session');await inspectTasks.appendEvent({task_id:inspectTask.id,work_id:'work',session_id:'session',thread_id:'thread',turn_id:'turn',kind:'tool',stage:'completed',refs:[],item_id:'ls',text:JSON.stringify({type:'commandExecution',status:'completed',command:'ls',output:'a',exit_code:0})},'ls');await inspectTasks.recordWorkOutcome('work','ok',{worker:'codex'})
  const inspectRef=inspectTasks.evidence(inspectTask.id)[0]!.ref
  const inspectGateway=new QueuedGateway([JSON.stringify({kind:'complete',evidence_refs:[inspectRef],criteria:[{index:0,evidence_refs:['nope']}]}),JSON.stringify({kind:'complete',evidence_refs:[inspectRef],criteria:[{index:0,evidence_refs:[inspectRef]}]})])
  assert.equal((await new GatewayTaskVerifier({gateway:inspectGateway,model:'test'}).evaluateTask(inspectTasks.get(inspectTask.id),inspectTasks.evidence(inspectTask.id),new AbortController().signal)).kind,'wait')
  await inspectTasks.close();await rm(inspectDir,{recursive:true,force:true})
  const transport=new QueuedGateway([],new GatewayError('TimeoutError'))
  await assert.rejects(new GatewayTaskVerifier({gateway:transport,model:'test'}).evaluateTask(current,tasks.evidence(task.id),new AbortController().signal),error=>error instanceof TaskCheckError&&error.stage==='model_call'&&error.code==='timeout_error')
  assert.equal(transport.completions.length,1)
 }finally{await tasks.close();await rm(dir,{recursive:true,force:true})}
})


test('compressor rejects oversized excerpts without truncating source facts', async () => {
  const items = [{channel:'conversation',seq:1,ts:1,trust:'untrusted_external',priority:100,content:{text:'x'.repeat(16001)},refs:[],outcome:null}] as MemoryItem[]
  await assert.rejects(new GatewayCompressor({gateway:new ScriptedGateway([],JSON.stringify({refs:['conversation:1']})),model:'qwen-flash'}).compress(items),/exceeds budget/)
  const gateway = new ScriptedGateway([], 'must not be used')
  assert.equal(await new GatewayCompressor({gateway,model:'qwen-flash'}).compress([]),'')
  assert.equal(gateway.completions.length,0)
})


test('compressor fits whole selected records and preserves trust, time, refs and source order', async () => {
  const items = [
    {channel:'codex',seq:1,ts:1,trust:'untrusted_external',priority:50,content:{text:'x'.repeat(17000)},refs:[],outcome:'ok'},
    {channel:'codex',seq:2,ts:2,trust:'untrusted_external',priority:50,content:{text:'34 passed; 2 failed; audit is NOT complete'},refs:['conversation:1'],outcome:'unknown'},
    {channel:'conversation',seq:1,ts:3,trust:'trusted_user',priority:100,content:{text:'Do not release'},refs:[],outcome:null},
  ] as MemoryItem[]
  const summary=await new GatewayCompressor({gateway:new ScriptedGateway([],JSON.stringify({refs:['conversation:1','codex:1','codex:2']})),model:'qwen-flash'}).compress(items)
  assert.equal(summary.slice(summary.indexOf('\n')+1),compressorPrompt(items.slice(1)))
})

/** The profile is written by one compaction call; these cover its transport, screening and reference restoration. */
const compactReply=(text:string,refs:string[])=>({about:{text,refs},work:[],interests:[],keywords:[]})
const compactGateway=(reply:(request:CompleteRequest)=>unknown,requests:CompleteRequest[]=[]):ModelGateway=>({complete:(request:CompleteRequest)=>{requests.push(request);return Promise.resolve({text:JSON.stringify(reply(request))})}}) as unknown as ModelGateway

test('Profile compaction restores exact original references and never sends internal ids',async()=>{
 const original={id:'source:'+('a'.repeat(64)),version:'b'.repeat(64),content:'我在设计语音助手',origin:'stated' as const};const requests:CompleteRequest[]=[]
 const result=await new GatewayPersonalWriter({gateway:compactGateway(()=>compactReply('你在设计语音助手。',['e0']),requests),model:'m'}).generateProfile([original],new AbortController().signal)
 assert.equal(requests.length,1,'one compaction call');assert.equal(requests[0]!.usage?.operation,'compact')
 assert.deepEqual(result.about?.refs,[{entry_id:original.id,version:original.version}]);assert.equal(result.about?.text,'你在设计语音助手。')
 assert(!requests[0]!.prompt.includes(original.id));assert(!requests[0]!.prompt.includes(original.version))
})

test('a compaction reply cut off or stopped at the token cap is retried once, and a second failure is not accepted',async()=>{
 const original={id:'plan',version:1,content:'我在设计语音助手',origin:'stated' as const}
 for(const first of [{text:'{"about":{"text":"尚未完成'},{text:'{"about":null,"work":['},{text:JSON.stringify({about:'被截断',work:[]}),finish_reason:'length'}]){
  const requests:CompleteRequest[]=[]
  const gateway={complete:(request:CompleteRequest)=>{requests.push(request);return Promise.resolve(requests.length===1?first:{text:JSON.stringify(compactReply('你在设计语音助手。',['e0']))})}} as unknown as ModelGateway
  const result=await new GatewayPersonalWriter({gateway,model:'m'}).generateProfile([original],new AbortController().signal)
  assert.equal(result.about?.text,'你在设计语音助手。',first.text);assert.equal(requests.length,2);assert.equal(requests[1]!.usage?.operation,'compact.retry')
 }
 const broken={complete:()=>Promise.resolve({text:'{"about":'})} as unknown as ModelGateway
 await assert.rejects(new GatewayPersonalWriter({gateway:broken,model:'m'}).generateProfile([original],new AbortController().signal))
})

test('Profile compaction carries time, author and relation while screening explicit credentials',async()=>{
 const requests:CompleteRequest[]=[]
 await new GatewayPersonalWriter({gateway:compactGateway(()=>compactReply('你考虑请同事协助部署。',['e0']),requests),model:'m'}).generateProfile([{id:'msg',version:1,origin:'inferred',content:'@Alex请协助部署。 password=test-only-secret',observed_at:'2026-10-10T00:00:00Z',source:{kind:'im',project:'IM',document:'消息',sender_id:'self',sender_name:'Self',relation:'self',thread_id:'thread',message_id:'message',parent_id:'outside',mention_ids:['alex']}}],new AbortController().signal)
 assert.equal(requests.length,1);assert(!requests[0]!.prompt.includes('test-only-secret'));assert(requests[0]!.prompt.includes('2026-10-10T00:00:00Z'))
 const input=JSON.parse(requests[0]!.prompt) as {entries:{sender:string;relation:string}[]};assert.equal(input.entries[0]!.sender,'self');assert.equal(input.entries[0]!.relation,'self')
})

test('internal message keys and sender aliases never reach the compacted profile prose',async()=>{
 // Synthetic collaborators and RFC 5737 documentation addresses only.
 const entries=Array.from({length:3},(_,i)=>({id:'message-'+i,version:1,origin:'stated' as const,content:'我设计语音助手 '+i}))
 const reply={about:{text:'你与示例乙（p00000002）和示例丙 p00000001 协作，界面渲染限制（e110）要先验证，参考 Qwen3 与 e2e 测试和 Pi5。',refs:['e0']},work:[{title:'部署 e5',text:'你和示例甲（p00000001）协作（e14、e40、e91）。',refs:['e1']}],interests:[{label:'示例设计',detail:'参考图（e50, e51），本地服务（如192.0.2.10:8080）',refs:['e2']}],keywords:[]}
 const result=await new GatewayPersonalWriter({gateway:compactGateway(()=>reply),model:'m'}).generateProfile(entries,new AbortController().signal)
 const all=[result.about!.text,...(result.work??[]).flatMap(item=>[item.title,item.text]),...result.interests.flatMap(item=>[item.label??'',item.detail??''])].join('\n')
 assert.doesNotMatch(all,/\be\d+\b|\bp[0-9a-f]{8}\b|（[\s,，、–—-]*）|\(\s*\)|\d+\.\d+\.\d+\.\d+/u)
 assert.match(all,/示例乙/u);assert.match(all,/示例丙/u);assert.match(all,/Qwen3/u);assert.match(all,/e2e/u);assert.match(all,/Pi5/u)
})

test('a compacted interest label always seeds the news module, even when its detail is long',async()=>{
 const reply={about:null,work:[],interests:[{label:'AI系统设计',detail:'关'.repeat(118),refs:['e0']}],keywords:[]}
 const result=await new GatewayPersonalWriter({gateway:compactGateway(()=>reply),model:'m'}).generateProfile([{id:'one',version:1,origin:'stated',content:'我关注AI系统设计'}],new AbortController().signal)
 assert.equal(result.interests.length,1);assert.equal(result.interests[0]!.label,'AI系统设计')
 const dir=await mkdtemp(join(await realpath(tmpdir()),'profile-news-')),news=new NewsService({path:join(dir,'news.json'),changed:()=>{/* observer fixture */},firstRefreshMs:null})
 try{await news.open?.();assert.equal(await news.seedInterests(result.interests.map(item=>item.label!)),true,'the news module is seeded from labels')}finally{await news.close?.();await rm(dir,{recursive:true,force:true})}
})


test('timeline writer accepts ordinary signals and restores only supplied short evidence keys',async()=>{
 const card={temporal:{kind:'deadline',dates:[{role:'deadline',date:'2026-10-20',ref:'e0',quote:'2026-10-20'}]},category:'Approval',title:'Check the pending approval',why_now:'Its current status needs checking',facts:[{text:'A request is pending',quote:'request is pending',ref:'e0'}],uncertainty:'No deadline supplied',actions:[{label:'Draft a question',kind:'draft'}],refs:['e0']}
 const gateway=new ScriptedGateway([],JSON.stringify({cards:[card,{...card,refs:['outside']}]}))
 const writer=new GatewayPersonalWriter({gateway,model:'same'})
 const result=await writer.generateTimeline([{id:'ordinary-message',version:'v1',kind:'im',text:'The request is pending. Due 2026-10-20.',observed_at:'2026-10-17T01:00:00Z',relation:'participant'}],{local_date:'2026-10-17',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.equal(result.cards.length,1);assert.deepEqual(result.cards[0]!.refs,['ordinary-message']);assert.equal(result.cards[0]!.facts[0]!.ref,'ordinary-message');assert.equal(result.cards[0]!.temporal?.dates[0]?.ref,'ordinary-message')
})

test('an unverifiable date claim is dropped alone without a repair call, and the card falls back to its reported anchor',async()=>{
 let calls=0
 const card={category:'Design',title:'Clarification design advanced',why_now:'A concrete design choice was recorded',facts:[{text:'Ask a question first',quote:'Ask first',ref:'e0'}],uncertainty:'',actions:[],refs:['e0']}
 const gateway={complete:()=>{calls++;return Promise.resolve({text:JSON.stringify({cards:[{...card,temporal:{kind:'event',dates:[{role:'occurred',date:'2026-10-17',quote:'Ask first',ref:'e0'}]}}]})})}} as unknown as ModelGateway
 const writer=new GatewayPersonalWriter({gateway,model:'same'})
 const result=await writer.generateTimeline([{id:'m',version:'v1',kind:'im',text:'Ask first',observed_at:'2026-10-13T01:00:00Z'}],{local_date:'2026-10-17',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.equal(calls,2,'compose and review only');assert.equal(result.cards.length,1);assert.deepEqual(result.cards[0]!.temporal?.dates,[])
 assert.equal(result.diagnostics?.date_claims_dropped,1)
})

test('a fact quote the composer misquoted loses only the quote without a repair call',async()=>{
 const operations:string[]=[]
 const card={temporal:{kind:'event',dates:[]},category:'Design',title:'Clarification design advanced',why_now:'A concrete design choice was recorded',facts:[{text:'Ask a question first',quote:'Ask a question before acting',ref:'e0'}],uncertainty:'',actions:[],refs:['e0']}
 const gateway={complete:(request:CompleteRequest)=>{operations.push(request.usage?.operation??"");return Promise.resolve({text:JSON.stringify({opening:'今天先看澄清设计',cards:[card]})})}} as unknown as ModelGateway
 const writer=new GatewayPersonalWriter({gateway,model:'same'})
 const result=await writer.generateTimeline([{id:'m',version:'v1',kind:'im',text:'Ask first',observed_at:'2026-10-13T01:00:00Z'}],{local_date:'2026-10-17',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.deepEqual(operations,['compose','review'])
 assert.equal(result.cards.length,1);assert.equal(result.cards[0]!.facts[0]!.text,'Ask a question first');assert.equal(result.cards[0]!.facts[0]!.quote,undefined)
 assert.equal(result.diagnostics?.quotes_dropped,1);assert.equal(result.opening,'今天先看澄清设计')
})

test('the compose prompt asks for the optional question, closing and opening, neutral and without a persona',async()=>{
 let system=''
 const gateway={complete:(request:CompleteRequest)=>{if(request.usage?.operation==='compose')system=request.system;return Promise.resolve({text:JSON.stringify({cards:[]})})}} as unknown as ModelGateway
 await new GatewayPersonalWriter({gateway,model:'same'}).generateTimeline([{id:'m',version:'v1',kind:'im',text:'Ask first',observed_at:'2026-10-13T01:00:00Z'}],{local_date:'2026-10-17',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.match(system,/就填写 question/);assert.match(system,/closing 在本卡引用的原文明确写了/);assert.match(system,/顶层 opening/);assert.match(system,/不扮演角色/)
})

test('each batch receives only the published cards citing its inputs, as keys, and prose never repeats an identifier the request sent',async()=>{
 const prompts:string[]=[]
 const card={temporal:{kind:'event',dates:[]},category:'Release g0',title:'Release prior-card-1 update (g0)',why_now:'g0 slipped',facts:[{text:'Release slipped in g0',quote:'Release slipped',ref:'e0'}],uncertainty:'',actions:[],refs:['e0'],closing:'g0 已完成'}
 const gateway={complete:(request:CompleteRequest)=>{prompts.push(request.prompt);return Promise.resolve({text:JSON.stringify({opening:'先看 g0 的发布',cards:[card]})})}} as unknown as ModelGateway
 const prior=[{id:'prior-card-1',title:'Release',category:'Release',why_now:'Slipping',anchor_date:'2026-10-16',evidence_ids:['m']},{id:'prior-card-2',title:'Elsewhere',category:'Other',why_now:'Unrelated',anchor_date:'2026-10-16',evidence_ids:['not-in-this-batch']}]
 const result=await new GatewayPersonalWriter({gateway,model:'same'}).generateTimeline([{id:'m',version:'v1',kind:'im',text:'Release slipped again',observed_at:'2026-10-16T01:00:00Z'}],{local_date:'2026-10-17',timezone:'Asia/Shanghai',prior_cards:prior,new_input_ids:['m']},new AbortController().signal)
 const sent=(JSON.parse(prompts[0]!) as {context:{prior_cards:{id:string;evidence_ids:string[]}[];new_input_ids:string[]}}).context
 assert.deepEqual(sent.prior_cards.map(item=>[item.id,item.evidence_ids]),[['prior-card-1',['e0']]],'only the related card, with batch keys');assert.deepEqual(sent.new_input_ids,['e0'])
 const {prior_id:_identity,...prose}=result.cards[0]! as {prior_id?:string};const text=JSON.stringify([prose,result.opening])
 assert.doesNotMatch(text,/\bg0\b|prior-card-1/);assert.match(result.cards[0]!.title,/Release/)
})

test('one timeline refresh stops composing at its call budget and leaves the remaining batches pending for the next one',async()=>{
 let compose=0,composition=0
 const gateway={complete:(request:CompleteRequest)=>{
  const body=JSON.parse(request.prompt) as {inputs:{key:string}[];topics:{id:string}[]}
  if(request.usage?.operation==='select')return Promise.resolve({text:JSON.stringify({topics:body.inputs.map(input=>({title:'Topic '+input.key,refs:[input.key]}))})})
  if(request.usage?.operation==='reconcile')return Promise.resolve({text:JSON.stringify({new_groups:body.topics.map(topic=>({members:[topic.id]}))})})
  composition++;if(request.usage?.operation==='compose')compose++
  return Promise.resolve({text:'{"cards":[]}'})
 }} as unknown as ModelGateway
 const pool=Array.from({length:400},(_,i)=>({id:'m'+i,version:'v1',kind:'im',text:('Separate matter '+i+' ').padEnd(3000,'x'),observed_at:'2026-10-16T01:00:00Z'}))
 const result=await new GatewayPersonalWriter({gateway,model:'same'}).generateTimeline(pool,{local_date:'2026-10-17',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.ok(compose>=TIMELINE_REFRESH_CALL_BUDGET/TIMELINE_BATCH_CALLS_MAX&&composition<=TIMELINE_REFRESH_CALL_BUDGET,'composition stops within the budget: '+composition)
 assert.ok((result.diagnostics?.pending_batches??0)>0,'the rest stays pending')
 assert.ok((result.completed_input_ids?.length??0)<pool.length,'pending inputs are not reported as covered')
})

test('two overlapping refreshes on one writer each spend their own call budget',async()=>{
 const compose={A:0,B:0,C:0}
 const gateway={complete:async(request:CompleteRequest)=>{
  const body=JSON.parse(request.prompt) as {inputs:{key:string}[];topics:{id:string}[]}
  if(request.usage?.operation==='select')return {text:JSON.stringify({topics:body.inputs.map(input=>({title:'Topic '+input.key,refs:[input.key]}))})}
  if(request.usage?.operation==='reconcile')return {text:JSON.stringify({new_groups:body.topics.map(topic=>({members:[topic.id]}))})}
  // Yield so the two refreshes interleave their composition calls.
  await new Promise(resolve=>setImmediate(resolve))
  if(request.usage?.operation==='compose')compose[request.prompt.includes('Pool A matter')?'A':request.prompt.includes('Pool B matter')?'B':'C']++
  return {text:'{"cards":[]}'}
 }} as unknown as ModelGateway
 const pool=(name:string)=>Array.from({length:400},(_,i)=>({id:name+i,version:'v1',kind:'im',text:('Pool '+name+' matter '+i+' ').padEnd(3000,'x'),observed_at:'2026-10-16T01:00:00Z'}))
 const writer=new GatewayPersonalWriter({gateway,model:'same'}),context={local_date:'2026-10-17',timezone:'Asia/Shanghai'}
 // A refresh alone sets the reference spend.
 await writer.generateTimeline(pool('C'),context,new AbortController().signal)
 await Promise.all([writer.generateTimeline(pool('A'),context,new AbortController().signal),writer.generateTimeline(pool('B'),context,new AbortController().signal)])
 for(const name of ['A','B'] as const)assert.equal(compose[name],compose.C,name+' composed as many batches as a refresh alone: the other refresh did not eat its budget')
})

test('timeline can retain nine original references for a multi-day synthesis within conversation limits',async()=>{
 const card={temporal:{kind:'synthesis',dates:[]},category:'Design',title:'Design decisions converged across discussions',why_now:'Several dated messages support the same decision',facts:[{text:'Ask first',quote:'Ask first',ref:'e0'}],uncertainty:'',actions:[],refs:Array.from({length:9},(_,i)=>'e'+i)}
 const gateway=new ScriptedGateway([],JSON.stringify({cards:[card]})),writer=new GatewayPersonalWriter({gateway,model:'same'})
 const result=await writer.generateTimeline(Array.from({length:9},(_,i)=>({id:'m'+i,version:'v1',kind:'im',text:'Ask first',observed_at:'2026-10-13T01:00:00Z'})),{local_date:'2026-10-17',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.deepEqual(result.cards[0]!.refs,Array.from({length:9},(_,i)=>'m'+i))
})

test('timeline composition preserves conversation boundaries after screening',async()=>{
 const gateway={complete:(request:CompleteRequest)=>{try{
  const prompt=JSON.parse(request.prompt) as {inputs:{group:string}[]}
  assert.notEqual(prompt.inputs[0]!.group,prompt.inputs[1]!.group)
  assert.match(request.system,/仅当原文明示指向同一事项才跨group合并/)
  return Promise.resolve({text:JSON.stringify({cards:[]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 await writer.generateTimeline([{id:'a',version:'1',kind:'im',group:'project-a',text:'Windows UI is updated',observed_at:'2026-10-17T00:00:00Z'},{id:'b',version:'1',kind:'im',group:'project-b',text:'Deploy next week',observed_at:'2026-10-17T00:00:00Z'}],{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
})

test('timeline reviews causal claims against bounded original context before publication',async()=>{
 let calls=0
 const card={temporal:{kind:'event',dates:[]},category:'Storage',title:'Alert recovered',why_now:'Cleanup freed capacity',facts:[{text:'The alert recovered',quote:'Alert recovered',ref:'e0'}],uncertainty:'Cause unknown',actions:[],refs:['e0']}
 const gateway={complete:(request:CompleteRequest)=>{try{
  calls++
  if(request.system.includes('现在是发布前的事实校对')){
   const prompt=JSON.parse(request.prompt) as {inputs:{key:string}[]}
   assert.deepEqual(prompt.inputs.map(x=>x.key),['e0','e1'])
   return Promise.resolve({text:JSON.stringify({cards:[{...card,why_now:'The alert recovered; its cause is not reported'}]})});
  }
  return Promise.resolve({text:JSON.stringify({cards:[card]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const writer=new GatewayPersonalWriter({gateway,model:'fixture'})
 const result=await writer.generateTimeline([{id:'alert',version:'1',kind:'im',text:'Alert recovered',observed_at:'2026-10-17T00:00:00Z'},{id:'other',version:'1',kind:'im',text:'Unrelated data',observed_at:'2026-10-17T00:00:00Z'}],{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(calls,2);assert.equal(result.cards[0]!.why_now,'The alert recovered; its cause is not reported')
})

test('one malformed card after repair does not discard unrelated grounded cards',async()=>{
 const card={temporal:{kind:'event',dates:[]},category:'Storage',title:'Alert recovered',why_now:'An update was reported',facts:[{text:'Alert recovered',quote:'Alert recovered',ref:'e0'}],uncertainty:'',actions:[],refs:['e0']}
 const gateway=new ScriptedGateway([],JSON.stringify({cards:[card,{...card,temporal:{kind:'someday'}}]}))
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline([{id:'alert',version:'1',kind:'im',text:'Alert recovered',observed_at:'2026-10-17T00:00:00Z'}],{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(result.cards.length,1);assert.equal(result.cards[0]!.title,'Alert recovered')
})

test('timeline accepts a complete fenced JSON response from a reasoning model',async()=>{
 const card={temporal:{kind:'event',dates:[]},category:'Storage',title:'Alert recovered',why_now:'An update was reported',facts:[{text:'Alert recovered',quote:'Alert recovered',ref:'e0'}],uncertainty:'',actions:[],refs:['e0']}
 const gateway=new ScriptedGateway([],'```json\n'+JSON.stringify({cards:[card]})+'\n```')
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline([{id:'alert',version:'1',kind:'im',text:'Alert recovered',observed_at:'2026-10-17T00:00:00Z'}],{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(result.cards.length,1);assert.equal(result.cards[0]!.facts[0]!.ref,'alert')
})

test('timeline normalizes array and double encoded wrappers without changing card evidence',async()=>{
 const card={temporal:{kind:'event',dates:[]},category:'Storage',title:'Alert recovered',why_now:'An update was reported',facts:[{text:'Alert recovered',quote:'Alert recovered',ref:'e0'}],uncertainty:'',actions:[],refs:['e0']}
 for(const body of [JSON.stringify([card]),JSON.stringify(JSON.stringify({cards:[card]}))]){
  const result=await new GatewayPersonalWriter({gateway:new ScriptedGateway([],body),model:'fixture'}).generateTimeline([{id:'alert',version:'1',kind:'im',text:'Alert recovered',observed_at:'2026-10-17T00:00:00Z'}],{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
  assert.equal(result.cards.length,1);assert.equal(result.cards[0]!.facts[0]!.ref,'alert')
 }
})

test('timeline keeps at most one next step per card and tells the model what is too small to suggest',async()=>{
 const step=(title:string)=>({title,detail:'确认后再处理'})
 const card={temporal:{kind:'event',dates:[]},category:'Storage',title:'Alert recovered',why_now:'The latest report records recovery',facts:[{text:'Alert recovered',quote:'Alert recovered',ref:'e0'}],next_steps:[step('核对一'),step('检查二'),step('查看三')],uncertainty:'',actions:[],refs:['e0']}
 const gateway=new ScriptedGateway([],JSON.stringify({cards:[card]}))
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline([{id:'a',version:'1',kind:'im',text:'Alert recovered',observed_at:'2026-10-17T00:00:00Z'}],{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(result.cards[0]!.next_steps!.length,1)
 const system=gateway.completions[0]!.system??''
 assert.match(system,/next_steps最多1条/);assert.match(system,/不输出文件路径/)
})

test('timeline prose does not expose evidence keys while exact quotes and references survive',async()=>{
 const card={temporal:{kind:'event',dates:[]},category:'Storage',title:'Alert recovered (e0)',why_now:'The latest report (e0/e1) records recovery',facts:[{text:'Alert recovered (e0/e1)',quote:'Alert recovered',ref:'e0'}],uncertainty:'',actions:[],refs:['e0','e1']}
 const result=await new GatewayPersonalWriter({gateway:new ScriptedGateway([],JSON.stringify({cards:[card]})),model:'fixture'}).generateTimeline(['a','b'].map(id=>({id,version:'1',kind:'im',text:'Alert recovered',observed_at:'2026-10-17T00:00:00Z'})),{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(result.cards[0]!.title,'Alert recovered');assert.equal(result.cards[0]!.facts[0]!.text,'Alert recovered')
 assert.equal(result.cards[0]!.facts[0]!.quote,'Alert recovered');assert.deepEqual(result.cards[0]!.refs,['a','b'])
})

test('timeline composes every screened topic in batches and reports validation losses',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:'m'+i,version:'1',kind:'im',text:'Update '+i,observed_at:'2026-10-17T00:00:00Z'}))
 const gateway={complete:(request:CompleteRequest)=>{try{
  if(request.usage?.operation==='reconcile'){const body=JSON.parse(request.prompt) as {topics:{id:string}[]};return Promise.resolve({text:JSON.stringify({new_groups:body.topics.map(topic=>({members:[topic.id]}))})});}
  const prompt=JSON.parse(request.prompt) as {output_schema?:unknown;inputs:{key:string;text:string}[];cards?:unknown[]}
  if(prompt.output_schema)return Promise.resolve({text:JSON.stringify({topics:prompt.inputs.slice(0,12).map(input=>({title:input.text,refs:[input.key]}))})});
  if(prompt.cards)return Promise.resolve({text:JSON.stringify({cards:prompt.cards})});
  return Promise.resolve({text:JSON.stringify({cards:prompt.inputs.map(input=>({temporal:{kind:'event',dates:[]},category:'Progress',title:input.text,why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.key}],uncertainty:'',actions:[],refs:[input.key]}))})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 const topics=Array.from({length:Math.ceil(201/TIMELINE_SCREENING_ROWS)},(_,i)=>Math.min(12,201-i*TIMELINE_SCREENING_ROWS)).reduce((a,b)=>a+b,0)
 assert.equal(result.cards.length,topics);assert.ok(result.cards.some(card=>card.refs.includes('m'+TIMELINE_SCREENING_ROWS*Math.floor(200/TIMELINE_SCREENING_ROWS))))
 assert.equal(result.diagnostics?.screened_topics,topics)
 assert.equal(result.diagnostics?.selected_inputs,topics)
 assert.ok((result.diagnostics?.composition_batches??0)>1)
 assert.equal(result.diagnostics?.stages.filter(stage=>stage.phase==='compose').reduce((sum,stage)=>sum+stage.accepted,0),topics)
})

test('a failed composition batch does not discard separately grounded updates',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:'m'+i,version:'1',kind:'im',text:'Update '+i,observed_at:'2026-10-17T00:00:00Z'}))
 const gateway={complete:(request:CompleteRequest)=>{try{
  if(request.usage?.operation==='reconcile'){const body=JSON.parse(request.prompt) as {topics:{id:string}[]};return Promise.resolve({text:JSON.stringify({new_groups:body.topics.map(topic=>({members:[topic.id]}))})});}
  const prompt=JSON.parse(request.prompt) as {output_schema?:unknown;inputs:{key:string;text:string}[];cards?:unknown[]}
  if(prompt.output_schema)return Promise.resolve({text:JSON.stringify({topics:prompt.inputs.slice(0,4).map(input=>({title:input.text,refs:[input.key]}))})});
  if(prompt.inputs[0]!.text==='Update 0')throw Error('transport unavailable')
  if(prompt.cards)return Promise.resolve({text:JSON.stringify({cards:prompt.cards})});
  const input=prompt.inputs[0]!
  return Promise.resolve({text:JSON.stringify({cards:[{temporal:{kind:'event',dates:[]},category:'Progress',title:input.text,why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.key}],uncertainty:'',actions:[],refs:[input.key]}]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 // Batches are cut by group id (07), so which topics share the failing batch depends on the ids: every other batch still
 // publishes its card, and nothing from the failed one is published.
 assert.equal(result.diagnostics?.failed_batches?.length,1);assert.equal(result.diagnostics?.failed_batches?.[0]?.reason,'generation_failed')
 assert.ok(result.cards.length>=1);assert.equal(result.cards.length,(result.diagnostics?.composition_batches??0)-1)
 assert.ok(result.cards.every(card=>!card.refs.includes('m0')))
})

test('timeline writer grounds name-only people tags and restores their evidence keys',async()=>{
 const text='林舟负责 Windows 复现，陈雨提供测试素材。'
 const card={category:'协作',title:'林舟与陈雨配合复现',why_now:'复现与素材准备有明确分工',facts:[{text,quote:text,ref:'e0'}],people:[{name:'林舟',quote:'林舟负责 Windows 复现',ref:'e0'},{name:'陈雨',quote:'陈雨提供测试素材',ref:'e0'},{name:'杜撰姓名',quote:text,ref:'e0'}],uncertainty:'',actions:[],refs:['e0']}
 const gateway=new ScriptedGateway([],JSON.stringify({cards:[card]})),writer=new GatewayPersonalWriter({gateway,model:'same'})
 const result=await writer.generateTimeline([{id:'original-message',version:'1',kind:'im',text,observed_at:'2026-10-17T01:00:00Z'}],{local_date:'2026-10-17',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.deepEqual(result.cards[0]!.people?.map(person=>[person.name,person.ref]),[['林舟','original-message'],['陈雨','original-message']])
})

test('timeline review keeps viewer identity even when selected evidence has only other speakers',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:'m'+i,version:'1',kind:'im',text:i===200?'我叫许明':i===0?'林舟将在2026-10-20把我需要的复现结果交给我。':'系统收到例行通知',observed_at:'2026-10-17T01:00:00Z',relation:i===200?'self' as const:'participant' as const,author:{key:i===200?'self':'peer',name:i===200?'许明':'林舟',is_user:i===200,kind:'person' as const}}))
 const card={category:'协作',title:'复现结果将在10月20日交付',why_now:'你的复现依赖这份结果',facts:[{text:inputs[0]!.text,quote:inputs[0]!.text,ref:'e0'}],uncertainty:'',actions:[],refs:['e0']}
 let composition=0
 const gateway={complete:(request:CompleteRequest)=>{try{
  const body=JSON.parse(request.prompt) as {context:{viewer_names:string[]};output_schema?:unknown;inputs:{text:string;author:{name:string;is_user:boolean}}[]}
  assert.deepEqual(body.context.viewer_names,['许明'])
  if(body.output_schema)return Promise.resolve({text:JSON.stringify({topics:body.inputs.some((i:{text:string})=>i.text===inputs[0]!.text)?[{title:'复现交付',refs:['e0']}]:[]})});
  assert.equal(body.inputs[0]!.author.name,'林舟');assert.equal(body.inputs[0]!.author.is_user,false)
  composition++;return Promise.resolve({text:JSON.stringify({cards:[card]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{local_date:'2026-10-18',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.equal(composition,2);assert.equal(result.cards.length,1)
})

test('timeline review retains the user request even when the draft cites only the collaborator update',async()=>{
 const inputs=[{id:'request',version:'1',kind:'im',text:'请帮我复现 Windows 上的语音问题。',observed_at:'2026-10-16T01:00:00Z',group:'thread',author:{key:'self',name:'许明',kind:'person' as const,is_user:true}},{id:'reply',version:'1',kind:'im',text:'我已完成复现，正在整理结果。',observed_at:'2026-10-17T01:00:00Z',group:'thread',author:{key:'peer',name:'林舟',kind:'person' as const,is_user:false}}]
 const card={temporal:{kind:'event',dates:[]},category:'协作',title:'林舟已完成语音问题复现',why_now:'你提出的复现请求有了结果',facts:[{text:'林舟已完成复现，正在整理结果。',quote:inputs[1]!.text,ref:'e1'}],uncertainty:'',actions:[],refs:['e1']}
 let reviewed=false
 const gateway={complete:(request:CompleteRequest)=>{try{
  const body=JSON.parse(request.prompt) as {cards?:unknown[];inputs:{text:string;author:{is_user:boolean}}[]}
  if(body.cards){reviewed=true;assert.equal(request.reasoning,'disabled');assert.equal(body.inputs.length,2);assert.equal(body.inputs[0]!.author.is_user,true);assert.equal(body.inputs[0]!.text,inputs[0]!.text)}
  return Promise.resolve({text:JSON.stringify({cards:[card]})});
 }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{local_date:'2026-10-18',timezone:'Asia/Shanghai'},new AbortController().signal)
 assert.equal(reviewed,true);assert.equal(result.cards.length,1)
})

test('timeline incremental synthesis carries prior card ids only in composition and preserves revisions',async()=>{
 const requests:{system:string;prompt:string}[]=[]
 const prior={id:'card-1',title:'Previous node check',category:'Storage',why_now:'Earlier view',anchor_date:'2026-10-10',evidence_ids:['alert']}
 const card={temporal:{kind:'event',dates:[]},category:'Storage',title:'Node recovered',why_now:'A recovery was reported',facts:[{text:'The node recovered',quote:'node recovered',ref:'e0'}],uncertainty:'',actions:[],refs:['e0'],prior_id:'card-1'}
 const gateway={complete:(request:{system:string;prompt:string})=>{requests.push(request);return Promise.resolve({text:JSON.stringify({cards:[card]})})}} as unknown as ModelGateway
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline([{id:'alert',version:'1',kind:'im',text:'The node recovered',observed_at:'2026-10-17T00:00:00Z'}],{local_date:'2026-10-17',timezone:'UTC',prior_cards:[prior],new_input_ids:['alert']},new AbortController().signal)
 assert.ok(requests.length>=1)
 for(const request of requests){
  assert.match(request.system,/本次是增量整理/)
  const body=JSON.parse(request.prompt) as {context:{prior_cards?:{id:string}[];new_input_ids?:string[]}}
  // Each batch sees only the prior cards citing its inputs, with evidence and new ids written as this request's input keys.
  assert.deepEqual(body.context.prior_cards,[{...prior,evidence_ids:['e0']}])
  assert.deepEqual(body.context.new_input_ids,['e0'])
 }
 assert.equal(result.cards[0]?.prior_id,'card-1','the composition keeps the prior card id for the host to resolve')
})

test('timeline diagnostics default the incremental cache counters when no run is supplied',async()=>{
 const inputs=Array.from({length:201},(_,i)=>({id:'m'+i,version:'1',kind:'im',text:'Update '+i,observed_at:'2026-10-17T00:00:00Z'}))
 const card=(input:{key:string;text:string})=>({temporal:{kind:'event' as const,dates:[]},category:'Progress',title:input.text,why_now:'A result was recorded',facts:[{text:input.text,quote:input.text,ref:input.key}],uncertainty:'',actions:[],refs:[input.key]})
 const gateway={complete:(request:CompleteRequest)=>{try{
   if(request.usage?.operation==='reconcile'){const body=JSON.parse(request.prompt) as {topics:{id:string}[]};return Promise.resolve({text:JSON.stringify({new_groups:body.topics.map(topic=>({members:[topic.id]}))})})}
   const prompt=JSON.parse(request.prompt) as {output_schema?:unknown;inputs:{key:string;text:string}[];cards?:unknown[]}
   if(prompt.output_schema)return Promise.resolve({text:JSON.stringify({topics:prompt.inputs.slice(0,1).map(entry=>({title:entry.text,refs:[entry.key]}))})})
   if(prompt.cards)return Promise.resolve({text:JSON.stringify({cards:prompt.cards})})
   return Promise.resolve({text:JSON.stringify({cards:prompt.inputs.map(card)})})
  }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}} as unknown as ModelGateway
 const result=await new GatewayPersonalWriter({gateway,model:'fixture'}).generateTimeline(inputs,{local_date:'2026-10-17',timezone:'UTC'},new AbortController().signal)
 assert.equal(result.diagnostics?.cache_reused_topics,0)
 assert.equal(result.diagnostics?.cache_reused_inputs,0)
 assert.equal(result.diagnostics?.cache_screened_inputs,0)
 assert.equal(result.diagnostics?.cache_stage_hits,0)
 assert.equal(result.diagnostics?.cache_stage_misses,0)
})

test('uncertainty that only describes what the source did not say is dropped', async () => {
  const {coverageGapFree} = await import('../src/model/personal-writer.js')
  assert.equal(coverageGapFree('原文未说明当前实际在用哪些模型版本。'), '')
  assert.equal(coverageGapFree('消息中没有提及负责人。'), '')
  assert.equal(coverageGapFree('是否已完成迁移仍待确认。'), '是否已完成迁移仍待确认。')
  assert.equal(coverageGapFree(''), '')
})

test('discovery diagnostics distinguish invalid JSON, envelopes and individual proposal issues without text',async()=>{
 const snapshot={user_scope:'local',local_date:'2026-09-11',weekday:'Friday',timezone:'UTC',memory:[],evidence_refs:['conversation:1'],recent_delivery:[]}
 const run=(text:string)=>new GatewayProactivity({gateway:new ScriptedGateway([],text),model:'m',proactivityPreset:'balanced'}).discoverDetailed(snapshot,new AbortController().signal)
 assert.deepEqual((await run('not json')).diagnostics,{raw_length:8,json_ok:false,proposal_count:null,resolved_memory_refs:0,dropped_memory_refs:0,rejections:[]})
 const envelope=await run('{"proposals":"private text"}')
 assert.equal(envelope.diagnostics.json_ok,true);assert.equal(envelope.diagnostics.proposal_count,null)
 assert.deepEqual(envelope.diagnostics.rejections,[{index:null,issues:[{path:['proposals'],code:'invalid_type'}]}])
 const base={kind:'question',summary:'Private invitation',why_now:'Now',evidence_refs:['conversation:1'],memory_refs:[]}
 const text=JSON.stringify({proposals:[{...base,memory_refs:['wrong']},base]})
 const result=await run(text)
 assert.deepEqual(result.proposals,[base,base]);assert.equal(result.diagnostics.dropped_memory_refs,1);assert.equal(result.diagnostics.resolved_memory_refs,0);assert.equal(result.diagnostics.raw_length,text.length);assert.equal(result.diagnostics.proposal_count,2)
 assert.deepEqual(result.diagnostics.rejections,[{index:0,issues:[{path:['memory_refs',0],code:'invalid_type'}]}])
 assert.equal(JSON.stringify(result.diagnostics).includes('Private invitation'),false)
})

test('discovery prompt distinguishes invitation conflicts from contradictions and grounds countdowns in local time',async()=>{
 const gateway=new ScriptedGateway([],'{"proposals":[]}'),proactive=new GatewayProactivity({gateway,model:'m',proactivityPreset:'balanced'})
 const snapshot={user_scope:'local',local_date:'2026-11-14',local_time:'13:42',weekday:'Saturday',timezone:'Asia/Shanghai',memory:[],evidence_refs:[],recent_delivery:[]}
 await proactive.discover(snapshot,new AbortController().signal)
 const request=gateway.completions[0]!
 assert.match(request.system,/contradictory facts about the same matter/)
 assert.match(request.system,/new or rescheduled invitation.*clashes with an existing calendar plan.*moved-up reply deadline.*valid why-now/)
 assert.match(request.system,/local_date, local_time and timezone/);assert.match(request.system,/never invent hour countdowns/)
 assert.match(request.system,/memory_refs must contain objects \{entry_id,version\}, never bare strings/)
 assert.match(request.system,/include a preference memory reference/)
 assert.match(request.system,/same request repeated across conversations.*are not a matter to raise/)
 assert.equal((JSON.parse(request.prompt) as {local_time:unknown}).local_time,'13:42')
})

test('discovery resolves exact snapshot memory IDs and drops bad refs individually without weakening proposal schema',async()=>{
 const entry={id:'known',version:3,content:'Prefers small groups',kind:'preference' as const,origin:'stated' as const,source_refs:[],observed_at:'2026-11-14T00:00:00Z',recorded_at:'2026-11-14T00:00:00Z',topic:'social',status:'active' as const,corrected_to:null,confidence_note:null}
 const snapshot={user_scope:'local',local_date:'2026-11-14',weekday:'Saturday',timezone:'UTC',memory:[entry,{...entry,id:'unversioned',version:null}],evidence_refs:['mail:1'],recent_delivery:[]}
 const base={kind:'question',summary:'Reply?',why_now:'Deadline',evidence_refs:['mail:1'],memory_refs:['known','unknown',' known','unversioned',{entry_id:'known',version:3,extra:true},null,{entry_id:'known',version:3}]}
 const gateway=new ScriptedGateway([],JSON.stringify({proposals:[base,{...base,evidence_refs:[],memory_refs:['unknown']},{...base,evidence_refs:[],memory_refs:['known']}]}))
 const result=await new GatewayProactivity({gateway,model:'m',proactivityPreset:'balanced'}).discoverDetailed(snapshot,new AbortController().signal)
 assert.equal(result.proposals.length,2)
 assert.deepEqual(result.proposals[0]!.memory_refs,[{entry_id:'known',version:3},{entry_id:'known',version:3}])
 assert.deepEqual(result.proposals[1]!.memory_refs,[{entry_id:'known',version:3}])
 assert.equal(result.diagnostics.resolved_memory_refs,2);assert.equal(result.diagnostics.dropped_memory_refs,6)
 const {proposalSchema}=await import('../src/personal-agent/contracts.js')
 assert.equal(proposalSchema.safeParse(base).success,false,'strict external/admission contract is unchanged')
})
