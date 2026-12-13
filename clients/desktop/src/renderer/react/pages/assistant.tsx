import React,{useEffect,useRef,useState} from 'react'
import {Action,Field,usePage,t} from './shared'
import {message,shown,currentLanguage} from '../../locale.mjs'
import {PERSONA_FILE_MAX_BYTES,PERSONA_PRESETS,assistantNameIn,isDefaultAssistantName,presetName,presetStoredName,presetStyle,exportPersona,parsePersonaFile} from '../../persona-file.mjs'
import {personaPresetChosen} from '../../accent-tint.mjs'
import {Segmented} from '../ui/kit'
import {PERSONA_PORTRAITS} from '../pet-clips'
import {usePortrait} from '../use-portrait'
/**
 * 编辑人设, as on the phone: the character is the subject (four templates and a portrait of your own), then three rows
 * — name, personality, how much of it shows — and one line in the assistant's voice. Import, export and the default
 * portrait sit in the ··· menu; what to call you lives on 关于你 and the contact rules in Settings.
 */
export function AssistantPage({onBack}:{onBack?:()=>void}={}){const {snapshot:s,local}=usePage(),soul=s?.soul??null,name=assistantNameIn(soul?.assistant_name,currentLanguage())
 return <section className="persona-editor soul-card" aria-label={t('编辑人设')}>
  <header className="persona-editor-head">{onBack&&<button type="button" className="persona-back" onClick={onBack}>‹ {name}</button>}<h3>{t('编辑人设')}</h3>{soul&&<PersonaMore soul={soul}/>}</header>
  {!soul?<p className="preference-caption">{t('正在读取…')}</p>:<>
   <h4 className="persona-group-label">{t('形象')}</h4>
   <PersonaTemplates soul={soul}/>
   {local.personaError&&<p className="soul-error" role="alert">{shown(local.personaError)}</p>}
   <PersonaUndo/>
   <h4 className="persona-group-label">{t('设定')}</h4>
   <div className="persona-form" role="group" aria-label={t('设定')}>
    <NameRow title="名字" field="assistant_name" value={soul.assistant_name} shownValue={name} empty={name} label="助手名字" edit="改名字" saveLabel="保存名字" cancelLabel="取消改名" maxLength={40} required/>
    <PersonalityRow soul={soul}/>
    <PersonaStrength soul={soul}/>
   </div>
   <p className="persona-bubble" aria-label={t('{0} 会这样说',name)}>{strengthLine(soul,['off','light','standard'].includes(soul.strength)?soul.strength:'light')}</p>
   {local.personaStrengthError&&<p className="soul-error" role="alert">{shown(local.personaStrengthError)}</p>}
   <PersonaImportPreview soul={soul}/>
  </>}
 </section>}

/** What to call you belongs to 关于你, as on the phone. */
export function UserNameRow(){const {snapshot:s}=usePage();return <div className="persona-form" role="group" aria-label={t('称呼')}><NameRow title="称呼" field="user_name" value={s?.settings?.user_name} empty="你还没告诉我该怎么称呼你" label="你的称呼" edit="改称呼" saveLabel="保存称呼" cancelLabel="取消改称呼" maxLength={64}/>{s?.capabilities?.native_full_duplex&&<p className="preference-caption persona-form-note">{t('当前语音模型不支持自定义名字和称呼，语音对话里不会生效。')}</p>}</div>}

/** The personality as one row; opening it shows the text, the one-line generator, and how speaking style is changed. */
function PersonalityRow({soul}:any){
 const {local,setLocal,command,pending}=usePage(),draft=local.soul,open=draft!==undefined,role=soul.role?.trim()
 const start=()=>setLocal('soul',{role:soul.role??'',version:soul.version??0,error:''})
 return <div className={`persona-row${open?' open':''}`}>
  <button type="button" className="persona-row-button" aria-expanded={open} onClick={()=>open?setLocal('soul',undefined):start()}><span className="persona-row-key">{t('性格')}</span><span className={`persona-row-value${role?'':' soul-placeholder'}`}>{role||t('还没写 · 一句话描述也行')}</span><span className="persona-row-chevron" aria-hidden="true">{open?'⌃':'›'}</span></button>
  {open&&<div className="persona-row-panel">
   <Field label="性格" multiline maxLength={1000} placeholder={t('比如：一个靠谱、说话直接、不啰嗦的搭档')} value={draft.role} disabled={pending.has('soul:save')} onChange={(v:string)=>setLocal('soul',{...draft,role:v})}/>
   {draft.error&&<p className="soul-error" role="alert">{shown(draft.error)}</p>}
   <div className="preference-actions"><Action className="page-add" actionKey="soul:save" action={async()=>{try{await command('soul.set',{role:draft.role,expected_version:draft.version});setLocal('soul',undefined)}catch(error:any){const code=error?.refusal_code??error?.message??'';setLocal('soul',{...draft,error:message(code==='stale'?'角色设定刚刚在别处被改过，你的草稿还在，请核对最新内容后再保存。':'保存失败：{0}',code)});throw error}}}>{t('保存')}</Action><Action actionKey="soul:save" action={()=>setLocal('soul',undefined)}>{t('取消')}</Action></div>
   <PersonaIdea soul={soul}/>
   <p className="preference-caption">{soul.reply_style?.trim()?t('说话方式：{0}。想改直接跟我说。',soul.reply_style.trim()):t('想调整说话方式，直接跟我说。')}</p>
  </div>}
 </div>
}

/** Taking back a template, an idea or a file, right where it was applied. */
function PersonaUndo(){
 const {command,local,setLocal}=usePage(),undo=local.personaUndo
 if(!undo)return null
 return <p className="persona-undo" role="status">{t('已换成 {0}',undo.label)} <Action className="ghost" actionKey="persona:undo" action={async()=>{try{setLocal('personaError',undefined);await command('persona.apply',{...undo.previous,...(typeof undo.version==='number'?{expected_version:undo.version}:{})});if(typeof undo.previous.preset==='string')personaPresetChosen(undo.previous.preset);setLocal('personaUndo',undefined)}catch(error){setLocal('personaError',personaError(error));throw error}}}>{t('撤销')}</Action></p>
}

const personaError=(error:any)=>{const code=error?.refusal_code??error?.message??'';return message(code==='stale'?'刚刚在别处改过，请看一下最新的样子再试。':code==='model_unavailable'?'还没有可用的模型，暂时不能生成。':code==='persona_file_invalid'?'这不是一个能用的人设文件。':code==='persona_file_too_large'?'这个人设文件太大了。':code==='invalid_avatar'||code==='avatar_too_large'?'这张图片用不了，换一张试试。':'没成功：{0}',code)}

/**
 * Applying a template, an idea or a file replaces the whole persona at once and can be taken back from the same place. A
 * file's portrait travels in the same command, so the Host validates it and commits it with the name and style or not at
 * all; undo carries the version it produced, so it never overwrites a change made elsewhere meanwhile, and puts the
 * earlier portrait back in the same write.
 */
function usePersonaApply(soul:any){
 const {command,setLocal}=usePage()
 return async(next:{assistant_name:string;style:string;preset:string|null},label:string,portrait?:string|null)=>{
  const previous:Record<string,unknown>={assistant_name:soul.assistant_name||'NearSide',style:soul.role??'',preset:soul.preset??null}
  if(portrait!==undefined)previous.image=(await command('persona.avatar.get',{}))?.avatar?.image??null
  const result=await command('persona.apply',{...next,...(portrait!==undefined?{image:portrait}:{}),expected_version:soul.version})
  setLocal('personaUndo',{label,previous,version:result?.version})
 }
}

/** The portrait of your own: picked from a file, or back to the built-in one (in the ··· menu). */
function useAvatarPicker(){
 const {api,command,setLocal}=usePage()
 return api?.welcome?.avatar?async(reset:boolean)=>{
  try{setLocal('personaError',undefined);const view=await api.welcome.avatar(reset);if(!view)return;const image=reset?null:view.profile?.avatar??null;if(!reset&&!image)return;await command('persona.avatar.set',{image})}
  catch(error){setLocal('personaError',personaError(error));throw error}
 }:null
}

/** Rare actions, one level down: import, export, the default portrait. */
function PersonaMore({soul}:any){
 const {identity,command,setLocal,execute}=usePage(),input=useRef<HTMLInputElement>(null),root=useRef<HTMLDivElement>(null),[open,setOpen]=useState(false),pick=useAvatarPicker(),custom=Boolean(identity?.profile?.avatar),name=soul.assistant_name||'NearSide',shownName=assistantNameIn(name,currentLanguage())
 const close=()=>setOpen(false)
 // A menu closes on Escape or a click elsewhere, like a native one.
 useEffect(()=>{if(!open)return;const away=(event:Event)=>{if(!root.current?.contains(event.target as Node))setOpen(false)};const key=(event:KeyboardEvent)=>{if(event.key==='Escape')setOpen(false)};document.addEventListener('pointerdown',away);document.addEventListener('keydown',key);return()=>{document.removeEventListener('pointerdown',away);document.removeEventListener('keydown',key)}},[open])
 const exportFile=async()=>{
  const read=await command('persona.avatar.get',{})
  const blob=new Blob([exportPersona({name,style:soul.role??'',avatar:read?.avatar?.image??undefined})],{type:'application/json'}),url=URL.createObjectURL(blob),link=document.createElement('a')
  link.href=url;link.download=`${shownName}.nova-persona`;link.click();setTimeout(()=>URL.revokeObjectURL(url),1000)
 }
 const read=async(file:File|undefined)=>{
  if(!file)return
  // The size is checked before the file is read, so a huge file never reaches memory.
  try{if(file.size>PERSONA_FILE_MAX_BYTES)throw Error('persona_file_too_large');const persona=parsePersonaFile(await file.text(),currentLanguage());setLocal('personaImport',{persona});if(persona.style){const result=await command('persona.draft',{language:currentLanguage(),assistant_name:persona.name,style:persona.style});setLocal('personaImport',{persona,sample:result?.sample})}}
  catch(error){setLocal('personaImport',{error:personaError(error)})}
 }
 return <div ref={root} className="persona-more"><button type="button" className="persona-more-button" aria-label={t('更多')} title={t('更多')} aria-haspopup="menu" aria-expanded={open} onClick={()=>setOpen(value=>!value)}>···</button><div className="persona-more-menu" role="menu" hidden={!open}>
  <button type="button" role="menuitem" onClick={()=>{close();input.current?.click()}}>{t('导入人设…')}</button>
  <button type="button" role="menuitem" onClick={()=>{close();void execute('persona:export',exportFile)}}>{t('导出人设')}</button>
  {pick&&custom&&<button type="button" role="menuitem" onClick={()=>{close();void execute('persona:avatar',()=>pick(true))}}>{t('用默认头像')}</button>}
 </div><input ref={input} type="file" accept=".nova-persona,application/json" hidden onChange={event=>{void read(event.target.files?.[0]);event.target.value=''}}/></div>
}

/** A persona read from a file is previewed in its own voice before it replaces anything. */
function PersonaImportPreview({soul}:any){
 const {local,setLocal}=usePage(),preview=local.personaImport,apply=usePersonaApply(soul)
 if(!preview)return null
 const use=async()=>{try{await apply({assistant_name:preview.persona.name,style:preview.persona.style,preset:null},preview.persona.name,preview.persona.avatar);setLocal('personaImport',undefined)}catch(error){setLocal('personaImport',{...preview,error:personaError(error)});throw error}}
 return <div className="persona-preview">{preview.error&&<p className="soul-error" role="alert">{shown(preview.error)}</p>}{preview.persona&&<>{preview.persona.avatar&&<img className="persona-avatar" src={preview.persona.avatar} alt=""/>}<strong>{preview.persona.name}</strong>{preview.sample&&<p className="persona-sample">“{preview.sample}”</p>}{preview.persona.style&&<details><summary>{t('看看完整设定')}</summary><p className="soul-role">{preview.persona.style}</p></details>}<div className="preference-actions"><Action className="page-add" actionKey="persona:import" action={use}>{t('用这个人设')}</Action><Action action={()=>setLocal('personaImport',undefined)}>{t('取消')}</Action></div></>}{preview.error&&!preview.persona&&<Action action={()=>setLocal('personaImport',undefined)}>{t('知道了')}</Action>}</div>
}

/**
 * The four reviewed templates, each with its portrait. A template fills name, style and template at once and puts its
 * portrait in place of one the user picked (NearSide brings back the built-in one); the accent colour follows it unless a
 * colour was chosen by hand.
 */
function PersonaTemplates({soul}:any){
 const apply=usePersonaApply(soul),{setLocal,identity}=usePage(),language=currentLanguage(),pick=useAvatarPicker(),custom=Boolean(identity?.profile?.avatar),portrait=usePortrait()
 const current=(id:string)=>!custom&&(soul.preset===id||(!soul.preset&&id==='nova'&&!soul.role?.trim()&&isDefaultAssistantName(soul.assistant_name)))
 return <div className="persona-chars" role="list" aria-label={t('形象')}>{PERSONA_PRESETS.map((preset:any)=>{const name=presetName(preset,language);return <Action key={preset.id} role="listitem" className={current(preset.id)?'persona-char selected':'persona-char'} aria-pressed={current(preset.id)} actionKey={`persona:preset:${preset.id}`} action={async()=>{try{setLocal('personaError',undefined);await apply({assistant_name:presetStoredName(preset,language),style:presetStyle(preset,language),preset:preset.id},name,null);personaPresetChosen(preset.id)}catch(error){setLocal('personaError',personaError(error));throw error}}}>{PERSONA_PORTRAITS[preset.id]&&<img src={portrait(PERSONA_PORTRAITS[preset.id])} alt="" aria-hidden="true"/>}<span>{name}</span></Action>})}
  {pick&&<Action role="listitem" className={custom?'persona-char persona-char-own selected':'persona-char persona-char-own'} aria-pressed={custom} actionKey="persona:avatar" action={()=>pick(false)}>{custom&&identity?.profile?.avatar?<img src={identity.profile.avatar} alt="" aria-hidden="true"/>:<span className="persona-char-plus" aria-hidden="true">＋</span>}<span>{t('换头像')}</span></Action>}
 </div>
}

type Strength='off'|'light'|'standard'
/** The one reply each level would give, so the setting shows what it does (the same lines as mobile). */
function strengthLine(soul:any,strength:Strength){
 if(strength==='off')return t('明天上午 10 点提醒你交报销。')
 if(strength==='light')return t('明天上午 10 点提醒你交报销，记下了。')
 const id=soul.preset??(isDefaultAssistantName(soul.assistant_name)?'nova':null)
 return id==='nova'?t('好的，明天上午 10 点提醒你交报销，到时候我叫你。'):id==='sprig'?t('记下了，明天上午 10 点提醒你交报销，先把票据理一理就好。'):id==='mallow'?t('好哒，明天上午 10 点提醒你交报销，别担心，我记着呢。'):id==='pip'?t('收到！明天上午 10 点提醒你交报销，票据别忘了带。'):t('明天上午 10 点提醒你交报销，记下了。会按你设的性格来说。')
}
/** How much personality shows. Names always apply; 不加 sends no style at all. Stored in the runtime, shared with the phone. */
function PersonaStrength({soul}:any){
 const {command,execute,setLocal,connected}=usePage(),value:Strength=['off','light','standard'].includes(soul.strength)?soul.strength:'light'
 const choose=(strength:Strength)=>execute('persona:strength',async()=>{try{setLocal('personaStrengthError',undefined);await command('persona.configure',{strength,expected_version:soul.version})}catch(error){setLocal('personaStrengthError',personaError(error));throw error}})
 return <div className="persona-row persona-strength"><span className="persona-row-key">{t('个性浓度')}</span><Segmented<Strength> role="group" label={t('个性浓度')} value={value} onChange={strength=>{if(connected)void choose(strength)}} options={[{value:'off',label:t('不加')},{value:'light',label:t('一点点')},{value:'standard',label:t('满满')}]}/></div>
}
/** One line in, a whole style out: the system writes the setting and speaks one line in it before anything changes. */
function PersonaIdea({soul}:any){
 const {command,local,setLocal}=usePage(),idea=local.personaIdea??{hint:''},apply=usePersonaApply(soul),name=soul.assistant_name||'NearSide',shownName=assistantNameIn(name,currentLanguage())
 const draft=async()=>{try{const result=await command('persona.draft',{language:currentLanguage(),assistant_name:shownName,hint:idea.hint.trim()});setLocal('personaIdea',{...idea,result,error:''})}catch(error){setLocal('personaIdea',{...idea,error:personaError(error)});throw error}}
 return <div className="persona-idea"><h4>{t('或者用一句话描述它')}</h4><Field label="一句话描述" value={idea.hint} maxLength={120} placeholder={t('比如：毒舌但心软的猫；像老派绅士一样讲究')} onChange={(hint:string)=>setLocal('personaIdea',{hint,error:''})}/><div className="preference-actions"><Action actionKey="persona:draft" disabled={!idea.hint.trim()} action={draft}>{t(idea.result?'换一个':'生成')}</Action></div>{idea.error&&<p className="soul-error" role="alert">{shown(idea.error)}</p>}{idea.result&&<div className="persona-preview"><p className="persona-sample">“{idea.result.sample}”</p><details><summary>{t('看看完整设定')}</summary><p className="soul-role">{idea.result.style}</p></details><div className="preference-actions"><Action className="page-add" actionKey="persona:use" action={async()=>{await apply({assistant_name:name,style:idea.result.style,preset:soul.preset??null},shownName);setLocal('personaIdea',undefined)}}>{t('就用这个')}</Action></div></div>}</div>
}

/** Both names live in the runtime, so the model, every client and this page read the same value. */
function NameRow({title,field,value,shownValue,empty,label,edit,saveLabel,cancelLabel,maxLength,required=false}:any){
 const {c,command,local,setLocal,pending,execute}=usePage(),draft=local[field],key=`identity:${field}`,busy=pending.has(key),ready=!required||Boolean(draft?.text.trim())
 const save=async()=>{try{if(draft.text.trim()===draft.initial){setLocal(field,undefined);return}await command('identity.configure',{[field]:draft.text.trim()});setLocal(field,undefined)}catch(error:any){setLocal(field,{...draft,error:message('保存失败：{0}',error?.message??'')});throw error}}
 if(draft===undefined)return <div className="persona-row"><button type="button" className="persona-row-button" aria-label={t(edit)} disabled={c.ordinarySpace===false} onClick={()=>{const text=value?shownValue??value:'';setLocal(field,{text,initial:text,error:''})}}><span className="persona-row-key">{t(title)}</span><span className={`persona-row-value${value?'':' soul-placeholder'}`}>{value?shownValue??value:shownValue??t(empty)}</span><span className="persona-row-chevron" aria-hidden="true">›</span></button></div>
 return <form className="persona-row open" onSubmit={event=>{event.preventDefault();if(ready&&!busy)void execute(key,save)}}><div className="persona-row-edit"><span className="persona-row-key">{t(title)}</span><Field label={label} value={draft.text} maxLength={maxLength} required={required} disabled={busy} onChange={(text:string)=>setLocal(field,{...draft,text,error:''})}/><Action actionKey={key} disabled={!ready} action={save}>{t(saveLabel)}</Action><Action disabled={busy} action={()=>setLocal(field,undefined)}>{t(cancelLabel)}</Action></div>{draft.error&&<p className="soul-error" role="alert">{shown(draft.error)}</p>}</form>
}
