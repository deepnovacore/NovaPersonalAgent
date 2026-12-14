import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {generateUnderstandingProducts,productPrompt,previousForPrompt,PRODUCT_PROMPT_MAX_CHARS} from '../src/model/understanding-writer.js'
import {InputBudgetError} from '../src/model/input-budget.js'
import {OpenAIModelGateway,GatewayError,type ModelGateway,type CompleteRequest} from '../src/model/model-gateway.js'
import {ProviderCircuit,ProviderUnavailableError,CIRCUIT_BASE_MS} from '../src/model/provider-circuit.js'
import {withUsageContext} from '../src/usage/context.js'
import {MemoryLedgerClient} from '../src/memory-ledger/store-client.js'
import {SubstrateMemoryResource,extractionSpeaker,EXTRACTION_SYSTEM} from '../src/memory-substrate/resource.js'
import type {ProductGenerationContext,UnderstandingProducts} from '../src/personal-agent/understanding-products.js'
import type {ProfileInput} from '../src/personal-agent/profile-warmup.js'

// ---- products prompt -----------------------------------------------------------------------------------------------

const ref=(n:number)=>({entry_id:'e'+n,version:'v'+n})
const entries:ProfileInput[]=Array.from({length:8},(_,n)=>({id:'e'+n,version:'v'+n,content:'消息'.repeat(1000),origin:'inferred' as const,observed_at:'2026-12-13T08:00:00Z',identity_key:'feishu:chat:'+n,source:{project:'Conversation',document:'chat-'+n}}))
/** The largest products the store keeps: 24 projects and 24 suggestions with full bodies and references. */
const fullProducts=():UnderstandingProducts=>({
 projects:Array.from({length:24},(_,n)=>({id:'p'+n,name:'项目'+n,relation:'participating' as const,status:'current' as const,summary:'摘'.repeat(500),as_of:null,refs:Array.from({length:8},(_,i)=>ref(i))})),
 suggestions:Array.from({length:24},(_,n)=>({id:'s'+n,kind:'action' as const,title:'事项'+n,body:'正'.repeat(1000),project_id:'p'+(n%24),source_key:'feishu:chat:'+n,todo_id:null,due:null,anchor:{entry_id:'e1',quote:'引'.repeat(160)},refs:Array.from({length:8},(_,i)=>ref(i))})),
})
/** What the agent actually passes as `previous`: the whole stored snapshot, profile draft and source list included. */
const bloatedSnapshot=()=>({...fullProducts(),revision:9,draft:{about:{text:'关'.repeat(5000),refs:[ref(1)]},work:Array.from({length:200},(_,n)=>({title:'工作'+n,text:'描'.repeat(300),refs:[ref(1)]})),interests:[]},generated_at:null,corrections:{},written_about:{text:'自'.repeat(3000),version:1,at:'x'},sources:Array.from({length:800},(_,n)=>({id:'e'+n,version:'v'+n,label:'feishu:chat:'+'x'.repeat(80),observed_at:'2026-12-13T08:00:00Z',type:'im',provider:'feishu'}))})
const context=(previous:UnderstandingProducts):ProductGenerationContext=>({projects:[],identities:Array.from({length:64},(_,n)=>({id:'i'+n,kind:'action',title:'旧'.repeat(60),project_id:null,source_key:'feishu:chat:'+n})),previous,corrections:{},timezone:'Asia/Shanghai',todos:Array.from({length:40},(_,n)=>({id:'t'+n,title:'待办'.repeat(20),status:'open',due:null}))})
const NOW='2026-12-13T08:00:00.000Z'

test('products prompt carries only the identity fields of the stored products, never the draft or source list',()=>{
 const lean=productPrompt(entries,context(fullProducts()),NOW),bloated=productPrompt(entries,context(bloatedSnapshot() as unknown as UnderstandingProducts),NOW)
 assert.equal(bloated,lean,'extra snapshot fields never reach the prompt')
 const previous=JSON.parse(lean).previous as ReturnType<typeof previousForPrompt>
 assert.deepEqual(Object.keys(previous.projects[0]!).sort(),['id','name','relation','status','summary'])
 assert.equal(previous.projects[0]!.summary.length,500,'a project keeps its summary so a rewrite can build on it')
 assert.deepEqual(Object.keys(previous.suggestions[0]!).sort(),['id','kind','project_id','title'])
 assert.doesNotMatch(JSON.stringify(previous),/"refs"|"body"|"anchor"/)
 assert.deepEqual(Object.keys(JSON.parse(lean)).filter(key=>['draft','sources','written_about','revision'].includes(key)),[])
})

test('products prompt for a full batch against the largest stored state stays within a fixed size',()=>{
 const prompt=productPrompt(entries,context(fullProducts()),NOW)
 // 16,000 characters of sources plus capped stored state. Before the projection this was well over 250,000.
 assert.ok(prompt.length<60_000,'products prompt is '+prompt.length+' characters')
 assert.ok(prompt.length<PRODUCT_PROMPT_MAX_CHARS)
})

test('products prompt puts the slowly changing context first and this batch last',()=>{
 const prompt=productPrompt(entries,context(fullProducts()),NOW)
 assert.deepEqual(Object.keys(JSON.parse(prompt)),['output_schema','timezone','corrections','previous','todos','projects','identities','entries','now'])
})

test('same-titled stored suggestions keep a short anchor so the model can tell them apart',()=>{
 const products=fullProducts();products.suggestions[1]={...products.suggestions[1]!,title:products.suggestions[0]!.title,project_id:products.suggestions[0]!.project_id}
 const previous=previousForPrompt(products)
 assert.equal(previous.suggestions[0]!.anchor?.length,80);assert.equal(previous.suggestions[0]!.anchor_entry,'e1');assert.ok('due' in previous.suggestions[1]!)
 assert.ok(!('anchor' in previous.suggestions[2]!))
})

test('the validator still reads the complete stored products: identity follows the stored references',async()=>{
 const entry:ProfileInput={id:'e1',version:'v1',content:'核对接口。',origin:'stated',observed_at:'2026-12-13T08:00:00Z',identity_key:'new-key'}
 // The stored suggestion has a different source key; only its refs tie it to this entry, and refs never reach the prompt.
 const stored:UnderstandingProducts={projects:[],suggestions:[{id:'kept-id',kind:'action',title:'核对接口',body:'',project_id:null,source_key:'old-key',todo_id:null,due:null,anchor:{entry_id:'e1',quote:'核对接口'},refs:[{entry_id:'e1',version:'v0'}]}]}
 let prompt=''
 const gateway={complete:(request:CompleteRequest)=>{prompt=request.prompt;return Promise.resolve({text:JSON.stringify({projects:[],suggestions:[{id:'kept-id',kind:'action',title:'核对新接口',body:'',project_id:null,todo_id:null,due:null,anchor:{entry_id:'e1',quote:'核对接口'},refs:[{entry_id:'e1',version:'v1'}]}]})})},stream(){throw Error('unused')}} as unknown as ModelGateway
 const result=await generateUnderstandingProducts(gateway,'fixture',[entry],{projects:[],previous:stored,corrections:{},timezone:'UTC',todos:[]},new AbortController().signal)
 assert.doesNotMatch(prompt,/old-key/)
 assert.equal(result.suggestions[0]?.id,'kept-id')
})

test('a long todo list never pushes a products prompt over its ceiling',()=>{
 const todos=Array.from({length:800},(_,n)=>({id:'todo-'+n,title:'很长的待办标题'.repeat(30),status:n%3?'done':'open',due:null}))
 const prompt=productPrompt(entries,{...context(fullProducts()),todos},NOW)
 assert.ok(prompt.length<80_000,'products prompt is '+prompt.length+' characters')
 const shown=JSON.parse(prompt).todos as {status:string}[]
 assert.equal(shown.length,120);assert.ok(shown.every(todo=>todo.status==='open'),'open todos come first')
})

test('an oversized products prompt is refused with a reason code before any model call',async()=>{
 let calls=0
 const gateway={complete:()=>{calls++;return Promise.resolve({text:'{"projects":[],"suggestions":[]}'})},stream(){throw Error('unused')}} as unknown as ModelGateway
 const huge:ProfileInput={...entries[0]!,content:'长'.repeat(PRODUCT_PROMPT_MAX_CHARS)}
 await assert.rejects(generateUnderstandingProducts(gateway,'fixture',[huge],context(fullProducts()),new AbortController().signal),(error:unknown)=>error instanceof InputBudgetError&&error.code==='input_too_large'&&error.operation==='products')
 assert.equal(calls,0)
})

// ---- provider circuit ----------------------------------------------------------------------------------------------

const completion=JSON.stringify({id:'r',choices:[{finish_reason:'stop',message:{content:'{}'}}],usage:{prompt_tokens:1,completion_tokens:1}})
function harness(){
 let now=1_000_000,status=402;const sent:string[]=[]
 const circuit=new ProviderCircuit(()=>now,()=>undefined)
 const fetch=((_url:string,init:{body:string})=>{sent.push(JSON.parse(init.body).messages[1].content);return Promise.resolve(new Response(status===200?completion:'{}',{status}))}) as unknown as typeof globalThis.fetch
 const gateway=new OpenAIModelGateway({baseUrl:'https://provider.test/v1',apiKey:'k',clock:{now:()=>0} as never,fetch,circuit,metrics:{record(){/* quiet */}}})
 return {gateway,circuit,sent,advance:(ms:number)=>{now+=ms},pay:()=>{status=200}}
}
const call=(gateway:ModelGateway,feature:'memory'|'profile'|'context'|'timeline'|undefined,prompt:string,trigger?:'manual')=>withUsageContext(feature?{feature,...(trigger?{trigger}:{})}:{},()=>gateway.complete({model:'m',system:'s',prompt}))

test('a spent balance stops every background feature on that credential until a single probe succeeds',async()=>{
 const {gateway,circuit,sent,advance,pay}=harness()
 await assert.rejects(call(gateway,'memory','first'),(error:unknown)=>error instanceof GatewayError&&error.classification==='HTTPStatus402')
 assert.deepEqual(circuit.status().state,'unavailable')
 // Every background feature now fails locally: no request leaves.
 for(const feature of ['memory','profile','context','timeline'] as const)
  await assert.rejects(call(gateway,feature,'blocked'),(error:unknown)=>error instanceof ProviderUnavailableError&&error.code==='insufficient_balance')
 assert.deepEqual(sent,['first'])
 // After the wait exactly one probe goes out; it fails, and the wait doubles.
 advance(CIRCUIT_BASE_MS)
 await assert.rejects(call(gateway,'memory','probe-1'),{classification:'HTTPStatus402'})
 await assert.rejects(call(gateway,'memory','blocked'),ProviderUnavailableError)
 advance(CIRCUIT_BASE_MS);await assert.rejects(call(gateway,'memory','blocked'),ProviderUnavailableError)
 advance(CIRCUIT_BASE_MS);pay()
 await call(gateway,'memory','probe-2')
 assert.deepEqual(circuit.status(),{state:'available'})
 await call(gateway,'profile','after')
 assert.deepEqual(sent,['first','probe-1','probe-2','after'])
})

test('only one probe is in flight at a time, and a stale call never frees a newer round',()=>{
 let now=0;const circuit=new ProviderCircuit(()=>now,()=>undefined)
 circuit.failed(new GatewayError('HTTPStatus402'))
 assert.throws(()=>circuit.admit(true),ProviderUnavailableError)
 now+=CIRCUIT_BASE_MS
 const a=circuit.admit(true).probe;assert.ok(a>0)
 assert.throws(()=>circuit.admit(true),ProviderUnavailableError,'a second background call waits for the probe')
 // A foreground success closes the circuit while probe A is still out; a new failure opens round two with probe B.
 circuit.succeeded();circuit.failed(new GatewayError('HTTPStatus402'));now+=CIRCUIT_BASE_MS
 const b=circuit.admit(true).probe;assert.ok(b>0&&b!==a)
 circuit.released(a)
 assert.throws(()=>circuit.admit(true),ProviderUnavailableError,'cancelling the old probe does not free the new slot')
 circuit.released(b);assert.ok(circuit.admit(true).probe>0,'cancelling the current probe frees it')
 const rejected=new ProviderCircuit(()=>0,()=>undefined);rejected.failed(new GatewayError('HTTPStatus401'))
 assert.equal((rejected.status() as {code:string}).code,'credential_rejected')
})

test('calls already in flight when the circuit opens do not stretch the wait',()=>{
 const circuit=new ProviderCircuit(()=>0,()=>undefined)
 for(let i=0;i<6;i++)circuit.failed(new GatewayError('HTTPStatus402'))
 assert.equal(Date.parse((circuit.status() as {retry_at:string}).retry_at),CIRCUIT_BASE_MS)
})

test('a rotated key is judged on its own',async()=>{
 const {rotateCredential,resetCredentialRotations}=await import('../src/config/credential-rotation.js')
 let status=401;const sent:string[]=[]
 const fetch=((_url:string,init:{headers:Record<string,string>})=>{sent.push(init.headers.authorization!);return Promise.resolve(new Response(status===200?completion:'{}',{status}))}) as unknown as typeof globalThis.fetch
 const gateway=new OpenAIModelGateway({baseUrl:'https://rotation.test/v1',apiKey:'old-key',clock:{now:()=>0} as never,fetch,metrics:{record(){/* quiet */}}})
 try{
  await assert.rejects(call(gateway,'memory','a'),{classification:'HTTPStatus401'})
  await assert.rejects(call(gateway,'memory','b'),ProviderUnavailableError)
  rotateCredential('old-key','new-key');status=200
  await call(gateway,'memory','c')
  assert.deepEqual(sent,['Bearer old-key','Bearer new-key'])
 }finally{resetCredentialRotations()}
})

test('a stream that ends without a completion does not close the circuit',async()=>{
 let now=0,status=402
 const circuit=new ProviderCircuit(()=>now,()=>undefined)
 const fetch=(()=>Promise.resolve(status===402?new Response('{}',{status}):new Response('data: {"error":{"message":"x"}}\n\ndata: [DONE]\n\n',{status:200,headers:{'content-type':'text/event-stream'}}))) as unknown as typeof globalThis.fetch
 const gateway=new OpenAIModelGateway({baseUrl:'https://stream.test/v1',apiKey:'k',clock:{now:()=>0} as never,fetch,circuit,metrics:{record(){/* quiet */}}})
 const drain=async()=>{for await (const _ of gateway.stream({model:'m',system:'s',prompt:'p'}))void _}
 await withUsageContext({feature:'memory'},()=>assert.rejects(drain(),{classification:'HTTPStatus402'}))
 now+=CIRCUIT_BASE_MS;status=200
 await withUsageContext({feature:'memory'},drain)
 assert.equal(circuit.status().state,'unavailable')
})

test('foreground calls are never refused and their success restores background work',async()=>{
 const {gateway,circuit,sent,pay}=harness()
 await assert.rejects(call(gateway,'memory','first'),{classification:'HTTPStatus402'})
 await assert.rejects(call(gateway,undefined,'chat-while-empty'),{classification:'HTTPStatus402'},'an untagged call reaches the provider')
 pay()
 await call(gateway,'profile','manual-refresh','manual')
 assert.deepEqual(circuit.status(),{state:'available'})
 await call(gateway,'memory','background')
 assert.deepEqual(sent,['first','chat-while-empty','manual-refresh','background'])
})

test('rate limits and server errors never open the circuit',()=>{
 const circuit=new ProviderCircuit(()=>0,()=>undefined)
 for(const status of ['HTTPStatus429','HTTPStatus500','TimeoutError'])circuit.failed(new GatewayError(status))
 assert.deepEqual(circuit.status(),{state:'available'});assert.equal(circuit.admit(true).probe,0)
})

// ---- memory extraction ---------------------------------------------------------------------------------------------

test('a spent balance pauses memory extraction on every way in and keeps the evidence pending',async()=>{
 const root=await mkdtemp(join(tmpdir(),'nova-extraction-paused-'));const requests:CompleteRequest[]=[]
 const gateway:ModelGateway={async *stream(){/* unused */},complete(request){requests.push(request);return Promise.reject(new GatewayError('HTTPStatus402'))}}
 const memory=new SubstrateMemoryResource({memorySources:()=>true,client:new MemoryLedgerClient(join(root,'memory.sqlite')),userId:'paused',gateway,model:'fixture',inputConsent:true})
 try{
  await memory.open();const grant=memory.processingGrant(true)
  await memory.ingestEvidence({sourceId:'im',locator:'first',text:'第一条',observedAt:new Date().toISOString(),kind:'im',processingConsent:grant})
  await memory.flush()
  assert.equal(requests.length,1);assert.equal(memory.extractionUnavailable,'insufficient_balance')
  // Ingestion, a conversation turn and an explicit observation all wait without calling the provider.
  for(let i=0;i<30;i++)await memory.ingestEvidence({sourceId:'im',locator:'m'+i,text:'消息 '+i,observedAt:new Date().toISOString(),kind:'im',processingConsent:grant})
  await memory.remember({sourceId:'turn',sessionId:'s',sequence:1,occurredAt:new Date().toISOString(),text:'我喜欢喝茶'})
  await assert.rejects(memory.observeSource({source_ref:{type:'conversation',ref:'observed',observed_at:new Date().toISOString()},content:'明天开会'} as never),ProviderUnavailableError)
  await memory.flush()
  assert.equal(requests.length,1,'no further model call while the provider is unavailable')
  const pending=await memory.options.client.memory('pending_evidence',{source_prefix:memory.prefix,provider:'fixture',limit:100}) as unknown[]
  assert.ok(pending.length>=31,'evidence stays pending for the retry: '+pending.length)
 }finally{await memory.close();await rm(root,{recursive:true,force:true})}
})

test('extractions already waiting for a slot stop once the provider refuses the account',async()=>{
 const root=await mkdtemp(join(tmpdir(),'nova-extraction-burst-'));let calls=0;let release!:()=>void;const gate=new Promise<void>(resolve=>{release=resolve})
 const gateway:ModelGateway={async *stream(){/* unused */},async complete(){calls++;await gate;throw new GatewayError('HTTPStatus402')}}
 const memory=new SubstrateMemoryResource({memorySources:()=>true,client:new MemoryLedgerClient(join(root,'memory.sqlite')),userId:'burst',gateway,model:'fixture',inputConsent:true})
 try{
  await memory.open();const grant=memory.processingGrant(true)
  for(let i=0;i<20;i++)await memory.ingestEvidence({sourceId:'im',locator:'b'+i,text:'消息 '+i,observedAt:new Date().toISOString(),kind:'im',processingConsent:grant})
  for(let i=0;i<100&&calls<4;i++)await new Promise(resolve=>setTimeout(resolve,5))
  release();await memory.flush()
  assert.equal(calls,4,'only the four extractions already in flight reached the provider')
 }finally{release();await memory.close();await rm(root,{recursive:true,force:true})}
})

test('each memory model call has its own usage label, and only single-message extraction runs without thinking',async()=>{
 const root=await mkdtemp(join(tmpdir(),'nova-extraction-labels-'));const requests:CompleteRequest[]=[]
 const entry={key:'tea',text:'喜欢喝茶',topic:'饮食',kind:'preference',due:null,direction:null,status:null,valid_until:null}
 const gateway:ModelGateway={async *stream(){/* unused */},complete(request){requests.push(request);return Promise.resolve({text:request.usage?.operation==='extract'?JSON.stringify({entries:[{...entry,key:'tea-'+requests.length}]}):JSON.stringify({decisions:[{candidate_index:0,action:'no_change',target_id:JSON.parse(request.prompt).existing[0].id}]})})}}
 const memory=new SubstrateMemoryResource({client:new MemoryLedgerClient(join(root,'memory.sqlite')),userId:'labels',gateway,model:'fixture',inputConsent:true})
 try{
  await memory.open()
  await memory.remember({sourceId:'a',sessionId:'s',sequence:1,occurredAt:new Date().toISOString(),text:'我喜欢喝茶'});await memory.flush()
  await memory.remember({sourceId:'b',sessionId:'s',sequence:2,occurredAt:new Date().toISOString(),text:'我还是喜欢喝茶'});await memory.flush()
  const extract=requests.filter(r=>r.usage?.operation==='extract'),resolve=requests.filter(r=>r.usage?.operation==='resolve')
  assert.ok(extract.length>=2&&resolve.length>=1,JSON.stringify(requests.map(r=>r.usage)))
  assert.ok(extract.every(r=>r.usage?.feature==='memory'&&r.reasoning==='disabled'))
  assert.ok(resolve.every(r=>r.usage?.feature==='memory'&&r.reasoning===undefined),'deduplication keeps its thinking')
 }finally{await memory.close();await rm(root,{recursive:true,force:true})}
})

test('extraction is told who spoke, so another person\'s words never become the user\'s memory',()=>{
 const base={id:'e',hash:'h',raw_text:'我晚点更新到文档上',observed_at:'2026-12-13T00:00:00Z',source_id:'s',source_kind:'im' as const}
 const im=(meta:Record<string,unknown>)=>extractionSpeaker({...base,source_metadata:{sender_id:'ou_a',account_id:'acc',recipient_id:'ou_me',sender_type:'user',...meta}})
 assert.deepEqual(im({sender_id:'ou_me'}),{speaker:'用户本人'})
 assert.deepEqual(im({mention:'direct'}),{speaker:'他人对用户说'})
 assert.deepEqual(im({}),{speaker:'他人'},'a group member who did not @ the user, or a chat of unknown kind')
 assert.deepEqual(im({chat_type:'p2p'}),{speaker:'他人对用户说'},'in a direct chat the other person always talks to the user')
 assert.deepEqual(im({chat_type:'group',recipient_name:'王俊杰'}),{speaker:'他人',user_names:['王俊杰','俊杰']})
 assert.deepEqual(im({sender_id:'ou_me',recipient_name:'Ada'}),{speaker:'用户本人',user_names:['Ada']})
 assert.deepEqual(im({recipient_name:'欧阳俊杰'}).user_names,['欧阳俊杰','俊杰'],'a compound surname is dropped whole')
 assert.deepEqual(im({recipient_name:'欧阳明'}).user_names,['欧阳明'],'a one-character given name is not an alias')
 assert.deepEqual(im({sender_type:'app',mention:'direct'}),{speaker:'应用通知'})
 assert.deepEqual(extractionSpeaker({...base,source_kind:'conversation'}),{},'a conversation has no connector sender')
 for(const rule of ['来源里的“我”指发消息的人','别人讲的自己或第三方的事实、偏好、计划和担忧一律不提取','派给其他人的任务','绝不提取密码'])assert.ok(EXTRACTION_SYSTEM.includes(rule),rule)
})

test('the @-mention check is told who spoke; only the conversation reaches memory extraction, and app notices never reach the model',async()=>{
 const root=await mkdtemp(join(tmpdir(),'nova-extraction-speaker-'));const prompts:{operation:string;source:string;speaker?:string;user_names?:string[]}[]=[]
 const gateway:ModelGateway={async *stream(){/* unused */},complete(request){prompts.push({operation:request.usage?.operation??'',...JSON.parse(request.prompt)});return Promise.resolve({text:request.usage?.operation==='life_capture'?'{"request":false,"title":null,"due":null,"quote":null}':'{"entries":[]}'})}}
 const memory=new SubstrateMemoryResource({client:new MemoryLedgerClient(join(root,'memory.sqlite')),userId:'speaker',gateway,model:'fixture',inputConsent:true})
 try{
  await memory.open();const grant=memory.processingGrant(true),at=new Date().toISOString()
  const im=(text:string,meta:Record<string,unknown>)=>memory.ingestEvidence({sourceId:'im',locator:text,text,observedAt:at,kind:'im',im:{sender_id:'ou_other',recipient_id:'ou_me',account_id:'acc',sender_type:'user',provider:'feishu',chat_id:'oc',...meta},processingConsent:grant})
  await im('我下周交报告',{sender_id:'ou_me',message_id:'m1'})
  await im('俊杰跟进下',{chat_type:'group',recipient_name:'王俊杰',message_id:'m2'})
  await im('你看下这个方案',{chat_type:'group',recipient_name:'王俊杰',mention:'direct',auto_capture:true,message_id:'m3'})
  await im('待你审批',{sender_type:'app',mention:'direct',auto_capture:true,message_id:'m4'})
  await memory.ingestEvidence({sourceId:'mail',locator:'sent',text:'我周五前回复',observedAt:at,kind:'mail',im:{sender_id:'me@example.test',account_id:'me@example.test',provider:'gmail'},processingConsent:grant})
  await memory.remember({sourceId:'chat',sessionId:'s',sequence:1,occurredAt:at,text:'我不吃辣'})
  await memory.flush()
  assert.deepEqual(prompts.map(p=>[p.operation,p.source,p.speaker??null]).sort(),[['extract','我不吃辣',null],['life_capture','你看下这个方案','他人对用户说']],JSON.stringify(prompts))
  assert.deepEqual(prompts.find(p=>p.operation==='life_capture')?.user_names,['王俊杰','俊杰'],'the user\'s names reach the model')
 }finally{await memory.close();await rm(root,{recursive:true,force:true})}
})
