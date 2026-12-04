import {test} from 'node:test';
import assert from 'node:assert/strict';
import {EventEmitter} from 'node:events';
import type {IncomingMessage,ServerResponse} from 'node:http';
import {GatewayHttpGuard,gatewaySource} from '../src/http-policy.js';
function request(peer:string,forwarded?:string,url='/v1/registrations') {return {socket:{remoteAddress:peer},headers:forwarded?{'x-forwarded-for':forwarded}:{},method:'POST',url} as IncomingMessage;}
const response=()=>new EventEmitter() as ServerResponse;
test('gateway ignores spoofed forwarding unless immediate peer is explicitly trusted',()=>{
 assert.equal(gatewaySource(request('192.0.2.1','198.51.100.2'),new Set()),'192.0.2.1');
 const trusted=new Set(['127.0.0.1']);
 assert.equal(gatewaySource(request('::ffff:127.0.0.1','198.51.100.2'),trusted),'198.51.100.2');
 assert.equal(gatewaySource(request('127.0.0.1','203.0.113.10, 198.51.100.2'),trusted),'198.51.100.2');
 assert.throws(()=>gatewaySource(request('127.0.0.1','not-an-ip'),trusted),/invalid_source_address/);
});
test('registration limits precede body work and are isolated behind trusted proxy; release is idempotent',()=>{
 let now=100_000;const guard=new GatewayHttpGuard({trustedProxyAddresses:['127.0.0.1'],registrationsPerMinute:1,maxConcurrent:1,now:()=>now});
 const first=response();guard.check(request('127.0.0.1','192.0.2.1'),first);
 assert.throws(()=>guard.check(request('127.0.0.1','192.0.2.2'),response()),/concurrency_limit/);
 first.emit('finish');first.emit('close');
 assert.throws(()=>guard.check(request('127.0.0.1','192.0.2.1'),response()),/registration_rate_limit/);
 now+=60_000;const next=response();guard.check(request('127.0.0.1','192.0.2.2'),next);next.emit('finish');
});
test('a hub\'s wakes are not limited per source, only globally',()=>{
 const guard=new GatewayHttpGuard({requestsPerMinute:1,maxConcurrentPerSource:1,maxConcurrent:3});
 const open=[0,1,2].map(()=>{const r=response();guard.check(request('192.0.2.9',undefined,'/v1/wake'),r);return r});
 assert.throws(()=>guard.check(request('192.0.2.9',undefined,'/v1/wake'),response()),/concurrency_limit/);
 for(const r of open)r.emit('close');
 guard.check(request('192.0.2.9',undefined,'/v1/registrations'),response());
 assert.throws(()=>guard.check(request('192.0.2.9',undefined,'/v1/registrations'),response()),/request_limit/);
});
test('hub keys: only Ed25519 PEM public keys are trusted',async()=>{
 const {parseHubKeys}=await import('../src/grant.js');const {generateKeyPairSync}=await import('node:crypto');
 const pem=(t:'ed25519'|'ec')=>(t==='ec'?generateKeyPairSync('ec',{namedCurve:'P-256'}):generateKeyPairSync('ed25519')).publicKey.export({type:'spki',format:'pem'}).toString();
 assert.equal(parseHubKeys(pem('ed25519')+'\n'+pem('ed25519')).length,2);
 assert.throws(()=>parseHubKeys(''),/invalid_hub_keys/);
 assert.throws(()=>parseHubKeys(pem('ec')),/invalid_hub_keys/);
});
