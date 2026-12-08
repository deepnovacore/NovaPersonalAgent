export {assistantNameIn} from './persona-file.mjs'
import {PERSONA_PRESETS,presetStyle} from './persona-file.mjs'
import {currentLanguage} from './locale.mjs'
import {portraitFor} from './persona-stills.mjs'

/**
 * The runtime owns both names. The desktop profile only keeps a copy for the startup screen, where no snapshot exists yet.
 * Until that profile has loaded there is no avatar either, so nothing is shown rather than half an identity.
 * A persona template other than Nova brings its own portrait (`portraits`, by template id): while no portrait of the
 * user's own is set it replaces the default one, and its animated loop replaces Nova's idle loop.
 */
export function withRuntimeNames(value,controller,portraits={}){
 const snapshot=controller.ordinarySpace?controller.snapshot:null
 if(!value?.profile||!snapshot?.soul)return value
 const soul=snapshot.soul,portrait=!soul.avatar&&typeof soul.preset==='string'&&soul.preset!=='nova'&&Object.hasOwn(portraits,soul.preset)?portraits[soul.preset]:undefined
 // The still is the template's first frame under Reduce Motion; the loop stays the animated file.
 return {...value,...(portrait?{defaultAvatar:portraitFor(portrait),defaultLoop:portrait}:{}),profile:{...value.profile,assistantName:soul.assistant_name||'Nova',userName:snapshot.settings?.user_name??''}}
}

/**
 * Copies runtime names into the desktop profile. Earlier versions saved a rename only there, so that name is offered to the
 * runtime once, and only while the runtime still has the default. A failure waits for the next connection or another name.
 */
export function createNameMirror({controller,save}){
 let busy=false,failed=null
 // Null outside the ordinary Space: an experience's names never reach the profile.
 const current=()=>controller.ordinarySpace&&controller.snapshot?.soul?.assistant_name?{assistantName:controller.snapshot.soul.assistant_name,userName:controller.snapshot.settings?.user_name??''}:null
 const same=(a,b)=>a.assistantName===b.assistantName&&a.userName===b.userName
 return {
  reconnected(){failed=null},
  async sync(value){
   const profile=value?.profile,seen=current()
   if(busy||!save||!profile||!seen||!controller.connected||!controller.presentationReady||(failed&&same(failed,seen)))return
   if(profile.namesMigrated&&same(profile,seen))return
   // A fresh profile is still meeting the assistant: its pick is applied once that screen saves it.
   if(!profile.namesMigrated&&!profile.meetSeen&&!profile.permissionsSeen)return
   const picked=!profile.namesMigrated&&seen.assistantName==='Nova'&&PERSONA_PRESETS.some(item=>item.id===profile.preset&&item.id!=='nova')
   const adopt=picked||(!profile.namesMigrated&&seen.assistantName==='Nova'&&profile.assistantName!=='Nova')
   let read=seen
   busy=true
   try{
    let names=seen
    // A character picked on the first screen (before the runtime could take it) becomes the persona once, while the
    // runtime still has the untouched default; a persona chosen since on another device stays.
    const preset=PERSONA_PRESETS.find(item=>item.id===profile.preset&&item.id!=='nova'),soul=controller.snapshot?.soul
    if(adopt&&preset&&!soul?.preset&&!soul?.role){
     const language=currentLanguage()==='en'?'en':'zh-CN'
     await controller.command('persona.apply',{assistant_name:profile.assistantName,style:presetStyle(preset,language),preset:preset.id,expected_version:soul?.version})
     read=current()??seen
     names={...read,assistantName:read.assistantName==='Nova'?profile.assistantName:read.assistantName}
    }else if(adopt){
     // The runtime answers with the name it kept: one chosen since on another device stays.
     const kept=await controller.command('identity.configure',{assistant_name:profile.assistantName,if_default:true})
     read=current()??seen
     names={...read,assistantName:kept?.assistant_name??profile.assistantName}
    }
    await save({...names,namesMigrated:true})
    // Refreshes are ignored while busy, so a snapshot that arrived during the save is written here.
    for(let next=current();next&&!same(next,read);next=current()){read=next;await save({...next,namesMigrated:true})}
    failed=null
   }catch{failed=read}
   finally{busy=false}
  },
 }
}
