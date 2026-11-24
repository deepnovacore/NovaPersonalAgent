import test from 'node:test'
import assert from 'node:assert/strict'
import {withRuntimeNames,createNameMirror} from '../src/renderer/identity-names.mjs'

const controller=(assistant_name,extra={})=>({ordinarySpace:true,connected:true,presentationReady:true,snapshot:{soul:{assistant_name},settings:{user_name:'小林'}},commands:[],async command(...args){this.commands.push(args)},...extra})
const profile=(value={})=>({profile:{assistantName:'Nova',userName:'',avatar:'A',namesMigrated:false,...value},defaultAvatar:'D'})

test('runtime names replace the stored copy, and nothing crosses into an experience Space',()=>{
 assert.deepEqual(withRuntimeNames(profile(),controller('小星')).profile,{assistantName:'小星',userName:'小林',avatar:'A',namesMigrated:false})
 const stored=profile({assistantName:'副本'})
 assert.equal(withRuntimeNames(stored,controller('小星',{ordinarySpace:false})),stored)
 assert.equal(withRuntimeNames(stored,controller('小星',{snapshot:null})),stored)
})

test('a desktop-only rename reaches a default runtime once; a runtime name always wins',async()=>{
 for(const [local,runtime,sent,kept] of [['小星','Nova',true,'小星'],['小星','小月',false,'小月'],['Nova','Nova',false,'Nova']]){
  const c=controller(runtime),saved=[],mirror=createNameMirror({controller:c,save:async value=>saved.push(value)})
  await mirror.sync(profile({assistantName:local}))
  assert.deepEqual(c.commands,sent?[['identity.configure',{assistant_name:local,if_default:true}]]:[])
  assert.deepEqual(saved,[{assistantName:kept,userName:'小林',namesMigrated:true}])
 }
 const c=controller('Nova'),saved=[]
 await createNameMirror({controller:c,save:async value=>saved.push(value)}).sync(profile({assistantName:'小星',namesMigrated:true}))
 assert.deepEqual(c.commands,[],'after migration the copy never writes back');assert.equal(saved[0].assistantName,'Nova')
})

test('migration yields to a name the runtime kept, and a name that arrives during a save is written too',async()=>{
 const kept=controller('Nova',{async command(){return {assistant_name:'小月',user_name:'小林'}}}),saved=[]
 await createNameMirror({controller:kept,save:async value=>saved.push(value)}).sync(profile({assistantName:'小星'}))
 assert.deepEqual(saved.map(value=>value.assistantName),['小月'])
 const c=controller('小星'),writes=[],mirror=createNameMirror({controller:c,save:async value=>{writes.push(value.userName);if(writes.length===1){c.snapshot={...c.snapshot,settings:{user_name:'老周'}};await mirror.sync(profile())}}})
 await mirror.sync(profile())
 assert.deepEqual(writes,['小林','老周'])
})

test('migration is single flight, waits for a ready ordinary Space, and retries a failure only after reconnecting',async()=>{
 let fail=true,release;const saved=[],c=controller('Nova',{async command(...args){this.commands.push(args);await new Promise(resolve=>{release=resolve});if(fail)throw Error('offline')}})
 const mirror=createNameMirror({controller:c,save:async value=>saved.push(value)}),value=profile({assistantName:'小星'})
 for(const key of ['ordinarySpace','connected','presentationReady']){c[key]=false;await mirror.sync(value);c[key]=true}
 assert.equal(c.commands.length,0)
 const first=mirror.sync(value);await mirror.sync(value);assert.equal(c.commands.length,1);release();await first
 await mirror.sync(value);assert.equal(c.commands.length,1);assert.deepEqual(saved,[],'a failure keeps the old name for the next attempt')
 fail=false;mirror.reconnected();const retry=mirror.sync(value);release();await retry
 assert.equal(c.commands.length,2);assert.equal(saved[0].assistantName,'小星')
})
