/* eslint-disable @typescript-eslint/require-await -- Fetch doubles model the asynchronous network boundary. */
import assert from 'node:assert/strict'
import {test} from 'node:test'
import {createVolcengineFlashAsrFactory, servesOfficialVolcengine, VOLCENGINE_FLASH_ASR_ENDPOINT} from '../src/realtime/volcengine/flash-asr.js'
import {priceUsage} from '../src/usage/pricing.js'
import type {UsageReport} from '../src/realtime/usage.js'

async function collect<T>(events:AsyncIterable<T>):Promise<T[]> {const result:T[]=[];for await(const event of events)result.push(event);return result}
const ok=(body:unknown,status='20000000')=>new Response(JSON.stringify(body),{headers:{'x-api-status-code':status,'x-api-message':'OK','x-tt-logid':'log-1'}})

test('flash ASR posts the finished clip as base64 WAV with the console key and resource',async()=>{
 const reports:UsageReport[]=[];let calls=0
 const session=await createVolcengineFlashAsrFactory({apiKey:'synthetic-key',onUsage:r=>reports.push(r),fetchImpl:async(url,init)=>{
  calls++;assert.equal(url,VOLCENGINE_FLASH_ASR_ENDPOINT);assert.equal(init?.redirect,'error')
  const headers=new Headers(init?.headers)
  assert.equal(headers.get('x-api-key'),'synthetic-key');assert.equal(headers.get('x-api-resource-id'),'volc.bigasr.auc_turbo')
  assert.equal(headers.get('x-api-sequence'),'-1');assert.match(headers.get('x-api-request-id')??'',/^[0-9a-f-]{36}$/u)
  const body=JSON.parse(init?.body as string) as {audio:{data:string;format:string};request:{model_name:string}}
  assert.equal(body.audio.format,'wav');assert.equal(body.request.model_name,'bigmodel')
  const wav=Buffer.from(body.audio.data,'base64');assert.equal(wav.toString('ascii',0,4),'RIFF');assert.equal(wav.readUInt32LE(24),16000)
  assert.deepEqual([...wav.subarray(44)],[1,0,2,0])
  return ok({audio_info:{duration:2499},result:{text:' 今天下午3点开会。 '}})
 }}).openClient().open()
 const input=Uint8Array.of(1,0);await session.append(input);input[0]=9;await session.append(Uint8Array.of(2,0));assert.equal(calls,0)
 const events=collect(session.events());await session.finish();assert.deepEqual(await events,[{text:'今天下午3点开会。',final:true}])
 assert.equal(reports.length,1);assert.equal(reports[0]?.model,'volc.bigasr.auc_turbo');assert.equal(reports[0]?.audioDurationMs,2499);assert.equal(reports[0]?.providerRequestId,'log-1')
 await assert.rejects(session.append(Uint8Array.of(0,0)));await session.close()
})

test('flash ASR reads a silent clip as an empty transcript and fails on other status codes',async()=>{
 const silent=await createVolcengineFlashAsrFactory({apiKey:'k',fetchImpl:async()=>new Response('{}',{headers:{'x-api-status-code':'20000003'}})}).openClient().open()
 await silent.append(new Uint8Array(320));const heard=collect(silent.events());await silent.finish();assert.deepEqual(await heard,[{text:'',final:true}])
 for(const [response,code] of [[new Response('{}',{headers:{'x-api-status-code':'45000030'}}),/status_45000030/u],[new Response('',{status:403}),/http_403/u],[ok({result:{}}),/invalid_response/u]] as const){
  const session=await createVolcengineFlashAsrFactory({apiKey:'k',fetchImpl:async()=>response}).openClient().open()
  await session.append(new Uint8Array(320));const events=collect(session.events())
  await assert.rejects(session.finish(),code);await assert.rejects(events,code);await session.close()
 }
})

test('flash ASR settles on cancellation and rejects bad audio or a missing key',async()=>{
 assert.throws(()=>createVolcengineFlashAsrFactory({apiKey:' '}),/missing_key/u)
 const session=await createVolcengineFlashAsrFactory({apiKey:'k',fetchImpl:async(_url,init)=>new Promise((_resolve,reject)=>init?.signal?.addEventListener('abort',()=>reject(new Error('aborted'))))}).openClient().open()
 await assert.rejects(session.append(Uint8Array.of(1)),/invalid_audio/u)
 await session.append(new Uint8Array(320));const controller=new AbortController();const finishing=session.finish(controller.signal)
 controller.abort();await assert.rejects(finishing,/aborted/u);await session.close()
})

test('only the official streaming host shares its key with flash, which is priced per hour',()=>{
 assert.equal(servesOfficialVolcengine('wss://openspeech.bytedance.com/api/v3/sauc/bigmodel'),true)
 assert.equal(servesOfficialVolcengine('wss://proxy.example/api/v3/sauc/bigmodel'),false)
 assert.equal(servesOfficialVolcengine('not a url'),false)
 const price=priceUsage({id:'x',provider:'volcengine',service:'asr',model:'volc.bigasr.auc_turbo',status:'complete',pricingRegion:'cn-beijing',audioDurationMs:3600000})
 assert.equal(price.costCny,4.5)
})
