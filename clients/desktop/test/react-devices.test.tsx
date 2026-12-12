import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'http://localhost',pretendToBeVisual:true})
const w=dom.window as any
Object.assign(globalThis,{localStorage:w.localStorage,window:w,document:w.document,HTMLElement:w.HTMLElement,Element:w.Element,Node:w.Node,NodeFilter:w.NodeFilter,HTMLInputElement:w.HTMLInputElement,HTMLButtonElement:w.HTMLButtonElement,HTMLSelectElement:w.HTMLSelectElement,DocumentFragment:w.DocumentFragment,getComputedStyle:w.getComputedStyle,Event:w.Event,CustomEvent:w.CustomEvent,KeyboardEvent:w.KeyboardEvent,MouseEvent:w.MouseEvent,PointerEvent:w.MouseEvent,FocusEvent:w.FocusEvent,MutationObserver:w.MutationObserver,requestAnimationFrame:(fn:any)=>setTimeout(fn,0),cancelAnimationFrame:(id:any)=>clearTimeout(id),IS_REACT_ACT_ENVIRONMENT:true})
w.ResizeObserver??=class{observe(){}unobserve(){}disconnect(){}};(globalThis as any).ResizeObserver=w.ResizeObserver
const copied:string[]=[],clipboard={writeText:async(text:string)=>{copied.push(text)}};for(const n of [w.navigator,globalThis.navigator])Object.defineProperty(n,'clipboard',{value:clipboard,configurable:true})
const {render,fireEvent,waitFor,cleanup,screen,act}=await import('@testing-library/react')
const {DevicesPanel,DEVICE_TIMING,DEVICE_HUB,lastOnline}=await import('../src/renderer/react/settings/devices.tsx')
const {Theme}=await import('@radix-ui/themes')
const {default:SettingsApp}=await import('../src/renderer/react/settings.tsx')
DEVICE_TIMING.poll=5
/** With a message: a bare assert.ok re-reads this file to describe each miss, which makes waitFor crawl. */
const ok=(value:unknown,message='expected a match')=>assert.ok(value,message)
DEVICE_HUB.configured='https://hub.example'
afterEach(()=>{cleanup();copied.length=0;DEVICE_TIMING.invite=10*60_000;w.localStorage.clear()})

const minutesAgo=(n:number)=>new Date(Date.now()-n*60_000).toISOString()
const SOLO={mode:'local',available:true,joining:false}
function synced(extra:any={}){return {mode:'synced',hub:'https://hub.example',space:'s1',device:'mac1',health:'synced',syncError:null,lastSynced:new Date().toISOString(),epoch:2,members:['mac1','phone1','pad1'],unsent:false,owner:{preference:'auto',extraction:'mac1',all:'mac1'},seen:{phone1:{at:minutesAgo(5),kind:'phone'},pad1:{at:minutesAgo(3*24*60),kind:'phone'}},names:{mac1:{name:'MacBook Pro',model:'Mac'},phone1:{name:'iPhone 15',model:'iPhone'},pad1:{name:'iPad',model:'iPad'}},...extra}}
/** A fake `space.action` bridge: `answers[action]` is a value or a function of the input. */
function space(answers:Record<string,any>){const calls:any[]=[];return {calls,api:{action:async(input:any)=>{calls.push(input);const a=answers[input.action];return typeof a==='function'?a(input):a??{error:'unexpected'}}}}}
const mount=(api:any)=>render(<Theme><DevicesPanel space={api}/></Theme>)

test('⓪ not synced: one card, Add device and Join an existing Space',async()=>{
 const s=space({status:SOLO});const v=mount(s.api)
 await waitFor(()=>ok(v.getByText('NearSide 现在只在这台电脑上')))
 ok(v.getByText(/加上手机或另一台电脑后，记忆、对话和设置会在它们之间同步/))
 ok(v.getByRole('button',{name:'添加设备'}));ok(v.getByRole('button',{name:'加入已有的 Space…'}))
 assert.equal(v.container.querySelector('.devices-list'),null,'no member list before syncing')
})

test('① synced: members with this computer first, last-online times, background owner, and hover-only removal',async()=>{
 const s=space({status:synced(),owner:(i:any)=>synced({owner:{preference:i.preference,extractionPreference:'auto',extraction:'mac1',all:'phone1'}})});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('.device-row')))
 const rows=[...v.container.querySelectorAll('.device-row')].map(r=>r.textContent)
 assert.deepEqual(rows.map(r=>r!.replace('移除','')),['MacBook Pro这台电脑','iPhone 155 分钟前','iPad3 天前'])
 assert.equal(v.container.querySelector('[data-device="mac1"] .device-remove'),null,'this computer cannot remove itself')
 ok(v.container.querySelector('[data-device="phone1"] .device-remove'))
 // Board cross-device-1206 ①: memories and scheduled work are chosen apart.
 const extraction=v.container.querySelector('#devices-owner-extraction') as HTMLSelectElement
 assert.equal(extraction.selectedOptions[0].textContent,'自动 · MacBook Pro')
 const owner=v.container.querySelector('#devices-owner-all') as HTMLSelectElement
 assert.equal(owner.selectedOptions[0].textContent,'自动 · MacBook Pro')
 assert.deepEqual([...owner.options].map(o=>o.value),['auto','mac1','phone1','pad1'])
 fireEvent.change(owner,{target:{value:'phone1'}})
 await waitFor(()=>assert.deepEqual(s.calls.at(-1),{action:'owner',work:'all',preference:'phone1'}))
 await waitFor(()=>assert.equal((v.container.querySelector('#devices-owner-all') as HTMLSelectElement).value,'phone1'))
 // A chosen device: "自动" no longer names who works now, that is the chosen one.
 assert.equal((v.container.querySelector('#devices-owner-all option[value="auto"]') as HTMLOptionElement).textContent,'自动')
 assert.equal((v.container.querySelector('#devices-owner-extraction') as HTMLSelectElement).value,'auto','memories keep their own choice')
})

test('a device without memory models is listed for memories but cannot be chosen',async()=>{
 const v=mount(space({status:synced({extractionOff:['phone1'],extractionReasons:{phone1:'no_memory_key'}})}).api)
 await waitFor(()=>ok(v.container.querySelector('#devices-owner-extraction')))
 const phone=v.container.querySelector('#devices-owner-extraction option[value="phone1"]') as HTMLOptionElement
 assert.equal(phone.disabled,true)
 assert.match(phone.textContent!,/还没配记忆用的模型 key/,'the entry\'s reason, in plain words')
 assert.equal((v.container.querySelector('#devices-owner-all option[value="phone1"]') as HTMLOptionElement).disabled,false,'the rest of the work can still go there')
})

test('this computer without memory learning cannot be chosen for memories',async()=>{
 const v=mount(space({status:synced({memoryLearning:false,memoryReason:'memory_off'})}).api)
 await waitFor(()=>ok(v.container.querySelector('#devices-owner-extraction')))
 const mac=v.container.querySelector('#devices-owner-extraction option[value="mac1"]') as HTMLOptionElement
 assert.equal(mac.disabled,true)
 assert.match(mac.textContent!,/记忆已关闭/)
 assert.equal((v.container.querySelector('#devices-owner-all option[value="mac1"]') as HTMLOptionElement).disabled,false)
})

test('a choice of a removed device shows as removed, and picking 自动 changes it',async()=>{
 const s=space({status:synced({owner:{preference:'gone1',extractionPreference:'auto',extraction:'mac1',all:null},names:{...synced().names,gone1:{name:'Old Mac',model:'Mac'}}}),owner:(i:any)=>synced({owner:{preference:i.preference,extractionPreference:'auto',extraction:'mac1',all:'mac1'}})})
 const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('#devices-owner-all')))
 const owner=v.container.querySelector('#devices-owner-all') as HTMLSelectElement
 assert.equal(owner.value,'gone1')
 assert.equal(owner.selectedOptions[0].textContent,'Old Mac（已移除）')
 fireEvent.change(owner,{target:{value:'auto'}})
 await waitFor(()=>assert.deepEqual(s.calls.at(-1),{action:'owner',work:'all',preference:'auto'}))
})

test('the only other device removed while chosen: the choice still shows, so it can go back to 自动',async()=>{
 const s=space({status:synced({members:['mac1'],seen:{},owner:{preference:'phone1',extractionPreference:'auto',extraction:'mac1',all:'mac1'}}),owner:(i:any)=>synced({members:['mac1'],seen:{},owner:{preference:i.preference,extractionPreference:'auto',extraction:'mac1',all:'mac1'}})})
 const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('#devices-owner-all')))
 assert.equal(v.container.querySelector('#devices-owner-extraction'),null,'memories never pointed elsewhere')
 const owner=v.container.querySelector('#devices-owner-all') as HTMLSelectElement
 assert.equal(owner.selectedOptions[0].textContent,'iPhone 15（已移除）')
 fireEvent.change(owner,{target:{value:'auto'}})
 await waitFor(()=>assert.deepEqual(s.calls.at(-1),{action:'owner',work:'all',preference:'auto'}))
 await waitFor(()=>assert.equal(v.container.querySelector('#devices-owner-all'),null))
})

test('this computer and a peer with one name: both get a short id, as "@" names the peer',async()=>{
 const v=mount(space({status:synced({members:['mac1','mac2x'],names:{mac1:{name:'Mac',model:'Mac'},mac2x:{name:'Mac',model:'Mac'}},seen:{}})}).api)
 await waitFor(()=>ok(v.container.querySelector('.device-row')))
 assert.deepEqual([...v.container.querySelectorAll('.device-row strong')].map(r=>r.textContent),['Mac (MAC1)','Mac (MAC2)'])
})

test('two members with one name are told apart in the list, the choices and the remove dialog',async()=>{
 const names={mac1:{name:'MacBook Pro',model:'Mac'},phone1:{name:'iPhone',model:'iPhone'},pad1:{name:'iPhone',model:'iPhone'}}
 const v=mount(space({status:synced({names})}).api)
 await waitFor(()=>ok(v.container.querySelector('.device-row')))
 const rows=[...v.container.querySelectorAll('.device-row strong')].map(r=>r.textContent)
 assert.deepEqual(rows,['MacBook Pro','iPhone (PHON)','iPhone (PAD1)'])
 assert.deepEqual([...(v.container.querySelector('#devices-owner-all') as HTMLSelectElement).options].map(o=>o.textContent).slice(1),['MacBook Pro','iPhone (PHON)','iPhone (PAD1)'])
 fireEvent.click(v.container.querySelector('[data-device="pad1"] .device-remove')!)
 await waitFor(()=>ok(screen.getByText('移除 iPhone (PAD1)？')))
})

test('the background row stays away while this computer is the only member',async()=>{
 const s=space({status:synced({members:['mac1'],seen:{}})});const v=mount(s.api)
await waitFor(()=>ok(v.container.querySelector('.device-row')))
 assert.equal(v.container.querySelector('[id^="devices-owner"]'),null)
 assert.equal(v.container.querySelector('#devices-server')?.textContent,'同步服务器加密服务器')
})

test('removing asks once, warns there is no undo, then calls remove',async()=>{
 const s=space({status:synced(),remove:()=>synced({members:['mac1','pad1']})});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('[data-device="phone1"]')))
 fireEvent.click(v.container.querySelector('[data-device="phone1"] .device-remove')!)
 await waitFor(()=>ok(screen.getByText('移除 iPhone 15？')))
 ok(screen.getByText(/不能撤销/))
 fireEvent.click(document.querySelector('#devices-remove-confirm')!)
 await waitFor(()=>assert.deepEqual(s.calls.at(-1),{action:'remove',device:'phone1'}))
 await waitFor(()=>assert.equal(v.container.querySelector('[data-device="phone1"]'),null))
})

test('the last member deletes the server copy after confirming; with others it only leaves',async()=>{
 const s=space({status:synced({members:['mac1'],seen:{}}),erase:SOLO});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('#devices-server')))
 fireEvent.click(v.container.querySelector('#devices-server')!)
 ok(v.container.querySelector('#devices-leave')===null,'no plain leave for the last member')
 fireEvent.click(v.container.querySelector('#devices-erase')!)
 await waitFor(()=>ok(screen.getByText('删除服务器上的数据？')))
 fireEvent.click(document.querySelector('#devices-erase-confirm')!)
 await waitFor(()=>ok(v.getByText('NearSide 现在只在这台电脑上')))
 assert.deepEqual(s.calls.at(-1),{action:'erase'})
})

test('the sync server page names the encrypted server and leaves the Space after confirming',async()=>{
 const s=space({status:synced(),leave:SOLO});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('#devices-server')))
 fireEvent.click(v.container.querySelector('#devices-server')!)
 assert.equal(v.container.querySelector('#devices-hub')?.textContent,'加密服务器')
 ok(v.container.querySelector('#devices-erase')===null,'others still in the Space: no delete')
 ok(v.getByText('要删除服务器上的数据，先移除其他设备。'))
 fireEvent.click(v.container.querySelector('#devices-leave')!)
 await waitFor(()=>ok(screen.getByText('离开这个 Space？')))
 fireEvent.click(document.querySelector('#devices-leave-confirm')!)
 await waitFor(()=>ok(v.getByText('NearSide 现在只在这台电脑上')))
 assert.deepEqual(s.calls.at(-1),{action:'leave'})
})

test('② first Add device: no server, no recovery code; the QR, the digits, then the recovery card on the page',async()=>{
 let requests:any[]=[],created=false,held=true,refusedOnce=false
 const after=()=>synced({members:['mac1','phone1'],seen:{},...(held?{recoveryCode:'K7QMX2WD9HTRPV4NB8ZCJEYA'}:{})})
 const s=space({status:()=>created?after():SOLO,create:()=>{created=true;return synced({members:['mac1'],seen:{}})},invite:{invitation:'nova-invite-1',qr:{size:2,cells:'1001'}},requests:()=>({requests}),admit:()=>after(),recovery_saved:()=>{if(!refusedOnce){refusedOnce=true;return {error:'write_failed'}}held=false;return after()}})
 const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'添加设备'})))
 fireEvent.click(v.getByRole('button',{name:'添加设备'}))
 await waitFor(()=>ok(screen.getByText('用手机上的 NearSide 扫码')))
 await waitFor(()=>assert.equal(document.querySelectorAll('.devices-qr g rect').length,2,'one module per set cell'))
 assert.deepEqual(s.calls.find(c=>c.action==='create'),{action:'create',hubUrl:'https://hub.example'})
 ok(document.querySelector('#devices-recovery')===null&&!document.querySelector('.devices-add')!.textContent!.includes('恢复码'),'the recovery code does not interrupt adding')
 ok(document.querySelector('#devices-hub-url')===null,'no address to type')
 ok(screen.getByText(/10 分钟内有效/))
 ok(screen.getByText('内容在设备上加密，服务器读不到'))
 ok(document.querySelector('[data-invitation]')===null,'the invitation is a picture only')
 ok(!document.body.innerHTML.includes('nova-invite-1'),'its secret is nowhere in the DOM')
 fireEvent.click(document.querySelector('#devices-copy-invitation')!)
 await waitFor(()=>ok(copied.includes('nova-invite-1')))
 requests=[{device:'phone1',code:'482913'}]
 await waitFor(()=>ok(screen.getByText('那台设备上显示的数字一样吗？')))
 assert.equal(document.querySelector('#devices-digits')?.textContent,'482 913')
 fireEvent.click(document.querySelector('#devices-admit')!)
 await waitFor(()=>ok(document.querySelector('.devices-add')===null,'closes once admitted'))
 await waitFor(()=>ok(v.getByText('保存恢复码')))
 fireEvent.click(v.container.querySelector('#devices-recovery-open')!)
 await waitFor(()=>assert.deepEqual([...document.querySelectorAll('#devices-recovery > span')].map(line=>line.textContent),['K7QM-X2WD-9HTR','PV4N-B8ZC-JEYA']))
 fireEvent.click(screen.getByRole('button',{name:'复制'}))
 await waitFor(()=>ok(copied.includes('K7QM-X2WD-9HTR-PV4N-B8ZC-JEYA')))
 fireEvent.click(document.querySelector('#devices-recovery-saved')!)
 await waitFor(()=>ok(screen.getByText('这台电脑上的副本还没清除，请再点一次'),'a failed clear keeps the dialog and says so'))
 ok(document.querySelector('#devices-recovery'),'the code is still on screen')
 fireEvent.click(document.querySelector('#devices-recovery-saved')!)
 await waitFor(()=>ok(v.queryByText('保存恢复码')===null,'the card goes once saved'))
 ok(s.calls.some(c=>c.action==='recovery_saved'))
})

test('a build without a server sends Add device to the server page; an address is kept only once it answers',async()=>{
 DEVICE_HUB.configured=''
 try{
  const s=space({status:SOLO,probe:(i:any)=>({reachable:i.hubUrl==='https://sync.example.org/space'})});const v=mount(s.api)
  await waitFor(()=>ok(v.getByRole('button',{name:'添加设备'})))
  fireEvent.click(v.getByRole('button',{name:'添加设备'}))
  await waitFor(()=>ok(v.container.querySelector('#devices-hub-url')))
  assert.equal((v.container.querySelector('#devices-server-default') as HTMLInputElement).disabled,true)
  ok(v.getByText('这个版本没有内置'))
  const field=v.container.querySelector('#devices-hub-url')!
  fireEvent.change(field,{target:{value:'https://example.org/'}});fireEvent.blur(field)
  await waitFor(()=>ok(v.getByText('连不上，或者这不是 NearSide 的同步服务器')))
  ok(w.localStorage.getItem(DEVICE_HUB.key)===null,'nothing kept')
  fireEvent.change(field,{target:{value:'https://sync.example.org/space'}});fireEvent.blur(field)
  await waitFor(()=>ok(v.getByText('✓ 可以连接')))
  assert.equal(w.localStorage.getItem(DEVICE_HUB.key),'https://sync.example.org/space')
  assert.deepEqual(s.calls.filter(c=>c.action==='probe').map(c=>c.hubUrl),['https://example.org','https://sync.example.org/space'])
 }finally{DEVICE_HUB.configured='https://hub.example'}
})

test('a synced Add device skips the server and the recovery code; Not the same spends the invitation',async()=>{
 const s=space({status:synced(),invite:{invitation:'nova-invite-2',qr:{size:1,cells:'1'}},requests:{requests:[{device:'stranger',code:'111222'}]}})
 const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('.device-row')))
 fireEvent.click(v.getByRole('button',{name:'添加设备'}))
 await waitFor(()=>ok(screen.getByText('有设备想加入')))
 assert.equal(s.calls.some(c=>c.action==='create'),false)
 assert.equal(screen.queryByText('保存恢复码'),null)
 fireEvent.click(document.querySelector('#devices-reject')!)
 await waitFor(()=>ok(screen.getByText('可能扫到了别人的码，请重新添加')))
 ok(document.querySelector('#devices-reinvite'))
 assert.equal(s.calls.some(c=>c.action==='admit'),false)
})

test('a rate-limited invitation says how long to wait, not the code',async()=>{
 for(const [answer,text] of [[{error:'rate_limited',retryAfter:150},'操作太频繁，请 3 分钟后再试'],[{error:'rate_limited',retryAfter:20},'操作太频繁，请 20 秒后再试'],[{error:'rate_limited'},'操作太频繁，请 1 分钟后再试']] as const){
  const s=space({status:synced(),invite:answer})
  const v=mount(s.api)
  await waitFor(()=>ok(v.container.querySelector('.device-row')))
  fireEvent.click(v.getByRole('button',{name:'添加设备'}))
  await waitFor(()=>ok(screen.queryByText(text),text))
  assert.equal(screen.queryByText(/rate_limited/),null)
  cleanup()
 }
})

test('a check still out when the default is picked again keeps the default',async()=>{
 let answer:(value:any)=>void=()=>{}
 const s=space({status:SOLO,probe:()=>new Promise(resolve=>{answer=resolve})});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('#devices-server')))
 fireEvent.click(v.container.querySelector('#devices-server')!)
 fireEvent.click(await waitFor(()=>v.container.querySelector('#devices-server-own')!))
 const field=await waitFor(()=>v.container.querySelector('#devices-hub-url')!)
 fireEvent.change(field,{target:{value:'https://sync.example.org'}});fireEvent.blur(field)
 await waitFor(()=>ok(s.calls.some(c=>c.action==='probe')))
 fireEvent.click(v.container.querySelector('#devices-server-default')!)
 await act(async()=>{answer({reachable:true})})
 ok(w.localStorage.getItem(DEVICE_HUB.key)===null,'the late answer does not bring the address back')
 ok((v.container.querySelector('#devices-server-default') as HTMLInputElement).checked,'the default stays picked')
})

test('going back while the address is checked returns once it is kept',async()=>{
 let answer:(value:any)=>void=()=>{}
 const s=space({status:SOLO,probe:()=>new Promise(resolve=>{answer=resolve})});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('#devices-server')))
 fireEvent.click(v.container.querySelector('#devices-server')!)
 fireEvent.click(await waitFor(()=>v.container.querySelector('#devices-server-own')!))
 const field=await waitFor(()=>v.container.querySelector('#devices-hub-url')!)
 fireEvent.change(field,{target:{value:'https://sync.example.org'}})
 fireEvent.click(v.container.querySelector('.devices-back')!)
 await waitFor(()=>ok(s.calls.some(c=>c.action==='probe')))
 ok(v.container.querySelector('#devices-hub-url'),'still on the server page while the check is out')
 await act(async()=>{answer({reachable:true})})
 await waitFor(()=>ok(v.container.querySelector('#devices-server')))
 ok(w.localStorage.getItem(DEVICE_HUB.key)==='https://sync.example.org','kept before the list reads it')
})

test('emptying the address forgets the one kept before',async()=>{
 w.localStorage.setItem(DEVICE_HUB.key,'https://sync.example.org')
 const s=space({status:SOLO});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('#devices-server')))
 fireEvent.click(v.container.querySelector('#devices-server')!)
 const field=await waitFor(()=>v.container.querySelector('#devices-hub-url')!)
 fireEvent.change(field,{target:{value:''}});fireEvent.blur(field)
 await waitFor(()=>ok(w.localStorage.getItem(DEVICE_HUB.key)===null,'forgotten'))
})

test('a first create that fails can be tried again or closed',async()=>{
 let tries=0
 const s=space({status:SOLO,create:()=>++tries===1?{error:'unreachable'}:synced({members:['mac1'],seen:{}}),invite:{invitation:'nova-invite-1',qr:{size:1,cells:'1'}},requests:{requests:[]}});const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'添加设备'})))
 fireEvent.click(v.getByRole('button',{name:'添加设备'}))
 await waitFor(()=>ok(document.querySelector('#devices-create-retry')))
 fireEvent.click(document.querySelector('#devices-create-retry')!)
 await waitFor(()=>ok(document.querySelectorAll('.devices-qr g rect').length===1,'the QR after the second try'))
 ok(tries===2)
})

test('an unreachable hub names the problem instead of creating anything',async()=>{
 const s=space({status:SOLO,create:{error:'unreachable'}});const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'添加设备'})))
 fireEvent.click(v.getByRole('button',{name:'添加设备'}))
 await waitFor(()=>ok(screen.getByText('连不上同步服务器，联网后再试')))
 assert.equal(s.calls.some(c=>c.action==='invite'),false)
})

test('Join an existing Space: paste the invitation, show the six digits and wait until admitted',async()=>{
 let admitted=false
 const s=space({status:()=>admitted?synced():SOLO,join:{code:'654321'},join_poll:()=>admitted?{admitted:true,reading:true}:{admitted:false,code:'654321'},join_peek:()=>({admitted:true,...synced()})})
 const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'加入已有的 Space…'})))
 fireEvent.click(v.getByRole('button',{name:'加入已有的 Space…'}))
 fireEvent.change(await waitFor(()=>document.querySelector('#devices-invitation')!),{target:{value:'  nova-invite-3  '}})
 fireEvent.click(document.querySelector('#devices-join-submit')!)
 await waitFor(()=>assert.equal(document.querySelector('#devices-join-digits')?.textContent,'654 321'))
 assert.deepEqual(s.calls.find(c=>c.action==='join'),{action:'join',invitation:'nova-invite-3'})
 ok(screen.getByText('等待中…'))
 await act(async()=>{admitted=true})
 await waitFor(()=>ok(v.container.querySelector('[data-device="phone1"]')))
})

const CONFLICTS=[
 {key:'diary:2026-12-03',kind:'diary',id:'2026-12-03',space:{day:'2026-12-03',text:'上午去看了展'},mine:{day:'2026-12-03',text:'上午去看了展，蓝色的画很好'},options:['space','mine','both']},
 {key:'memory:e1',kind:'memory',id:'e1',space:null,mine:{id:'e1',content:{text:'对花生过敏'}},options:['space','mine']},
 {key:'setting:user_name',kind:'setting',id:'user_name',space:'阿杰',mine:'杰哥',options:['space','mine']},
]
async function admittedWith(peek:any,extra:Record<string,any>={}){
 const s=space({status:SOLO,join:{code:'654321'},join_poll:{admitted:true,reading:true},join_peek:peek,join_cancel:SOLO,...extra});const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'加入已有的 Space…'})))
 fireEvent.click(v.getByRole('button',{name:'加入已有的 Space…'}))
 fireEvent.change(await waitFor(()=>document.querySelector('#devices-invitation')!),{target:{value:'nova-invite-3'}})
 fireEvent.click(document.querySelector('#devices-join-submit')!)
 return {s,v}
}

test('11 §10.1: after approval every difference is asked; nothing is preselected and Merge waits for all',async()=>{
 const {s}=await admittedWith({admitted:true,conflicts:CONFLICTS},{join_resolve:()=>({admitted:true,...synced()})})
 await waitFor(()=>ok(screen.getByText('有 3 处两边不一样')))
 const merge=()=>document.querySelector('#join-merge') as HTMLButtonElement
 assert.equal(merge().disabled,true);assert.equal(merge().textContent,'还差 3 处')
 assert.equal(document.querySelectorAll('.join-choice.on').length,0,'no default side')
 ok(document.querySelector('#join-diary\\:2026-12-03-both'),'a diary day can keep both');assert.equal(document.querySelector('#join-memory\\:e1-both'),null,'a deletion cannot')
 ok(screen.getByText('这条删掉了'))
 assert.equal(document.querySelector('#join-diary\\:2026-12-03-mine mark')?.textContent,'，蓝色的画很好','the part that differs is marked')
 fireEvent.click(document.querySelector('#join-diary\\:2026-12-03-both')!)
 fireEvent.click(document.querySelector('#join-memory\\:e1-mine')!)
 assert.equal(merge().textContent,'还差 1 处')
 fireEvent.click(document.querySelector('#join-setting\\:user_name-space')!)
 assert.equal(merge().disabled,false)
 fireEvent.click(merge())
 await waitFor(()=>assert.deepEqual(s.calls.find(c=>c.action==='join_resolve'),{action:'join_resolve',choices:{'diary:2026-12-03':'both','memory:e1':'mine','setting:user_name':'space'}}))
 await waitFor(()=>assert.equal(document.querySelector('.join-dialog'),null))
 assert.equal(s.calls.some(c=>c.action==='join_cancel'),false)
})

test('a failed read of the Space merges nothing: retry reads again, cancel leaves',async()=>{
 let reads=0
 const {s}=await admittedWith(()=>++reads===1?{admitted:true,unread:true}:{admitted:true,conflicts:CONFLICTS})
 await waitFor(()=>ok(screen.getByText('没能读到那边的内容')))
 fireEvent.click(document.querySelector('#devices-join-retry')!)
 await waitFor(()=>ok(screen.getByText('有 3 处两边不一样')))
 fireEvent.click(document.querySelector('#join-cancel')!)
 await waitFor(()=>assert.deepEqual(s.calls.filter(c=>c.action==='join_cancel'),[{action:'join_cancel'}]))
 assert.equal(s.calls.some(c=>c.action==='join_resolve'),false)
})

test('leaving after choosing asks first; a click outside never leaves',async()=>{
 const {s}=await admittedWith({admitted:true,conflicts:CONFLICTS})
 await waitFor(()=>ok(screen.getByText('有 3 处两边不一样')))
 fireEvent.click(document.querySelector('#join-diary\\:2026-12-03-mine')!)
 fireEvent.pointerDown(document.body)
 fireEvent.keyDown(document.querySelector('#join-dialog')!,{key:'Escape'})
 await waitFor(()=>ok(screen.getByText('放弃加入？')))
 ok(document.querySelector('#join-dialog'),'still open')
 fireEvent.click(document.querySelector('#join-keep')!)
 await waitFor(()=>assert.equal(screen.queryByText('放弃加入？'),null))
 ok(document.querySelector('#join-diary\\:2026-12-03-mine.on'),'the choice is kept')
 fireEvent.click(document.querySelector('#join-cancel')!)
 fireEvent.click(await waitFor(()=>document.querySelector('#join-leave')!))
 await waitFor(()=>assert.deepEqual(s.calls.filter(c=>c.action==='join_cancel'),[{action:'join_cancel'}]))
})

test('a failed merge is named in the list; a change here since the read asks the new list, keeping the choices',async()=>{
 const ROW={key:'todos:t1',kind:'todos',id:'t1',space:{id:'t1',title:'买牛奶',status:'open',due:'2026-12-08'},mine:{id:'t1',title:'买牛奶',status:'done',due:'2026-12-08'},options:['space','mine','both']}
 let answers=0
 const {s}=await admittedWith({admitted:true,conflicts:CONFLICTS},{join_resolve:()=>++answers===1?{error:'unreachable'}:answers===2?{admitted:true,changed:true,conflicts:[...CONFLICTS,ROW]}:{admitted:true,...synced()}})
 await waitFor(()=>ok(screen.getByText('有 3 处两边不一样')))
 for(const id of ['diary\\:2026-12-03-space','memory\\:e1-space','setting\\:user_name-mine'])fireEvent.click(document.querySelector(`#join-${id}`)!)
 fireEvent.click(document.querySelector('#join-merge')!)
 await waitFor(()=>ok(screen.getByText('连不上同步服务器，联网后再试')))
 ok(document.querySelector('#join-dialog'),'the list stays')
 fireEvent.click(document.querySelector('#join-merge')!)
 await waitFor(()=>ok(screen.getByText('有 4 处两边不一样')))
 ok(screen.getByText(/之前的选择还在/))
 assert.equal(screen.queryByText('连不上同步服务器，联网后再试'),null)
 // Two rows that differ only in status still read differently.
 ok(document.querySelector('#join-todos\\:t1-space')!.textContent!.includes('未开始'))
 ok(document.querySelector('#join-todos\\:t1-mine')!.textContent!.includes('已完成'))
 assert.equal((document.querySelector('#join-merge') as HTMLButtonElement).textContent,'还差 1 处')
 fireEvent.click(document.querySelector('#join-todos\\:t1-mine')!)
 fireEvent.click(document.querySelector('#join-merge')!)
 await waitFor(()=>ok(!document.querySelector('.join-dialog'),'the list closed'))
 assert.deepEqual(s.calls.filter(c=>c.action==='join_resolve').at(-1),{action:'join_resolve',choices:{'diary:2026-12-03':'space','memory:e1':'space','setting:user_name':'mine','todos:t1':'mine'}})
})

test('while the choices are being merged they cannot change and Esc does nothing',async()=>{
 let release=()=>{}
 const {s}=await admittedWith({admitted:true,conflicts:CONFLICTS},{join_resolve:()=>new Promise(done=>{release=()=>done({admitted:true,...synced()})})})
 await waitFor(()=>ok(screen.getByText('有 3 处两边不一样')))
 for(const id of ['diary\\:2026-12-03-space','memory\\:e1-space','setting\\:user_name-mine'])fireEvent.click(document.querySelector(`#join-${id}`)!)
 fireEvent.click(document.querySelector('#join-merge')!)
 await waitFor(()=>assert.equal((document.querySelector('#join-diary\\:2026-12-03-mine') as HTMLButtonElement).disabled,true))
 fireEvent.click(document.querySelector('#join-diary\\:2026-12-03-mine')!)
 fireEvent.keyDown(document.querySelector('#join-dialog')!,{key:'Escape'})
 assert.equal(screen.queryByText('放弃加入？'),null)
 ok(document.querySelector('#join-diary\\:2026-12-03-space.on'))
 await act(async()=>release())
 await waitFor(()=>ok(!document.querySelector('.join-dialog'),'the list closed'))
 assert.equal(s.calls.some(c=>c.action==='join_cancel'),false)
})

test('a Space whose content was deleted from the server only offers to leave',async()=>{
 const {s}=await admittedWith({admitted:true,unread:true,reason:'space_without_genesis'})
 await waitFor(()=>ok(screen.getByText('这个 Space 的内容已从服务器删除')))
 assert.equal(document.querySelector('#devices-join-retry'),null)
 fireEvent.click(document.querySelector('#devices-join-cancel')!)
 await waitFor(()=>assert.deepEqual(s.calls.filter(c=>c.action==='join_cancel'),[{action:'join_cancel'}]))
})

test('a merge answered with an emptied Space or a failed read is said so, never closed as joined',async()=>{
 for(const [answer,title] of [[{admitted:true,unread:true,reason:'space_without_genesis'},'这个 Space 的内容已从服务器删除'],[{admitted:true,unread:true},'没能读到那边的内容']] as const){
  const {s}=await admittedWith({admitted:true,conflicts:CONFLICTS},{join_resolve:()=>answer})
  await waitFor(()=>ok(screen.getByText('有 3 处两边不一样')))
  for(const id of ['diary\\:2026-12-03-space','memory\\:e1-space','setting\\:user_name-mine'])fireEvent.click(document.querySelector(`#join-${id}`)!)
  fireEvent.click(document.querySelector('#join-merge')!)
  await waitFor(()=>ok(screen.getByText(title)))
  fireEvent.click(document.querySelector('#devices-join-cancel')!)
  await waitFor(()=>assert.deepEqual(s.calls.filter(c=>c.action==='join_cancel'),[{action:'join_cancel'}]))
  cleanup()
 }
})

test('a merge too large for one op keeps the choices open to pick again',async()=>{
 const {s}=await admittedWith({admitted:true,conflicts:CONFLICTS},{join_resolve:()=>({error:'payload_too_large'})})
 await waitFor(()=>ok(screen.getByText('有 3 处两边不一样')))
 for(const id of ['diary\\:2026-12-03-space','memory\\:e1-space','setting\\:user_name-mine'])fireEvent.click(document.querySelector(`#join-${id}`)!)
 fireEvent.click(document.querySelector('#join-merge')!)
 await waitFor(()=>ok(screen.getByText(/要带的内容太多，放不进一次合并/)))
 ok(document.querySelector('#join-merge'))
 fireEvent.click(document.querySelector('#join-merge')!)
 await waitFor(()=>assert.equal(s.calls.filter(c=>c.action==='join_resolve').length,2))
})

test('a bad invitation is named and nothing waits',async()=>{
 const s=space({status:SOLO,join:{error:'invalid_invitation'}});const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'加入已有的 Space…'})))
 fireEvent.click(v.getByRole('button',{name:'加入已有的 Space…'}))
 fireEvent.change(await waitFor(()=>document.querySelector('#devices-invitation')!),{target:{value:'hello'}})
 fireEvent.click(document.querySelector('#devices-join-submit')!)
 await waitFor(()=>ok(screen.getByText(/这不是 NearSide 的邀请链接/)))
 assert.equal(s.calls.some(c=>c.action==='join_poll'),false)
})

test('last-online wording',()=>{
 const now=Date.parse('2026-12-03T12:00:00Z')
 assert.equal(lastOnline('2026-12-03T11:59:40Z',now),'刚刚')
 assert.equal(lastOnline('2026-12-03T11:55:00Z',now),'5 分钟前')
 assert.equal(lastOnline('2026-12-03T09:00:00Z',now),'3 小时前')
 assert.equal(lastOnline('2026-11-30T12:00:00Z',now),'3 天前')
 assert.equal(lastOnline(undefined,now),'还没联系过')
})

test('the 设备 category stands alone under 设备与空间 and hides the save footer',async()=>{
 const view={language:'zh-CN',startupView:'workbench',focusCategory:'devices',secretsPresent:{},capabilities:{}}
 const settings={get:async()=>view,onChanged:()=>()=>{},personalCommand:async()=>({settings:{},capabilities:{}}),feishuCommand:async()=>({available:false,configured:false}),voiceprint:async()=>({healthy:false}),set:async()=>view}
 const s=space({status:SOLO})
 const v=render(<SettingsApp bridge={{settings,space:s.api,wakeWord:{activity(){}}}}/>)
 await waitFor(()=>assert.equal(v.container.querySelector('#category-devices')?.getAttribute('aria-current'),'true'))
 const ids=[...v.container.querySelectorAll('.settings-nav .nav-item')].map(b=>b.id)
 assert.equal(ids.indexOf('category-devices'),ids.indexOf('category-permissions')+1)
 assert.equal(ids.indexOf('category-general'),ids.indexOf('category-devices')+1)
 const group=v.container.querySelector('#category-devices')!.closest('.nav-group')!
 assert.equal(group.querySelector('.nav-group-label')!.textContent,'设备与空间')
 assert.equal(group.querySelectorAll('.nav-item').length,1)
 await waitFor(()=>ok(v.getByText('NearSide 现在只在这台电脑上')))
 assert.equal((v.container.querySelector('footer') as HTMLElement).hidden,true)
})

test('the 设备 page waits for the experience state instead of flashing the member list',async()=>{
 const view={language:'zh-CN',startupView:'workbench',focusCategory:'devices',secretsPresent:{},capabilities:{}}
 const settings={get:async()=>view,onChanged:()=>()=>{},personalCommand:async()=>({settings:{},capabilities:{}}),feishuCommand:async()=>({available:false,configured:false}),voiceprint:async()=>({healthy:false}),set:async()=>view}
 let resolve:(value:any)=>void=()=>{}
 const experience={list:()=>new Promise(done=>{resolve=done}),onChanged:()=>()=>{}}
 const s=space({status:synced()})
 const v=render(<SettingsApp bridge={{settings,space:s.api,experience,wakeWord:{activity(){}}}}/>)
 await waitFor(()=>ok(v.container.querySelector('#devices-section')))
 await new Promise(r=>setTimeout(r,20))
 assert.equal(v.container.querySelector('.device-row'),null,'no member list while the experience state is unknown')
 assert.equal(s.calls.length,0)
 await act(async()=>{resolve({available:true,active:'persona-1',personas:[]})})
 await waitFor(()=>ok(v.getByText(/体验空间只在这台电脑上/)))
 assert.equal(v.container.querySelector('.device-row'),null)
})

test('cancelling a join while waiting withdraws the request',async()=>{
 const s=space({status:SOLO,join:{code:'654321'},join_poll:{admitted:false,code:'654321'},join_cancel:SOLO});const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'加入已有的 Space…'})))
 fireEvent.click(v.getByRole('button',{name:'加入已有的 Space…'}))
 fireEvent.change(await waitFor(()=>document.querySelector('#devices-invitation')!),{target:{value:'nova-invite-3'}})
 fireEvent.click(document.querySelector('#devices-join-submit')!)
 await waitFor(()=>ok(document.querySelector('#devices-join-cancel')))
 await waitFor(()=>ok(s.calls.some(c=>c.action==='join_poll')))
 fireEvent.click(document.querySelector('#devices-join-cancel')!)
 await waitFor(()=>assert.deepEqual(s.calls.filter(c=>c.action==='join_cancel'),[{action:'join_cancel'}]))
 await waitFor(()=>assert.equal(document.querySelector('#devices-join-digits'),null))
 const polls=s.calls.filter(c=>c.action==='join_poll').length
 await new Promise(resolve=>setTimeout(resolve,40))
 assert.equal(s.calls.filter(c=>c.action==='join_poll').length,polls,'no polling after cancel')
})

test('closing a join that never got a request withdraws nothing',async()=>{
 const s=space({status:SOLO});const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'加入已有的 Space…'})))
 fireEvent.click(v.getByRole('button',{name:'加入已有的 Space…'}))
 await waitFor(()=>ok(document.querySelector('#devices-invitation')))
 fireEvent.keyDown(document.activeElement!,{key:'Escape'})
 await waitFor(()=>assert.equal(document.querySelector('#devices-invitation'),null))
 assert.equal(s.calls.some(c=>c.action==='join_cancel'),false)
})

test('the dialog cannot close while the Space is being created',async()=>{
 let finish:(value:any)=>void=()=>{}
 const s=space({status:SOLO,create:()=>new Promise(resolve=>{finish=resolve}),invite:{invitation:'nova-invite-1',qr:{size:1,cells:'1'}},requests:{requests:[]}})
 const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'添加设备'})))
 fireEvent.click(v.getByRole('button',{name:'添加设备'}))
 await waitFor(()=>ok(screen.getByText('正在准备…')))
 fireEvent.keyDown(document.activeElement??document.body,{key:'Escape'})
 await new Promise(resolve=>setTimeout(resolve,20))
 ok(screen.queryByText('正在准备…')!==null,'Escape does not close it mid-create')
 await act(async()=>{finish(synced({members:['mac1'],seen:{}}))})
 await waitFor(()=>assert.equal(document.querySelectorAll('.devices-qr g rect').length,1))
})

test('a synced status carrying the last round\'s sync failure is not an error: the offline banner shows and actions succeed',async()=>{
 const offline=(extra:any={})=>synced({health:'offline',syncError:'unreachable',lastSynced:new Date(Date.now()-3*3_600_000).toISOString(),...extra})
 const s=space({status:offline(),owner:(i:any)=>offline({owner:{preference:i.preference,extraction:'phone1',all:'phone1'}})});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('.device-row')))
 assert.equal(v.queryByText('NearSide 启动后才能管理设备。'),null)
 ok(v.getByText('连不上同步服务器（已 3 小时）。这台电脑照常可用，联网后自动补上。'))
 fireEvent.change(v.container.querySelector('#devices-owner-all')!,{target:{value:'phone1'}})
 await waitFor(()=>assert.equal((v.container.querySelector('#devices-owner-all') as HTMLSelectElement).value,'phone1'))
 assert.equal(v.container.querySelector('.devices-error'),null)
})

test('a bridge that rejects is named as a failure, not left busy',async()=>{
 const s=space({status:synced(),remove:()=>Promise.reject(new Error('ipc gone'))});const v=mount(s.api)
 await waitFor(()=>ok(v.container.querySelector('[data-device="phone1"]')))
 fireEvent.click(v.container.querySelector('[data-device="phone1"] .device-remove')!)
 fireEvent.click(await waitFor(()=>document.querySelector('#devices-remove-confirm')!))
 await waitFor(()=>ok(v.getByText('没能完成（space_unavailable）')))
 assert.equal((v.container.querySelector('[data-device="pad1"] .device-remove') as HTMLButtonElement).disabled,false)
})

test('closing Join while the request is still out withdraws it once it lands',async()=>{
 let answer:(value:any)=>void=()=>{}
 const s=space({status:SOLO,join:()=>new Promise(resolve=>{answer=resolve}),join_cancel:SOLO});const v=mount(s.api)
 await waitFor(()=>ok(v.getByRole('button',{name:'加入已有的 Space…'})))
 fireEvent.click(v.getByRole('button',{name:'加入已有的 Space…'}))
 fireEvent.change(await waitFor(()=>document.querySelector('#devices-invitation')!),{target:{value:'nova-invite-3'}})
 fireEvent.click(document.querySelector('#devices-join-submit')!)
 await waitFor(()=>ok(s.calls.some(c=>c.action==='join')))
 fireEvent.keyDown(document.activeElement??document.body,{key:'Escape'})
 await waitFor(()=>assert.equal(document.querySelector('#devices-invitation'),null))
 assert.equal(s.calls.some(c=>c.action==='join_cancel'),false,'nothing to withdraw yet')
 await act(async()=>{answer({code:'654321'})})
 await waitFor(()=>assert.deepEqual(s.calls.filter(c=>c.action==='join_cancel'),[{action:'join_cancel'}]))
 assert.equal(s.calls.some(c=>c.action==='join_poll'),false)
})

test('while the experience state is still being read nothing about devices shows',async()=>{
 const s=space({status:synced()})
 const v=render(<Theme><DevicesPanel space={s.api} experienceActive={null}/></Theme>)
 await waitFor(()=>ok(v.getByText('正在读取…')))
 await new Promise(resolve=>setTimeout(resolve,20))
 assert.equal(v.container.querySelector('.device-row'),null)
 assert.equal(s.calls.length,0)
})

test('an experience persona has no devices to manage',async()=>{
 const s=space({status:synced()})
 const v=render(<Theme><DevicesPanel space={s.api} experienceActive/></Theme>)
 await waitFor(()=>ok(v.getByText(/体验空间只在这台电脑上，不能连接其他设备/)))
 assert.equal(v.queryByRole('button',{name:'添加设备'}),null)
 await new Promise(resolve=>setTimeout(resolve,20))
 assert.equal(s.calls.length,0,'asks the worker nothing')
})

test('a running NearSide whose ledger is unavailable says so instead of asking to start NearSide',async()=>{
 const v=mount(space({status:{error:'memory_unavailable'}}).api)
 await waitFor(()=>ok(v.getByText('这台电脑的本地数据没能打开（memory_unavailable），暂时不能同步和管理设备。')))
 assert.equal(v.queryByText('NearSide 启动后才能管理设备。'),null)
 cleanup()
 const down=mount({action:async()=>{throw Error('backend down')}})
 await waitFor(()=>ok(down.getByText('NearSide 启动后才能管理设备。')))
})

test('a damaged local ledger is named, not offered as a fresh computer to add devices to',async()=>{
 // The real answer of a desktop whose ledger.json could not be read: no error, but not available.
 const v=mount(space({status:{mode:'local',available:false,unavailable:'ledger_damaged',joining:false}}).api)
 await waitFor(()=>ok(v.getByText('这台电脑的本地数据没能打开（ledger_damaged），暂时不能同步和管理设备。')))
 assert.equal(v.queryByRole('button',{name:'添加设备'}),null)
})

test('a synced computer whose ledger did not open warns, and keeps the page for leaving or removing',async()=>{
 const v=mount(space({status:synced({available:false,unavailable:'ledger_damaged'})}).api)
 await waitFor(()=>ok(v.getByText('这台电脑的本地数据没能打开（ledger_damaged），暂时不能同步。')))
 ok(v.container.querySelector('#devices-owner-all'))
})

test('a sync server too old for phone sources and Days says so in one line, and only then',async()=>{
 const line='加密服务器版本较旧：手机的原料和电脑整理的朝暮、画像暂时不能在设备之间同步，其余照常。'
 const v=mount(space({status:synced({hubOutdated:['derived','sources']})}).api)
 await waitFor(()=>ok(v.getByText(line)))
 cleanup()
 const current=mount(space({status:synced()}).api)
 await waitFor(()=>ok(current.container.querySelector('#devices-owner-all')))
 assert.equal(current.queryByText(line),null)
})

test('a synced computer that learns no memories says memories sync but are not learned here',async()=>{
 const v=mount(space({status:synced({memoryLearning:false})}).api)
 await waitFor(()=>ok(v.getByText('这台电脑没有启用本地记忆学习：记忆照常同步，但新记忆不在这里整理。')))
 cleanup()
 const keyless=mount(space({status:synced({memoryLearning:false,memoryReason:'no_memory_key'})}).api)
 await waitFor(()=>ok(keyless.getByText('这台电脑还没配记忆用的模型 key：记忆照常同步，但新记忆不在这里整理。')))
 cleanup()
 const learning=mount(space({status:synced()}).api)
 await waitFor(()=>ok(learning.container.querySelector('#devices-owner-all')))
 assert.equal(learning.queryByText(/没有启用本地记忆学习/),null)
})
