export {assistantNameIn} from './persona-file.mjs'
import {PERSONA_PRESETS,presetStyle,assistantNameIn,isDefaultAssistantName} from './persona-file.mjs'
import {currentLanguage} from './locale.mjs'
import {portraitFor} from './persona-stills.mjs'

/**
 * The runtime owns both names. The desktop profile only keeps a copy for the startup screen, where no snapshot exists yet.
 * Until that profile has loaded there is no avatar either, so nothing is shown rather than half an identity.
 * A persona template other than NearSide brings its own portrait (`portraits`, by template id): while no portrait of the
 * user's own is set it replaces the default one, and its animated loop replaces NearSide's idle loop.
 */
export function withRuntimeNames(value,controller,portraits={}){
 // An experience Space carries its own sample persona: the user's character never shows there.
 if(!value?.profile||!controller.ordinarySpace)return value
 const soul=controller.snapshot?.soul
 // The character picked on the first screen shows at once, before the runtime has it (or while it cannot connect);
 // once the runtime knows a character, the runtime decides. A portrait of the user's own always wins.
 // The pick is handed to the runtime once (namesMigrated); after that a runtime persona without a preset stays without one.
 const preset=!soul?value.profile.preset:typeof soul.preset==='string'&&soul.preset?soul.preset:value.profile.namesMigrated?undefined:value.profile.preset
 const own=soul?soul.avatar:value.profile.avatar
 const portrait=!own&&typeof preset==='string'&&preset!=='nova'&&Object.hasOwn(portraits,preset)?portraits[preset]:undefined
 // The still is the template's first frame under Reduce Motion; the loop stays the animated file.
 const shown=portrait?{...value,defaultAvatar:portraitFor(portrait),defaultLoop:portrait}:value
 if(!soul)return shown
 return {...shown,profile:{...value.profile,assistantName:assistantNameIn(soul.assistant_name),userName:controller.snapshot.settings?.user_name??''}}
}

/**
 * Copies runtime names into the desktop profile. Earlier versions saved a rename only there, so that name is offered to the
 * runtime once, and only while the runtime still has the default. A failure waits for the next connection or another name.
 */
export function createNameMirror({controller,save}){
 let busy=false,failed=null
 // Null outside the ordinary Space: an experience's names never reach the profile.
 // The character goes with the names, so the next start's portrait is the one this device (or another) chose last.
 const presetOf=soul=>typeof soul?.preset==='string'&&/^[a-z0-9][a-z0-9-]{0,39}$/.test(soul.preset)?soul.preset:''
 const current=()=>controller.ordinarySpace&&controller.snapshot?.soul?.assistant_name?{assistantName:controller.snapshot.soul.assistant_name,userName:controller.snapshot.settings?.user_name??'',preset:presetOf(controller.snapshot.soul)}:null
 const same=(a,b)=>a.assistantName===b.assistantName&&a.userName===b.userName&&(a.preset??'')===(b.preset??'')
 return {
  reconnected(){failed=null},
  async sync(value){
   const profile=value?.profile,seen=current()
   if(busy||!save||!profile||!seen||!controller.connected||!controller.presentationReady||(failed&&same(failed,seen)))return
   if(profile.namesMigrated&&same(profile,seen))return
   // A fresh profile is still meeting the assistant: its pick is applied once that screen saves it.
   if(!profile.namesMigrated&&!profile.meetSeen&&!profile.permissionsSeen)return
   const picked=!profile.namesMigrated&&isDefaultAssistantName(seen.assistantName)&&PERSONA_PRESETS.some(item=>item.id===profile.preset&&item.id!=='nova')
   const adopt=picked||(!profile.namesMigrated&&isDefaultAssistantName(seen.assistantName)&&!isDefaultAssistantName(profile.assistantName))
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
     names={...read,assistantName:isDefaultAssistantName(read.assistantName)?profile.assistantName:read.assistantName}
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
