import test from 'node:test';
import assert from 'node:assert/strict';
import {createConnection,type Socket} from 'node:net';
import {RelayServer} from '../src/server.js';

const base={securityPath:':memory:',spaceLogPath:':memory:',bootstrapToken:'operator-only-bootstrap-secret'};
// Any authenticated route: without a session it answers 401, which shows the request passed admission.
const guarded='/v1/logs/ledger/status';

test('network service refuses public plaintext binding by default', () => {
  assert.throws(() => new RelayServer({...base,bind:'0.0.0.0'}), /tls_required/);
});

test('retired client-mode routes are gone', async () => {
  const service=new RelayServer(base);const url=await service.listen();
  try {
    for (const [method,path] of <[string,string][]>[['GET','/v1/mailbox'],['POST','/v1/spaces'],['POST','/v1/pairing/requests'],['GET','/v1/devices'],['POST','/v1/media/sessions'],['GET','/v1/presence']]) {
      const response=await fetch(`${url}${path}`,{method,headers:{'content-type':'application/json'},...(method==='POST'?{body:'{}'}:{})});
      assert.ok([401,404].includes(response.status),`${method} ${path}: ${response.status}`);
    }
  } finally {await service.close();}
});

test('HTTP limits reject oversized bodies and cap bootstrap abuse',async()=> {
  const service=new RelayServer({...base,maxBodyBytes:8192,bootstrapPerMinute:5});const url=await service.listen();
  try {
    const large=await fetch(`${url}/v1/auth/challenge`,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({data:'x'.repeat(9000)})});
    assert.equal(large.status,413);
    let response:Response|undefined;
    for(let i=0;i<5;i++) response=await fetch(`${url}/v1/auth/challenge`,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({space:'space',device:'device'})});
    assert.equal(response?.status,429);
  } finally {await service.close();}
});

test('rate-limited answers say when to come back',async()=> {
  const service=new RelayServer({...base,bootstrapPerMinute:1});const url=await service.listen();
  try {
    const challenge=()=>fetch(`${url}/v1/auth/challenge`,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({space:'space',device:'device'})});
    assert.notEqual((await challenge()).status,429);
    const limited=await challenge();
    assert.equal(limited.status,429);
    assert.deepEqual(await limited.json(),{error:'rate_limited'});
    const wait=Number(limited.headers.get('retry-after'));
    assert.ok(Number.isInteger(wait) && wait>=1 && wait<=60,`retry-after ${wait}`);
    // Other refusals carry no Retry-After.
    assert.equal((await fetch(`${url}${guarded}`)).headers.get('retry-after'),null);
  } finally {await service.close();}
});

test('default bootstrap budget lets a household add several devices and retry',async()=> {
  // One home address: a desktop, a headless server and two phones log in (two requests each), two pairing
  // requests, two admissions, then every step tried again once after a failure: 2×(8+2+2) = 24, with headroom.
  const service=new RelayServer(base);const url=await service.listen();
  try {
    for(let i=0;i<100;i++) {
      const response=await fetch(`${url}/v1/auth/challenge`,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({space:'space',device:`device-${i}`})});
      assert.notEqual(response.status,429,`request ${i+1}`);
    }
  } finally {await service.close();}
});

test('global request budget applies independently of source and service closes before listening',async()=> {
  const service=new RelayServer({...base,globalRequestsPerMinute:1});const url=await service.listen();
  try {assert.equal((await fetch(`${url}${guarded}`)).status,401);assert.equal((await fetch(`${url}${guarded}`)).status,429);}
  finally {await service.close();}
  const unopened=new RelayServer(base);
  await unopened.close();
});

test('raw TCP source connection cap bounds unauthenticated sockets',async()=> {
  const service=new RelayServer({...base,maxConnectionsPerIp:2});
  const url=new URL(await service.listen());const sockets:Socket[]=[];
  try {
    for(let i=0;i<2;i++) {
      const socket=createConnection({host:'127.0.0.1',port:Number(url.port)});sockets.push(socket);
      await new Promise<void>((resolve,reject)=>{socket.once('connect',resolve);socket.once('error',reject);});
    }
    const third=createConnection({host:'127.0.0.1',port:Number(url.port)});sockets.push(third);
    await new Promise<void>((resolve,reject)=>{third.once('close',()=>resolve());third.once('error',reject);setTimeout(()=>reject(new Error('source connection cap not enforced')),1000).unref();});
  } finally {for(const socket of sockets)socket.destroy();await service.close();}
});

test('trusted reverse proxy separates real source budgets while forged prefixes cannot evade them',async()=>{
 const service=new RelayServer({...base,trustedProxyAddresses:['127.0.0.1'],requestsPerMinute:1});const url=await service.listen();
 try{
  const request=(xff:string)=>fetch(`${url}${guarded}`,{headers:{'x-forwarded-for':xff}});
  assert.equal((await request('192.0.2.1')).status,401);
  assert.equal((await request('192.0.2.2')).status,401);
  assert.equal((await request('198.51.100.4, 192.0.2.1')).status,429);
  assert.equal((await request('192.0.2.3, malformed')).status,400);
 }finally{await service.close();}
});

test('untrusted direct callers cannot choose their rate bucket through forwarding headers',async()=>{
 const service=new RelayServer({...base,requestsPerMinute:1});const url=await service.listen();
 try{
  assert.equal((await fetch(`${url}${guarded}`,{headers:{'x-forwarded-for':'192.0.2.1'}})).status,401);
  assert.equal((await fetch(`${url}${guarded}`,{headers:{'x-forwarded-for':'192.0.2.2'}})).status,429);
 }finally{await service.close();}
});
