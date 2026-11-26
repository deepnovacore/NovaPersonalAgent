/** SHA-256 of a data URL's bytes, as the runtime names a stored portrait. */
export async function avatarDigest(dataUrl){
 if(!dataUrl)return null
 const base64=dataUrl.slice(dataUrl.indexOf(',')+1),bytes=Uint8Array.from(atob(base64),char=>char.charCodeAt(0))
 return [...new Uint8Array(await crypto.subtle.digest('SHA-256',bytes))].map(byte=>byte.toString(16).padStart(2,'0')).join('')
}

/**
 * The runtime owns the persona's portrait so every device shows the same one; the desktop profile keeps a copy for the
 * startup screen, where no snapshot exists yet. A portrait chosen here before personas existed is offered to the runtime
 * once. A failure waits for the next connection or another portrait.
 */
export function createAvatarMirror({controller,adopt,digest=avatarDigest}){
 // Which runtime portrait last failed; a missing portrait (null) is a value of its own.
 const NONE=Symbol('none')
 let busy=false,failed=NONE
 const seen=()=>controller.ordinarySpace&&controller.snapshot?.soul?controller.snapshot.soul.avatar?.sha256??null:undefined
 return {
  reconnected(){failed=NONE},
  async sync(value){
   const profile=value?.profile,remote=seen()
   if(busy||!adopt||!profile||remote===undefined||!controller.connected||!controller.presentationReady||failed===remote)return
   busy=true
   try{
    const local=await digest(profile.avatar)
    if(local===remote){if(!profile.avatarMigrated)await adopt(profile.avatar,true);return}
    if(remote===null&&local!==null&&!profile.avatarMigrated){await controller.command('persona.avatar.set',{image:profile.avatar});await adopt(profile.avatar,true);return}
    if(remote===null){await adopt(null,true);return}
    const read=await controller.command('persona.avatar.get',{})
    if(read?.avatar?.sha256===remote&&read.avatar.image)await adopt(read.avatar.image,true)
    failed=NONE
   }catch{failed=remote}
   finally{busy=false}
  },
 }
}
