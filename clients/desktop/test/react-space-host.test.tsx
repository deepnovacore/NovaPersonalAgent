import test,{afterEach} from 'node:test'
import assert from 'node:assert/strict'
import React from 'react'
import {JSDOM} from 'jsdom'
const dom=new JSDOM('<!doctype html><html><body></body></html>',{url:'http://localhost'})
Object.assign(globalThis,{window:dom.window,document:dom.window.document,HTMLElement:dom.window.HTMLElement,HTMLInputElement:dom.window.HTMLInputElement,MutationObserver:dom.window.MutationObserver,IS_REACT_ACT_ENVIRONMENT:true})
const {render,fireEvent,waitFor,cleanup,act}=await import('@testing-library/react')
const {SpaceHostPanel,SpaceCreateForm}=await import('../src/renderer/react/settings/space-host.tsx')
afterEach(cleanup)
function assertCollapsedDetail(node:HTMLElement|null){
 assert.ok(!node||node.closest('details:not([open])'),'private connection details must stay collapsed')
}
test('React Space panel requires the phone fingerprint and explicit revocation confirmation',async()=>{
 const calls:any[]=[];let pending=true;const fingerprint='F'.repeat(43);
 const api={personalCommand:async(method:string,params:any)=>{calls.push([method,params]);if(method==='space.status')return {mode:'host',space:'safe-space',clients:['phone']};if(method==='space.pairings')return pending?[{id:'pair',device:'new-phone',fingerprint}]:[];if(method==='space.confirm_pairing')pending=false;if(method==='space.invitation')return {space:'safe-space',qr_image:'data:image/png;base64,cXJjb2Rl',secret:'one-time'};return {}}};
 const v=render(<SpaceHostPanel api={api}/>);
 await waitFor(()=>assert.ok(v.queryByRole('button',{name:'一致，连接'})));
 assert.ok(v.getByLabelText('手机指纹 '+fingerprint));assert.equal(v.container.querySelectorAll('.space-host-pairing-fingerprint span').length,11);assertCollapsedDetail(v.queryByText('new-phone'));assertCollapsedDetail(v.queryByText('phone'));assertCollapsedDetail(v.queryByText('safe-space'));
 assert.ok(!calls.some(([m])=>m==='space.confirm_pairing'),'nothing pairs before the person says it matches');
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'一致，连接'})));await waitFor(()=>assert.ok(calls.some(([m,p])=>m==='space.confirm_pairing'&&p.id==='pair'&&p.fingerprint===fingerprint)));
 await waitFor(()=>assert.ok(!v.queryByRole('button',{name:'一致，连接'})));assert.ok(v.getByText('手机已连接。'));
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'生成一次性配对码'})));await waitFor(()=>assert.ok(v.queryByAltText('使用手机扫码绑定')));
 assertCollapsedDetail(v.queryByLabelText('配对内容'));assertCollapsedDetail(v.queryByText('safe-space'));
 await act(async()=>fireEvent.click(v.getByText('连接详情')));await waitFor(()=>assert.ok(v.getByLabelText('配对内容').closest('details[open]')));
 assert.deepEqual(JSON.parse((v.getByLabelText('配对内容') as HTMLTextAreaElement).value),{space:'safe-space',secret:'one-time'});
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'撤销 phone'})));assert.ok(!calls.some(([m])=>m==='space.revoke'));await act(async()=>fireEvent.click(v.getByRole('button',{name:'取消'})));assert.ok(!v.queryByRole('button',{name:'确认撤销并轮换密钥'}));
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'撤销 phone'})));await act(async()=>fireEvent.click(v.getByRole('button',{name:'确认撤销并轮换密钥'})));await waitFor(()=>assert.ok(calls.some(([m,p])=>m==='space.revoke'&&p.device==='phone')));
})
test('pairing list failures are visible and late reads after unmount do not restore a panel',async()=>{
 let resolve:any;const api={personalCommand:async(method:string)=>method==='space.status'?{mode:'host',space:'safe',clients:[]}:new Promise(r=>{resolve=r})};
 const v=render(<SpaceHostPanel api={api}/>);await act(async()=>{});await waitFor(()=>assert.ok(resolve));v.unmount();await act(async()=>resolve([{id:'late',fingerprint:'late'}]));assert.equal(v.container.textContent,'');
 const failed=render(<SpaceHostPanel api={{personalCommand:async(method:string)=>{if(method==='space.status')return {mode:'host',clients:[]};throw Error('pairings unavailable')}}}/>);await waitFor(()=>assert.match(failed.getByRole('alert').textContent??'',/操作未完成，请重新尝试/));assert.doesNotMatch(failed.container.textContent??'',/pairings unavailable/);
})
const TOKEN='operator-bootstrap-token-0123456789abcdef'
function independentApi(overrides:any={}){
 const calls:any[]=[];let mode='independent'
 const api:any={calls,
  personalCommand:async(method:string,params:any)=>{calls.push([method,params]);if(method==='space.status')return mode==='host'?{mode:'host',space:'new-space',clients:[]}:{mode:'independent'};if(method==='space.pairings')return [];if(method==='space.invitation')return {space:'new-space',qr_image:'data:image/png;base64,cXI='};return {}},
  spaceCreate:async(request:any)=>{calls.push(['create',request]);return {ok:true}},
  restart:async()=>{calls.push(['restart']);mode='host';return {operationStatus:'applied'}},
  ...overrides}
 return api
}
test('Tailscale creation needs no typed credentials and opens a QR after restart',async()=>{
 const api=independentApi(),v=render(<SpaceHostPanel api={api}/>)
 await act(async()=>{});await waitFor(()=>assert.ok(v.queryByRole('button',{name:'创建空间'})))
 assert.ok(v.queryByLabelText('Bootstrap 凭据')===null)
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})))
 await waitFor(()=>assert.ok(v.queryByAltText('使用手机扫码绑定')))
 assert.deepEqual(api.calls.find(([m]:any)=>m==='create')[1],{mode:'tailscale',dataMode:'isolated'})
})
test('creation completion survives Strict Mode effect cleanup',async()=>{
 const api=independentApi();let ready=false
 const v=render(<React.StrictMode><SpaceCreateForm api={api} label={zh=>zh} onReady={async()=>{ready=true}}/></React.StrictMode>)
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})))
 await waitFor(()=>assert.equal(ready,true))
})

test('an unconfigured Space offers in-page creation and validates before calling main',async()=>{
 const api=independentApi(),v=render(<SpaceHostPanel api={api}/>)
 await act(async()=>{});await waitFor(()=>assert.ok(v.queryByRole('button',{name:'创建空间'}),'condition not met'))
 fireEvent.change(v.getByLabelText('连接方式'),{target:{value:'manual'}})
 assert.match(v.container.textContent??'',/全新空间/);assert.ok(v.getByLabelText('空间数据'));assert.equal(v.container.textContent?.includes('nova-space-host init'),false)
 const token=v.getByLabelText('Bootstrap 凭据') as HTMLInputElement;assert.equal(token.type,'password')
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})));await waitFor(()=>assert.match(v.container.textContent??'',/填写 relay 地址/))
 fireEvent.change(v.getByLabelText('Relay 地址'),{target:{value:'http://relay.example'}});fireEvent.change(token,{target:{value:TOKEN}})
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})));await waitFor(()=>assert.match(v.container.textContent??'',/HTTPS/))
 fireEvent.change(v.getByLabelText('Relay 地址'),{target:{value:'https://relay.example'}});fireEvent.change(token,{target:{value:'short'}})
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})));await waitFor(()=>assert.match(v.container.textContent??'',/至少 32 个字符/))
 assert.ok(!api.calls.some(([m]:any)=>m==='create'),'condition not met')
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'显示凭据'})));assert.equal((v.getByLabelText('Bootstrap 凭据') as HTMLInputElement).type,'text')
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'隐藏凭据'})));assert.equal((v.getByLabelText('Bootstrap 凭据') as HTMLInputElement).type,'password')
})
test('creating a Space restarts the backend, locks the form meanwhile, then opens pairing',async()=>{
 let finishCreate:any,finishRestart:any
 const api=independentApi();const create=api.spaceCreate,restart=api.restart
 let creates=0;api.spaceCreate=(request:any)=>{creates++;return new Promise(resolve=>{finishCreate=()=>resolve(create(request))})}
 api.restart=()=>new Promise(resolve=>{finishRestart=()=>resolve(restart())})
 const v=render(<SpaceHostPanel api={api}/>)
 await waitFor(()=>assert.ok(v.queryByRole('button',{name:'创建空间'}),'condition not met'))
 fireEvent.change(v.getByLabelText('连接方式'),{target:{value:'manual'}})
 fireEvent.change(v.getByLabelText('Relay 地址'),{target:{value:' https://relay.example '}});fireEvent.change(v.getByLabelText('Bootstrap 凭据'),{target:{value:TOKEN}})
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})))
 await waitFor(()=>assert.match(v.container.textContent??'',/正在创建空间/))
 assert.equal((v.getByRole('button',{name:'创建空间'}) as HTMLButtonElement).disabled,true)
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})))
 assert.equal(creates,1)
 await act(async()=>finishCreate())
 assert.deepEqual(api.calls.find(([m]:any)=>m==='create')[1],{relayUrl:'https://relay.example',bootstrapToken:TOKEN,dataMode:'isolated'});await waitFor(()=>assert.match(v.container.textContent??'',/正在重启后台/))
 assert.equal((v.getByRole('button',{name:'创建空间'}) as HTMLButtonElement).disabled,true)
 assert.equal((v.getByLabelText('Bootstrap 凭据') as HTMLInputElement).value,'','the token leaves renderer state once main has it')
 await act(async()=>finishRestart());await waitFor(()=>assert.ok(v.queryByRole('button',{name:'生成一次性配对码'}),'condition not met'))
 assertCollapsedDetail(v.queryByText('new-space'))
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'生成一次性配对码'})));await waitFor(()=>assert.ok(v.queryByAltText('使用手机扫码绑定'),'condition not met'))
 assert.ok(!(v.container.textContent??'').includes(TOKEN),'condition not met')
})
test('creation failures show a redacted reason and keep the form usable; a failed restart can be retried',async()=>{
 for(const [error,pattern] of [['bootstrap_denied',/拒绝了 bootstrap 凭据/],['relay_unreachable',/无法连接 relay/],['space_relay_mismatch',/https:\/\/old\.example/],['something_new',/创建失败/]] as const){
  const api=independentApi({spaceCreate:async()=>({ok:false,error,relayUrl:'https://old.example'})}),v=render(<SpaceHostPanel api={api}/>)
  await waitFor(()=>assert.ok(v.queryByRole('button',{name:'创建空间'}),'condition not met'))
 fireEvent.change(v.getByLabelText('连接方式'),{target:{value:'manual'}})
  fireEvent.change(v.getByLabelText('Relay 地址'),{target:{value:'https://relay.example'}});fireEvent.change(v.getByLabelText('Bootstrap 凭据'),{target:{value:TOKEN}})
  await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})));await waitFor(()=>assert.match(v.container.textContent??'',pattern))
  assert.ok(!(v.container.textContent??'').includes(TOKEN),'condition not met');assert.equal((v.getByRole('button',{name:'创建空间'}) as HTMLButtonElement).disabled,false)
  assert.ok(!api.calls.some(([m]:any)=>m==='restart'),'condition not met')
  cleanup()
 }
 let restarts=0
 const api=independentApi({restart:async()=>{restarts++;if(restarts===1)return {operationStatus:'busy'};api.calls.push(['restart']);return {operationStatus:'applied'}}})
 const status=api.personalCommand;api.personalCommand=async(method:string,params:any)=>method==='space.status'&&restarts>=2?{mode:'host',space:'new-space',clients:[]}:status(method,params)
 const v=render(<SpaceHostPanel api={api}/>)
 await waitFor(()=>assert.ok(v.queryByRole('button',{name:'创建空间'}),'condition not met'))
 fireEvent.change(v.getByLabelText('连接方式'),{target:{value:'manual'}})
 fireEvent.change(v.getByLabelText('Relay 地址'),{target:{value:'https://relay.example'}});fireEvent.change(v.getByLabelText('Bootstrap 凭据'),{target:{value:TOKEN}})
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})));await waitFor(()=>assert.match(v.container.textContent??'',/后台未能重启/))
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'重启后台'})));await waitFor(()=>assert.ok(v.queryByRole('button',{name:'生成一次性配对码'}),'condition not met'))
})
test('an already-created but not-yet-active Space offers a locked restart; an active one keeps the plain notice',async()=>{
 let restarts=0
 const api=independentApi({spaceCreate:async()=>({ok:false,error:'space_already_created'})});const baseRestart=api.restart
 api.restart=async()=>{restarts++;return baseRestart()}
 const v=render(<SpaceHostPanel api={api}/>)
 await waitFor(()=>assert.ok(v.queryByRole('button',{name:'创建空间'}),'condition not met'))
 fireEvent.change(v.getByLabelText('连接方式'),{target:{value:'manual'}})
 fireEvent.change(v.getByLabelText('Relay 地址'),{target:{value:'https://relay.example'}});fireEvent.change(v.getByLabelText('Bootstrap 凭据'),{target:{value:TOKEN}})
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'创建空间'})))
 await waitFor(()=>assert.ok(v.queryByRole('button',{name:'重启后台'}),'condition not met'))
 assert.match(v.container.textContent??'',/空间已创建，重启后台后生效/)
 assert.equal((v.getByRole('button',{name:'创建空间'}) as HTMLButtonElement).disabled,true)
 assert.equal(restarts,0)
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'重启后台'})))
 await waitFor(()=>assert.ok(v.queryByRole('button',{name:'生成一次性配对码'}),'condition not met'))
 assert.equal(restarts,1)
 cleanup()
 let hostNow=false
 const active=independentApi({spaceCreate:async()=>{hostNow=true;return {ok:false,error:'space_already_created'}}})
 const base=active.personalCommand;active.personalCommand=async(method:string,params:any)=>method==='space.status'&&hostNow?{mode:'host',space:'x',clients:[]}:base(method,params)
 const w=render(<SpaceHostPanel api={active}/>)
 await waitFor(()=>assert.ok(w.queryByRole('button',{name:'创建空间'}),'condition not met'))
 fireEvent.change(w.getByLabelText('连接方式'),{target:{value:'manual'}})
 fireEvent.change(w.getByLabelText('Relay 地址'),{target:{value:'https://relay.example'}});fireEvent.change(w.getByLabelText('Bootstrap 凭据'),{target:{value:TOKEN}})
 await act(async()=>fireEvent.click(w.getByRole('button',{name:'创建空间'})))
 await waitFor(()=>assert.match(w.container.textContent??'',/已经创建过空间/))
 assert.ok(!w.queryByRole('button',{name:'重启后台'}))
})

test('existing data creation sends only the explicit mode, never a renderer path',async()=>{
 const api=independentApi(),v=render(<SpaceHostPanel api={api}/>)
 await act(async()=>{});await waitFor(()=>assert.ok(v.queryByLabelText('空间数据')))
 fireEvent.change(v.getByLabelText('空间数据'),{target:{value:'existing'}})
 assert.match(v.container.textContent??'',/配对的手机可查看本机数据/)
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'连接本机数据'})))
 await waitFor(()=>assert.ok(api.calls.some(([m]:any)=>m==='restart')))
 assert.deepEqual(api.calls.find(([m]:any)=>m==='create')[1],{mode:'tailscale',dataMode:'existing'})
})


test('a phone that scans while the panel is open appears by itself and can be turned away',async()=>{
 let rows:any[]=[];const calls:string[]=[];const api={personalCommand:async(method:string)=>{calls.push(method);if(method==='space.status')return {mode:'host',clients:[]};if(method==='space.pairings')return rows;return {}}};
 const v=render(<SpaceHostPanel api={api}/>);await act(async()=>{});assert.equal(v.queryByRole('button',{name:'一致，连接'}),null);
 rows=[{id:'stranger',fingerprint:'a'.repeat(43),expiresAt:Date.now()+60000}];
 await waitFor(()=>assert.ok(v.queryByRole('button',{name:'不是我的手机'})),{timeout:4000});
 await act(async()=>fireEvent.click(v.getByRole('button',{name:'不是我的手机'})));assert.equal(v.queryByRole('button',{name:'一致，连接'}),null);
 const reads=calls.filter(m=>m==='space.pairings').length;await waitFor(()=>assert.ok(calls.filter(m=>m==='space.pairings').length>reads),{timeout:4000});
 assert.equal(v.queryByRole('button',{name:'一致，连接'}),null,'a turned-away request stays away');assert.ok(!calls.includes('space.confirm_pairing'));
 v.unmount();const after=calls.length;await new Promise(r=>setTimeout(r,2300));assert.equal(calls.length,after,'polling stops with the panel');
});
test('polling rests while the window is hidden, and slows down while the relay is out of reach',async()=>{
 let hidden=true,fails=false;const calls:string[]=[];const api={personalCommand:async(method:string)=>{calls.push(method);if(method==='space.status')return {mode:'host',clients:[]};if(method==='space.pairings')return fails?{error:'relay_unreachable'}:[];return {}}};
 const reads=()=>calls.filter(m=>m==='space.pairings').length;
 Object.defineProperty(document,'visibilityState',{configurable:true,get:()=>hidden?'hidden':'visible'});
 try{
  const v=render(<SpaceHostPanel api={api}/>);await act(async()=>{});await act(async()=>{await new Promise(r=>setTimeout(r,2300))});
  assert.equal(reads(),0,'a hidden window asks nothing');
  hidden=false;fails=true;await act(async()=>{fireEvent(document,new window.Event('visibilitychange'))});assert.equal(reads(),1,'coming back asks at once');
  await act(async()=>{await new Promise(r=>setTimeout(r,2300))});assert.equal(reads(),1,'a failure is not repeated at the normal pace');
  await act(async()=>fireEvent.click(v.getByRole('button',{name:'重试'})));assert.equal(reads(),2,'retry asks at once');
  hidden=true;await act(async()=>{fireEvent(document,new window.Event('visibilitychange'))});assert.equal(reads(),2);
 }finally{delete (document as any).visibilityState}
});
test('requests that can no longer be confirmed leave and a fresh code takes their place',async()=>{
 for(const reason of ['pairing_request_expired','pairing_fingerprint_mismatch']){
  const fingerprint='f'.repeat(43),calls:any[]=[];
  const api={personalCommand:async(method:string,params:any)=>{calls.push([method,params]);if(method==='space.status')return {mode:'host',clients:[]};if(method==='space.pairings')return [{id:'late',device:'opaque-phone',fingerprint,expiresAt:Date.now()+60000}];if(method==='space.confirm_pairing')return {error:reason};if(method==='space.invitation')return {qr_image:'data:image/png;base64,cXI='};return {}}};
  const v=render(<SpaceHostPanel api={api}/>);await act(async()=>{});await waitFor(()=>assert.ok(v.queryByRole('button',{name:'一致，连接'})));
  await act(async()=>fireEvent.click(v.getByRole('button',{name:'一致，连接'})));
  await waitFor(()=>assert.ok(v.queryByAltText('使用手机扫码绑定')));assert.match(v.container.textContent??'',/再扫一次配对码/);
  assert.equal(v.container.textContent?.includes(reason),false);assert.equal(v.queryByRole('button',{name:'一致，连接'}),null);assert.equal(v.queryByText('手机已连接。'),null);
  assert.ok(calls.some(([method,params])=>method==='space.confirm_pairing'&&params.fingerprint===fingerprint));cleanup()
 }
});
test('a request that already expired is never shown',async()=>{
 const calls:string[]=[],api={personalCommand:async(method:string)=>{calls.push(method);if(method==='space.status')return {mode:'host',clients:[]};if(method==='space.pairings')return [{id:'expired',device:'opaque-phone',fingerprint:'f'.repeat(43),expiresAt:Date.now()-1}];return {}}};
 const v=render(<SpaceHostPanel api={api}/>);await act(async()=>{});await waitFor(()=>assert.ok(v.queryByRole('button',{name:'生成一次性配对码'})));
 assert.equal(v.queryByRole('button',{name:'一致，连接'}),null);assert.doesNotMatch(v.container.textContent??'',/过期/);
});
