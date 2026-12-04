import {createPublicKey,verify,type KeyObject} from 'node:crypto';

/** Longest validity a hub may give a registration grant (12-hub-spec §2.7). */
export const MAX_GRANT_MS=15*60_000;
const SUBJECT=/^[A-Za-z0-9_-]{43}$/;

/** Every PEM public key in [text]: the deployment's trusted hub signing keys. Ed25519 only. */
export function parseHubKeys(text:string):KeyObject[] {
 const keys=(text.match(/-----BEGIN PUBLIC KEY-----[\s\S]+?-----END PUBLIC KEY-----/g)??[]).map(pem=>createPublicKey(pem));
 if(!keys.length||keys.some(key=>key.asymmetricKeyType!=='ed25519'))throw new Error('invalid_hub_keys');
 return keys;
}

/**
 * The opaque subject (a hash of Space and device) of a valid grant signed by one of [keys], or null. A grant is
 * `base64url(payload).base64url(signature)`; the signature covers `nova-push-grant-v1.` + the payload segment.
 */
export function verifyGrant(grant:unknown,keys:readonly KeyObject[],now:number):string|null {
 if(typeof grant!=='string'||grant.length>1024)return null;
 const [body,signature,...rest]=grant.split('.');
 if(!body||!signature||rest.length||!/^[\w-]+$/.test(body)||!/^[\w-]+$/.test(signature))return null;
 const message=Buffer.from('nova-push-grant-v1.'+body),sig=Buffer.from(signature,'base64url');
 if(!keys.some(key=>{try{return verify(null,message,key,sig)}catch{return false}}))return null;
 let claims:unknown;
 try{claims=JSON.parse(Buffer.from(body,'base64url').toString('utf8'))}catch{return null}
 if(!claims||typeof claims!=='object')return null;
 const {v,sub,iat,exp}=claims as Record<string,unknown>;
 if(v!==1||typeof sub!=='string'||!SUBJECT.test(sub)||!Number.isSafeInteger(iat)||!Number.isSafeInteger(exp))return null;
 const issued=iat as number,expires=exp as number;
 // A small clock skew between hub and gateway is tolerated on the issue time only.
 if(expires<=now||issued>now+60_000||expires<=issued||expires-issued>MAX_GRANT_MS)return null;
 return sub;
}
