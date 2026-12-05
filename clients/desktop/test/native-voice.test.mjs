import assert from 'node:assert/strict'
import test from 'node:test'
import {applySettingsUpdate, normalizeSettings, publicSettings, readSecret} from '../src/main/settings-store.mjs'
import {backendLaunchSpec} from '../src/main/backend.mjs'
const fields={personaplexRealtimeUrl:'wss://voice.example/v1/realtime'}
function launch(settings,secrets,parentEnv={}) { return backendLaunchSpec({nodeEntry:'/tmp/runtime.mjs',nodeResourcesPath:'/tmp',workspace:'/tmp',token:'a'.repeat(32),readyEndpoint:'127.0.0.1:12345',parentEnv:{MEMORY_CONNECTION:'disabled',...parentEnv},settings,decryptedSecrets:secrets}).env }
test('personaplex settings survive projection and map only the endpoint credential',()=>{
 const settings=normalizeSettings({pipelineMode:'integrated',integratedProvider:'personaplex',...fields})
 assert.equal(settings.integratedProvider,'personaplex')
 assert.equal(publicSettings(settings).personaplexRealtimeUrl,fields.personaplexRealtimeUrl)
 const env=launch(settings,{personaplexRealtimeApiKey:'persona-secret',stepfunApiKey:'step-secret'},{NATIVE_REALTIME_API_KEY:'stale'})
 assert.equal(env.NATIVE_REALTIME_URL,fields.personaplexRealtimeUrl)
 assert.equal(env.NATIVE_REALTIME_API_KEY,'persona-secret')
 assert.equal(env.NATIVE_REALTIME_VOICE,'NATF2')
 assert.equal(launch(settings,{}, {NATIVE_REALTIME_API_KEY:'stale'}).NATIVE_REALTIME_API_KEY,'')
})
test('a stored provider that no longer exists falls back to the default integrated provider',()=>{
 assert.notEqual(normalizeSettings({pipelineMode:'integrated',integratedProvider:'retired-native'}).integratedProvider,'retired-native')
})
test('native endpoint changes clear the saved secret and reject unsafe addresses',()=>{
 const initial=applySettingsUpdate(normalizeSettings({...fields}),{secrets:{personaplexRealtimeApiKey:'persona-secret'}})
 const changed=applySettingsUpdate(initial,{personaplexRealtimeUrl:'wss://new.example/v1/realtime'})
 assert.equal(readSecret(changed,'personaplexRealtimeApiKey'),'')
 assert.ok(!JSON.stringify(publicSettings(initial)).includes('persona-secret'))
 for(const url of ['ws://remote.example/v1/realtime','wss://user:secret@example.com/v1/realtime','wss://example.com/?token=secret','ws://127.1/v1/realtime'])assert.throws(()=>applySettingsUpdate(initial,{personaplexRealtimeUrl:url}),{code:'invalid_settings_commit'})
})
test('native capability probe uses the saved provider endpoint and never returns its credential',async()=>{
 const {probeNativeVoice}=await import('../src/main/native-voice-service.mjs')
 const settings=normalizeSettings({...fields})
 let request
 const result=await probeNativeVoice('personaplex',settings,{personaplexRealtimeApiKey:'private-token'},async(url,options)=>{
  request={url,options};return new Response(JSON.stringify({native_full_duplex:true,input_audio_format:{rate:24000},output_audio_format:{rate:24000},voices:['NATF2','NATM1']}))
 })
 assert.equal(request.url,'https://voice.example/v1/realtime/capabilities')
 assert.equal(request.options.headers.Authorization,'Bearer private-token')
 assert.equal(request.options.redirect,'error')
 assert.deepEqual(result.voices,['NATF2','NATM1'])
 assert.ok(!JSON.stringify(result).includes('private-token'))
 await assert.rejects(probeNativeVoice('personaplex',settings,{},async()=>new Response(JSON.stringify({native_full_duplex:false}))),/native_service_incompatible/)
})

test('native capability probe binds its endpoint and credential to one queued settings snapshot',async()=>{
 const {readFile}=await import('node:fs/promises')
 const {runInNewContext}=await import('node:vm')
 const source=await readFile(new URL('../src/main/main.mjs',import.meta.url),'utf8')
 const handlerSource=source.slice(source.indexOf("ipcMain.handle('nova:settings:native-voice'"),source.indexOf("ipcMain.handle('nova:settings:get'"))
 const sender={},previous={personaplexRealtimeUrl:'wss://old.example/v1/realtime',key:'old-key'}
 let handler,request
 const context={settingsWindow:{webContents:sender},currentSettings:previous,secretCodec:{},
  decryptSecretsForSpawn:settings=>({personaplexRealtimeApiKey:settings.key}),
  accessCredentials:async operation=>{const result=operation();context.currentSettings={personaplexRealtimeUrl:'wss://new.example/v1/realtime',key:''};return result},
  probeNativeVoice:async(provider,settings,secrets)=>{request={provider,url:settings.personaplexRealtimeUrl,key:secrets.personaplexRealtimeApiKey};return {}},
  ipcMain:{handle(_channel,fn){handler=fn}},
 }
 runInNewContext(handlerSource,context)
 await assert.rejects(handler({sender:{}},'personaplex'),/settings request rejected/)
 assert.equal(request,undefined)
 await handler({sender},'personaplex')
 assert.deepEqual(request,{provider:'personaplex',url:previous.personaplexRealtimeUrl,key:'old-key'})
})
