import {generateKeyPairSync,randomBytes,sign,type KeyObject} from 'node:crypto';

/** A test hub's grant signing key pair (12-hub-spec §2.7). */
export const hub=generateKeyPairSync('ed25519');
export const subject=()=>randomBytes(32).toString('base64url');
/** A grant as the relay signs it. */
export function grant(claims:{sub?:string;iat?:number;exp?:number;v?:number}={},key:KeyObject=hub.privateKey):string {
 const now=Date.now();
 const body=Buffer.from(JSON.stringify({v:1,sub:subject(),iat:now,exp:now+600_000,...claims})).toString('base64url');
 return body+'.'+sign(null,Buffer.from('nova-push-grant-v1.'+body),key).toString('base64url');
}
