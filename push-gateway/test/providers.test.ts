import {test} from 'node:test';
import assert from 'node:assert/strict';
import {exportPKCS8,generateKeyPair,jwtVerify} from 'jose';
import {ApnsProvider,FcmProvider,WAKE_TTL_MS} from '../src/providers.js';
const message={token:'device-private-token',handle:'opaque'};
test('APNs sends a content-free background push with an ES256 provider JWT',async()=>{
 const pair=await generateKeyPair('ES256',{extractable:true});const privateKey=await exportPKCS8(pair.privateKey);let count=0;
 const p=new ApnsProvider({teamId:'team',keyId:'key',privateKey,topic:'example.nova'},async(origin,path,headers,body)=>{
  count++;assert.equal(origin,'https://api.sandbox.push.apple.com');assert.equal(path,'/3/device/device-private-token');
  const {payload,protectedHeader}=await jwtVerify(headers.authorization!.slice(7),pair.publicKey,{issuer:'team',algorithms:['ES256']});
  assert.equal(protectedHeader.kid,'key');assert.ok(payload.iat);
  assert.equal(headers['apns-push-type'],'background');assert.equal(headers['apns-priority'],'5');assert.equal(headers['apns-topic'],'example.nova');
  const expiration=Number(headers['apns-expiration']);assert.ok(expiration>Date.now()/1000+WAKE_TTL_MS/1000-10&&expiration<=Date.now()/1000+WAKE_TTL_MS/1000);
  assert.match(headers['apns-collapse-id']!,/^[a-f0-9]{32}$/);
  assert.deepEqual(JSON.parse(body),{aps:{'content-available':1}});
  return count===1?{status:410,reason:'Unregistered'}:{status:200,reason:''};
 });
 assert.equal((await p.send({...message,environment:'sandbox'})).status,'invalid_token');
 assert.equal((await p.send({...message,environment:'sandbox'})).status,'accepted');assert.equal(count,2);
});
test('APNs production endpoint and status mapping',async()=>{
 const pair=await generateKeyPair('ES256',{extractable:true});const privateKey=await exportPKCS8(pair.privateKey);
 const replies=[{status:400,reason:'BadDeviceToken'},{status:429,reason:''},{status:503,reason:''},{status:400,reason:'BadPriority'}];
 const p=new ApnsProvider({teamId:'team',keyId:'key',privateKey,topic:'example.nova'},async origin=>{assert.equal(origin,'https://api.push.apple.com');return replies.shift()!});
 const results=[];for(let i=0;i<4;i++)results.push(await p.send(message));
 assert.deepEqual(results.map(r=>r.status),['invalid_token','quota_exceeded','unknown','rejected']);
 // The provider's own code travels on for the log; an empty reason becomes the HTTP status.
 assert.deepEqual(results.map(r=>r.reason),['BadDeviceToken','http_429','http_503','BadPriority']);
});
test('FCM exchanges a service-account assertion then sends a data-only high-priority wake',async()=>{
 const pair=await generateKeyPair('RS256',{extractable:true});const privateKey=await exportPKCS8(pair.privateKey);let count=0;
 const request:typeof fetch=async(input,init)=>{
  count++;
  if(String(input)==='https://oauth2.googleapis.com/token'){
   const params=new URLSearchParams(String(init!.body));const {payload}=await jwtVerify(params.get('assertion')!,pair.publicKey,{issuer:'service@example.invalid',audience:'https://oauth2.googleapis.com/token',algorithms:['RS256']});
   assert.equal(payload.scope,'https://www.googleapis.com/auth/firebase.messaging');return new Response(JSON.stringify({access_token:'oauth-access',expires_in:3600}));
  }
  assert.equal(String(input),'https://fcm.googleapis.com/v1/projects/project/messages:send');
  assert.equal((init!.headers as Record<string,string>).authorization,'Bearer oauth-access');
  const body=JSON.parse(String(init!.body)) as {message:{token:string;data:unknown;notification?:unknown;android:{priority:string;ttl:string;collapse_key:string}}};
  assert.equal(body.message.token,'device-private-token');assert.deepEqual(body.message.data,{type:'wake'});assert.equal(body.message.notification,undefined);
  assert.equal(body.message.android.priority,'HIGH');assert.equal(body.message.android.ttl,`${WAKE_TTL_MS/1000}s`);assert.match(body.message.android.collapse_key,/^[a-f0-9]{32}$/);
  return new Response(JSON.stringify({error:{details:[{errorCode:'UNREGISTERED'}]}}),{status:404});
 };
 const p=new FcmProvider({projectId:'project',clientEmail:'service@example.invalid',privateKey},request);
 assert.deepEqual(await p.send(message),{status:'invalid_token',reason:'UNREGISTERED'});assert.equal((await p.send(message)).status,'invalid_token');assert.equal(count,3);
});
test('FCM never revokes a token on a bare HTTP 400',async()=>{
 const pair=await generateKeyPair('RS256',{extractable:true});const privateKey=await exportPKCS8(pair.privateKey);
 const p=new FcmProvider({projectId:'project',clientEmail:'service@example.invalid',privateKey},async input=>String(input).includes('oauth2')?new Response(JSON.stringify({access_token:'a'})):new Response('{}',{status:400}));
 assert.equal((await p.send(message)).status,'rejected');
});
test('FCM releases response bodies it does not read',async()=>{
 const pair=await generateKeyPair('RS256',{extractable:true});const privateKey=await exportPKCS8(pair.privateKey);let cancelled=0;
 const body=()=>new ReadableStream({cancel(){cancelled++;}});
 const replies=[new Response(body(),{status:500}),new Response(JSON.stringify({access_token:'a'})),new Response(body(),{status:200})];
 const p=new FcmProvider({projectId:'project',clientEmail:'service@example.invalid',privateKey},async()=>replies.shift()!);
 // A failed token exchange, then an accepted send: neither body is read, both are released.
 assert.equal((await p.send(message)).status,'rejected');
 assert.equal((await p.send(message)).status,'accepted');
 assert.equal(cancelled,2);
});
test('APNs transport keeps one HTTP/2 connection per origin',async()=>{
 const {createServer}=await import('node:http2');const {apnsHttp2}=await import('../src/providers.js');
 let sessions=0;const open:import('node:http2').ServerHttp2Session[]=[];const server=createServer();server.on('session',s=>{sessions++;open.push(s);});
 server.on('stream',(stream,headers)=>{stream.respond({':status':headers[':path']==='/3/device/bad'?410:200});stream.end(headers[':path']==='/3/device/bad'?'{"reason":"Unregistered"}':'');});
 await new Promise<void>(resolve=>server.listen(0,'127.0.0.1',resolve));
 const origin=`http://127.0.0.1:${(server.address() as {port:number}).port}`;
 try{
  assert.deepEqual(await apnsHttp2(origin,'/3/device/a',{},'{}'),{status:200,reason:''});
  assert.deepEqual(await apnsHttp2(origin,'/3/device/bad',{},'{}'),{status:410,reason:'Unregistered'});
  await Promise.all([1,2,3].map(()=>apnsHttp2(origin,'/3/device/a',{},'{}')));
  assert.equal(sessions,1);
 }finally{
  // The client keeps its connection, as APNs asks; close it from this end so the test process can exit.
  for(const s of open)s.destroy();
  await new Promise<void>(resolve=>server.close(()=>resolve()));
 }
});
test('a notice is a visible APNs alert with mutable-content and a generic fallback; collapse follows the tag',async()=>{
 const pair=await generateKeyPair('ES256',{extractable:true});const privateKey=await exportPKCS8(pair.privateKey);const seen:{headers:Record<string,string>;body:Record<string,unknown>}[]=[];
 const p=new ApnsProvider({teamId:'team',keyId:'key',privateKey,topic:'example.nova'},async(_origin,_path,headers,body)=>{seen.push({headers,body:JSON.parse(body)});return {status:200,reason:''}});
 await p.send({...message,notice:{ciphertext:'jwe',tag:'a'}});await p.send({...message,notice:{ciphertext:'jwe',tag:'b'}});await p.send(message);
 assert.equal(seen[0]!.headers['apns-push-type'],'alert');assert.equal(seen[0]!.headers['apns-priority'],'10');
 assert.deepEqual(seen[0]!.body,{aps:{alert:{title:'NearSide',body:'Open NearSide to view new updates.'},'mutable-content':1,sound:'default'},handle:'opaque',ciphertext:'jwe',tag:'a'});
 assert.notEqual(seen[0]!.headers['apns-collapse-id'],seen[1]!.headers['apns-collapse-id']);assert.notEqual(seen[0]!.headers['apns-collapse-id'],seen[2]!.headers['apns-collapse-id']);
 assert.equal(seen[2]!.headers['apns-push-type'],'background');
});
test('a notice is an FCM data message carrying the handle and ciphertext',async()=>{
 const pair=await generateKeyPair('RS256',{extractable:true});const privateKey=await exportPKCS8(pair.privateKey);let data:unknown;
 const p=new FcmProvider({projectId:'project',clientEmail:'service@example.invalid',privateKey},async(input,init)=>{if(String(input).includes('oauth2'))return new Response(JSON.stringify({access_token:'a'}));data=(JSON.parse(String(init!.body)) as {message:{data:unknown}}).message.data;return new Response('{}')});
 assert.equal((await p.send({...message,notice:{ciphertext:'jwe',tag:'t'}})).status,'accepted');
 assert.deepEqual(data,{type:'notice',handle:'opaque',ciphertext:'jwe',tag:'t'});
});
