/**
 * The runtime owns both names. The desktop profile only keeps a copy for the startup screen, where no snapshot exists yet.
 */
export function withRuntimeNames(value,controller){
 const snapshot=controller.ordinarySpace?controller.snapshot:null
 if(!snapshot?.soul)return value
 return {...value,profile:{...value?.profile,assistantName:snapshot.soul.assistant_name||'Nova',userName:snapshot.settings?.user_name??''}}
}

/**
 * Copies runtime names into the desktop profile. Earlier versions saved a rename only there, so that name is offered to the
 * runtime once, and only while the runtime still has the default. A failure waits for the next connection.
 */
export function createNameMirror({controller,save}){
 let busy=false,failed=false
 return {
  reconnected(){failed=false},
  async sync(value){
   const profile=value?.profile,soul=controller.snapshot?.soul
   if(busy||failed||!save||!profile||!soul?.assistant_name||!controller.ordinarySpace||!controller.connected||!controller.presentationReady)return
   const current=()=>({assistantName:controller.snapshot.soul.assistant_name,userName:controller.snapshot.settings?.user_name??''})
   let names=current()
   const adopt=!profile.namesMigrated&&soul.assistant_name==='Nova'&&profile.assistantName!=='Nova'
   if(profile.namesMigrated&&profile.assistantName===names.assistantName&&profile.userName===names.userName)return
   busy=true
   try{
    // The runtime answers with the name it kept: one chosen since on another device stays.
    if(adopt){const kept=await controller.command('identity.configure',{assistant_name:profile.assistantName,if_default:true});names={...current(),assistantName:kept?.assistant_name??profile.assistantName}}
    const before=current()
    await save({...names,namesMigrated:true})
    // Refreshes are ignored while busy, so a snapshot that arrived during the save is written here.
    while(controller.ordinarySpace&&controller.snapshot?.soul){
     const next=current()
     if(next.assistantName===before.assistantName&&next.userName===before.userName)break
     names=next;Object.assign(before,next);await save({...names,namesMigrated:true})
    }
   }catch{failed=true}
   finally{busy=false}
  },
 }
}
