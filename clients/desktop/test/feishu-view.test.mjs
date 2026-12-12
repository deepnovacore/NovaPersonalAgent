import {test} from 'node:test'
import {readFile} from 'node:fs/promises'
import assert from 'node:assert/strict'
import {mountPersonalView} from '../src/renderer/personal-view.mjs'
import {feishuVerificationUrl} from '../src/main/security.mjs'
import {setLanguage} from '../src/renderer/locale.mjs'

class Node {
 constructor(tag,text){this.tag=tag;this.text=text;this.children=[];this.listeners={};this.dataset={};this.classList={add:()=>{}}}
 append(...children){for(const child of children){if(child.parentElement)child.parentElement.children=child.parentElement.children.filter(node=>node!==child);child.parentElement=this}this.children.push(...children)}
 prepend(...children){for(const child of children){if(child.parentElement)child.parentElement.children=child.parentElement.children.filter(node=>node!==child);child.parentElement=this}this.children.unshift(...children)}
 replaceChildren(...children){this.children=children}
 setAttribute(key,value){this[key]=value}
 addEventListener(name,fn){this.listeners[name]=fn}
 querySelectorAll(tag){return this.children.flatMap(node=>[...(node.tag===tag?[node]:[]),...node.querySelectorAll(tag)])}
 querySelector(tag){return this.querySelectorAll(tag)[0]}
 contains(node){return this===node||this.children.some(child=>child.contains(node))}
 focus(){}
}
test('only official HTTPS verification destinations can open outside the application',()=>{
 assert.equal(feishuVerificationUrl('https://accounts.feishu.cn/login?code=public'),'https://accounts.feishu.cn/login?code=public')
 for(const url of ['http://feishu.cn','https://feishu.cn.attacker.test','https://attackerfeishu.cn','https://user:pass@feishu.cn','file:///tmp/code','https://feishu.cn:9443/'])assert.throws(()=>feishuVerificationUrl(url))
})

test('the real authorization IPC rejects other windows before opening a URL',async()=>{
 const source=await readFile(new URL('../src/main/main.mjs',import.meta.url),'utf8')
 const block=source.slice(source.indexOf("  ipcMain.handle('nova:personal:feishu-verification'"),source.indexOf("  ipcMain.handle('nova:personal:connector-authorization'"))
 const mainWindow={webContents:{}},settingsWindow={webContents:{}},opened=[];let handler
 new Function('ipcMain','mainWindow','shell','feishuVerificationUrl','settingsWindow',block)({handle:(_,fn)=>{handler=fn}},mainWindow,{openExternal:async url=>opened.push(url)},feishuVerificationUrl,settingsWindow)
 await assert.rejects(handler({sender:{}},'https://accounts.feishu.cn/login'),/rejected/)
 await assert.rejects(handler({sender:mainWindow.webContents},'https://evil.test'),/无效/)
 assert.deepEqual(opened,[])
 await handler({sender:mainWindow.webContents},'https://accounts.feishu.cn/login')
 await handler({sender:settingsWindow.webContents},'https://accounts.feishu.cn/login')
 assert.deepEqual(opened,['https://accounts.feishu.cn/login','https://accounts.feishu.cn/login'])
})

test('read-only project entries have no correction or forget controls',async()=>{
 const body=new Node('body'),shell=new Node('div');body.append(shell)
 globalThis.window={addEventListener(){}}
 globalThis.document={addEventListener(){},body,createElement:tag=>new Node(tag),createElementNS:(_,tag)=>new Node(tag),visibilityState:'hidden',hasFocus:()=>false,createTextNode:text=>new Node('text',text),querySelector:selector=>selector==='#shell'?shell:null}
 const sent=[]
 const view=mountPersonalView({send:frame=>(sent.push(frame),true),start:async()=>{},stop:async()=>{},tasks:()=>({tasks:[]}),taskAction:()=>{},results:()=>[],openResults:()=>{},api:{orbMenu:{},personal:{}}})
 view.controller.connect()
 const entry=(id,editable)=>({id,editable,version:1,topic:id,content:'项目进展',kind:'topic',status:'active',source_refs:[]})
 view.receive({type:'personal.state',revision:1,memory:{entries:[entry('只读项目',false),entry('个人记忆',true)]},capabilities:{memory:{list:true,correct:true,forgetEntry:true}}})
 await body.querySelectorAll('button').find(button=>button.dataset.page==='profile').listeners.click()
 assert.ok(body.querySelectorAll('details').some(node=>node.className==='memory-section'),'memory lives under Profile as a disclosure')
 const articles=body.querySelectorAll('article')
 const buttons=topic=>articles.find(article=>article.querySelector('h4')?.textContent===topic).querySelectorAll('button').map(button=>button.textContent)
 assert.deepEqual(buttons('只读项目'),['接着聊'])
 assert.deepEqual(buttons('个人记忆'),['接着聊','纠正','忘记'])
 const expiredToggle=()=>body.querySelectorAll('label').find(label=>label.children.some(child=>child.text==='包含已过期')).children[0]
 const toggle=expiredToggle();assert.equal(toggle.checked,false)
 toggle.checked=true;const pending=toggle.listeners.change();const request=sent.at(-1)
 assert.deepEqual(request.params,{limit:50,include_expired:true})
 const expired={...entry('过期安排',true),status:'expired',content:'已经过期的安排'}
 view.receive({type:'personal.state',revision:2,memory:{include_expired:true,entries:[entry('个人记忆',true),expired]},capabilities:{memory:{list:true,correct:true,forgetEntry:true}}})
 view.receive({type:'personal.result',request_id:request.request_id,ok:true,data:{}});await pending
 assert.equal(expiredToggle().checked,true)
 assert.ok(body.querySelectorAll('h4').some(node=>node.textContent==='过期安排'))
 assert.ok(body.querySelectorAll('span').some(node=>node.textContent==='已过期'))
 assert.ok(!body.querySelectorAll('p').filter(node=>node.className==='memory-overview-copy').some(node=>node.textContent.includes('已经过期')))
})

test('text captions never duplicate persisted users; voice captions and generation states remain visible',()=>{
 const body=new Node('body'),shell=new Node('div');body.append(shell)
 globalThis.window={addEventListener(){}};globalThis.document={addEventListener(){},body,createElement:tag=>new Node(tag),createElementNS:(_,tag)=>new Node(tag),visibilityState:'hidden',hasFocus:()=>false,createTextNode:text=>new Node('text',text),querySelector:()=>shell}
 const view=mountPersonalView({send:()=>true,start:async()=>{},stop:async()=>{},tasks:()=>({tasks:[]}),results:()=>[],api:{orbMenu:{},personal:{}}});view.controller.connect()
 const snapshot=(revision,voice,status='pending')=>view.receive({type:'personal.state',revision,conversations:{selected_id:'a',voice_id:voice,items:[{id:'a',kind:'chat',title:'A'}],messages:[{id:'u',conversation_id:'a',role:'user',text:'one admitted text',generation_status:status}]},memory:{entries:[]}})
 snapshot(1,null)
 view.receive({type:'caption',conversation_id:'a',turn_id:'synthetic',role:'user',text:'one admitted text',final:true})
 assert.equal(body.querySelectorAll('p').filter(n=>n.textContent==='one admitted text').length,1)
 assert.ok(body.querySelectorAll('small').some(n=>n.textContent==='正在回复…'))
 snapshot(2,null,'interrupted');assert.ok(body.querySelectorAll('small').some(n=>n.textContent==='回复已中断，请重新发送'))
 snapshot(3,'a','completed');view.receive({type:'caption',conversation_id:'a',turn_id:'voice-turn',role:'user',text:'live voice',final:false})
 assert.equal(body.querySelectorAll('p').filter(n=>n.textContent==='live voice').length,1)
})

test('NearSide stays visible while all contextual tabs live in the right topbar',async()=>{
 const body=new Node('body'),shell=new Node('div');body.append(shell)
 globalThis.window={addEventListener(){}};globalThis.document={addEventListener(){},body,createElement:tag=>new Node(tag),createElementNS:(_,tag)=>new Node(tag),visibilityState:'hidden',hasFocus:()=>false,createTextNode:text=>new Node('text',text),querySelector:()=>shell}
 const calls=[];mountPersonalView({send:frame=>(calls.push(frame),true),start:async()=>{},stop:async()=>{},tasks:()=>({tasks:[]}),results:()=>[],api:{orbMenu:{},personal:{}}})
 const pane=body.querySelectorAll('aside').find(node=>node.id==='chat-pane'),parent=pane.parentElement
 assert.equal(body.querySelectorAll('select').find(node=>node['aria-label']==='显示模式').disabled,false)
 for(const page of ['goals','profile','timeline']){await body.querySelectorAll('button').find(node=>node.dataset.page===page).listeners.click();assert.equal(pane.hidden,false);assert.equal(pane.parentElement,parent)}
 assert.equal(body.querySelectorAll('button').some(node=>node.className==='chat-toggle'||node.className==='chat-close'),false)
 const tabs=body.querySelectorAll('button').filter(node=>node.className==='workspace-tab').map(node=>node.children.find(c=>c.className==='workspace-tab-label')?.textContent)
 assert.deepEqual(tabs,['时间线','想法','目标','资讯','任务','个人资料']);assert.equal(calls.length,0)
})

test('permanent memory deletion requires its own confirmation and reports incomplete cleanup',async()=>{
 const body=new Node('body'),shell=new Node('div');body.append(shell)
 globalThis.window={addEventListener(){}};globalThis.document={addEventListener(){},body,createElement:tag=>new Node(tag),createElementNS:(_,tag)=>new Node(tag),visibilityState:'hidden',hasFocus:()=>false,createTextNode:text=>new Node('text',text),querySelector:()=>shell}
 const sent=[],view=mountPersonalView({send:frame=>(sent.push(frame),true),start:async()=>{},stop:async()=>{},tasks:()=>({tasks:[]}),results:()=>[],api:{orbMenu:{},personal:{}}});view.controller.connect()
 view.receive({type:'personal.state',revision:1,memory:{entries:[{id:'selected',version:3,content:'合成记忆',kind:'preference',status:'active',source_refs:[]}]},capabilities:{memory:{list:true,purgeEntry:true}}})
 const click=label=>body.querySelectorAll('button').find(node=>node.textContent===label||node.children.some(c=>c.className==='workspace-tab-label'&&c.textContent===label)).listeners.click()
 await click('个人资料');await click('彻底删除')
 assert.equal(sent.filter(frame=>frame.method==='memory.purge').length,0)
 const pending=click('确认彻底删除');const request=sent.at(-1)
 assert.equal(request.method,'memory.purge');assert.deepEqual(request.params,{id:'selected',expected_version:3})
 view.receive({type:'personal.result',request_id:request.request_id,ok:true,data:{status:'incomplete',backup_cleanup:{status:'incomplete',unresolved:['legacy_backup_unavailable']}}});await pending
 assert.match(view.controller.error,/未完成|未清除/)
 view.receive({type:'personal.state',revision:2,memory:{entries:[],pending_purges:[{entry_id:'selected',expected_revision:3,operation_id:'purge-1'}]},capabilities:{memory:{list:true,purgeEntry:true}}})
 const retry=click('继续清理');const next=sent.at(-1)
 assert.equal(next.method,'memory.purge');assert.deepEqual(next.params,{id:'selected',expected_version:3})
 view.receive({type:'personal.result',request_id:next.request_id,ok:true,data:{status:'complete'}});await retry
 assert.equal(view.controller.error,'')
})

test('coding target menu lives in the composer, appears only with a coding executor and drives conversations.target',async()=>{
 const body=new Node('body'),shell=new Node('div');body.append(shell)
 globalThis.window={addEventListener(){}};globalThis.document={addEventListener(){},removeEventListener(){},body,createElement:tag=>new Node(tag),createElementNS:(_,tag)=>new Node(tag),visibilityState:'hidden',hasFocus:()=>false,createTextNode:text=>new Node('text',text),querySelector:()=>shell}
 const sent=[];const view=mountPersonalView({send:frame=>(sent.push(frame),true),start:async()=>{},stop:async()=>{},tasks:()=>({tasks:[]}),results:()=>[],api:{orbMenu:{},personal:{}}});await view.controller.connect()
 const snapshot=(revision,id,target=null)=>view.receive({type:'personal.state',revision,conversations:{selected_id:id,voice_id:null,items:[{id:'a',kind:'chat',title:'A'},{id:'b',kind:'chat',title:'B',coding_target:target}],messages:[]},memory:{entries:[]}})
 const reply=data=>{const request=sent.at(-1);view.receive({type:'personal.result',request_id:request.request_id,ok:true,data})}
 const flush=async()=>{await Promise.resolve();await Promise.resolve();await Promise.resolve()}
 snapshot(1,'a')
 assert.equal(body.querySelectorAll('select').some(node=>node['aria-label']==='执行工作区'),false,'the two disabled selects are gone')
 assert.equal(body.querySelectorAll('button').some(node=>node.textContent==='刷新工作区'),false)
 const menu=()=>{const all=n=>[n,...n.children.flatMap(all)];return all(body).find(node=>node.className==='target-menu')}
 assert.equal(menu().hidden,true,'no coding executor announced yet')
 view.receive({type:'executor.state',state:'idle'})
 assert.equal(menu().hidden,false)
 const chip=body.querySelectorAll('button').find(node=>node.className==='target-chip')
 const target={workspace_id:'ws-1',session_id:'session-7',project:'Project',title:'Session',executor:'codex'}
 chip.listeners.click();assert.equal(sent.at(-1).method,'conversations.targets')
 reply({targets:[{...target,session_id:null,directory:'/registered/one'},{...target,directory:'/registered/one'}]});await flush()
 const item=text=>body.querySelectorAll('button').find(node=>node.className==='target-item'&&node.textContent===text)
 item('Project').listeners.click();assert.deepEqual(sent.at(-1).params,{id:'a',target:{workspace_id:'ws-1',session_id:null}})
 reply({});snapshot(2,'a',{...target,session_id:null});await flush()
 item('Session').listeners.click();assert.deepEqual(sent.at(-1).params,{id:'a',target:{workspace_id:'ws-1',session_id:'session-7'}});reply({});await flush()
})

test('opening a waiting approval never acknowledges an unseen card and lands in the workbench dock',async()=>{
 const source=await readFile(new URL('../src/renderer/personal-view.mjs',import.meta.url),'utf8')
 assert.equal(source.includes("c.command('presentation.seen'"),false)
 assert.match(source,/item\.conversation_id!==c\.selectedId\)await c\.select\(item\.conversation_id\);[\s\S]{0,160}await c\.setPresentation\('workbench'\);chat\.reveal\(\)/)
 assert.doesNotMatch(source,/item\.conversation_id!==c\.selectedId\)await c\.select\(item\.conversation_id\);await c\.setPresentation\('orb'\)/)
})
