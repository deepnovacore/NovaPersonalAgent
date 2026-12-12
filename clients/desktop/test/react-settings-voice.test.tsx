import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'http://localhost'})
// Other windows, as the page sees them: every other channel hears a post, the sender does not.
class FakeChannel{static all=new Set<FakeChannel>();onmessage:any=null;constructor(public name:string){FakeChannel.all.add(this)}
 postMessage(data:any){for(const other of FakeChannel.all)if(other!==this&&other.name===this.name)queueMicrotask(()=>other.onmessage?.({data}))}
 close(){FakeChannel.all.delete(this)}}
(globalThis as any).BroadcastChannel=FakeChannel
// A fake context whose clips end when the test says so.
const clips:any[]=[]
class FakeAudioContext{state='running';currentTime=0;destination={};createBuffer(_c:number,length:number,rate:number){return {duration:length/rate,copyToChannel(){}}}
 createBufferSource(){const source:any={connect(){},disconnect(){},stop(){},start(){clips.push(source)},onended:null};return source}
 async resume(){} async suspend(){}}
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,HTMLInputElement:dom.window.HTMLInputElement,MutationObserver:dom.window.MutationObserver,AudioContext:FakeAudioContext,IS_REACT_ACT_ENVIRONMENT:true})
const {render,fireEvent,waitFor,cleanup,act}=await import('@testing-library/react')
const {default:SettingsApp}=await import('../src/renderer/react/settings.tsx')
afterEach(()=>{cleanup();clips.length=0;dom.window.localStorage.clear()})
function base(extra:any={}){return {language:'zh-CN',startupView:'workbench',pipelineMode:'integrated',integratedProvider:'qwen',integratedModel:'qwen-audio-3.1-realtime-plus',integratedVoice:'longanqian_v3.1',cascadedAsrProvider:'volcengine',cascadedLlmProvider:'deepseek',cascadedLlmModels:{deepseek:'deepseek-flash'},cascadedTtsProvider:'volcengine',cascadedTtsVoice:'zh_female_vv_uranus_bigtts',geminiTtsVoice:'Kore',compatibleTtsBaseUrl:'https://tts.example/v1',compatibleTtsModel:'tts-1',compatibleTtsVoice:'alloy',codexBinaryMode:'auto',codexApprovalMode:'ask',proactivity:'balanced',codexHeartbeatSeconds:30,settingsApplyStatus:'applied',backendStatus:'connected',secretsPresent:{dashscopeApiKey:true},secretSources:{},capabilitiesDocument:{version:1},capabilities:{},...extra}}
function bridge(view=base(),{preview,personal}:any={}){const calls:any[]=[],previews:any[]=[],cancels:number[]=[];let cancelled=0
 const api:any={get:async()=>view,onChanged:()=>()=>{},personalCommand:async(method:string,params:any)=>{calls.push([method,params]);return personal?.(method,params)??{settings:{},capabilities:{}}},feishuCommand:async()=>({available:false,configured:false}),voiceprint:async()=>({healthy:false}),set:async()=>({saved:true}),
  previewVoice:async(draft:any,text:string)=>{previews.push([structuredClone(draft),text]);return preview?preview(draft,text):{ok:true,pcm:new Uint8Array(4800),sample_rate:24000}},cancelPreviewVoice:async()=>{cancelled++;cancels.push(cancelled)}}
 return {api,bridge:{settings:api,wakeWord:{activity(){}},camera:{requestPermission:async()=>({status:'granted'}),listDevices:async()=>[]}},calls,previews,cancels}}
async function openPipeline(v:any){await waitFor(()=>assert.equal((v.container.querySelector('#startup-view') as HTMLSelectElement).value,'workbench'));fireEvent.click(v.container.querySelector('#category-models')!);fireEvent.click(v.container.querySelector('#model-tab-pipeline')!)}

test('the speech block is its own block, visible in both pipeline modes, and not part of the cascaded pipeline',async()=>{
 for(const pipelineMode of ['integrated','cascaded']){
  const b=bridge(base({pipelineMode}));const v=render(<SettingsApp bridge={b.bridge}/>);await openPipeline(v)
  const block=v.container.querySelector('#tts-voice-section') as HTMLElement
  assert.ok(block,'block exists');assert.equal(block.closest('#cascaded-pipeline'),null);assert.equal(block.closest('[hidden]'),null,`${pipelineMode}: block is shown`)
  assert.ok(v.getByRole('heading',{name:'语音合成与音色'}));assert.ok(block.textContent?.includes('用于级联通话和主动语音消息。'))
  const row=block.querySelector('.tts-row')!;for(const id of ['cascadedTtsProvider','cascadedTtsVoicePreset','tts-preview'])assert.ok(row.querySelector('#'+id),`${id} shares the row`)
  v.unmount()}
})
test('voice controls follow the service: dropdown with a gated custom ID, or free text with suggestions for compatible services',async()=>{
 const b=bridge(base());const v=render(<SettingsApp bridge={b.bridge}/>);await openPipeline(v)
 const q=(s:string)=>v.container.querySelector(s) as any
 const preset=q('#cascadedTtsVoicePreset') as HTMLSelectElement
 assert.ok(preset.options.length>12,'more public Volcengine voices plus the custom entry');assert.ok([...preset.options].some(o=>/中文女/.test(o.textContent??'')))
 assert.equal(q('#cascadedTtsVoiceCustom').hidden,true);assert.equal(q('#compatible-tts-voice-field').hidden,true)
 fireEvent.change(preset,{target:{value:'__custom__'}});assert.equal(q('#cascadedTtsVoiceCustom').hidden,false);assert.equal(q('#cascadedTtsVoiceCustom').maxLength,256)
 fireEvent.change(q('#cascadedTtsProvider'),{target:{value:'gemini'}})
 assert.equal((q('#cascadedTtsVoicePreset') as HTMLSelectElement).options.length,31,'30 prebuilt Gemini voices plus custom');assert.ok([...(q('#cascadedTtsVoicePreset') as HTMLSelectElement).options].some(o=>o.value==='Zephyr'&&/多语言女/.test(o.textContent??'')))
 fireEvent.change(q('#cascadedTtsProvider'),{target:{value:'openai-compatible'}})
 assert.equal(q('#cascaded-tts-voice-settings').hidden,true);assert.equal(q('#compatible-tts-voice-field').hidden,false)
 assert.equal(q('#compatibleTtsVoice').getAttribute('list'),'compatible-tts-voice-list');assert.equal(q('#compatibleTtsVoice').maxLength,256)
 assert.ok([...q('#compatible-tts-voice-list').querySelectorAll('option')].some((o:any)=>o.value==='alloy'))
})
test('a custom Volcengine voice never shows beside a service that has no such voice, and "custom" does not follow to another service',async()=>{
 const b=bridge(base({cascadedTtsVoice:'S_custom'}));const v=render(<SettingsApp bridge={b.bridge}/>);await openPipeline(v)
 const q=(s:string)=>v.container.querySelector(s) as any,choose=(value:string)=>fireEvent.change(q('#cascadedTtsProvider'),{target:{value}})
 assert.equal(q('#cascadedTtsVoiceCustom').hidden,false)
 for(const provider of ['openai-compatible','self-hosted']){choose(provider);assert.equal(q('#cascadedTtsVoiceCustom').hidden,true,provider)}
 choose('volcengine');assert.equal(q('#cascadedTtsVoiceCustom').hidden,false);assert.equal(q('#cascadedTtsVoiceCustom').value,'S_custom')
 fireEvent.change(q('#cascadedTtsVoicePreset'),{target:{value:'__custom__'}});choose('gemini');assert.equal(q('#cascadedTtsVoiceCustom').hidden,true);assert.equal(q('#cascadedTtsVoicePreset').value,'Kore')
})
test('preview sends the unsaved form with the typed key, shows loading then stop, and ends when the clip ends',async()=>{
 const b=bridge(base({secretsPresent:{doubaoBigmodelApiKey:true}}));const v=render(<SettingsApp bridge={b.bridge}/>);await openPipeline(v)
 const button=v.container.querySelector('#tts-preview') as HTMLButtonElement;assert.equal(button.textContent,'试听')
 fireEvent.change(v.container.querySelector('#cascadedTtsVoicePreset')!,{target:{value:'zh_male_m191_uranus_bigtts'}})
 fireEvent.input(v.container.querySelector('#doubaoBigmodelApiKey')!,{target:{value:'typed-key'}})
 fireEvent.click(button);assert.equal(button.textContent,'合成中…')
 await waitFor(()=>assert.equal(button.textContent,'停止'));assert.equal(b.previews.length,1)
 const [draft,text]=b.previews[0];assert.equal(draft.cascadedTtsProvider,'volcengine');assert.equal(draft.cascadedTtsVoice,'zh_male_m191_uranus_bigtts');assert.equal(draft.key,'typed-key');assert.equal(text,'你好，我是 NearSide。这是当前音色的试听。')
 assert.equal(Object.hasOwn(draft,'integratedVoice'),false,'only speech fields travel');assert.equal(JSON.stringify(draft).includes('dashscope'),false)
 await act(async()=>{clips[0].onended()});assert.equal(button.textContent,'试听')
})
test('a cleared saved key is sent as an empty key and an untouched key is left to main',async()=>{
 const b=bridge(base({secretsPresent:{doubaoBigmodelApiKey:true}}));const v=render(<SettingsApp bridge={b.bridge}/>);await openPipeline(v)
 fireEvent.click(v.container.querySelector('#tts-preview')!);await waitFor(()=>assert.equal(b.previews.length,1));assert.equal(Object.hasOwn(b.previews[0][0],'key'),false)
 await waitFor(()=>assert.equal((v.container.querySelector('#tts-preview') as HTMLElement).textContent,'停止'));fireEvent.click(v.container.querySelector('#tts-preview')!);await waitFor(()=>assert.equal((v.container.querySelector('#tts-preview') as HTMLElement).textContent,'试听'))
 fireEvent.click(v.container.querySelector('button.clear[data-key="doubaoBigmodelApiKey"]')!)
 fireEvent.click(v.container.querySelector('#tts-preview')!);await waitFor(()=>assert.equal(b.previews.length,2));assert.equal(b.previews[1][0].key,'')
})
test('stop during playback and during synthesis cancels in main; failures show localized messages per code',async()=>{
 let release:any;const b=bridge(base(),{preview:()=>new Promise(r=>{release=r})});const v=render(<SettingsApp bridge={b.bridge}/>);await openPipeline(v)
 const button=v.container.querySelector('#tts-preview') as HTMLButtonElement
 fireEvent.click(button);assert.equal(button.textContent,'合成中…');fireEvent.click(button);assert.equal(button.textContent,'试听');assert.equal(b.cancels.length,1)
 await act(async()=>release({ok:true,pcm:new Uint8Array(4800)}));assert.equal(clips.length,0,'a stopped request never plays');assert.equal(button.textContent,'试听')
 const messages:Record<string,RegExp>={speech_not_configured:/没配置完整/,speech_auth:/密钥被服务拒绝/,speech_voice:/音色当前不可用|这个音色当前不可用/,speech_timeout:/超时/,speech_network:/无法连接语音服务/,speech_failed:/试听失败/,surprise:/试听失败/}
 for(const [code,pattern] of Object.entries(messages)){
  const c=bridge(base(),{preview:()=>({ok:false,code})});const w=render(<SettingsApp bridge={c.bridge}/>);await openPipeline(w)
  fireEvent.click(w.container.querySelector('#tts-preview')!);await waitFor(()=>assert.match(w.container.querySelector('#tts-preview-status')?.textContent??'',pattern),undefined)
  assert.equal((w.container.querySelector('#tts-preview') as HTMLElement).textContent,'试听');w.unmount()}
 const c=bridge(base(),{preview:()=>({ok:false,code:'cancelled'})});const w=render(<SettingsApp bridge={c.bridge}/>);await openPipeline(w);fireEvent.click(w.container.querySelector('#tts-preview')!);await waitFor(()=>assert.equal((w.container.querySelector('#tts-preview') as HTMLElement).textContent,'试听'));assert.equal(w.container.querySelector('#tts-preview-status')?.textContent,'')
})
test('leaving the settings window cancels a preview in flight',async()=>{
 const b=bridge(base(),{preview:()=>new Promise(()=>{})});const v=render(<SettingsApp bridge={b.bridge}/>);await openPipeline(v)
 fireEvent.click(v.container.querySelector('#tts-preview')!);v.unmount();assert.equal(b.cancels.length,1)
})
test('the voice message card offers four frequencies and writes the chosen one through discovery.configure',async()=>{
 const b=bridge(base(),{personal:(method:string)=>method==='state'?{settings:{voice_message_frequency:'sometimes'},capabilities:{voice_messages:true}}:{ok:true}});const v=render(<SettingsApp bridge={b.bridge}/>)
 await waitFor(()=>assert.ok(v.getByRole('heading',{name:'主动语音消息'})))
 const select=await waitFor(()=>{const el=v.getByLabelText('语音消息频率') as HTMLSelectElement;assert.equal(el.disabled,false);return el})
 assert.deepEqual([...select.options].map(o=>[o.value,o.textContent]),[['never','从不'],['sometimes','偶尔（约 20%）'],['often','经常（约 50%）'],['always','总是']]);assert.equal(select.value,'sometimes')
 assert.ok(v.container.textContent?.includes('发给你配置的语音合成服务，可能产生费用'));assert.equal(v.container.querySelector('#voice-messages-configure'),null)
 fireEvent.change(select,{target:{value:'always'}});await waitFor(()=>assert.ok(b.calls.some(c=>c[0]==='discovery.configure'&&c[1].voice_message_frequency==='always')))
})
test('without a speech service the frequency is disabled and the link jumps to the speech block',async()=>{
 const b=bridge(base(),{personal:()=>({settings:{},capabilities:{voice_messages:false}})});const v=render(<SettingsApp bridge={b.bridge}/>)
 await waitFor(()=>assert.ok(v.container.querySelector('#voice-messages-configure')))
 assert.equal((v.getByLabelText('语音消息频率') as HTMLSelectElement).disabled,true)
 fireEvent.click(v.container.querySelector('#voice-messages-configure')!);await waitFor(()=>assert.equal(v.container.querySelector('#category-models')?.getAttribute('aria-current'),'true'))
 assert.equal(v.container.querySelector('#model-tab-pipeline')?.getAttribute('aria-selected'),'true');assert.equal((v.container.querySelector('#tts-voice-section') as HTMLElement).closest('[hidden]'),null)
})
