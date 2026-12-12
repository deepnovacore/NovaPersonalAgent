import test from 'node:test'
import assert from 'node:assert/strict'
import {resetTrayUnreadForBackend,trayClickAction,updateTrayUnread} from '../src/main/tray-unread.mjs'
test('tray clears stale unread on disconnect and connection replacement only',()=>{
 const calls=[];const tray={setTitle:value=>calls.push(['title',value]),setToolTip:value=>calls.push(['tip',value])};const connection={}
 updateTrayUnread(tray,3,'darwin');assert.equal(calls[0][1],'3');calls.length=0
 resetTrayUnreadForBackend(tray,{connection},{state:'connected',connection},'darwin');assert.equal(calls.length,0)
 for(const next of [{state:'reconnecting',connection:null},{state:'starting',connection:null},{state:'connected',connection:{}}]){resetTrayUnreadForBackend(tray,{connection},next,'darwin');assert.deepEqual(calls.splice(0),[['title',''],['tip','NearSide']])}
 updateTrayUnread(tray,2,'linux');assert.deepEqual(calls,[['tip','NearSide · 2 条未读提醒']])
})
test('tray click leads to pending items and only toggles when nothing is pending',()=>{
 assert.equal(trayClickAction(1,true),'attention');assert.equal(trayClickAction(2,false),'attention')
 assert.equal(trayClickAction(0,true),'hide');assert.equal(trayClickAction(0,false),'workbench')
})
import {normalizeTrayPreviews,trayIconFile,trayTooltip} from '../src/main/tray-unread.mjs'
import {trayPreviewHtml,trayPreviewPosition,trayPreviewSize} from '../src/main/tray-preview.mjs'
import {existsSync} from 'node:fs'
test('macOS gets template icons with an unread variant; the other platforms keep the approved colour mark',()=>{
 assert.equal(trayIconFile('darwin',false),'trayTemplate.png');assert.equal(trayIconFile('darwin',true),'trayUnreadTemplate.png')
 assert.equal(trayIconFile('win32',true),'tray-32.png');assert.equal(trayIconFile('linux',false),'tray-22.png');assert.equal(trayIconFile('freebsd',false),'tray-22.png')
 for(const name of ['trayTemplate','trayUnreadTemplate'])for(const suffix of ['','@2x'])assert.ok(existsSync(new URL(`../resources/tray/${name}${suffix}.png`,import.meta.url)),name+suffix)
})
test('unread previews are bounded plain strings with a count, and the hover card escapes them',()=>{
 const previews=normalizeTrayPreviews([{title:'NearSide',text:'第一行\n<b>第二行</b>',count:16},{title:'x'.repeat(200),text:''}])
 assert.equal(previews[0].text,'第一行 <b>第二行</b>');assert.equal(previews[1].title.length,80);assert.equal(previews[1].count,1)
 for(const bad of [null,{},[1],[{title:1,text:''}],[{title:'a',text:'b',count:0}],[{title:'a',text:'b',count:1.5}],Array(9).fill({title:'a',text:'b'})])assert.throws(()=>normalizeTrayPreviews(bad))
 const html=trayPreviewHtml(previews,{language:'zh'})
 assert.ok(html.includes('NearSide：第一行 &lt;b&gt;第二行&lt;/b&gt;'));assert.ok(!html.includes('<b>第二行'));assert.ok(!/<script/i.test(html))
 assert.match(html,/<b>16<\/b>/);assert.equal((html.match(/<li>/g)??[]).length,2)
})
test('the hover card is as small as its rows: menu-like height, width bounded by its longest row',()=>{
 const one=trayPreviewSize([{title:'审批',text:'',count:1}]);assert.deepEqual(one,{width:200,height:10+26})
 const long=trayPreviewSize(Array(8).fill({title:'王敏思',text:'x'.repeat(300),count:2}));assert.deepEqual(long,{width:380,height:10+8*26})
 const area={x:0,y:25,width:1440,height:875}
 assert.deepEqual(trayPreviewPosition({x:1200,y:0,width:24,height:24},area,one),{x:1200,y:26,width:200,height:36})
 assert.equal(trayPreviewPosition({x:1420,y:0,width:24,height:24},area,one).x,1440-200-4)
})
test('tooltips list previews only where there is no hover card',()=>{
 assert.equal(trayTooltip(0,[{title:'a',text:'b'}]),'NearSide')
 assert.equal(trayTooltip(2,[{title:'NearSide',text:'早'}]),'NearSide · 2 条未读提醒\nNearSide：早')
 const calls=[];const tray={setTitle:v=>calls.push(['title',v]),setToolTip:v=>calls.push(['tip',v])}
 updateTrayUnread(tray,2,'darwin',[{title:'NearSide',text:'早'}]);assert.deepEqual(calls.splice(0),[['title','2'],['tip','']])
 updateTrayUnread(tray,2,'win32',[{title:'NearSide',text:'早'}]);assert.deepEqual(calls.splice(0),[['tip','NearSide · 2 条未读提醒\nNearSide：早']])
})
import {createTrayPreview} from '../src/main/tray-preview.mjs'
test('the hover card shows on hover only with previews and a placed icon, and never takes focus',()=>{
 const handlers={},windows=[];let bounds={x:0,y:900,width:40,height:0}
 const tray={on:(event,fn)=>{handlers[event]=fn},getBounds:()=>bounds}
 class BrowserWindow{constructor(options){this.options=options;this.visible=false;windows.push(this);this.webContents={}}setIgnoreMouseEvents(){}setVisibleOnAllWorkspaces(){}on(){}isDestroyed(){return false}isVisible(){return this.visible}setBounds(b){this.bounds=b}loadURL(){return Promise.resolve()}showInactive(){this.visible=true}hide(){this.visible=false}}
 const screen={getDisplayNearestPoint:()=>({workArea:{x:0,y:25,width:1440,height:875}})}
 const preview=createTrayPreview({BrowserWindow,screen,tray,language:()=>'zh'})
 handlers['mouse-enter']();assert.equal(windows.length,0)
 preview.update([{title:'NearSide',text:'早',count:1}],1);handlers['mouse-enter']();assert.equal(windows.length,0)
 bounds={x:1200,y:0,width:24,height:24};handlers['mouse-enter']()
 assert.equal(windows[0].visible,true);assert.equal(windows[0].options.focusable,false);assert.equal(windows[0].options.webPreferences.javascript,false)
 handlers['mouse-leave']();assert.equal(windows[0].visible,false)
 handlers['mouse-enter']();preview.update([],0);assert.equal(windows[0].visible,false)
})
