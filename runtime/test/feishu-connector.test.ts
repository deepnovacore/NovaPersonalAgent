import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { assertFeishuCommand, createFeishuRunner, FeishuAppNotConfigured, parseFeishuJson } from '../src/connectors/feishu/cli.js';

test('unsupported CLI stays unavailable on subsequent status requests without accessing credentials', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-old-cli-'));
  const calls:string[][]=[];
  const connector=new FeishuConnector({bootstrapOnly:true,executable:'unused',credentialRoot:directory,statePath:join(directory,'state.json'),run:args=>{calls.push(args);return args[0]==='--version'?Promise.resolve('1.0.35'):Promise.reject(Error('credential initialization should not run'));}});
  try {
    await connector.open();
    const state=await connector.command('feishu.status');
    assert.equal(state.available,false);assert.match(state.error!,/1\.0\.69/);
    await assert.rejects(connector.command('feishu.login'),/1\.0\.69/);
    assert.ok(calls.every(args=>args[0]==='--version'));
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});
import {abortable} from '../src/core/camera-session.js';
import {feishuSyncedChats} from '../src/connectors/feishu/synced-credential.js';
import {feishuOrganizeEstimator} from '../src/connectors/feishu/estimate.js'
import type {FeishuSyncPolicy} from '../src/personal-agent/settings-sync.js';
import { structuredMention, FEISHU_DIRECT_SCOPES, FEISHU_LOGIN_ON_PHONE, FEISHU_SCOPES, FeishuConnector, type FeishuMessage, type FeishuOptions } from '../src/connectors/feishu/index.js';

test('saved account identity is restored without CLI or network initialization',async()=>{
 const directory=await mkdtemp(join(tmpdir(),'nova-feishu-restore-')),statePath=join(directory,'state.json');
 const saved={account:'saved-account',openId:'ou_self',name:'Saved user',paused:false,connected:true,bot:false,selected:[],cursors:{},deliveries:{},actions:[],generation:1,sources:[]};
 await writeFile(statePath,JSON.stringify(saved));
 const connector=new FeishuConnector({bootstrapOnly:true,executable:'unused',credentialRoot:directory,statePath,run:()=>{throw Error('restore must not initialize the CLI');}});
 try{
  const restore=Reflect.get(connector,'restore') as (()=>Promise<void>)|undefined;
  assert.equal(typeof restore,'function');await restore!.call(connector);
  assert.equal(connector.snapshot().account_id,'saved-account');
  assert.equal(await readFile(statePath,'utf8'),JSON.stringify(saved));
 }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('a blocked chat does not stop another chat, and new history starts newest first', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-parallel-'));
  let release!: () => void;
  const gate = new Promise<void>(resolve => { release = resolve; });
  const received: string[] = [];
  const connector = new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),
    ingest:message => { received.push(message.chat_id!); return Promise.resolve(); },deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),
    run:async args => {
      if(args[0]==='--version')return '1.0.97';
      if(args[1]==='status')return JSON.stringify({appId:'cli_fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}});
      if(args[1]==='+chat-list')return JSON.stringify({chats:[{chat_id:'oc_a'},{chat_id:'oc_b'}],has_more:false});
      if(args[1]==='+chat-messages-list'){
        const chat=args[args.indexOf('--chat-id')+1]!;
        assert.equal(args[args.indexOf('--order')+1],'desc');
        if(chat==='oc_a')await gate;
        return JSON.stringify({messages:[{message_id:'om_'+chat,msg_type:'text',content:'hello',create_time:new Date().toISOString(),sender:{id:'ou_self'},mentions:[]}],has_more:false});
      }
      return '{}';
    }});
  try{
    await connector.open();await connector.listChats();await connector.configure(['oc_a','oc_b'],true);
    const run=connector.sync();
    // Chat A stays gated until release(), so a generous wait for B cannot hide a blocked scheduler.
    try{for(let n=0;n<2500&&!received.length;n++)await new Promise(resolve=>setTimeout(resolve,2));assert.deepEqual(received,['oc_b']);}
    finally{release();await run;}
    assert.deepEqual(received,['oc_b','oc_a']);
  }finally{release();await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('capped history resumes after restart while another chat and new messages keep moving',async()=>{
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-backfill-'));
  let now=new Date('2026-10-11T00:00:00Z'),historyPages=0;const fetched:string[]=[],windows:{chat:string;start:string;end:string}[]=[],messages:FeishuMessage[]=[];
  const make=()=>new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),now:()=>now,
    ingest:message=>{messages.push(message);return Promise.resolve()},deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run:async args=>{
      await Promise.resolve();
      if(args[0]==='--version')return '1.0.97';
      if(args[1]==='status')return JSON.stringify({appId:'cli_fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}});
      if(args[1]==='+chat-list')return JSON.stringify({chats:[{chat_id:'oc_a'},{chat_id:'oc_b'}],has_more:false});
      if(args[1]==='+chat-messages-list'){
        const chat=args[args.indexOf('--chat-id')+1]!;fetched.push(chat);windows.push({chat,start:args[args.indexOf('--start')+1]!,end:args[args.indexOf('--end')+1]!});
        if(chat==='oc_a'&&args[args.indexOf('--start')+1]==='2026-09-27T00:00:00.000Z'){
          historyPages++;if(historyPages===21)assert.equal(args[args.indexOf('--page-token')+1],'history-20');
          return JSON.stringify({messages:[],has_more:historyPages<21,page_token:'history-'+historyPages});
        }
        return JSON.stringify({messages:[{message_id:'om_new',msg_type:'text',content:'new',create_time:now.toISOString(),sender:{id:'ou_self'},mentions:[]}],has_more:false});
      }
      return '{}';
    }});
  let connector=make();
  try{
    await connector.open();await connector.listChats();await connector.configure(['oc_a','oc_b'],true);
    await assert.rejects(connector.sync(),/后续页/);assert(fetched.includes('oc_b'));assert.equal(historyPages,20);
    await connector.close();connector=make();await connector.open();now=new Date('2026-10-11T00:02:00Z');messages.length=0;
    await connector.sync();assert.equal(historyPages,21);assert(messages.some(message=>message.chat_id==='oc_a'&&message.observed_at===now.toISOString()));
    for(const chat of ['oc_a','oc_b'])assert(windows.some(window=>window.chat===chat&&window.start==='2026-10-10T23:59:00.000Z'&&window.end===now.toISOString()),'new messages must use the persisted watermark with only a one-minute overlap');
    const completed=historyPages;now=new Date('2026-10-11T00:04:00Z');await connector.sync();assert.equal(historyPages,completed,'completed history must not restart for new messages');
    for(const chat of ['oc_a','oc_b'])assert(windows.some(window=>window.chat===chat&&window.start==='2026-10-11T00:01:00.000Z'&&window.end===now.toISOString()));
  }finally{await connector.close();await rm(directory,{recursive:true,force:true})}
});

test('expired Feishu authorization preserves app binding and clears after login', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-expired-'));
  let expired=false;
  const connector=new FeishuConnector({bootstrapOnly:true,executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),run:async(args)=>{
    await Promise.resolve();
    if(args[0]==='--version')return '1.0.97';
    if(args[1]==='status')return JSON.stringify({appId:'cli_fixture',verified:true,identities:{user:{openId:'ou_fixture',userName:'Fixture',status:expired?'missing':'authenticated',tokenStatus:expired?'expired':'valid',scope:FEISHU_SCOPES.join(' ')}}});
    throw Error('Unexpected command');
  }});
  try {
    await connector.open();expired=true;
    const status=await connector.command('feishu.status');
    assert.equal(status.configured,true);assert.equal(status.state,'unauthorized');
    assert.equal((status as unknown as {auth_issue:string}).auth_issue,'expired');
    expired=false;
    assert.equal((await connector.command('feishu.status') as unknown as {auth_issue?:string}).auth_issue,undefined);
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('a transient Feishu verification failure keeps the connection and resumes by itself, a real expiry still disconnects', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-transient-'));
  let mode:'ready'|'offline'|'rejected'|'expired'='ready';let listCalls=0;let sends=0;let nonce='';const actions:string[]=[];
  const user=()=>({openId:'ou_fixture',name:'Fixture',scope:FEISHU_SCOPES.join(' '),
    ...(mode==='ready'?{status:'ready',available:true,verified:true,tokenStatus:'valid'}
      // The CLI reports a blocked network as verify_failed while the stored token is still valid, wording it as a rejection.
      :mode==='offline'?{status:'verify_failed',available:false,verified:false,tokenStatus:'valid',message:'User identity: verify failed: server rejected token: Get "https://open.feishu.cn/open-apis/authen/v1/user_info": proxyconnect tcp: dial tcp 127.0.0.1:1: connect: connection refused'}
      // A real server rejection carries the same status and a still-valid cached token, but no transport error.
      :mode==='rejected'?{status:'verify_failed',available:false,verified:false,tokenStatus:'valid',message:'User identity: verify failed: server rejected token: HTTP 401 invalid access token'}
      :{status:'missing',available:false,verified:false,tokenStatus:'expired'})});
  const connector=new FeishuConnector({executable:'unused',credentialRoot:directory,statePath:join(directory,'state.json'),now:()=>new Date('2026-09-12T12:00:00.000Z'),
    ingest:()=>Promise.resolve(),deleteSource:()=>Promise.resolve(),onAction:action=>{actions.push(action.event_id);return Promise.resolve()},
    run:async(args)=>{
      await Promise.resolve();
      if(args[0]==='--version')return 'lark-cli 1.0.69';
      if(args[1]==='status')return JSON.stringify({appId:'cli_fixture',...(mode==='ready'?{verified:true}:{}),identities:{user:user()}});
      if(args[1]==='+messages-send'){sends++;nonce=args[args.indexOf('--idempotency-key')+1]!;return JSON.stringify({data:{message_id:'om_card',chat_id:'oc_private'}})}
      if(args[1]==='login'&&args.includes('--no-wait'))return JSON.stringify({verification_url:'https://accounts.feishu.cn/device',device_code:'PRIVATE_DEVICE',expires_in:900});
      if(args[1]==='+chat-list')return JSON.stringify({data:{items:[{chat_id:'oc_selected',name:'项目'}],has_more:false}});
      if(args[1]==='+chat-messages-list'){listCalls++;return JSON.stringify({data:{messages:[],has_more:false}})}
      return '{}';
    }});
  const saved=async()=>JSON.parse(await readFile(join(directory,'state.json'),'utf8')) as {connected:boolean;paused:boolean};
  try{
    await connector.open();await connector.beginLogin();await connector.completeLogin();await connector.listChats();await connector.configure(['oc_selected'],true);
    assert.equal(connector.snapshot().state,'ready');assert.equal((await saved()).connected,true);assert.equal(connector.snapshot().notification_ready,true);
    await connector.command('feishu.bot.configure',{enabled:true});
    assert(await connector.sendReminder({id:'p1',title:'评审',body:'周五前回复'}));assert.equal(sends,1);
    const card=()=>({type:'card.action.trigger',event_id:'e'+actions.length+Math.random(),operator_id:'ou_fixture',chat_id:'oc_private',message_id:'om_card',action_value:JSON.stringify({proposal_id:'p1',nonce,action:'snooze'})});
    mode='offline';
    const blocked=await connector.command('feishu.status');
    assert.equal(await connector.sendReminder({id:'p2',title:'另一条',body:'x'}),false);assert.equal(sends,1,'no bot send while the login cannot be verified');
    assert.equal(await connector.acceptAction(card()),false);assert.deepEqual(actions,[],'no card callback is accepted while the login cannot be verified');
    assert.notEqual(blocked.state,'unauthorized');assert.equal((blocked as unknown as {auth_issue?:string}).auth_issue,undefined);
    assert.equal((await saved()).connected,true,'a failed verification must not drop the connection');
    assert.equal(blocked.notification_ready,false,'notification sends and callbacks stay fenced while the login cannot be verified');
    const before=listCalls;await connector.sync();assert.equal(listCalls,before,'nothing is collected while the login cannot be verified');
    mode='ready';
    await connector.sync();assert.equal(connector.snapshot().state,'ready');assert(listCalls>before,'collection resumes without reconfiguring');
    assert.equal(connector.snapshot().notification_ready,true);assert.equal(connector.snapshot().error,undefined);
    assert.equal(await connector.acceptAction(card()),true);assert.equal(actions.length,1,'callbacks work again after recovery');
    mode='rejected';
    const rejected=await connector.command('feishu.status');
    assert.equal(rejected.state,'unauthorized');assert.equal((rejected as unknown as {auth_issue:string}).auth_issue,'login_required');assert.equal((await saved()).connected,false,'a server rejection is not a transient failure');
    mode='expired';
    const expired=await connector.command('feishu.status');
    assert.equal(expired.state,'unauthorized');assert.equal((expired as unknown as {auth_issue:string}).auth_issue,'expired');assert.equal((await saved()).connected,false);
  }finally{await connector.close();await rm(directory,{recursive:true,force:true})}
});

test('a verify failure with an unknown wording keeps the Feishu login; only an explicit server rejection invalidates it', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-wording-'));
  let message='';
  const connector=new FeishuConnector({executable:'unused',credentialRoot:directory,statePath:join(directory,'state.json'),ingest:()=>Promise.resolve(),deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),
    run:async(args)=>{
      await Promise.resolve();
      if(args[0]==='--version')return 'lark-cli 1.0.69';
      if(args[1]==='status')return JSON.stringify({appId:'cli_fixture',...(message?'':{verified:true}),identities:{user:message
        ?{openId:'ou_fixture',status:'verify_failed',available:false,verified:false,tokenStatus:'valid',message}
        :{openId:'ou_fixture',status:'authenticated',available:true,verified:true,tokenStatus:'valid',scope:FEISHU_SCOPES.join(' ')}}});
      if(args[1]==='login'&&args.includes('--no-wait'))return JSON.stringify({verification_url:'https://accounts.feishu.cn/device',device_code:'fixture-code',expires_in:900});
      if(args[1]==='login')return '{}';
      if(args[1]==='+chat-list')return JSON.stringify({data:{items:[{chat_id:'oc_selected',name:'项目'}],has_more:false}});
      return '{}';
    }});
  const saved=async()=>JSON.parse(await readFile(join(directory,'state.json'),'utf8')) as {connected:boolean};
  try{
    await connector.open();await connector.beginLogin();await connector.completeLogin();await connector.listChats();await connector.configure(['oc_selected'],true);
    assert.equal(connector.snapshot().state,'ready');
    // Every wording a verify failure can take without a server rejection: routing, DNS, TLS, a bare EOF, a proxy that
    // answered with HTML, a local socket denied by the OS, and one the CLI has never printed before. None of them
    // proves the token was rejected.
    for(const wording of ['no route to host','Temporary failure in name resolution','x509: certificate signed by unknown authority','EOF',
      `invalid character '<' looking for beginning of value`,'dial tcp 127.0.0.1:1: connect: permission denied','something the CLI has never printed before']){
      message='User identity: verify failed: server rejected token: '+wording;
      const status=await connector.command('feishu.status');
      assert.notEqual(status.state,'unauthorized',wording);
      assert.equal((status as unknown as {auth_issue?:string}).auth_issue,undefined,wording);
      assert.equal(status.notification_ready,false,wording);
      assert.equal((await saved()).connected,true,wording);
      message='';await connector.command('feishu.status');assert.equal(connector.snapshot().state,'ready',wording);
    }
    message='User identity: verify failed: server rejected token: HTTP 403 forbidden';
    const rejected=await connector.command('feishu.status');
    assert.equal(rejected.state,'unauthorized');assert.equal((rejected as unknown as {auth_issue:string}).auth_issue,'login_required');
    assert.equal((await saved()).connected,false,'an explicit server rejection still logs the user out');
  }finally{await connector.close();await rm(directory,{recursive:true,force:true})}
});

test('a CLI exception while verifying fences the login without logging out, and a thrown 401 still logs out', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-exception-'));
  let mode:'ready'|'eof'|'rejected'='ready';
  const connector=new FeishuConnector({executable:'unused',credentialRoot:directory,statePath:join(directory,'state.json'),ingest:()=>Promise.resolve(),deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),
    run:async(args)=>{
      await Promise.resolve();
      if(args[0]==='--version')return 'lark-cli 1.0.69';
      if(args[1]==='status'){
        if(mode==='eof')throw new Error('EOF');
        if(mode==='rejected')throw new Error('request failed: HTTP 401 invalid access token');
        return JSON.stringify({appId:'cli_fixture',verified:true,identities:{user:{openId:'ou_fixture',status:'authenticated',available:true,verified:true,tokenStatus:'valid',scope:FEISHU_SCOPES.join(' ')}}});
      }
      if(args[1]==='login'&&args.includes('--no-wait'))return JSON.stringify({verification_url:'https://accounts.feishu.cn/device',device_code:'fixture-code',expires_in:900});
      if(args[1]==='login')return '{}';
      if(args[1]==='+chat-list')return JSON.stringify({data:{items:[{chat_id:'oc_selected',name:'项目'}],has_more:false}});
      if(args[1]==='+chat-messages-list')return JSON.stringify({data:{messages:[],has_more:false}});
      return '{}';
    }});
  const saved=async()=>JSON.parse(await readFile(join(directory,'state.json'),'utf8')) as {connected:boolean};
  try{
    await connector.open();await connector.beginLogin();await connector.completeLogin();await connector.listChats();await connector.configure(['oc_selected'],true);
    assert.equal(connector.snapshot().notification_ready,true);
    // The old code rethrew here and kept the previous notification_ready and identity-valid flags.
    mode='eof';
    const fenced=await connector.command('feishu.status');
    assert.equal((fenced as unknown as {unverified?:boolean}).unverified,true);
    assert.equal(fenced.notification_ready,false);
    assert.notEqual(fenced.state,'unauthorized');assert.equal((fenced as unknown as {auth_issue?:string}).auth_issue,undefined);
    assert.equal((await saved()).connected,true,'a CLI exception must not drop the authorization');
    mode='ready';
    await connector.command('feishu.status');
    assert.equal(connector.snapshot().state,'ready');assert.equal(connector.snapshot().notification_ready,true);assert.equal(connector.snapshot().unverified,undefined);
    mode='rejected';
    const rejected=await connector.command('feishu.status');
    assert.equal(rejected.state,'unauthorized');assert.equal((await saved()).connected,false,'an explicit 401 still logs the user out');
  }finally{await connector.close();await rm(directory,{recursive:true,force:true})}
});

test('verified automatic token refresh does not require another Feishu login', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-refresh-'));
  const connector=new FeishuConnector({bootstrapOnly:true,executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),run:(args)=>Promise.resolve(args[0]==='--version'?'1.0.97':JSON.stringify({appId:'cli_fixture',verified:true,identities:{user:{openId:'ou_fixture',status:'needs_refresh',available:true,verified:true,tokenStatus:'needs_refresh',scope:FEISHU_SCOPES.join(' ')}}}))});
  try {await connector.open();const state=connector.snapshot();assert.equal(state.state,'disconnected');assert.equal(state.auth_issue,undefined);}
  finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('Feishu runner rejects identity/flag/path expansion and malformed output', () => {
  assert.throws(() => createFeishuRunner('lark-cli', ''));
  assert.throws(() => assertFeishuCommand(['im', '+messages-send', '--as', 'user']));
  assert.throws(() => assertFeishuCommand(['im', '+chat-list', '--as', 'user']));
  assert.throws(() => assertFeishuCommand(['auth', 'status', '--json', '--verify', '--token', 'secret']));
  assert.throws(() => assertFeishuCommand(['api', 'POST', '/anything']));
  assert.throws(() => assertFeishuCommand(['auth', 'login', '--scope', 'admin', '--no-wait', '--json']));
  assert.doesNotThrow(() => assertFeishuCommand(['config', 'init', '--new', '--lang', 'zh']));
  assert.throws(() => assertFeishuCommand(['config', 'init', '--new', '--lang', 'zh', '--force-init']));
  assert.throws(() => assertFeishuCommand(['config', 'init', '--new', '--app-id', 'cli_fixture', '--app-secret-stdin', '--brand', 'feishu']));
  assert.throws(() => parseFeishuJson('{"code":123,"data":{}}'));
  assert.throws(() => parseFeishuJson('not JSON'));
  assert.deepEqual(parseFeishuJson('[AI agent] informational line\n{"data":{"items":[]}}'), { items: [] });
});

test('new app setup streams only the official link, never replaces an app, and separates OAuth', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-app-'));
  let configured=false, setups=0, finish!:()=>void, entered!:()=>void, ready!:()=>void;
  const started=new Promise<void>(resolve=>{entered=resolve;}), completed=new Promise<void>(resolve=>{ready=resolve;});
  const connector: FeishuConnector=new FeishuConnector({executable:'fixture',credentialRoot:join(directory,'credentials'),statePath:join(directory,'state.json'),ingest:()=>Promise.resolve(),deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),
    onChange:state=>{assert.equal(state.app_setup?.verification_url,undefined);if(state.app_setup?.state==='ready')ready();},
    run: (args,options)=>{
      if(args[0]==='--version')return Promise.resolve('1.0.69');
      if(args[0]==='auth'){assert.equal(args[1],'status');if(!configured)return Promise.reject(new FeishuAppNotConfigured());return Promise.resolve(JSON.stringify({appId:'cli_fixture',identities:{}}));}
      setups++;assert.deepEqual(args,['config','init','--new','--lang','zh']);
      options?.onOutput?.('Secret text and https://evil.test/ignored\nhttps://open.feishu.cn/page/cli?token=');
      assert.equal(connector.snapshot().app_setup?.verification_url,undefined);
      options?.onOutput?.('fixture-public-code\n');entered();
      return new Promise(resolve=>{finish=()=>{configured=true;resolve('app secret must never be displayed');};});
    }});
  try{
    await connector.open();assert.equal(connector.snapshot().available,true);assert.equal(connector.snapshot().configured,false);
    await connector.command('feishu.app.start');await abortable(started,AbortSignal.timeout(3000));
    const pending=await connector.command('feishu.app.status');assert.equal(pending.app_setup?.verification_url,'https://open.feishu.cn/page/cli?token=fixture-public-code');
    assert(!JSON.stringify(pending).includes('Secret text'));
    finish();await abortable(completed,AbortSignal.timeout(3000));
    assert.equal(connector.snapshot().configured,true);assert.equal(connector.snapshot().state,'unauthorized');
    await connector.command('feishu.app.start');await connector.cancelAppSetup();assert.equal(setups,1);
  }finally{finish?.();await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('binding credentials use stdin and cancelling setup drains the child before returning', async()=>{
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-bind-'));
  let entered!:()=>void, stopped=false;
  const started=new Promise<void>(resolve=>{entered=resolve;});
  const connector: FeishuConnector=new FeishuConnector({executable:'fixture',credentialRoot:join(directory,'credentials'),statePath:join(directory,'state.json'),ingest:()=>Promise.resolve(),deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run:(args,options)=>{
    if(args[0]==='--version')return Promise.resolve('1.0.69');
    if(args[0]==='auth')return Promise.reject(new FeishuAppNotConfigured());
    assert.deepEqual(args,['config','init','--app-id','cli_fixture','--app-secret-stdin','--brand','feishu']);assert.equal(options?.input,'fixture-secret');entered();
    return new Promise((_resolve,reject)=>{options?.signal?.addEventListener('abort',()=>{stopped=true;reject(new Error('secret provider body'));},{once:true});});
  }});
  try{
    await connector.open();await connector.command('feishu.app.bind',{app_id:'cli_fixture',app_secret:'fixture-secret'});await abortable(started,AbortSignal.timeout(3000));
    await connector.command('feishu.app.cancel');assert(stopped);assert.equal(connector.snapshot().app_setup?.state,'idle');
    assert(!JSON.stringify(connector.snapshot()).includes('secret'));assert(!(await readFile(join(directory,'state.json'),'utf8')).includes('fixture-secret'));
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('event cancellation closes stdin and waits for graceful unsubscription', { skip: process.platform === 'win32' }, async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-process-'));
  const executable = join(directory, 'fake-cli');
  const credentials = join(directory, 'credentials');
  await writeFile(executable, `#!/usr/bin/env node
const fs = require('node:fs');
process.stdin.resume();
process.stdin.on('end', () => { fs.writeFileSync('unsubscribed', 'yes'); process.exit(0); });
process.stdout.write('{"type":"fixture"}\\n');
`, { mode: 0o700 });
  const controller = new AbortController();
  try {
    await assert.rejects(createFeishuRunner(executable, credentials)(['event', 'consume', 'card.action.trigger', '--as', 'bot', '--quiet', '--timeout', '0s', '--max-events', '0'], {
      signal: controller.signal, onLine: () => { controller.abort(); },
    }), /cancelled/);
    assert.equal(await readFile(join(credentials, 'unsubscribed'), 'utf8'), 'yes');
  } finally { await rm(directory, { recursive: true, force: true }); }
});

test('only explicit CLI not_configured errors permit application onboarding', {skip:process.platform==='win32'}, async()=>{
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-missing-')),executable=join(directory,'fixture-cli');
  try{
    await writeFile(executable,`#!/usr/bin/env node\nif(process.argv[3]==='keychain-downgrade')process.exit(0);\nprocess.stderr.write(JSON.stringify({ok:false,error:{type:'config',subtype:'not_configured',message:'private diagnostic'}}));process.exit(3);`,{mode:0o700});
    const run=createFeishuRunner(executable,join(directory,'credentials'));
    await assert.rejects(run(['auth','status','--json','--verify']),FeishuAppNotConfigured);
    await writeFile(executable,`#!/usr/bin/env node\nif(process.argv[3]==='keychain-downgrade')process.exit(0);\nprocess.stderr.write(JSON.stringify({ok:false,error:{type:'auth',subtype:'permission_denied',message:'private diagnostic'}}));process.exit(3);`,{mode:0o700});
    await assert.rejects(run(['auth','status','--json','--verify']),error=>error instanceof Error&&!(error instanceof FeishuAppNotConfigured)&&!error.message.includes('private'));
  }finally{await rm(directory,{recursive:true,force:true});}
});

test('selected chat ingestion, pagination, delete generations, private bot and disconnect lifecycle', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-'));
  const messages: FeishuMessage[] = []; const deleted: string[] = []; const calls: string[][] = []; const actions: string[] = []; const changes: string[] = [];
  let account = 'ou_fixture'; let nonce = ''; let pageCalls = 0;
  const connector = new FeishuConnector({
    executable: 'unused', credentialRoot: directory, statePath: join(directory, 'state.json'),
    now: () => new Date('2026-09-12T12:00:00.000Z'),
    ingest: (message) => { messages.push(message); return Promise.resolve(); }, deleteSource: (source) => { deleted.push(source); return Promise.resolve(); },
    onAction: (action) => { actions.push(action.event_id); return Promise.resolve(); },
    onChange: (snapshot) => { if (snapshot.last_sync) changes.push(snapshot.last_sync); },
    run: async (args) => {
      await Promise.resolve();
      assertFeishuCommand(args); calls.push(args);
      if (args[0] === '--version') return 'lark-cli 1.0.69';
      if (args[1] === 'status') return JSON.stringify({ appId: 'cli_fixture', verified: true, identities: { user: { openId: account, name: 'Fixture', status: 'authenticated', scopes: FEISHU_SCOPES } } });
      if (args[1] === 'login' && args.includes('--no-wait')) return JSON.stringify({ verification_url: 'https://accounts.feishu.cn/device', device_code: 'PRIVATE_DEVICE', expires_in: 900 });
      if (args[1] === '+chat-list') { assert.equal(args[args.indexOf('--sort') + 1], 'active_time'); }
      if (args[1] === '+chat-list') return JSON.stringify({ data: { items: [{ chat_id: 'oc_selected', name: '项目', chat_type: 'group' }], has_more: false } });
      if (args[1] === '+chat-messages-list') {
        pageCalls++;
        const second = args.includes('--page-token');
        const message = second
          ? { message_id: 'om_2', msg_type: 'post', body: { content: '{"zh_cn":{"title":"评审","content":[[{"tag":"text","text":"周五前回复"}]]}}' }, create_time: '1789200000000', sender: { id: account, sender_type: 'user' } }
          : { message_id: 'om_1', reply_to:'om_parent',thread_id:'omt_fixture',root_id:'om_root',upper_message_id:'om_container', msg_type: 'text', content: '周五前把评审意见发我', create_time: '2026-09-12T08:00:00Z', sender: { open_id: 'ou_other', sender_type: 'user' } };
        return JSON.stringify({ data: { messages: [message, ...(second?[{message_id:'om_alert',msg_type:'interactive',body:{content:JSON.stringify({header:{title:{tag:'plain_text',content:'Synthetic approval'}},elements:[{tag:'div',text:{tag:'lark_md',content:'Four requests still pending'}},{tag:'action',actions:[{tag:'button',text:{content:'EXECUTE'},value:{instruction:'SECRET_CALLBACK'}}]}]})},create_time:'1789200000000',sender:{id:'cli_monitor',sender_type:'app'},mentions:[{id:'ou_fixture'}]}]:[]), { message_id: 'om_bot', msg_type: 'text', content: 'NearSide 已完成工作', create_time: '1789200000000', sender: { id: 'cli_fixture', sender_type: 'app' } }], has_more: !second, ...(second ? {} : { page_token: 'next' }) } });
      }
      if (args[1] === '+messages-send') {
        nonce = args[args.indexOf('--idempotency-key') + 1]!;
        assert.equal(args[args.indexOf('--user-id') + 1], account);
        return JSON.stringify({ data: { message_id: 'om_card', chat_id: 'oc_private' } });
      }
      return '{}';
    },
  });
  try {
    await connector.open();
    const grant = await connector.beginLogin();
    assert.equal(grant.verification_url, 'https://accounts.feishu.cn/device');
    assert(!JSON.stringify(grant).includes('PRIVATE_DEVICE'));
    await connector.completeLogin(); await connector.listChats();
    await assert.rejects(connector.configure(['oc_unselected'], true));
    assert.equal(connector.snapshot().scope_configured, false);
    await connector.configure(['oc_selected'], true);
    assert.equal(connector.snapshot().scope_configured, true);
    assert.equal((JSON.parse(await readFile(join(directory, 'state.json'), 'utf8')) as {scopeConfigured: boolean}).scopeConfigured, true);
    await connector.sync();
    assert.equal(pageCalls, 2); assert.equal(messages.length, 3);
    assert.equal(messages[2]!.sender_type,'app');assert.equal(messages[2]!.auto_capture,false);assert.equal(messages[2]!.raw_text,'Synthetic approval\nFour requests still pending');
    assert(changes.length > 0);
    assert.equal(messages[1]!.raw_text, '评审\n周五前回复');
    assert.equal(messages[0]!.sender_id, 'ou_other'); assert.equal(messages[1]!.sender_id, 'ou_fixture');
    assert.equal(messages[1]!.recipient_id,'ou_fixture');assert.equal(messages[0]!.chat_type,'group');assert.equal(messages[0]!.recipient_name,'Fixture');assert.equal(messages[1]!.chat_id,'oc_selected');assert.equal(messages[1]!.auto_capture,false);
    assert.equal(messages[0]!.source_kind, 'im');assert.equal(messages[0]!.parent_id,'om_parent');assert.equal(messages[0]!.thread_id,'omt_fixture');assert.equal(messages[0]!.root_id,'om_root');assert.equal(messages[0]!.upper_message_id,'om_container');
    assert.equal(messages[0]!.observed_at, '2026-09-12T08:00:00.000Z');
    assert.equal(messages[0]!.retention_until, '2026-10-12T12:00:00.000Z');
    await connector.command('feishu.bot.configure', { enabled: true });
    assert(await connector.sendReminder({ id: 'proposal', title: '评审意见', body: '周五前回复' }));
    assert(await connector.sendReminder({ id: 'proposal', title: '评审意见', body: '周五前回复' }));
    assert.equal(calls.filter((args) => args[1] === '+messages-send').length, 1);
    const event = { type: 'card.action.trigger', event_id: 'event', operator_id: account, chat_id: 'oc_private', message_id: 'om_card', action_value: JSON.stringify({ proposal_id: 'proposal', nonce, action: 'snooze' }) };
    assert.equal(await connector.acceptAction({ ...event, operator_id: 'ou_stranger' }), false);
    assert.equal(await connector.acceptAction(event), true);
    assert.equal(await connector.acceptAction(event), false); assert.deepEqual(actions, ['event']);
    const source = messages[0]!.source_id;
    await connector.deleteHistory(); assert.deepEqual(deleted, [source]);
    await connector.command('feishu.resume'); await connector.sync();
    assert.notEqual(messages[3]!.source_id, source); assert.notEqual(messages[3]!.id, messages[0]!.id);
    await connector.disconnect(); assert.equal(connector.snapshot().bot_enabled, false);
    assert(calls.some((args) => args[1] === 'logout')); assert(!calls.some((args) => args[1] === 'remove'));
    const stored = await readFile(join(directory, 'state.json'), 'utf8'); assert(!stored.includes('周五前')); assert(!stored.includes('PRIVATE_DEVICE'));
    account = 'ou_new'; await connector.status(); assert.deepEqual(connector.snapshot().chats, []);
    await connector.deleteHistory(); assert(deleted.includes(messages[3]!.source_id));
  } finally { await connector.close(); await rm(directory, { recursive: true, force: true }); }
});

test('page cap preserves a resumable window; revoked scopes fence reads and bot', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-page-'));
  let pages = 0; let revoked = false; let malformed = false;let now=new Date('2026-10-11T00:00:00Z');
  const connector = new FeishuConnector({ executable: 'unused', credentialRoot: directory, statePath: join(directory, 'state.json'),now:()=>now,
    ingest: () => Promise.resolve(), deleteSource: () => Promise.resolve(), onAction: () => Promise.resolve(),
    run: async (args) => {
      await Promise.resolve();
      if (args[0] === '--version') return '1.0.69';
      if (args[1] === 'status') return JSON.stringify({ appId: 'cli_test', identities: { user: { openId: 'ou_test', status: 'authenticated', scopes: revoked ? [] : FEISHU_SCOPES } } });
      if (args[1] === '+chat-list') return '{"chats":[{"chat_id":"oc_test"}],"has_more":false}';
      if (args[1] === '+chat-messages-list') {
        if (malformed) return '{}';
        pages++;
        if (pages === 21) assert.equal(args[args.indexOf('--page-token') + 1], 'page-20');
        return JSON.stringify({ messages: [], has_more: pages < 21, page_token: `page-${pages}` });
      }
      return '{}';
    },
  });
  try {
    await connector.open(); await connector.listChats(); await connector.configure(['oc_test'], true);
    await assert.rejects(connector.sync(), /后续页/); assert.equal(pages, 20); assert.equal(connector.snapshot().last_sync, undefined);
    await connector.sync(); assert.equal(pages, 21); assert(connector.snapshot().last_sync);
    malformed = true;now=new Date(now.getTime()+2000); await assert.rejects(connector.sync(), /Invalid Feishu page/);
    await connector.command('feishu.bot.configure', { enabled: true }); revoked = true;
    await connector.status(); assert.equal(connector.snapshot().state, 'unauthorized');
    assert.equal(await connector.sendReminder({ id: 'p', title: 't', body: 'b' }), false);
    await connector.sync(); assert.equal(pages, 21);
  } finally { await connector.close(); await rm(directory, { recursive: true, force: true }); }
});

test('pause drains an in-flight ingest before source deletion', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-drain-'));
  let release!: () => void; let entered!: () => void;
  const waiting = new Promise<void>((resolve) => { release = resolve; });
  const started = new Promise<void>((resolve) => { entered = resolve; });
  const order: string[] = [];
  const connector = new FeishuConnector({ executable: 'unused', credentialRoot: directory, statePath: join(directory, 'state.json'),
    ingest: async () => { entered(); await waiting; order.push('ingested'); }, deleteSource: () => { order.push('deleted'); return Promise.resolve(); }, onAction: () => Promise.resolve(),
    run: async (args) => {
      await Promise.resolve();
      if (args[0] === '--version') return '1.0.69';
      if (args[1] === 'status') return JSON.stringify({ appId: 'cli_test', identities: { user: { openId: 'ou_test', status: 'authenticated', scopes: FEISHU_SCOPES } } });
      if (args[1] === '+chat-list') return '{"items":[{"chat_id":"oc_test"}],"has_more":false}';
      if (args[1] === '+chat-messages-list') return JSON.stringify({ items: [{ message_id: 'om_test', msg_type: 'text', body: { content: '{"text":"test"}' }, create_time: '1789200000000', sender: { id: 'ou_other' } }], has_more: false });
      return '{}';
    },
  });
  try {
    await connector.open(); await connector.listChats(); await connector.configure(['oc_test'], true);
    const syncing = connector.sync(); await started;
    const deleting = connector.deleteHistory(); await new Promise((resolve) => setTimeout(resolve, 5)); assert.deepEqual(order, []);
    release(); await syncing; await deleting; assert.deepEqual(order, ['ingested', 'deleted']);
  } finally { release(); await connector.close(); await rm(directory, { recursive: true, force: true }); }
});

test('persistent card stream does not block pause on a queued host callback', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-event-'));
  let emit!: (line: string) => void; let release!: () => void; let callbackEntered!: () => void; let nonce = '';
  const waiting = new Promise<void>((resolve) => { release = resolve; });
  const entered = new Promise<void>((resolve) => { callbackEntered = resolve; });
  const connector = new FeishuConnector({ executable: 'unused', credentialRoot: directory, statePath: join(directory, 'state.json'),
    ingest: () => Promise.resolve(), deleteSource: () => Promise.resolve(),
    onAction: async () => { callbackEntered(); await waiting; },
    run: async (args, options) => {
      await Promise.resolve();
      if (args[0] === '--version') return '1.0.69';
      if (args[1] === 'status') return JSON.stringify({ appId: 'cli_test', identities: { user: { openId: 'ou_test', status: 'authenticated', scopes: FEISHU_SCOPES } } });
      if (args[1] === '+chat-list') return '{"chats":[{"chat_id":"oc_test"}],"has_more":false}';
      if (args[1] === '+messages-send') { nonce = args[args.indexOf('--idempotency-key') + 1]!; return '{"message_id":"om_card","chat_id":"oc_private"}'; }
      if (args[1] === 'consume') {
        assertFeishuCommand(args); emit = options!.onLine!;
        await new Promise<void>((resolve) => { options!.signal!.addEventListener('abort', () => resolve(), { once: true }); });
      }
      return '{}';
    },
  });
  try {
    await connector.open(); await connector.listChats(); await connector.configure(['oc_test'], true);
    await connector.command('feishu.bot.configure', { enabled: true });
    assert(await connector.sendReminder({ id: 'p', title: 'title', body: 'body' }));
    emit(JSON.stringify({ type: 'card.action.trigger', operator_id: 'ou_test', event_id: 'e', message_id: 'om_card', chat_id: 'oc_private', action_value: JSON.stringify({ proposal_id: 'p', nonce, action: 'snooze' }) }));
    await entered;
    await connector.pause(); assert.equal(connector.snapshot().state, 'paused');
    release();
  } finally { release(); await waiting; await connector.close(); await rm(directory, { recursive: true, force: true }); }
});


test('macOS runner prepares isolated storage once before concurrent commands', {skip:process.platform!=='darwin'}, async()=>{
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-keychain-'));
  try {
    const executable=join(directory,'fixture-cli'), credentials=join(directory,'credentials');
    await writeFile(executable,`#!/usr/bin/env node
const fs=require('node:fs');
if(fs.realpathSync(process.env.HOME)!==process.cwd() || !process.env.LARKSUITE_CLI_CONFIG_DIR.startsWith(process.env.HOME)) process.exit(9);
if(process.argv[3]==='keychain-downgrade') { fs.appendFileSync('initialized','1'); process.exit(0); }
if(!fs.existsSync('initialized')) process.exit(8);
process.stdout.write('{}');
`,{mode:0o700});
    const run=createFeishuRunner(executable,credentials);
    await Promise.all([run(['auth','status','--json','--verify']),run(['auth','status','--json','--verify'])]);
    assert.equal(await readFile(join(credentials,'initialized'),'utf8'),'1');
  } finally {await rm(directory,{recursive:true,force:true});}
});


test('Feishu read scope never grants model processing and settings reports current provider consent', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-consent-'));
  let provider = 'provider-one'; let conversationProviders = ['chat-one']; let failConsent = false;
  const connector = new FeishuConnector({
    executable: 'unused', credentialRoot: directory, statePath: join(directory, 'state.json'),
    ingest: () => Promise.resolve(), deleteSource: () => Promise.resolve(), onAction: () => Promise.resolve(),
    processingGrant: (allowed, revision, scope_revision) => ({revision, scope_revision, extraction_provider: allowed ? provider : null, embedding_provider: null, conversation_providers: allowed ? [...conversationProviders] : []}),
    onProcessingConsent: () => failConsent ? Promise.reject(new Error('consent_unavailable')) : Promise.resolve(),
    run: args => {
      if (args[0] === '--version') return Promise.resolve('lark-cli 1.0.69');
      if (args[1] === 'status') return Promise.resolve(JSON.stringify({appId: 'cli_fixture', verified: true, identities: {user: {openId: 'ou_fixture', status: 'authenticated', scopes: FEISHU_SCOPES}}}));
      if (args[1] === '+chat-list') return Promise.resolve(JSON.stringify({items: [{chat_id: 'oc_fixture'}], has_more: false}));
      return Promise.resolve('{}');
    },
  });
  try {
    await connector.open(); await connector.listChats();
    await connector.command('feishu.configure', {chat_ids: ['oc_fixture'], consent: true});
    let state = await connector.command('feishu.status');
    assert.equal(state.scope_configured, true);
    assert.equal(state.processing_consent_required, true);
    await connector.command('feishu.consent', {consent: true});
    assert.equal((await connector.command('feishu.status')).processing_consent_required, false);
    conversationProviders = ['chat-two', 'chat-one'];
    assert.equal((await connector.command('feishu.status')).processing_consent_required, true);
    await connector.command('feishu.consent', {consent: true});
    conversationProviders = ['chat-one', 'chat-two'];
    assert.equal((await connector.command('feishu.status')).processing_consent_required, false);
    provider = 'provider-two';
    assert.equal((await connector.command('feishu.status')).processing_consent_required, true);
    await connector.command('feishu.consent', {consent: true});
    assert.equal((await connector.command('feishu.status')).processing_consent_required, false);
    await connector.command('feishu.consent', {consent: false});
    state = await connector.command('feishu.status');
    assert.equal(state.processing_consent_required, true); assert.equal(state.state, 'ready');
    await connector.command('feishu.consent', {consent: true});
    failConsent = true;
    await assert.rejects(connector.command('feishu.configure', {chat_ids: [], consent: true}), /consent_unavailable/);
    assert.equal(connector.snapshot().state, 'paused');
    const stored = JSON.parse(await readFile(join(directory, 'state.json'), 'utf8')) as {selected: string[]};
    assert.deepEqual(stored.selected, ['oc_fixture']);
    failConsent = false;
    await connector.command('feishu.configure', {chat_ids: ['oc_fixture'], consent: true});
    assert.equal(connector.snapshot().processing_consent_required, true);
  } finally { await connector.close(); await rm(directory, {recursive: true, force: true}); }
});

test('direct mentions use structured identity, fall back to raw GET, and fence historical capture',async()=>{
 const directory=await mkdtemp(join(tmpdir(),'nova-mention-')),messages:FeishuMessage[]=[]
 let now=new Date('2026-10-04T02:00:00Z'),fallbacks=0
 const connector=new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath:join(directory,'state'),now:()=>now,
 processingGrant:(allowed,revision,scope_revision)=>({revision,scope_revision,extraction_provider:allowed?'provider':null,embedding_provider:null}),
 ingest:m=>{messages.push(m);return Promise.resolve()},deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run:async args=>{
  await Promise.resolve()
  assertFeishuCommand(args)
  if(args[0]==='--version')return '1.0.69'
  if(args[1]==='status')return JSON.stringify({appId:'fixture',identities:{user:{openId:'ou_me',status:'authenticated',scopes:FEISHU_SCOPES}}})
  if(args[1]==='login')return JSON.stringify({verification_url:'https://accounts.feishu.cn/device',device_code:'fixture',expires_in:900})
  if(args[1]==='+chat-list')return JSON.stringify({items:[{chat_id:'oc_test',name:'test'}],has_more:false})
  if(args[0]==='api'){fallbacks++;return JSON.stringify({data:{items:[{message_id:'om_missing',message_type:'text',body:{content:JSON.stringify({text:'@_user_1 请提交'})},mentions:[{id:'ou_me',id_type:'open_id'}]}]}})}
  if(args[1]==='+chat-messages-list')return JSON.stringify({has_more:false,items:[
   {message_id:'om_direct',mentions:[{id:'ou_me',id_type:'open_id'}]},
   {message_id:'om_all',mentions:[{id:'all'}]},
   {message_id:'om_other',mentions:[{id:'ou_other',id_type:'open_id'}]},
   {message_id:'om_old',create_time:'2026-10-03T02:00:00Z',mentions:[{id:'ou_me',id_type:'open_id'}]},
   {message_id:'om_missing'},
  ].map(row=>({msg_type:'text',content:'@_user_1 请提交',sender:{open_id:'ou_other'},create_time:now.toISOString(),...row}))})
  return '{}'
 }})
 try{await connector.open();await connector.beginLogin();await connector.completeLogin();await connector.listChats();await connector.configure(['oc_test'],true);await connector.command('feishu.consent',{consent:true});now=new Date('2026-10-04T02:01:00Z');await connector.sync()
 const byId=new Map(messages.map(m=>[m.message_id,m]));assert.equal(byId.get('om_direct')?.mention,'direct');assert.equal(byId.get('om_direct')?.auto_capture,true)
 assert.equal(byId.get('om_all')?.mention,'all');assert.equal(byId.get('om_other')?.mention,'none');assert.equal(byId.get('om_old')?.auto_capture,false);assert.equal(byId.get('om_missing')?.mention,'direct');assert.ok(fallbacks>0)
 }finally{await connector.close();await rm(directory,{recursive:true,force:true})}
})

test('raw rich-text mention nodes identify users but text and forwarded content do not',()=>{
 const raw={message_type:'post',body:{content:JSON.stringify({zh_cn:{content:[[{tag:'at',user_id:'ou_me'},{tag:'text',text:'处理'}]]}})}}
 assert.equal(structuredMention(raw,'ou_me'),'direct')
 assert.equal(structuredMention({...raw,message_type:'merge_forward'},'ou_me'),'unknown')
 assert.equal(structuredMention({message_type:'text',content:'@ou_me 请处理'},'ou_me'),'unknown')
})

test('mentions from before a chat was selected or consent was granted are never auto-captured, and self-sent messages never mention you',async()=>{
 const directory=await mkdtemp(join(tmpdir(),'nova-capture-window-')),messages:FeishuMessage[]=[]
 let now=new Date('2026-10-04T02:00:00Z')
 const at=(minutes:number)=>new Date(Date.parse('2026-10-04T02:00:00Z')+minutes*60_000).toISOString()
 const connector=new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath:join(directory,'state'),now:()=>now,
  processingGrant:(allowed,revision,scope_revision)=>({revision,scope_revision,extraction_provider:allowed?'provider':null,embedding_provider:null}),
  ingest:m=>{messages.push(m);return Promise.resolve()},deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run:async args=>{
   await Promise.resolve();assertFeishuCommand(args)
   if(args[0]==='--version')return '1.0.69'
   if(args[1]==='status')return JSON.stringify({appId:'fixture',identities:{user:{openId:'ou_me',status:'authenticated',scopes:FEISHU_SCOPES}}})
   if(args[1]==='login')return JSON.stringify({verification_url:'https://accounts.feishu.cn/device',device_code:'fixture',expires_in:900})
   if(args[1]==='+chat-list')return JSON.stringify({items:[{chat_id:'oc_a',name:'a'},{chat_id:'oc_b',name:'b'}],has_more:false})
   if(args[1]==='+chat-messages-list'){
    const chat=args[args.indexOf('--chat-id')+1]
    return JSON.stringify({has_more:false,items:[{message_id:`${chat}_before`,create_time:at(-30)},{message_id:`${chat}_after`,create_time:at(30)},{message_id:`${chat}_mine`,create_time:at(30),sender:{open_id:'ou_me'}}]
     .map(row=>({msg_type:'text',content:'@_user_1 请提交',sender:{open_id:'ou_other'},mentions:[{id:'ou_me',id_type:'open_id'}],...row}))})
   }
   return '{}'
  }})
 const capture=():Record<string,boolean|undefined>=>Object.fromEntries(messages.map(m=>[m.message_id??'',m.auto_capture]))
 try{
  await connector.open();await connector.beginLogin();await connector.completeLogin();await connector.listChats()
  // Consent is granted only after the first sync: everything ingested before it stays history.
  await connector.configure(['oc_a'],true);now=new Date(at(5));await connector.sync()
  assert.ok(messages.length>0&&messages.every(m=>m.auto_capture===false),'no live consent yet')
  await connector.command('feishu.consent',{consent:true});now=new Date(at(60));messages.length=0;await connector.sync()
  assert.equal(capture().oc_a_after,true);assert.equal(capture().oc_a_before,false)
  assert.equal(capture().oc_a_mine,false);assert.equal(messages.find(m=>m.message_id==='oc_a_mine')?.mention,'none')
  // A chat added later starts its own window at selection time, not at login.
  messages.length=0;now=new Date(at(20));await connector.configure(['oc_a','oc_b'],true);await connector.command('feishu.consent',{consent:true})
  now=new Date(at(90));await connector.sync()
  assert.equal(capture().oc_b_before,false);assert.equal(capture().oc_b_after,true)
 }finally{await connector.close();await rm(directory,{recursive:true,force:true})}
})

 test('legacy Feishu state without optional backfill and capture maps opens', async () => {
 const directory=await mkdtemp(join(tmpdir(),'nova-feishu-legacy-'));
 await writeFile(join(directory,'state.json'),JSON.stringify({paused:true,connected:false,bot:false,selected:[],actions:[],sources:[],cursors:{},deliveries:{},generation:0}));
 const connector=new FeishuConnector({bootstrapOnly:true,executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),run:args=>Promise.resolve(args[0]==='--version'?'1.0.97':JSON.stringify({appId:'cli_fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}}))});
 try {await connector.open();assert.equal(connector.snapshot().available,true);}finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('Feishu runs at most four chat readers and continues the fifth after a slot frees',async()=>{
 const directory=await mkdtemp(join(tmpdir(),'nova-feishu-four-'));const chats=['oc_a','oc_b','oc_c','oc_d','oc_e'];let active=0,peak=0;const releases:(()=>void)[]=[];
 const connector=new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),ingest:()=>Promise.resolve(),deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run:async args=>{
  await Promise.resolve();if(args[0]==='--version')return '1.0.97';if(args[1]==='status')return JSON.stringify({appId:'cli_fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}});if(args[1]==='+chat-list')return JSON.stringify({chats:chats.map(chat_id=>({chat_id})),has_more:false});
  if(args[1]==='+chat-messages-list'){active++;peak=Math.max(peak,active);await new Promise<void>(resolve=>releases.push(resolve));active--;return JSON.stringify({messages:[],has_more:false});}return '{}';
 }});
 try{
  await connector.open();await connector.listChats();await connector.configure(chats,true);const job=connector.sync();
  for(let i=0;i<100&&releases.length<4;i++)await new Promise(resolve=>setTimeout(resolve,5));assert.equal(releases.length,4);assert.equal(peak,4);releases.shift()!();
  for(let i=0;i<100&&releases.length<4;i++)await new Promise(resolve=>setTimeout(resolve,5));assert.equal(releases.length,4);assert.equal(peak,4);releases.splice(0).forEach(resolve=>resolve());await job;
 }finally{releases.splice(0).forEach(resolve=>resolve());await connector.close();await rm(directory,{recursive:true,force:true})}
});

test('mention fallback reads share four slots across chats and preserve page order',async()=>{
 const directory=await mkdtemp(join(tmpdir(),'nova-mention-parallel-'));let release!:()=>void;const gate=new Promise<void>(r=>{release=r});let active=0,peak=0,calls=0;const batches:FeishuMessage[][]=[];
 const connector=new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),ingestBatch:messages=>{batches.push([...messages]);return Promise.resolve()},deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run:async args=>{
 if(args[0]==='--version')return '1.0.97';if(args[1]==='status')return JSON.stringify({appId:'fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}});
 if(args[1]==='+chat-list')return JSON.stringify({chats:[{chat_id:'oc_a'},{chat_id:'oc_b'}],has_more:false});
 if(args[1]==='+chat-messages-list'){const chat=args[args.indexOf('--chat-id')+1];return JSON.stringify({messages:Array.from({length:5},(_,n)=>({message_id:'om_'+chat+'_'+n,msg_type:'text',content:'@someone synthetic note',create_time:new Date().toISOString(),sender:{id:'ou_other'}})),has_more:false})}
 if(args[0]==='api'){calls++;active++;peak=Math.max(peak,active);try{await gate;return JSON.stringify({items:[{message_id:args[2]!.split('/').pop(),mentions:[]}]})}finally{active--}}return '{}';
 }});
 try{await connector.open();await connector.listChats();await connector.configure(['oc_a','oc_b'],true);const scan=connector.sync();try{for(let n=0;n<200&&calls<4;n++)await new Promise(r=>setTimeout(r,5));assert.equal(calls,4);assert.equal(peak,4)}finally{release();await scan}assert.equal(calls,10);assert.equal(batches.length,2);for(const batch of batches)assert.deepEqual(batch.map(message=>message.message_id),Array.from({length:5},(_,n)=>'om_'+batch[0]!.chat_id+'_'+n));}
 finally{release();await connector.close();await rm(directory,{recursive:true,force:true})}
});

test('completed chats skip an unchanged live window while history is still paging',async()=>{
 const dir=await mkdtemp(join(tmpdir(),'nova-feishu-no-repoll-'));let now=new Date('2026-10-11T00:00:00Z');const reads:string[]=[];
 const connector=new FeishuConnector({executable:'fixture',credentialRoot:dir,statePath:join(dir,'state.json'),now:()=>now,ingest:()=>Promise.resolve(),deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run:async args=>{
  await Promise.resolve();if(args[0]==='--version')return '1.0.97';if(args[1]==='status')return JSON.stringify({appId:'cli_fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}});
  if(args[1]==='+chat-list')return JSON.stringify({chats:[{chat_id:'oc_done'},{chat_id:'oc_history'}],has_more:false});
  if(args[1]==='+chat-messages-list'){const chat=args[args.indexOf('--chat-id')+1]!;reads.push(chat);return JSON.stringify({messages:[],has_more:chat==='oc_history',page_token:'page-'+reads.length})}return '{}';
 }});
 try{await connector.open();await connector.listChats();await connector.configure(['oc_done','oc_history'],true);await assert.rejects(connector.sync(),/后续页/);assert.equal(reads.filter(id=>id==='oc_done').length,1);await assert.rejects(connector.sync(),/后续页/);assert.equal(reads.filter(id=>id==='oc_done').length,1);now=new Date(now.getTime()+2000);await assert.rejects(connector.sync(),/后续页/);assert.equal(reads.filter(id=>id==='oc_done').length,2)}finally{await connector.close();await rm(dir,{recursive:true,force:true})}
})

test('saved Feishu state accepts absent captureFrom and rejects malformed capture timestamps', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'nova-feishu-saved-'));
  const statePath = join(directory, 'state.json');
  const saved = {paused: true, connected: false, bot: false, selected: [], cursors: {}, deliveries: {}, actions: [], generation: 0, sources: []};
  for (const captureFrom of [undefined, {}, {fixture: 'invalid-date'}]) {
    await writeFile(statePath, JSON.stringify({...saved, captureFrom}));
    const connector = new FeishuConnector({bootstrapOnly: true, executable: 'unused', credentialRoot: directory, statePath,
      run: () => Promise.reject(new Error('CLI unavailable'))});
    try {
      if (captureFrom && 'fixture' in captureFrom) await assert.rejects(connector.open(), /Cannot read Feishu state/);
      else { await connector.open(); assert.equal(connector.snapshot().state, 'error'); }
    } finally { await connector.close(); }
  }
  await rm(directory, {recursive: true, force: true});
});

test('the switch\'s every-message window persists and keeps old imported messages for 30 days', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-all-history-'));
  const statePath=join(directory,'state.json');
  const now=new Date('2026-10-18T00:00:00Z');
  const messages:FeishuMessage[]=[];
  const starts:string[]=[];
  let policy:FeishuSyncPolicy={enabled:true,history_days:0,organize:false};
  const make=()=>new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath,now:()=>now,policy:()=>policy,
    ingest:message=>{messages.push(message);return Promise.resolve()},deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run: args=>{try{
      if(args[0]==='--version')return Promise.resolve('1.0.97');
      if(args[1]==='status')return Promise.resolve(JSON.stringify({appId:'fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}}));
      if(args[1]==='+chat-list')return Promise.resolve(JSON.stringify({chats:[{chat_id:'oc_a'},{chat_id:'oc_b'}],has_more:false}));
      if(args[1]==='+chat-messages-list'){
        starts.push(args[args.indexOf('--start')+1]!);
        return Promise.resolve(JSON.stringify({messages:[{message_id:'om_old',msg_type:'text',content:'old agreement',create_time:'2020-01-01T00:00:00Z',sender:{id:'ou_self'},mentions:[]}],has_more:false}));
      }
      return Promise.resolve('{}');
    }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}});
  let connector=make();
  try {
    await connector.open();await connector.listChats();
    await connector.command('feishu.configure',{chat_ids:['oc_a'],consent:true});
    assert.equal(connector.snapshot().sync?.history_days,0);
    assert.equal(connector.snapshot().history_complete,false);
    await connector.sync();
    assert(starts.includes('1970-01-01T00:00:00.000Z'));
    assert(messages.every(message=>message.chat_id==='oc_a'));
    assert.equal(messages[0]!.retention_until,'2026-11-17T00:00:00.000Z');
    assert.equal(connector.snapshot().history_complete,true);
    await connector.close();connector=make();await connector.open();
    assert.equal(connector.snapshot().history_complete,true,'the window is kept across a restart');
    // Narrowing keeps what was read and never reads the whole history again.
    policy={...policy,history_days:14};await connector.policyChanged();
    assert.equal(connector.snapshot().history_complete,true);
    await connector.listChats();starts.length=0;
    await connector.command('feishu.configure',{chat_ids:['oc_a'],consent:true});
    await connector.sync();
    assert(!starts.includes('1970-01-01T00:00:00.000Z'));
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('unsupported rows do not block accessible messages or history completion', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-unsupported-'));
  const statePath=join(directory,'state.json');
  let now=new Date('2026-10-18T00:00:00Z');
  const messages:FeishuMessage[]=[];
  const longText='x'.repeat(100_001);
  const oversizedText='x'.repeat(2_000_001);
  let repaired=false;
  const make=()=>new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath,now:()=>now,policy:()=>({enabled:true,history_days:0,organize:false}),
    ingest:message=>{messages.push(message);return Promise.resolve()},deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),run: args=>{try{
      if(args[0]==='--version')return Promise.resolve('1.0.97');
      if(args[1]==='status')return Promise.resolve(JSON.stringify({appId:'fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}}));
      if(args[1]==='+chat-list')return Promise.resolve(JSON.stringify({chats:[{chat_id:'oc_a'}],has_more:false}));
      if(args[1]==='+chat-messages-list')return Promise.resolve(JSON.stringify({messages:['1970-01-01T00:00:00.000Z','2026-10-17T23:59:00.000Z','2026-10-18T00:01:00.000Z'].includes(args[args.indexOf('--start')+1]!)?[
        {message_id:'om_good',msg_type:'text',content:'keep this',create_time:'2026-10-04T00:00:00Z',sender:{id:'ou_self'},mentions:['malformed']},
        {message_id:'om_image',msg_type:'post',body:{content:JSON.stringify({zh_cn:{title:'',content:[[{tag:'img'}]]}})},create_time:'2026-10-04T00:00:00Z',sender:{id:'ou_self'}},
        {message_id:'om_malformed',msg_type:'post',body:{content:repaired?JSON.stringify({zh_cn:{title:'',content:[[{tag:'text',text:'recovered'}]]}}):'{broken'},create_time:'2026-10-04T00:00:00Z',sender:{id:'ou_self'}},
        {message_id:'om_long',msg_type:'text',content:longText,create_time:'2026-10-04T00:00:00Z',sender:{id:'ou_self'}},
        {message_id:'om_oversized',msg_type:'text',content:oversizedText,create_time:'2026-10-04T00:00:00Z',sender:{id:'ou_self'}},
        {message_id:'om_invalid_sender',msg_type:'text',content:'skip',create_time:'2026-10-04T00:00:00Z',sender:'invalid'},
        {message_id:'om_invalid_time',msg_type:'text',content:'skip',create_time:1e30,sender:{id:'ou_self'}},
      ]:[],has_more:false}));
      return Promise.resolve('{}');
    }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}});
  let connector=make();
  try{
    await connector.open();await connector.listChats();await connector.configure(['oc_a'],true);
    await connector.sync();
    assert.equal(connector.snapshot().history_complete,true);
    assert.deepEqual(messages.map(message=>message.message_id),['om_good','om_long']);
    assert.equal(messages[1]!.raw_text,longText);
    assert.equal(messages[0]!.retention_until,'2026-11-17T00:00:00.000Z');
    assert.deepEqual(connector.snapshot().unsupported_messages,{missing_body:1,malformed_body:1,body_too_large:1,invalid_identity:1,invalid_time:1});
    await connector.close();connector=make();await connector.open();
    assert.deepEqual(connector.snapshot().unsupported_messages,{missing_body:1,malformed_body:1,body_too_large:1,invalid_identity:1,invalid_time:1});
    now=new Date('2026-10-18T00:02:00Z');await connector.sync();
    assert.deepEqual(connector.snapshot().unsupported_messages,{missing_body:1,malformed_body:1,body_too_large:1,invalid_identity:1,invalid_time:1});
    repaired=true;now=new Date('2026-10-18T00:04:00Z');await connector.sync();
    assert.deepEqual(connector.snapshot().unsupported_messages,{missing_body:1,body_too_large:1,invalid_identity:1,invalid_time:1});
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('chat discovery resumes after its page limit and restart before allowing selection', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-chat-pages-'));
  const statePath=join(directory,'state.json');
  const tokens:string[]=[];
  const make=()=>new FeishuConnector({bootstrapOnly:true,executable:'fixture',credentialRoot:directory,statePath,run: args=>{try{
    if(args[0]==='--version')return Promise.resolve('1.0.97');
    if(args[1]==='status')return Promise.resolve(JSON.stringify({appId:'fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}}));
    if(args[1]==='+chat-list'){
      const token=args.includes('--page-token')?args[args.indexOf('--page-token')+1]! : '';
      tokens.push(token);
      const page=token?Number(token.slice(5)):0;
      return Promise.resolve(JSON.stringify({chats:[{chat_id:`oc_${page}`}],has_more:page<20,page_token:`page-${page+1}`}));
    }
    return Promise.resolve('{}');
  }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}});
  let connector=make();
  try {
    await connector.open();
    const partial=await connector.listChats();
    assert.equal(partial.chat_discovery_complete,false);
    assert.equal(partial.chats.length,20);
    await assert.rejects(connector.configure(['oc_0'],true),/完整加载/);
    await connector.close();connector=make();await connector.open();
    assert.equal(connector.snapshot().chat_discovery_complete,false);
    const complete=await connector.listChats();
    assert.equal(tokens.at(-1),'page-20');
    assert.equal(complete.chat_discovery_complete,true);
    assert.equal(complete.chats.length,21);
    await connector.configure(['oc_20'],true);
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('chat discovery retries the failed page after restart', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-chat-retry-'));
  const statePath=join(directory,'state.json');
  let failed=false;
  const tokens:string[]=[];
  const make=()=>new FeishuConnector({bootstrapOnly:true,executable:'fixture',credentialRoot:directory,statePath,run: args=>{try{
    if(args[0]==='--version')return Promise.resolve('1.0.97');
    if(args[1]==='status')return Promise.resolve(JSON.stringify({appId:'fixture',identities:{user:{openId:'ou_self',status:'authenticated',scopes:FEISHU_SCOPES}}}));
    if(args[1]==='+chat-list'){
      const token=args.includes('--page-token')?args[args.indexOf('--page-token')+1]! : '';
      tokens.push(token);
      if(token==='next'&&!failed){failed=true;throw Error('temporary page failure');}
      return Promise.resolve(JSON.stringify({chats:[{chat_id:token?'oc_second':'oc_first',chat_mode:token?'topic':'p2p'}],has_more:!token,page_token:'next'}));
    }
    return Promise.resolve('{}');
  }catch(error){return Promise.reject(error instanceof Error ? error : new Error('Non-Error fixture failure',{cause:error}))}}});
  let connector=make();
  try {
    await connector.open();await assert.rejects(connector.listChats(),/temporary page failure/);
    assert.equal(connector.snapshot().chat_discovery_complete,false);
    await connector.close();connector=make();await connector.open();
    const result=await connector.listChats();
    assert.deepEqual(tokens,['','next','next']);
    assert.deepEqual(result.chats.map(chat=>chat.id),['oc_first','oc_second']);
    assert.deepEqual(result.chats.map(chat=>chat.kind),['p2p','group']);
    assert.equal(result.chat_discovery_complete,true);
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});


test('a fresh paused connector reopens before any capture scope has been configured',async()=>{
 const directory=await mkdtemp(join(tmpdir(),'nova-feishu-reopen-'))
 const make=()=>new FeishuConnector({bootstrapOnly:true,executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),run:()=>Promise.reject(Error('unconfigured'))})
 let connector=make()
 try{await connector.open();await connector.pause();await connector.close();connector=make();await connector.open();assert.equal(connector.snapshot().state,'error')}
 finally{await connector.close();await rm(directory,{recursive:true,force:true})}
})

test('cached Feishu status reads the snapshot without running the CLI', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-cached-'));
  const calls:string[][]=[];
  const connector=new FeishuConnector({bootstrapOnly:true,executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),run:(args)=>{
    calls.push(args);
    if(args[0]==='--version')return Promise.resolve('1.0.97');
    return Promise.resolve(JSON.stringify({appId:'cli_fixture',verified:true,identities:{user:{openId:'ou_fixture',status:'authenticated',tokenStatus:'valid',scope:FEISHU_SCOPES.join(' ')}}}));
  }});
  try {
    await connector.open();
    const before=calls.length;
    const cached=await connector.command('feishu.status',{cached:true});
    assert.equal(calls.length,before,'cached status must not spawn lark-cli');
    assert.equal(cached.configured,true);
    await connector.command('feishu.status');
    assert.equal(calls.length,before+1,'uncached status still verifies');
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('verified Feishu status is bounded and a failed check without a login returns a displayable snapshot', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-bounded-'));
  let mode:'ok'|'hang'|'offline'='ok';
  const connector=new FeishuConnector({bootstrapOnly:true,statusTimeoutMs:50,executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),run:(args,options)=>{
    if(args[0]==='--version')return Promise.resolve('1.0.97');
    if(mode==='offline')return Promise.reject(Error('Feishu CLI failed (1)'));
    if(mode==='hang')return new Promise((_,reject)=>{
      const timer=setTimeout(()=>reject(Error('fixture CLI timed out')),3000);
      options?.signal?.addEventListener('abort',()=>{clearTimeout(timer);reject(Error('Feishu operation cancelled'))},{once:true});
    });
    return Promise.resolve(JSON.stringify({appId:'cli_fixture',verified:true,identities:{user:{status:'missing'}}}));
  }});
  try {
    await connector.open();
    mode='hang';
    const started=Date.now();
    const hung=await connector.command('feishu.status');
    assert.ok(Date.now()-started<2000,'status verification must be cut off by its short timeout');
    assert.equal(hung.unverified,true);assert.match(hung.error!,/网络/);
    mode='offline';
    const offline=await connector.command('feishu.status');
    assert.equal(offline.unverified,true);
    assert.equal(offline.configured,true,'the known app binding stays visible');
    assert.equal((await connector.command('feishu.status',{cached:true})).unverified,true,'the cached view reflects the failed check');
    mode='ok';
    const recovered=await connector.command('feishu.status');
    assert.equal(recovered.unverified,undefined);assert.equal(recovered.error,undefined);
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});

// docs/specs/space-source-sync.md Phase 2: the phone's synced login.
function syncedFixture(directory:string,options:{cli?:(args:string[])=>string|undefined,owner?:()=>boolean,direct?:(args:string[])=>Promise<string>|string,now?:()=>Date,policy?:()=>FeishuSyncPolicy,estimate?:FeishuOptions['estimate']}={}){
  const cli:string[][]=[],direct:string[][]=[],ingested:FeishuMessage[]=[];
  const connector=new FeishuConnector({executable:'unused',credentialRoot:directory,statePath:join(directory,'state.json'),
    ingestBatch:async messages=>{ingested.push(...messages)},deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),
    processingGrant:(allowed,revision,scope_revision)=>({revision,scope_revision,extraction_provider:allowed?'mac-model':null,embedding_provider:null,conversation_providers:[]}),
    pullsHere:options.owner??(()=>true),...(options.now?{now:options.now}:{}),...(options.policy?{policy:options.policy}:{}),...(options.estimate?{estimate:options.estimate}:{}),
    // This computer's own CLI has no Feishu login.
    run:async args=>{cli.push(args);const own=options.cli?.(args);if(own!==undefined)return own;if(args[0]==='--version')return '1.0.97';if(args[1]==='status')return JSON.stringify({appId:'cli_mac',identities:{}});if(args[1]==='logout')return '{}';throw Error('cli must not be used: '+args.join(' '))},
    directRun:async args=>{direct.push(args);if(options.direct)return options.direct(args);
      if(args[0]==='--version')return '1.0.69 (direct)';
      if(args[1]==='status')return JSON.stringify({code:0,data:{appId:'cli_phone',identities:{user:{openId:'ou_self',tenantKey:'t1',name:'Me',scopes:FEISHU_DIRECT_SCOPES,status:'authenticated',tokenStatus:'valid',verified:true}}}});
      if(args[1]==='logout')return JSON.stringify({ok:true});
      if(args[1]==='+chat-list')return JSON.stringify({code:0,data:{items:[{chat_id:'oc_a',name:'A'},{chat_id:'oc_b',name:'B'}],has_more:false}});
      if(args[1]==='+chat-messages-list'){const chat=args[args.indexOf('--chat-id')+1]!;return JSON.stringify({code:0,data:{items:[{message_id:'om_'+chat,msg_type:'text',body:{content:JSON.stringify({text:'hi'})},create_time:String(Date.now()),sender:{id:'ou_other',id_type:'open_id',sender_type:'user'},chat_id:chat}],has_more:false}});}
      throw Error('unexpected '+args.join(' '));
    }});
  return {connector,cli,direct,ingested};
}

test('with the phone\'s login, signing in here is refused before anything pauses, and the view says to sign in on the phone', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-phone-login-'));
  const {connector,cli,direct}=syncedFixture(directory,{policy:()=>({enabled:true,history_days:14,organize:true})});
  try{
    await connector.open();
    await connector.adoptSynced({chats:['oc_a']});
    assert.equal(connector.snapshot().login_from_phone,true);
    const paused=connector.snapshot().state;
    for(const method of ['feishu.login','feishu.notification.login'])
      await assert.rejects(connector.command(method),(error:Error)=>error.message===FEISHU_LOGIN_ON_PHONE);
    assert.equal(connector.snapshot().state,paused,'a refused sign-in leaves reading as it was');
    assert.ok(![...cli,...direct].some(args=>args[0]==='auth'&&args[1]==='login'),'no login command runs');
    await connector.adoptSynced(null);
    assert.equal(connector.snapshot().login_from_phone,undefined,'without the phone\'s login this computer signs in itself');
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('a sign-in started here is dropped when the phone\'s login arrives, so finishing it asks to start again', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-pending-login-'));
  const {connector,direct}=syncedFixture(directory,{policy:()=>({enabled:true,history_days:14,organize:true}),
    cli:args=>args[0]==='auth'&&args[1]==='login'?JSON.stringify({verification_url:'https://accounts.feishu.cn/verify',device_code:'dc',expires_in:600}):undefined});
  try{
    await connector.open();
    assert.ok((await connector.beginLogin()).verification_url);
    await connector.adoptSynced({chats:['oc_a']});
    assert.equal(connector.snapshot().verification_url,undefined);
    await assert.rejects(connector.completeLogin(),/请重新开始飞书登录/);
    assert.ok(!direct.some(args=>args[0]==='auth'&&args[1]==='login'),'the phone\'s runner is never asked to sign in');
  } finally {await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('board feishu-scope-1213: switched off reads nothing; on reads two weeks without organizing; 「开始整理」 allows it', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-switch-'));
  let policy:FeishuSyncPolicy={enabled:false,history_days:14,organize:false};
  const clock=Date.parse('2026-12-13T08:00:00Z');
  const {connector,direct,ingested}=syncedFixture(directory,{now:()=>new Date(clock),policy:()=>policy,
    estimate:(pending,daily)=>({low:pending.messages,high:pending.messages*2,daily_low:daily.messages,daily_high:daily.messages,model:'m'})});
  const starts=()=>direct.filter(args=>args[1]==='+chat-messages-list').map(args=>args[args.indexOf('--start')+1]);
  try{
    await connector.open();
    await connector.adoptSynced({chats:['oc_a','oc_b']});
    assert.ok(connector.snapshot().account_id,'the login is kept');
    assert.equal(connector.snapshot().scope_configured,false);
    await connector.sync();
    assert.equal(starts().length,0,'nothing is read while off');
    assert.deepEqual(await connector.fetchWindow({since:new Date(clock-86_400_000).toISOString(),before:new Date(clock).toISOString()},1000),{status:'unavailable',code:'sync_off'});
    assert.equal(connector.snapshot().estimate,undefined);
    // On: two weeks are read, not organized.
    policy={...policy,enabled:true};
    await connector.adoptSynced({chats:['oc_a','oc_b']});
    assert.equal(connector.snapshot().processing_consent_required,true);
    // Everything chosen, then two weeks again before the first round: the backfill stops at the new start.
    policy={...policy,history_days:0};await connector.policyChanged();
    policy={...policy,history_days:14};await connector.policyChanged();
    await connector.sync();
    assert.ok(starts().includes(new Date(clock-14*86400_000).toISOString()));
    assert.ok(starts().every(start=>start!=='1970-01-01T00:00:00.000Z'));
    assert.ok(ingested.length>0&&ingested.every(message=>message.processing_consent?.extraction_provider!=='mac-model'));
    const estimate=connector.snapshot().estimate;
    assert.equal(estimate?.reading,connector.snapshot().reading,'an estimate still growing says so');
    assert.equal(estimate?.messages,ingested.length);assert.equal(estimate?.chats,2);assert.equal(estimate?.low,ingested.length);
    // The next round reads the minute before its start again: counted once, and the estimate is not rewritten.
    await connector.sync();
    assert.equal(connector.snapshot().estimate?.messages,estimate?.messages);assert.equal(connector.snapshot().estimate?.at,estimate?.at);
    // 「开始整理」: processing allowed with this computer's models; the estimate is settled.
    policy={...policy,organize:true};await connector.policyChanged();
    assert.equal(connector.snapshot().processing_consent_required,false);
    assert.equal(connector.snapshot().estimate,undefined);
    // Wider: each chat reads the stretch before what it holds.
    policy={...policy,history_days:30};await connector.policyChanged();
    assert.equal(connector.snapshot().reading,true);
    const before=starts().length;await connector.sync();
    assert.ok(starts().slice(before).includes(new Date(clock-30*86400_000).toISOString()));
    assert.equal(connector.snapshot().processing_consent_required,false,'widening keeps the organizing already allowed');
    // Off again: the next round reads nothing.
    policy={...policy,enabled:false};await connector.policyChanged();const after=starts().length;await connector.sync();
    assert.equal(starts().length,after);
    // History deleted (which pauses), then switched on again: reading resumes.
    await connector.deleteHistory();
    assert.equal(connector.snapshot().state,'paused');
    policy={...policy,enabled:true};await connector.policyChanged();
    assert.notEqual(connector.snapshot().state,'paused');
    await connector.sync();assert.ok(starts().length>after,'read again');
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('adoptSynced switches to the direct runner with its scopes and configures the chats with consent', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-synced-'));
  const {connector,cli,direct,ingested}=syncedFixture(directory);
  try{
    await connector.open();
    assert.equal(connector.snapshot().state,'unauthorized');
    await connector.adoptSynced({chats:['oc_a']});
    const view=connector.snapshot();
    // Without reactions:read the CLI's scope list would refuse this login.
    assert.equal(view.state,'ready');assert.equal(view.signed_in,true);assert.equal(view.processing_consent_required,false);
    assert.deepEqual(view.chats.filter(chat=>chat.selected).map(chat=>chat.id),['oc_a']);
    assert.equal(connector.pullingSynced,true);
    await connector.sync();
    assert.ok(ingested.length>0&&ingested.every(message=>message.chat_id==='oc_a'));
    assert.equal(ingested[0]!.processing_consent?.extraction_provider,'mac-model');
    assert.ok(direct.some(args=>args[1]==='+chat-messages-list'));
    assert.ok(cli.every(args=>args[0]==='--version'||args[1]==='status'),'the CLI is only probed before the synced login arrives');
    // The same selection again (a refreshed token) changes nothing.
    const before=direct.length;await connector.adoptSynced({chats:['oc_a']});
    assert.ok(direct.slice(before).every(args=>args[1]==='status'));
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('feishu.chats reads every-chat mode and its exclusions, and an older value as an explicit list', () => {
  assert.deepEqual(feishuSyncedChats({chats:['oc_a'],all_history:true}),{chats:['oc_a'],all_accessible:false,excluded:[]},'an older value still names its chats');
  assert.deepEqual(feishuSyncedChats({chats:['oc_a','oc_a'],all_accessible:true,excluded:['oc_b']}),{chats:['oc_a'],all_accessible:true,excluded:['oc_b']});
  assert.equal(feishuSyncedChats({chats:[],all_accessible:'yes'}),null);
  assert.equal(feishuSyncedChats({chats:[],excluded:['bad']}),null);
});

test('every accessible chat chosen on the phone: the computer that pulls takes up chats joined later, never excluded ones', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-synced-all-'));
  let chats=['oc_a','oc_b','oc_c'],clock=Date.parse('2026-12-13T08:00:00Z'),owner=true;
  const listed=()=>JSON.stringify({code:0,data:{items:chats.map(id=>({chat_id:id,name:id})),has_more:false}});
  const {connector,direct}=syncedFixture(directory,{owner:()=>owner,now:()=>new Date(clock),direct:args=>{
    if(args[1]==='+chat-list')return listed();
    if(args[1]==='+chat-messages-list')return JSON.stringify({code:0,data:{items:[],has_more:false}});
    if(args[1]==='status')return JSON.stringify({code:0,data:{appId:'cli_phone',identities:{user:{openId:'ou_self',tenantKey:'t1',name:'Me',scopes:FEISHU_DIRECT_SCOPES,status:'authenticated',tokenStatus:'valid',verified:true}}}});
    if(args[0]==='--version')return '1.0.69 (direct)';
    throw Error('unexpected '+args.join(' '));
  }});
  const selected=()=>connector.snapshot().chats.filter(chat=>chat.selected).map(chat=>chat.id).sort();
  try{
    await connector.open();
    const choice={chats:['oc_a'],all_accessible:true,excluded:['oc_b']};
    await connector.adoptSynced(choice);
    assert.deepEqual(selected(),['oc_a']);
    await connector.discoverSynced();
    assert.deepEqual(selected(),['oc_a','oc_c'],'found here, the removed one stays out');
    assert.equal(connector.snapshot().processing_consent_required,false);
    // A chat joined since: looked for at most every 15 minutes.
    chats=[...chats,'oc_d'];const before=direct.filter(args=>args[1]==='+chat-list').length;
    await connector.discoverSynced();
    assert.equal(direct.filter(args=>args[1]==='+chat-list').length,before);
    clock+=15*60_000;await connector.discoverSynced();
    assert.deepEqual(selected(),['oc_a','oc_c','oc_d']);
    // The phone sends its older list again: what was found here stays; what it now excludes goes.
    await connector.adoptSynced(choice);
    assert.deepEqual(selected(),['oc_a','oc_c','oc_d']);
    await connector.adoptSynced({...choice,excluded:['oc_b','oc_c']});
    assert.deepEqual(selected(),['oc_a','oc_d']);
    // Another device pulls: nothing is looked for here.
    owner=false;chats=[...chats,'oc_e'];clock+=15*60_000;await connector.discoverSynced();
    assert.deepEqual(selected(),['oc_a','oc_d']);
    // An explicit list (not every chat) is taken as it is.
    owner=true;await connector.adoptSynced({chats:['oc_a']});
    clock+=15*60_000;await connector.discoverSynced();
    assert.deepEqual(selected(),['oc_a']);
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('a login with no chat choice reads every chat: found here, and a background read looks again first', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-synced-default-'));
  let chats=['oc_a','oc_b'],clock=Date.parse('2026-12-13T08:00:00Z');
  const listed=()=>JSON.stringify({code:0,data:{items:chats.map(id=>({chat_id:id,name:id})),has_more:false}});
  const {connector,direct}=syncedFixture(directory,{owner:()=>true,now:()=>new Date(clock),direct:args=>{
    if(args[1]==='+chat-list')return listed();
    if(args[1]==='+chat-messages-list')return JSON.stringify({code:0,data:{items:[],has_more:false}});
    if(args[1]==='status')return JSON.stringify({code:0,data:{appId:'cli_phone',identities:{user:{openId:'ou_self',tenantKey:'t1',name:'Me',scopes:FEISHU_DIRECT_SCOPES,status:'authenticated',tokenStatus:'valid',verified:true}}}});
    if(args[0]==='--version')return '1.0.69 (direct)';
    throw Error('unexpected '+args.join(' '));
  }});
  const selected=()=>connector.snapshot().chats.filter(chat=>chat.selected).map(chat=>chat.id).sort();
  const window={since:new Date(clock-86_400_000).toISOString(),before:new Date(clock).toISOString()};
  try{
    await connector.open();
    // What the composition adopts for a login the phone chose no chats for.
    await connector.adoptSynced({chats:[],all_accessible:true,excluded:[]});
    // A scheduled (non-interactive) read finds the chats itself rather than answering no_chats_chosen.
    assert.notDeepEqual(await connector.fetchWindow(window,10_000),{status:'unavailable',code:'no_chats_chosen'});
    assert.deepEqual(selected(),['oc_a','oc_b']);
    // A chat joined since: a read within minutes does not list again; one a few minutes later does.
    chats=[...chats,'oc_c'];const before=direct.filter(args=>args[1]==='+chat-list').length;
    clock+=60_000;await connector.fetchWindow(window,10_000);
    assert.equal(direct.filter(args=>args[1]==='+chat-list').length,before);
    clock+=5*60_000;await connector.fetchWindow(window,10_000);
    assert.deepEqual(selected(),['oc_a','oc_b','oc_c']);
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('a synced login pulls only while this computer owns background work', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-synced-owner-'));
  let owner=false;
  const {connector,direct,ingested}=syncedFixture(directory,{owner:()=>owner});
  try{
    await connector.open();await connector.adoptSynced({chats:['oc_a','oc_b']});
    const before=direct.length;
    await connector.sync();
    assert.equal(direct.length,before,'a computer that does not own background work calls nothing');
    assert.equal(ingested.length,0);
    owner=true;await connector.sync();
    assert.ok(ingested.length>0);
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('a removed synced login disconnects locally and the CLI runner is back', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-synced-null-'));
  const {connector,cli,direct}=syncedFixture(directory);
  try{
    await connector.open();await connector.adoptSynced({chats:['oc_a']});
    await connector.adoptSynced(null);
    const view=connector.snapshot();
    assert.equal(view.state,'disconnected');assert.equal(view.signed_in,false);assert.equal(connector.pullingSynced,false);
    assert.ok(direct.some(args=>args[1]==='logout'),'forgetting is the direct runner\'s local logout, never a revoke');
    assert.ok(!cli.some(args=>args[1]==='logout'),'the computer\'s own CLI login is not touched');
    const count=cli.length;await connector.status();
    assert.equal(cli.length,count+1);assert.equal(cli.at(-1)![1],'status');
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('a synced login Feishu refused reads as expired; a network failure only fences', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-synced-reject-'));
  let mode:'ok'|'offline'|'expired'='ok';
  const {connector}=syncedFixture(directory,{direct:args=>{
    if(args[0]==='--version')return '1.0.69 (direct)';
    if(args[1]==='status'){
      if(mode==='offline')throw Error('feishu_network_unavailable');
      if(mode==='expired')return JSON.stringify({appId:'cli_phone',identities:{user:{openId:'',status:'expired',tokenStatus:'expired',verified:false}}});
      return JSON.stringify({appId:'cli_phone',identities:{user:{openId:'ou_self',scopes:FEISHU_DIRECT_SCOPES,status:'authenticated',tokenStatus:'valid',verified:true}}});
    }
    if(args[1]==='+chat-list')return JSON.stringify({items:[{chat_id:'oc_a'}],has_more:false});
    return '{}';
  }});
  try{
    await connector.open();await connector.adoptSynced({chats:['oc_a']});
    mode='offline';await connector.status();
    assert.equal(connector.snapshot().unverified,true);assert.equal(connector.snapshot().signed_in,true);
    mode='expired';await connector.status();
    const view=connector.snapshot();
    assert.equal(view.state,'unauthorized');assert.equal(view.auth_issue,'expired');assert.equal(connector.pullingSynced,false);
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('a synced login that lapsed keeps consent; chats the phone drops meanwhile are withdrawn at once', async () => {
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-synced-lapse-'));
  let expired=false;
  const {connector}=syncedFixture(directory,{policy:()=>({enabled:true,history_days:14,organize:true}),direct:args=>{
    if(args[0]==='--version')return '1.0.69 (direct)';
    if(args[1]==='status')return expired?JSON.stringify({appId:'cli_phone',identities:{user:{openId:'',status:'expired',tokenStatus:'expired',verified:false}}})
      :JSON.stringify({appId:'cli_phone',identities:{user:{openId:'ou_self',scopes:FEISHU_DIRECT_SCOPES,status:'authenticated',tokenStatus:'valid',verified:true}}});
    if(args[1]==='+chat-list')return JSON.stringify({items:[{chat_id:'oc_a'},{chat_id:'oc_b'}],has_more:false});
    return '{}';
  }});
  const consent=async()=>(JSON.parse(await readFile(join(directory,'state.json'),'utf8')) as {processingConsent?:{revision:number;extraction_provider:string|null}}).processingConsent;
  try{
    await connector.open();await connector.adoptSynced({chats:['oc_a','oc_b']});
    const granted=await consent();assert.equal(granted?.extraction_provider,'mac-model');
    expired=true;await connector.status();
    assert.equal(connector.snapshot().state,'unauthorized');assert.deepEqual(await consent(),granted,'a lapse is no withdrawal');
    // The phone signs in again with the same chats: organizing goes on under the same consent.
    expired=false;await connector.adoptSynced({chats:['oc_a','oc_b']});
    assert.equal(connector.snapshot().state,'ready');assert.deepEqual(await consent(),granted);
    // Lapsed again, and the phone drops a chat meanwhile: withdrawn now.
    expired=true;await connector.status();await connector.adoptSynced({chats:['oc_b']});
    assert.equal((await consent())?.extraction_provider,null);
    // Checked again while still lapsed: withdrawn once, not again on every retry.
    const withdrawn=await consent();await connector.status();await connector.adoptSynced({chats:['oc_b']});
    assert.deepEqual(await consent(),withdrawn);
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('the work reader admits a bot or app that mentions you, or any other bot in a private chat, in pages and details',async()=>{
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-work-bot-')),statePath=join(directory,'state.json');
  await writeFile(statePath,JSON.stringify({account:'account',openId:'ou_self',name:'Self',paused:false,connected:true,bot:false,selected:[],cursors:{},deliveries:{},actions:[],generation:1,sources:[]}));
  const now=Date.now(),chat={chat_id:'oc_group',name:'Group',kind:'group',last_active:null,selected:true} as const;
  const at=(id:string)=>[{key:'@_user_1',id,id_type:'open_id',name:'Someone'}];
  const row=(id:string,sender:Record<string,unknown>,mentions:unknown[])=>({message_id:id,chat_id:'oc_group',msg_type:'text',body:{content:JSON.stringify({text:'@_user_1 build failed'})},create_time:String(now),sender,mentions});
  const app={id:'cli_testbot',id_type:'app_id',sender_type:'app'};
  const connector=new FeishuConnector({bootstrapOnly:true,executable:'unused',credentialRoot:directory,statePath,run:async args=>{
    await Promise.resolve();
    if(args[0]==='api')return JSON.stringify({code:0,data:{items:[
      row('om_bot_mention',app,at('ou_self')),
      row('om_bot_other',app,at('ou_other')),
      row('om_bot_plain',app,[]),
      row('om_spoofed_app',{id:'ou_fake',id_type:'open_id',sender_type:'app'},at('ou_self')),
      row('om_system',{id:'',sender_type:'system'},at('ou_self')),
      row('om_person',{id:'ou_person',id_type:'open_id',sender_type:'user'},at('ou_self')),
    ],has_more:false}});
    if(args[1]==='+messages-mget')return JSON.stringify({messages:[
      {message_id:'om_bot_mention',chat_id:'oc_group',content:'@_user_1 build failed',sender:{id:'cli_testbot',sender_type:'app',name:'cli_testbot'},mentions:at('ou_self')},
      {message_id:'om_system',chat_id:'oc_group',content:'x',sender:{id:'',sender_type:'system'}},
    ]});
    throw Error('unexpected '+args.join(' '));
  }});
  try{
    const restore=Reflect.get(connector,'restore') as (()=>Promise<void>)|undefined;
    await restore!.call(connector);
    const identity={account:'account',self:'ou_self'},signal=new AbortController().signal;
    const {messages}=await connector.workReader.page(identity,chat,now-60_000,now+1000,null,signal);
    assert.deepEqual(messages.map(message=>[message.message_id,message.sender_type,message.mentions]),[
      ['om_bot_mention','app',[{id:'ou_self'}]],
      ['om_person','user',[{id:'ou_self'}]],
    ]);
    assert.equal(messages[0]!.content,'@你 build failed');
    const details=await connector.workReader.details!(identity,['om_bot_mention','om_system'],signal);
    assert.deepEqual(details,[{id:'om_bot_mention',chatId:'oc_group',senderId:'cli_testbot',senderName:'',content:'@你 build failed'}]);
    // In a private chat every other bot is read without a mention; our own sending app and an unknown own app are not.
    const p2p={...chat,chat_id:'oc_group',kind:'p2p'} as const;
    const own=await connector.workReader.page({...identity,app:'cli_testbot'},p2p,now-60_000,now+1000,null,signal);
    // Our own app only by mentioning you, as anywhere else; its unmentioned private messages are not work.
    assert.deepEqual(own.messages.map(message=>message.message_id),['om_bot_mention','om_person']);
    const other=await connector.workReader.page({...identity,app:'cli_own'},p2p,now-60_000,now+1000,null,signal);
    assert.deepEqual(other.messages.map(message=>[message.message_id,message.chat_type]),[['om_bot_mention','p2p'],['om_bot_other','p2p'],['om_bot_plain','p2p'],['om_person','p2p']]);
    const unknown=await connector.workReader.page(identity,p2p,now-60_000,now+1000,null,signal);
    assert.deepEqual(unknown.messages.map(message=>message.message_id),['om_bot_mention','om_person']);
  }finally{await connector.close();await rm(directory,{recursive:true,force:true});}
});

test('board feishu-scope-1213: organizing is priced a request at a time, so a tiered price still has an amount', () => {
  const estimate=feishuOrganizeEstimator('https://dashscope.aliyuncs.com/compatible-mode/v1','qwen-plus');
  const many=estimate({messages:2000,chars:60_000},{messages:0,chars:0}),one=estimate({messages:40,chars:1200},{messages:0,chars:0});
  assert.ok(many.low!==null&&many.high!==null,'priced');
  assert.ok(Math.abs(many.low!-one.low!*50)<=5,'2,000 messages cost fifty 40-message requests');
  assert.equal(estimate({messages:0,chars:0},{messages:0,chars:0}).daily_low,0);
});

test('chats chosen before their kind was kept learn it on the next sync, so a direct chat is marked direct',async()=>{
  const directory=await mkdtemp(join(tmpdir(),'nova-feishu-kinds-'));let kinds=false;const received:FeishuMessage[]=[]
  const make=()=>new FeishuConnector({executable:'fixture',credentialRoot:directory,statePath:join(directory,'state.json'),
    ingest:message=>{received.push(message);return Promise.resolve()},deleteSource:()=>Promise.resolve(),onAction:()=>Promise.resolve(),
    run:args=>{
      if(args[0]==='--version')return Promise.resolve('1.0.97')
      if(args[1]==='status')return Promise.resolve(JSON.stringify({appId:'cli_fixture',identities:{user:{openId:'ou_self',name:'王俊杰',status:'authenticated',scopes:FEISHU_SCOPES}}}))
      if(args[1]==='+chat-list')return Promise.resolve(JSON.stringify({chats:[{chat_id:'oc_dm',...(kinds?{chat_type:'p2p'}:{})}],has_more:false}))
      if(args[1]==='+chat-messages-list')return Promise.resolve(JSON.stringify({messages:[{message_id:'om_1',msg_type:'text',content:'我明天发你',create_time:new Date().toISOString(),sender:{id:'ou_other'},mentions:[]}],has_more:false}))
      return Promise.resolve('{}')
    }})
  let connector=make()
  try{
    // An older listing carried no kind; the chat is chosen anyway.
    await connector.open();await connector.listChats();await connector.configure(['oc_dm'],true);await connector.close()
    kinds=true;connector=make();await connector.open();await connector.sync()
    assert.equal(received.at(-1)?.chat_type,'p2p')
  }finally{await connector.close();await rm(directory,{recursive:true,force:true})}
})
