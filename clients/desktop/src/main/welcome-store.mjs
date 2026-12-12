import {readFile,writeFile,rename,mkdir,unlink} from 'node:fs/promises'
import {dirname} from 'node:path'
import {randomUUID} from 'node:crypto'
export const DEFAULT_WELCOME=Object.freeze({version:1,assistantName:'NearSide',userName:'',avatar:null,permissionsSeen:false,introduced:false,namesMigrated:false,avatarMigrated:false,meetSeen:false,preset:''})
export function validateWelcomePatch(patch){
 if(!patch||Object.getPrototypeOf(patch)!==Object.prototype)throw Error('invalid_profile')
 const result={}
 for(const [key,value]of Object.entries(patch)){
  if(['assistantName','userName'].includes(key)){
   if(typeof value!=='string'||value.trim().length>(key==='userName'?64:40)||/[\p{Cc}\p{Cf}]/u.test(value))throw Error('invalid_name')
   // The old default was the lowercase product name; it reads as the brand name now.
   result[key]=key==='assistantName'&&/^nova$/i.test(value.trim())?'NearSide':value.trim()||(key==='assistantName'?'NearSide':'')
  }else if(key==='avatar'){
   if(value!==null&&(typeof value!=='string'||value.length>WELCOME_AVATAR_MAX||!/^data:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$/.test(value)))throw Error('invalid_avatar')
   result[key]=value
  }else if(key==='preset'){
   // The character picked on the first screen, applied to the runtime once it is connected.
   if(typeof value!=='string'||!/^(?:|[a-z0-9][a-z0-9-]{0,39})$/.test(value))throw Error('invalid_profile');result[key]=value
  }else if(['permissionsSeen','introduced','namesMigrated','avatarMigrated','meetSeen'].includes(key)){
   if(typeof value!=='boolean')throw Error('invalid_profile');result[key]=value
  }else throw Error('invalid_profile')
 }
 return result
}
/** The portrait as a data URL; the file is read back with room for it plus the short fields. */
const WELCOME_AVATAR_MAX=2_100_000,WELCOME_FILE_MAX=WELCOME_AVATAR_MAX+16_384
/** A separate local preference file: no keychain access and no restart of ongoing tasks. */
export function createWelcomeStore(path){
 let queue=Promise.resolve()
 const read=async()=>{
  try{const raw=await readFile(path,'utf8');if(raw.length>WELCOME_FILE_MAX)throw Error('profile_too_large');const {version,...saved}=JSON.parse(raw);if(version!==1)throw Error('invalid_profile');return {...DEFAULT_WELCOME,...validateWelcomePatch(saved)}}
  catch(error){if(error.code==='ENOENT')return {...DEFAULT_WELCOME};throw error}
 }
 return {get:()=>queue.then(read),async update(patch){
  const validated=validateWelcomePatch(patch)
  const pending=queue.then(async()=>{
   const next={...await read(),...validated},temporary=path+'.'+randomUUID()+'.tmp'
   await mkdir(dirname(path),{recursive:true,mode:0o700})
   try{await writeFile(temporary,JSON.stringify(next),{mode:0o600,flag:'wx'});await rename(temporary,path)}finally{await unlink(temporary).catch(()=>{})}
   return next
  });queue=pending.catch(()=>{});return pending
 }}
}
