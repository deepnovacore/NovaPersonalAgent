import test from 'node:test'
import assert from 'node:assert/strict'
import {withRuntimeNames,createNameMirror} from '../src/renderer/identity-names.mjs'

const controller=(assistant_name,extra={})=>({ordinarySpace:true,connected:true,presentationReady:true,snapshot:{soul:{assistant_name},settings:{user_name:'小林'}},commands:[],async command(...args){this.commands.push(args)},...extra})
const profile=(value={})=>({profile:{assistantName:'NearSide',userName:'',avatar:'A',namesMigrated:false,permissionsSeen:true,...value},defaultAvatar:'D'})

test('runtime names replace the stored copy, and nothing crosses into an experience Space',()=>{
 assert.deepEqual(withRuntimeNames(profile(),controller('小星')).profile,{assistantName:'小星',userName:'小林',avatar:'A',namesMigrated:false,permissionsSeen:true})
 const stored=profile({assistantName:'副本'})
 assert.equal(withRuntimeNames(stored,controller('小星',{ordinarySpace:false})),stored)
 assert.equal(withRuntimeNames(stored,controller('小星',{snapshot:null})),stored)
 for(const early of [null,undefined,{defaultAvatar:'D'}])assert.equal(withRuntimeNames(early,controller('小星')),early,'a snapshot before the profile never builds half an identity')
})

test('the character picked on the first screen shows its portrait before the runtime has it; then the runtime decides',()=>{
 const portraits={sprig:'sprig.webm',nova:'nova.webm'},picked=profile({avatar:undefined,preset:'sprig',assistantName:'Sprig'})
 const early=withRuntimeNames(picked,controller('NearSide',{snapshot:null}),portraits)
 assert.equal(early.defaultLoop,'sprig.webm','no connection yet: the picked character, not NearSide')
 assert.equal(early.profile.assistantName,'Sprig')
 assert.equal(withRuntimeNames(picked,controller('Sprig',{snapshot:{soul:{assistant_name:'Sprig'},settings:{}}}),portraits).defaultLoop,'sprig.webm','a runtime without a character yet keeps the pick')
 assert.equal(withRuntimeNames(picked,controller('NearSide',{snapshot:{soul:{assistant_name:'NearSide',preset:'nova'},settings:{}}}),portraits).defaultLoop,undefined,'a character the runtime knows wins')
 assert.equal(withRuntimeNames(profile({preset:'sprig'}),controller('NearSide',{snapshot:null}),portraits).defaultLoop,undefined,'a portrait of the user own wins')
 assert.equal(withRuntimeNames(picked,controller('NearSide',{ordinarySpace:false,snapshot:null}),portraits),picked,'never inside an experience Space')
 assert.equal(withRuntimeNames({...picked,profile:{...picked.profile,namesMigrated:true}},controller('自定义',{snapshot:{soul:{assistant_name:'自定义'},settings:{}}}),portraits).defaultLoop,undefined,'once handed over, a custom runtime persona does not bring the first pick back')
})

test('a desktop-only rename reaches a default runtime once; a runtime name always wins',async()=>{
 for(const [local,runtime,sent,kept] of [['小星','NearSide',true,'小星'],['小星','小月',false,'小月'],['NearSide','NearSide',false,'NearSide']]){
  const c=controller(runtime),saved=[],mirror=createNameMirror({controller:c,save:async value=>saved.push(value)})
  await mirror.sync(profile({assistantName:local}))
  assert.deepEqual(c.commands,sent?[['identity.configure',{assistant_name:local,if_default:true}]]:[])
  assert.deepEqual(saved,[{assistantName:kept,userName:'小林',preset:'',namesMigrated:true}])
 }
 const c=controller('NearSide'),saved=[]
 await createNameMirror({controller:c,save:async value=>saved.push(value)}).sync(profile({assistantName:'小星',namesMigrated:true}))
 assert.deepEqual(c.commands,[],'after migration the copy never writes back');assert.equal(saved[0].assistantName,'NearSide')
})

test('migration yields to a name the runtime kept, and a name that arrives during a save is written too',async()=>{
 const kept=controller('NearSide',{async command(){return {assistant_name:'小月',user_name:'小林'}}}),saved=[]
 await createNameMirror({controller:kept,save:async value=>saved.push(value)}).sync(profile({assistantName:'小星'}))
 assert.deepEqual(saved.map(value=>value.assistantName),['小月'])
 const c=controller('小星'),writes=[],mirror=createNameMirror({controller:c,save:async value=>{writes.push(value.userName);if(writes.length===1){c.snapshot={...c.snapshot,settings:{user_name:'老周'}};await mirror.sync(profile())}}})
 await mirror.sync(profile())
 assert.deepEqual(writes,['小林','老周'])
})

test('leaving the ordinary Space or losing the snapshot during a command writes only the kept ordinary names',async()=>{
 for(const change of [c=>{c.ordinarySpace=false;c.snapshot={soul:{assistant_name:'体验'},settings:{user_name:'访客'}}},c=>{c.snapshot=null},c=>{c.snapshot={settings:{}}}]){
  const saved=[],c=controller('NearSide',{async command(){change(this);return {assistant_name:'小星',user_name:'小林'}}})
  await createNameMirror({controller:c,save:async value=>saved.push(value)}).sync(profile({assistantName:'小星'}))
  assert.deepEqual(saved,[{assistantName:'小星',userName:'小林',preset:'',namesMigrated:true}])
 }
})

test('a failed save is not repeated for the same names but is tried again for new ones',async()=>{
 let attempts=0,fail=true;const saved=[],c=controller('小星'),mirror=createNameMirror({controller:c,save:async value=>{attempts++;if(fail)throw Error('disk');saved.push(value)}})
 await mirror.sync(profile());await mirror.sync(profile());assert.equal(attempts,1)
 fail=false;c.snapshot={soul:{assistant_name:'小月'},settings:{user_name:'小林'}};await mirror.sync(profile())
 assert.deepEqual(saved.map(value=>value.assistantName),['小月'])
})

test('migration is single flight, waits for a ready ordinary Space, and retries a failure only after reconnecting',async()=>{
 let fail=true,release;const saved=[],c=controller('NearSide',{async command(...args){this.commands.push(args);await new Promise(resolve=>{release=resolve});if(fail)throw Error('offline')}})
 const mirror=createNameMirror({controller:c,save:async value=>saved.push(value)}),value=profile({assistantName:'小星'})
 for(const key of ['ordinarySpace','connected','presentationReady']){c[key]=false;await mirror.sync(value);c[key]=true}
 assert.equal(c.commands.length,0)
 const first=mirror.sync(value);await mirror.sync(value);assert.equal(c.commands.length,1);release();await first
 await mirror.sync(value);assert.equal(c.commands.length,1);assert.deepEqual(saved,[],'a failure keeps the old name for the next attempt')
 fail=false;mirror.reconnected();const retry=mirror.sync(value);release();await retry
 assert.equal(c.commands.length,2);assert.equal(saved[0].assistantName,'小星')
})

test('a template other than NearSide brings its portrait and loop until the user picks one of their own',()=>{
 const portraits={nova:'N.webp',sprig:'S.webp'},view=soul=>withRuntimeNames(profile(),{ordinarySpace:true,snapshot:{soul:{assistant_name:'芽芽',...soul},settings:{}}},portraits)
 assert.deepEqual([view({preset:'sprig'}).defaultAvatar,view({preset:'sprig'}).defaultLoop],['S.webp','S.webp'])
 assert.equal(view({preset:'nova'}).defaultAvatar,'D','NearSide keeps the built-in portrait')
 assert.equal(view({preset:'sprig',avatar:{sha256:'x',mime:'image/png'}}).defaultAvatar,'D','a portrait of their own wins')
 assert.equal(view({preset:'toString'}).defaultAvatar,'D')
 assert.equal(view({}).defaultLoop,undefined)
})

test('a character picked on the first screen becomes the persona once, only over the untouched default',async()=>{
 const c=controller('NearSide',{async command(method,payload){this.commands.push([method,payload]);if(method==='persona.apply')this.snapshot={...this.snapshot,soul:{assistant_name:payload.assistant_name,preset:payload.preset,role:payload.style}}}}),saved=[]
 c.snapshot.soul.version=3
 await createNameMirror({controller:c,save:async value=>saved.push(value)}).sync(profile({assistantName:'芽芽',preset:'sprig'}))
 assert.equal(c.commands.length,1);const [method,payload]=c.commands[0]
 assert.equal(method,'persona.apply');assert.equal(payload.preset,'sprig');assert.equal(payload.assistant_name,'芽芽');assert.equal(payload.expected_version,3);assert.ok(payload.style.length>0)
 assert.deepEqual(saved,[{assistantName:'芽芽',userName:'小林',preset:'sprig',namesMigrated:true}])
 // A persona already chosen elsewhere (here: a style) is left alone; only the name is offered, as before.
 const styled=controller('NearSide');styled.snapshot.soul.role='已有设定'
 await createNameMirror({controller:styled,save:async()=>{}}).sync(profile({assistantName:'芽芽',preset:'sprig'}))
 assert.deepEqual(styled.commands.map(([m])=>m),['identity.configure'])
})

test('a character chosen since (here or on another device) reaches the profile, so the next start shows its portrait',async()=>{
 const c=controller('芽芽'),saved=[];c.snapshot.soul.preset='mallow'
 await createNameMirror({controller:c,save:async value=>saved.push(value)}).sync(profile({assistantName:'芽芽',preset:'sprig',namesMigrated:true}))
 assert.deepEqual(c.commands,[]);assert.equal(saved.length,1);assert.equal(saved[0].preset,'mallow')
})

test('a fresh profile still meeting the assistant is left alone until that screen saves the pick',async()=>{
 const c=controller('NearSide'),saved=[]
 await createNameMirror({controller:c,save:async value=>saved.push(value)}).sync(profile({permissionsSeen:false}))
 assert.deepEqual([c.commands,saved],[[],[]])
 // A picked character applies even when its name is left as NearSide.
 await createNameMirror({controller:c,save:async value=>saved.push(value)}).sync(profile({permissionsSeen:false,meetSeen:true,preset:'pip',assistantName:'NearSide'}))
 assert.equal(c.commands[0]?.[0],'persona.apply');assert.equal(c.commands[0][1].preset,'pip')
})
