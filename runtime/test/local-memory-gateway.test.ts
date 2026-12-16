import assert from 'node:assert/strict'
import {test} from 'node:test'
import {VirtualClock} from '../src/core/clock.js'
import {createLocalMemoryGateway} from '../src/composition/realtime-assembly.js'
import {loadSettings,resolveMemoryExtractionProtocol} from '../src/config/config.js'

test('the production local-memory gateway transmits explicit Qwen Profile reasoning controls',async()=>{
 for(const baseUrl of ['https://dashscope.aliyuncs.com/compatible-mode/v1','https://example.invalid/v1']){
  const bodies:Record<string,unknown>[]=[]
  const gateway=createLocalMemoryGateway({baseUrl,apiKey:'synthetic',clock:new VirtualClock(),metrics:{record:()=>undefined},fetch:(_url,init)=>{bodies.push(JSON.parse(init!.body as string) as Record<string,unknown>);return Promise.resolve(Response.json({choices:[{message:{content:'{}'}}]}))}})
  await gateway.complete({model:'qwen3-vl-plus',system:'s',prompt:'p',reasoning:'enabled',reasoningBudget:4096,maxTokens:6000,jsonSchema:{type:'object'}})
  await gateway.complete({model:'qwen3-vl-plus',system:'s',prompt:'p',reasoning:'disabled',jsonSchema:{type:'object'}})
  if(baseUrl.includes('dashscope.')){assert.equal(bodies[0]!.enable_thinking,true);assert.equal(bodies[0]!.thinking_budget,4096);assert.equal(Object.hasOwn(bodies[0]!,'response_format'),false);assert.equal(bodies[1]!.enable_thinking,false);assert.deepEqual(bodies[1]!.response_format,{type:'json_object'})}
  else assert.equal(Object.hasOwn(bodies[0]!,'enable_thinking'),false)
 }
})

const sse=(events:unknown[])=>new Response(events.map(event=>`data: ${JSON.stringify(event)}\n\n`).join(''),{headers:{'content-type':'text/event-stream'}})

test('a Responses-only extraction endpoint (the ChatGPT account proxy) is called on /responses, never /chat/completions',async()=>{
 const urls:string[]=[]
 const fetch=(input:string|URL|Request)=>{const url=input instanceof Request?input.url:input.toString();urls.push(url);return Promise.resolve(url.endsWith('/responses')?sse([{type:'response.output_text.delta',delta:'{"ok":true}'},{type:'response.completed',response:{id:'r',output:[],usage:{input_tokens:1,output_tokens:1}}}]):new Response('',{status:404}))}
 const responses=createLocalMemoryGateway({baseUrl:'http://127.0.0.1:1/v1',apiKey:'synthetic',clock:new VirtualClock(),metrics:{record:()=>undefined},fetch},'responses')
 assert.deepEqual(await responses.complete({model:'m',system:'s',prompt:'p',jsonSchema:{type:'object'}}),{text:'{"ok":true}'})
 assert.deepEqual(urls,['http://127.0.0.1:1/v1/responses'])
 urls.length=0
 const chat=createLocalMemoryGateway({baseUrl:'http://127.0.0.1:1/v1',apiKey:'synthetic',clock:new VirtualClock(),metrics:{record:()=>undefined},fetch})
 await assert.rejects(chat.complete({model:'m',system:'s',prompt:'p'}))
 assert.deepEqual(urls,['http://127.0.0.1:1/v1/chat/completions'])
})

test('extraction speaks Responses only when the OpenAI-compatible conversation provider does',()=>{
 const base={OPENAI_COMPATIBLE_API_KEY:'k',OPENAI_COMPATIBLE_BASE_URL:'https://gateway.example.com/v1',CASCADE_LLM_PROVIDER:'openai-compatible',CASCADE_LLM_MODEL:'m'}
 assert.equal(resolveMemoryExtractionProtocol(loadSettings({...base,OPENAI_COMPATIBLE_PROTOCOL:'responses'},true)),'responses')
 assert.equal(resolveMemoryExtractionProtocol(loadSettings(base,true)),'chat-completions')
 assert.equal(resolveMemoryExtractionProtocol(loadSettings({...base,OPENAI_COMPATIBLE_PROTOCOL:'responses',CASCADE_LLM_PROVIDER:'deepseek',DEEPSEEK_API_KEY:'k',CASCADE_LLM_MODEL:'deepseek-flash'},true)),'chat-completions')
})
