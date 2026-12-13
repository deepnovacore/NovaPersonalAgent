import test from 'node:test'
import assert from 'node:assert/strict'
import {assistantNameIn,isDefaultAssistantName,exportPersona,parsePersonaFile,PERSONA_PRESETS,presetName,presetStoredName,presetStyle} from '../src/renderer/persona-file.mjs'
import {readFile} from 'node:fs/promises'
import {createHash} from 'node:crypto'
import {avatarDigest,createAvatarMirror} from '../src/renderer/persona-avatar.mjs'
import {createWelcomeStore,validateWelcomePatch} from '../src/main/welcome-store.mjs'
import {mkdtemp,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

const PNG='data:image/png;base64,iVBORw0KGgo='

test('the templates are the four reviewed public ones, word for word as on mobile',async()=>{
 assert.deepEqual(PERSONA_PRESETS.map(preset=>preset.id),['nova','sprig','mallow','pip'])
 assert.deepEqual(PERSONA_PRESETS.map(preset=>presetName(preset,'zh-CN')),['诺诺','芽芽','棉棉','啾啾'])
 assert.deepEqual(PERSONA_PRESETS.map(preset=>presetName(preset,'en')),['Nova','Sprig','Mallow','Pip'])
 assert.deepEqual(PERSONA_PRESETS.map(preset=>presetStoredName(preset,'zh-CN')),['NearSide','芽芽','棉棉','啾啾'],'NearSide stays stored as the default')
 const dart=await readFile(new URL('../../flutter/lib/persona/persona.dart',import.meta.url),'utf8')
 for(const preset of PERSONA_PRESETS.slice(1))for(const language of ['zh-CN','en'])assert.ok(dart.includes(`'${presetStyle(preset,language).replaceAll("'","\\'")}'`),`${preset.id} ${language} style matches mobile`)
})

test('the default persona reads 诺诺 in Chinese and Nova in English; an old Nova reads as it; a chosen name reads the same everywhere',()=>{
 assert.equal(assistantNameIn('NearSide','zh-CN'),'诺诺');assert.equal(assistantNameIn('NearSide','en'),'Nova')
 assert.equal(assistantNameIn('Nova','zh-CN'),'诺诺');assert.equal(assistantNameIn(' Nova ','en'),'Nova');assert.equal(assistantNameIn('NOVA','en'),'Nova')
 assert.equal(assistantNameIn('','zh-CN'),'诺诺');assert.equal(assistantNameIn(undefined,'en'),'Nova')
 // With no language it stays the stored default.
 assert.equal(assistantNameIn('Nova'),'NearSide');assert.equal(isDefaultAssistantName('Nova'),true)
 assert.equal(assistantNameIn('芽芽','en'),'芽芽')
})

test('the desktop ships the approved portraits byte for byte',async()=>{
 const sha=async path=>createHash('sha256').update(await readFile(new URL(path,import.meta.url))).digest('hex')
 for(const [desktop,mobile] of [['../src/renderer/assets/personas/nova.webp','../../flutter/assets/pets/nova.webp'],['../src/renderer/assets/personas/sprig.webp','../../flutter/assets/personas/sprig.webp'],['../src/renderer/assets/personas/mallow.webp','../../flutter/assets/personas/mallow.webp'],['../src/renderer/assets/personas/pip.webp','../../flutter/assets/personas/pip.webp'],['../src/main/nova-avatar.png','../../flutter/assets/pets/nova.png']])
  assert.equal(await sha(desktop),await sha(mobile),desktop)
})

test('a persona file round-trips and is read as untrusted data',()=>{
 const text=exportPersona({name:'阿简',style:'温和幽默',avatar:PNG})
 assert.deepEqual(parsePersonaFile(text,'zh-CN'),{name:'阿简',style:'温和幽默',avatar:PNG})
 assert.equal(parsePersonaFile(exportPersona({name:'Nova',style:''}),'en').name,'NearSide')
 const both=JSON.stringify({format:'nova-persona',version:1,name:'Ada',style:{'zh-CN':'沉稳','en':'Calm'},extra:'dropped'})
 assert.deepEqual(parsePersonaFile(both,'en'),{name:'Ada',style:'Calm'})
 for(const bad of ['not json',JSON.stringify({format:'other',version:1,name:'x'}),JSON.stringify({format:'nova-persona',version:2,name:'x'}),JSON.stringify({format:'nova-persona',version:1,name:'a​b'}),JSON.stringify({format:'nova-persona',version:1,name:'x',style:'<!-- hidden'}),JSON.stringify({format:'nova-persona',version:1,name:'A<!--'}),JSON.stringify({format:'nova-persona',version:1,name:'x',avatar:'data:image/png;base64,!'}),JSON.stringify({format:'nova-persona',version:1,name:'x',avatar:3}),JSON.stringify({format:'nova-persona',version:1,name:'x',avatar:'https://example.com/a.png'}),JSON.stringify({format:'nova-persona',version:1,name:'x',style:'字'.repeat(1001)})])
  assert.throws(()=>parsePersonaFile(bad,'zh-CN'),/persona_file_invalid/u,bad.slice(0,40))
 assert.throws(()=>parsePersonaFile('x'.repeat(2_200_001),'zh-CN'),/persona_file_too_large/u)
})

function harness(remote,profile){
 const commands=[],adopted=[]
 const controller={ordinarySpace:true,connected:true,presentationReady:true,snapshot:{soul:{avatar:remote}},async command(method,params){commands.push([method,params]);if(method==='persona.avatar.get')return {avatar:{sha256:remote.sha256,image:'data:image/png;base64,UkVNT1RF'}};return {}}}
 const mirror=createAvatarMirror({controller,adopt:async image=>{adopted.push(image)},digest:async url=>url?'sha:'+url:null})
 return {mirror,commands,adopted,profile:{profile}}
}

test('the desktop copy follows the runtime portrait, and a portrait chosen here earlier is offered once',async()=>{
 const follow=harness({sha256:'remote'},{avatar:null,avatarMigrated:true})
 await follow.mirror.sync(follow.profile)
 assert.deepEqual(follow.commands,[['persona.avatar.get',{}]]);assert.deepEqual(follow.adopted,['data:image/png;base64,UkVNT1RF'])
 const offer=harness(undefined,{avatar:PNG,avatarMigrated:false})
 offer.mirror.sync=offer.mirror.sync.bind(offer.mirror)
 const controller={ordinarySpace:true,connected:true,presentationReady:true,snapshot:{soul:{}},commands:[],async command(method,params){this.commands.push([method,params])}}
 const adopted=[],mirror=createAvatarMirror({controller,adopt:async image=>{adopted.push(image)},digest:async url=>url?'sha':null})
 await mirror.sync({profile:{avatar:PNG,avatarMigrated:false}})
 assert.deepEqual(controller.commands,[['persona.avatar.set',{image:PNG}]]);assert.deepEqual(adopted,[PNG])
 // Once offered, a portrait removed on another device is removed here too.
 controller.commands.length=0;adopted.length=0
 await mirror.sync({profile:{avatar:PNG,avatarMigrated:true}})
 assert.deepEqual(controller.commands,[]);assert.deepEqual(adopted,[null])
 // The same portrait on both sides costs nothing.
 const same=harness({sha256:'sha:'+PNG},{avatar:PNG,avatarMigrated:true});await same.mirror.sync(same.profile)
 assert.deepEqual([same.commands,same.adopted],[[],[]])
})

test('the portrait digest matches the runtime naming',async()=>{
 assert.equal(await avatarDigest(null),null)
 assert.equal(await avatarDigest('data:image/png;base64,'+Buffer.from('abc').toString('base64')),'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')
})

test('the startup copy takes every portrait format the runtime stores',()=>{
 for(const mime of ['png','jpeg','webp'])assert.equal(validateWelcomePatch({avatar:`data:image/${mime};base64,AAAA`}).avatar,`data:image/${mime};base64,AAAA`)
 assert.throws(()=>validateWelcomePatch({avatar:'data:image/gif;base64,AAAA'}),/invalid_avatar/)
})

test('a large portrait copy can be read back and reset',async()=>{
 const root=await mkdtemp(join(tmpdir(),'nova-welcome-')),store=createWelcomeStore(join(root,'welcome.json'))
 try{
  const big='data:image/jpeg;base64,'+'A'.repeat(2_000_000)
  await store.update({avatar:big});assert.equal((await store.get()).avatar,big)
  await store.update({avatar:null});assert.equal((await store.get()).avatar,null)
 }finally{await rm(root,{recursive:true,force:true})}
})
