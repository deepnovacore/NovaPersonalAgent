// The accent family, the same six as mobile `NovaTint` (clients/flutter/lib/ui/theme.dart). It is a per-machine look,
// not a host setting: it lives in localStorage like the display preferences, every window applies it to its document root
// (`data-nova-tint`, whose `--nova-accent*` values are in react/theme.css), and an open window follows a change made in
// another through the `storage` event or, in the window that wrote it, a CustomEvent.
//
// Until someone picks a colour in Settings › appearance the accent follows the persona template: choosing 芽芽 turns the
// accent green, choosing NearSide turns it back to NearSide blue. Picking a colour by hand stops that; `followPersonaAccent`
// starts it again.
export const ACCENT_STORAGE_KEY='nova.accent'
export const ACCENT_CHANGE_EVENT='nova-accent-tint'
export const DEFAULT_TINT='nova'

/** Light and dark values per tint: accent, pressed, wash (selected rows, the user's bubble) and ink (accent text on wash). */
export const NOVA_TINTS=Object.freeze([
 {id:'nova',name:{'zh-CN':'NearSide 蓝','en':'NearSide blue'},light:{accent:'#2f62de',pressed:'#2251c6',wash:'#e4edfe',ink:'#1f4fc4'},dark:{accent:'#6b9cff',pressed:'#8fb3ff',wash:'rgba(107,156,255,.16)',ink:'#a9c4ff'}},
 {id:'sprig',name:{'zh-CN':'芽芽绿','en':'Sprig green'},light:{accent:'#4f7a55',pressed:'#42684a',wash:'#e9f0ea',ink:'#3d6043'},dark:{accent:'#8fbf96',pressed:'#aed3b3',wash:'rgba(143,191,150,.16)',ink:'#b8dcbd'}},
 {id:'mallow',name:{'zh-CN':'棉棉紫','en':'Mallow violet'},light:{accent:'#6e679e',pressed:'#5d578a',wash:'#ecebf4',ink:'#575080'},dark:{accent:'#a9a3d9',pressed:'#c2bde6',wash:'rgba(169,163,217,.16)',ink:'#cbc7ee'}},
 {id:'pip',name:{'zh-CN':'啾啾赭','en':'Pip ochre'},light:{accent:'#96612f',pressed:'#82532a',wash:'#f4ede6',ink:'#7a4f27'},dark:{accent:'#d6a370',pressed:'#e3bc93',wash:'rgba(214,163,112,.16)',ink:'#ecc9a3'}},
 {id:'rose',name:{'zh-CN':'豆沙粉','en':'Dusty rose'},light:{accent:'#a35a73',pressed:'#8c4c62',wash:'#f4eaee',ink:'#834659'},dark:{accent:'#dc97ae',pressed:'#e8b4c6',wash:'rgba(220,151,174,.16)',ink:'#f0c3d2'}},
 {id:'slate',name:{'zh-CN':'墨灰','en':'Slate'},light:{accent:'#4d5560',pressed:'#3f4650',wash:'#eceef1',ink:'#3b424b'},dark:{accent:'#aab3be',pressed:'#c3cad3',wash:'rgba(170,179,190,.16)',ink:'#ccd3dc'}},
].map(tint=>Object.freeze({...tint,name:Object.freeze(tint.name),light:Object.freeze(tint.light),dark:Object.freeze(tint.dark)})))
const IDS=new Set(NOVA_TINTS.map(tint=>tint.id))
/** The persona templates that bring their own colour; any other template or a custom persona keeps the current accent. */
const PRESET_TINTS=Object.freeze({nova:'nova',sprig:'sprig',mallow:'mallow',pip:'pip'})

export const tintName=(id,language)=>{const tint=NOVA_TINTS.find(item=>item.id===id);return tint?tint.name[language]??tint.name['zh-CN']:id}
export const tintForPreset=presetId=>PRESET_TINTS[presetId]??null

/** `{tint, follow}`: an unknown or damaged value reads as NearSide blue following the persona. */
export function normalizeAccent(raw){
 const source=raw&&typeof raw==='object'&&!Array.isArray(raw)?raw:{}
 return {tint:IDS.has(source.tint)?source.tint:DEFAULT_TINT,follow:source.follow!==false}
}
function defaultStorage(){try{return globalThis.localStorage??null}catch{return null}}
export function readAccent(storage=defaultStorage()){
 let parsed=null
 try{parsed=JSON.parse(storage?.getItem?.(ACCENT_STORAGE_KEY)??'null')}catch{parsed=null}
 return normalizeAccent(parsed)
}
function write(value,{storage=defaultStorage(),target=globalThis}={}){
 const next=normalizeAccent(value)
 try{storage?.setItem?.(ACCENT_STORAGE_KEY,JSON.stringify(next))}catch{/* the window still shows the choice until it closes */}
 applyAccentTint(next.tint,target?.document)
 const Ctor=target?.CustomEvent??globalThis.CustomEvent
 if(typeof target?.dispatchEvent==='function'&&typeof Ctor==='function')target.dispatchEvent(new Ctor(ACCENT_CHANGE_EVENT,{detail:next}))
 return next
}
/** A colour picked by hand in Settings › appearance; the accent stops following the persona. */
export const setAccentTint=(id,options)=>write({tint:IDS.has(id)?id:DEFAULT_TINT,follow:false},options)
/** Hands the accent back to the persona template, starting from `presetId`'s colour when it has one. */
export const followPersonaAccent=(presetId,options)=>write({tint:tintForPreset(presetId)??readAccent(options?.storage).tint,follow:true},options)
/** Called when a persona template is applied: the accent follows it unless a colour was picked by hand. */
export function personaPresetChosen(presetId,options){
 const current=readAccent(options?.storage),tint=tintForPreset(presetId)
 if(!current.follow||!tint||tint===current.tint)return current
 return write({tint,follow:true},options)
}

/** Paints `id` on the document root; NearSide blue is the stylesheet's own default, so it clears the attribute. */
export function applyAccentTint(id,document=globalThis.document){
 const root=document?.documentElement
 if(!root)return
 if(IDS.has(id)&&id!==DEFAULT_TINT)root.setAttribute('data-nova-tint',id)
 else root.removeAttribute('data-nova-tint')
}

/** Applies the stored accent now and keeps this window in step with changes made here or in another window. */
export function installAccentTint(target=globalThis,storage=defaultStorage()){
 const apply=()=>applyAccentTint(readAccent(storage).tint,target?.document)
 apply()
 const onStorage=event=>{if(!event||event.key===null||event.key===ACCENT_STORAGE_KEY)apply()}
 target?.addEventListener?.('storage',onStorage);target?.addEventListener?.(ACCENT_CHANGE_EVENT,apply)
 return()=>{target?.removeEventListener?.('storage',onStorage);target?.removeEventListener?.(ACCENT_CHANGE_EVENT,apply)}
}
