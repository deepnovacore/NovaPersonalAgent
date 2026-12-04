import assert from 'node:assert/strict';
import {test} from 'node:test';
import {mkdtempSync,rmSync,statSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {compactDecrypt,importJWK} from 'jose';
import {generateDeviceIdentity,encryptBody,decryptBody,wrapContentKey,unwrapContentKey,
 saveDeviceIdentity,loadDeviceIdentity,generateContentKey,verifyEnvelope} from '../src/crypto.js';

async function fixture() {
 const dir=mkdtempSync(join(tmpdir(),'nova-security-'));
 const host=await generateDeviceIdentity();const client=await generateDeviceIdentity();
 return {dir,host,client,close(){rmSync(dir,{recursive:true,force:true});}};
}
test('persistent key identity and JOSE ciphertext interoperate with jose and bind metadata',async()=>{
 const f=await fixture();try{
  const file=join(f.dir,'identity.json');saveDeviceIdentity(file,f.host);assert.deepEqual(loadDeviceIdentity(file),f.host);if(process.platform!=='win32')assert.equal(statSync(file).mode & 0o777,0o600);
  const key=generateContentKey();const body=await encryptBody({private:'secret'},key);
  assert.deepEqual(await decryptBody(body,key),{private:'secret'});
  const raw=Buffer.from(body,'base64').toString('utf8');const independent=await compactDecrypt(raw,key,{keyManagementAlgorithms:['dir'],contentEncryptionAlgorithms:['A256GCM']});assert.equal(Buffer.from(independent.plaintext).toString(),'{"private":"secret"}');
  await assert.rejects(()=>decryptBody(body,generateContentKey()));
  const payload={v:1 as const,space:'space',epoch:2,recipient:f.client.device,key:Buffer.from(key).toString('base64url')};
  const wrapped=await wrapContentKey(payload,f.client.encryptionPublicKey);assert.deepEqual(await unwrapContentKey(wrapped,f.client.encryptionPrivateKey),payload);
  const decoded=await compactDecrypt(wrapped,await importJWK(f.client.encryptionPrivateKey,'ECDH-ES+A256KW'));assert.equal(JSON.parse(Buffer.from(decoded.plaintext).toString()).epoch,2);
 }finally{f.close();}
});
test('fixed JOSE vector verifies across independent endpoint keys',async()=>{
 const {joseFixture:f}=await import('./fixtures/jose-v1.js');
 const key=Buffer.from(f.key,'base64url');verifyEnvelope(f.envelope,f.host.signingPublicKey);
 assert.deepEqual(await decryptBody(f.envelope.body,key),f.plaintext);
 verifyEnvelope(f.keyEnvelope,f.host.signingPublicKey);
 assert.deepEqual(await unwrapContentKey(f.wrapped,f.client.encryptionPrivateKey),f.keyDelivery);
});
test('bad key-delivery context and malformed identities are rejected before persistence',async()=>{
 const f=await fixture();try{
  const bad={v:1 as const,space:'',epoch:0,recipient:'',key:'short'};
  await assert.rejects(()=>wrapContentKey(bad,f.client.encryptionPublicKey),/invalid_key_delivery/);
  assert.throws(()=>saveDeviceIdentity(join(f.dir,'bad.json'),{...f.host,device:'invalid id'}),/invalid/);
  assert.throws(()=>saveDeviceIdentity(join(f.dir,'bad.json'),{...f.host,signingPrivateKey:f.client.signingPrivateKey}),/invalid_identity/);
 }finally{f.close();}
});
