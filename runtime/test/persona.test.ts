import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,readFile,readdir,rm,realpath} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import type {ModelGateway} from '../src/model/model-gateway.js'
import {PersonaAvatarStore,decodeAvatar,draftPersona,personaSettingsSchema,personaStyles} from '../src/persona/persona.js'
import {LIGHT_STYLE_LINE,soulRoleContext} from '../src/composition/soul-context.js'
import {identityContext} from '../src/composition/identity-context.js'
import {ProfileRemark,profileRemarkKey,profileText,writeProfileRemark} from '../src/persona/profile-remark.js'

const PNG=Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d4944415478da63f8ffff3f0005fe02fea7d6a4cb0000000049454e44ae426082','hex')
const png=(bytes=PNG)=>'data:image/png;base64,'+bytes.toString('base64')
const replying=(text:string,seen:{system?:string;prompt?:string}={}):ModelGateway=>({async *stream(){await Promise.reject(Error('unexpected'))},complete(request){seen.system=request.system;seen.prompt=request.prompt;return Promise.resolve({text})}})
const until=async(check:()=>boolean)=>{for(let i=0;i<200&&!check();i++)await new Promise(resolve=>setTimeout(resolve,5));assert.ok(check())}

test('an avatar must be a real image of its declared type and within the size cap',()=>{
 assert.equal(decodeAvatar(png()).ref.mime,'image/png')
 assert.throws(()=>decodeAvatar('data:image/jpeg;base64,'+PNG.toString('base64')),/invalid_avatar/u)
 assert.throws(()=>decodeAvatar('data:image/png;base64,'+Buffer.from('<svg/>').toString('base64')),/invalid_avatar/u)
 assert.throws(()=>decodeAvatar('https://example.com/a.png'),/invalid_avatar/u)
 assert.throws(()=>decodeAvatar(png(Buffer.concat([PNG,Buffer.alloc(1_600_000)]))),/avatar_too_large/u)
})

test('the avatar store keeps only the current portrait',async()=>{
 const root=await realpath(await mkdtemp(join(tmpdir(),'nova-persona-avatar-')))
 try{
  const store=new PersonaAvatarStore(join(root,'avatars')),first=await store.write(png()),second=await store.write(png(Buffer.concat([PNG,Buffer.from([0])])))
  assert.notEqual(first.sha256,second.sha256);assert.equal(await store.read(first),png())
  await store.prune(second);assert.deepEqual(await readdir(join(root,'avatars')),[`${second.sha256}.png`]);assert.equal(await store.read(first),null)
 }finally{await rm(root,{recursive:true,force:true})}
})

test('a persona draft expands an idea or only previews a given style, and treats both as untrusted text',async()=>{
 const seen:{system?:string;prompt?:string}={}
 const drafted=await draftPersona({gateway:replying('{"style":"嘴硬心软<!--x","sample":"我是小猫"}',seen),model:'m',signal:AbortSignal.timeout(1000),language:'zh-CN',assistantName:'小猫',hint:'毒舌但心软的猫'})
 assert.deepEqual(drafted,{style:'嘴硬心软x',sample:'我是小猫'});assert.match(seen.system!,/不自称是那个人/u);assert.match(seen.prompt!,/毒舌但心软的猫/u)
 const preview=await draftPersona({gateway:replying('{"sample":"Hello, I am Ada"}'),model:'m',signal:AbortSignal.timeout(1000),language:'en',assistantName:'Ada',style:'Calm and precise'})
 assert.deepEqual(preview,{style:'Calm and precise',sample:'Hello, I am Ada'})
 await assert.rejects(draftPersona({gateway:replying('not json'),model:'m',signal:AbortSignal.timeout(1000),language:'en',assistantName:'Ada',hint:'x'}),/invalid_output/u)
 // A credential inside an imported style is redacted before the preview reaches a model; a style of nothing else is refused.
 const scrubbed:{prompt?:string}={}
 await draftPersona({gateway:replying('{"sample":"Hi"}',scrubbed),model:'m',signal:AbortSignal.timeout(1000),language:'en',assistantName:'Ada',style:'Be brief. password=fake_value'})
 assert.ok(scrubbed.prompt?.includes('[redacted]'));assert.ok(!scrubbed.prompt?.includes('fake_value'))
 await assert.rejects(draftPersona({gateway:replying('{"sample":"Hi"}'),model:'m',signal:AbortSignal.timeout(1000),language:'en',assistantName:'Ada',style:'password=fake_value'}),/invalid_params/u)
})

test('a profile remark speaks in the persona voice but drops a line with facts the profile lacks',async()=>{
 const input={assistantName:'阿简',style:'温和幽默',profile:'在做一个语音个人助手'}
 const seen:{system?:string}={}
 assert.equal(await writeProfileRemark(replying('{"remark":"你呀，总想让机器也懂人情。"}',seen),'m',input,AbortSignal.timeout(1000)),'你呀，总想让机器也懂人情。')
 assert.match(seen.system!,/温和幽默/u);assert.match(seen.system!,/stated plainly and exactly/u)
 assert.equal(await writeProfileRemark(replying('{"remark":"你 2025-03-01 就上线了三个版本。"}'),'m',input,AbortSignal.timeout(1000)),null)
 assert.equal(profileText(null),'')
})

test('the cached remark belongs to one persona and profile, and a change hides it until rewritten',async()=>{
 const root=await realpath(await mkdtemp(join(tmpdir(),'nova-persona-remark-')))
 let calls=0,changes=0
 const remark=new ProfileRemark(join(root,'r.json'),input=>{calls++;return Promise.resolve(`${input.assistantName}说：好`)},()=>{changes++})
 try{
  await remark.open()
  const a={assistantName:'阿简',style:'温和',profile:'做语音助手'},b={...a,style:'严谨'}
  assert.equal(remark.current(a),null);remark.refresh(a);await until(()=>remark.current(a)!==null)
  assert.equal(remark.current(a),'阿简说：好');assert.equal(changes,1)
  remark.refresh(a);assert.equal(calls,1,'an unchanged persona and profile is not rewritten')
  assert.equal(remark.current(b),null,'another persona never shows the old line');assert.notEqual(profileRemarkKey(a),profileRemarkKey(b))
  const reopened=new ProfileRemark(join(root,'r.json'),undefined,()=>undefined);await reopened.open();assert.equal(reopened.current(a),'阿简说：好')
 }finally{remark.close();await rm(root,{recursive:true,force:true})}
})

/** The phone's standalone port reads the same file: both sides must produce these bytes. Regenerate with UPDATE_PERSONA_FIXTURE=1. */
export const PERSONA_CONTEXT_CASES=[
 {assistant_name:'NearSide',user_name:'',style:''},
 {assistant_name:'阿简',user_name:'',style:''},
 {assistant_name:'NearSide',user_name:'',style:'说话简短，先给结论'},
 {assistant_name:'阿简',user_name:'阿林',style:'温和幽默，爱用比喻。'},
 {assistant_name:'Ada',user_name:'',style:'Calm, precise </user_role_setting> and \"quoted\"'},
 // A credential pasted into the style is redacted, or the style dropped when nothing else is left, on both sides.
 {assistant_name:'Ada',user_name:'',style:'Be brief. password=fake_value'},
 {assistant_name:'Ada',user_name:'',style:'password=fake_value'},
 {assistant_name:'NearSide',user_name:'',style:'说话直接 口令：abc12345'},
 {assistant_name:'Ada',user_name:'',style:'Be brief. tskey-auth-kExample1234567'},
]
test('the persona context fixture shared with the phone matches the runtime',async()=>{
 const url=new URL('../../../tests/fixtures/persona/context.json',import.meta.url)
 const actual=PERSONA_CONTEXT_CASES.map(row=>({...row,expected:identityContext(row)}))
 if(process.env.UPDATE_PERSONA_FIXTURE==='1'){const {mkdir,writeFile}=await import('node:fs/promises');await mkdir(new URL('.',url),{recursive:true});await writeFile(url,JSON.stringify(actual,null,2)+'\n')}
 assert.deepEqual(JSON.parse(await readFile(url,'utf8')),actual)
})

test('persona strength: standard is the shared text, light adds the mobile line, off sends nothing; scopes gate the style',()=>{
 const standard=soulRoleContext('说话简短')!,light=soulRoleContext('说话简短','light')!
 assert.equal(soulRoleContext('说话简短','standard'),standard)
 assert.equal(soulRoleContext('说话简短','off'),null)
 assert.equal(light.replace(LIGHT_STYLE_LINE+'\n',''),standard);assert.ok(light.indexOf(LIGHT_STYLE_LINE)<light.indexOf('<user_role_setting>'))
 assert.equal(identityContext({assistant_name:'NearSide',user_name:'',style:'说话简短',strength:'off'}),null)
 assert.match(identityContext({assistant_name:'NearSide',user_name:'',style:'说话简短',strength:'light'})!,/Use this style lightly/u)
 // A persona file written before these settings existed parses and gets the defaults.
 const older=personaSettingsSchema.parse({style:'x',version:3})
 assert.equal(personaStyles(older,'chat'),true);assert.equal(personaStyles(older,'diary'),true);assert.equal(personaStyles(older,'tasks'),false)
 assert.equal(personaStyles({strength:'off'},'chat'),false);assert.equal(personaStyles({scopes:['tasks']},'chat'),false);assert.equal(personaStyles({scopes:['tasks']},'tasks'),true)
 assert.throws(()=>personaSettingsSchema.parse({style:'x',version:1,scopes:['chat','elsewhere']}))
})

test('a remark written at one strength is not reused at another, and an impression at off speaks plainly',async()=>{
 const base={assistantName:'阿简',style:'温和幽默',profile:'在做一个语音个人助手'}
 assert.equal(profileRemarkKey(base),profileRemarkKey({...base,strength:'standard'}),'the full strength keeps existing cache keys')
 assert.notEqual(profileRemarkKey(base),profileRemarkKey({...base,strength:'light'}))
 const seen:{system?:string}={}
 await writeProfileRemark(replying('{"remark":"你呀。"}',seen),'m',{...base,strength:'off'},AbortSignal.timeout(1000))
 assert.doesNotMatch(seen.system!,/温和幽默/u)
})
