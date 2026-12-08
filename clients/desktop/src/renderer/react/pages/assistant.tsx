import React,{useRef} from 'react'
import {Action,Field,usePage,t} from './shared'
import {message,shown,currentLanguage} from '../../locale.mjs'
import {PERSONA_FILE_MAX_BYTES,PERSONA_PRESETS,assistantNameIn,presetName,presetStoredName,presetStyle,exportPersona,parsePersonaFile} from '../../persona-file.mjs'
import {personaPresetChosen} from '../../accent-tint.mjs'
import {Segmented} from '../ui/kit'
import {PERSONA_PORTRAITS} from '../pet-clips'
import {soulIntro,contactSummary} from './model'
/**
 * The character comes first, in the order mobile shows it: portrait and name, the four templates, the name, the
 * personality and how much of it shows; then the one-line generator, what to call the user, and the rest.
 */
export function AssistantPage(){const {snapshot:s,local,setLocal,command,openSettings,pending}=usePage(),soul=s?.soul??null,draft=local.soul,language=currentLanguage();return <section className="preference-card soul-card" aria-label={t('我的样子')}><div><h3>{t('我的样子')}</h3><p className="preference-caption">{t('这是你期望的我，你说了算')}</p></div>{!soul?<p className="preference-caption">{t('正在读取…')}</p>:<><PersonaHero soul={soul}/><PersonaTemplates soul={soul}/><NameRow title="名字" field="assistant_name" value={soul.assistant_name} shownValue={assistantNameIn(soul.assistant_name,language)} empty="Nova" label="助手名字" edit="改名字" saveLabel="保存名字" cancelLabel="取消改名" maxLength={40} required/><div className="soul-row"><h4>{t('性格')}</h4>{draft?<><Field label="性格" multiline maxLength={1000} placeholder={t('比如：一个靠谱、说话直接、不啰嗦的搭档')} value={draft.role} disabled={pending.has('soul:save')} onChange={(v:string)=>setLocal('soul',{...draft,role:v})}/>{draft.error&&<p className="soul-error" role="alert">{shown(draft.error)}</p>}<div className="preference-actions"><Action className="page-add" actionKey="soul:save" action={async()=>{try{await command('soul.set',{role:draft.role,expected_version:draft.version});setLocal('soul',undefined)}catch(error:any){const code=error?.refusal_code??error?.message??'';setLocal('soul',{...draft,error:message(code==='stale'?'角色设定刚刚在别处被改过，你的草稿还在，请核对最新内容后再保存。':'保存失败：{0}',code)});throw error}}}>{t('保存')}</Action><Action actionKey="soul:save" action={()=>setLocal('soul',undefined)}>{t('取消')}</Action></div></>:<><p className={`soul-role${soul.role?.trim()?'':' soul-placeholder'}`}>{soul.role?.trim()?soul.role:t('比如：一个靠谱、说话直接、不啰嗦的搭档')}</p><div className="preference-actions"><Action action={()=>setLocal('soul',{role:soul.role??'',version:soul.version??0,error:''})}>{t(soul.role?.trim()?'编辑':'写下来')}</Action></div></>}</div><PersonaStrength soul={soul}/><PersonaIdea soul={soul}/><p className="soul-intro">{soulIntro(soul)}</p><NameRow title="怎么称呼你" field="user_name" value={s.settings?.user_name} empty="你还没告诉我该怎么称呼你" label="你的称呼" edit="改称呼" saveLabel="保存称呼" cancelLabel="取消改称呼" maxLength={64}/>{s.capabilities?.native_full_duplex&&<p className="preference-caption">{t('当前语音模型不支持自定义名字和称呼，语音对话里不会生效。')}</p>}<div className="soul-row"><h4>{t('说话方式')}</h4><p>{soul.reply_style?.trim()?soul.reply_style:t('还没有特别的要求')}</p><p className="preference-caption">{t('想改就直接跟我说')}</p></div><div className="soul-row"><h4>{t('联系方式')}</h4><p>{contactSummary(soul.contact)}</p><Action className="ghost" disabled={!openSettings} action={()=>openSettings?.('general')}>{t('去调整')}</Action></div><PersonaFiles soul={soul}/></>}</section>}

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
  const previous:Record<string,unknown>={assistant_name:soul.assistant_name||'Nova',style:soul.role??'',preset:soul.preset??null}
  if(portrait!==undefined)previous.image=(await command('persona.avatar.get',{}))?.avatar?.image??null
  const result=await command('persona.apply',{...next,...(portrait!==undefined?{image:portrait}:{}),expected_version:soul.version})
  setLocal('personaUndo',{label,previous,version:result?.version})
 }
}

function PersonaHero({soul}:any){
 const {identity,api,command,local,setLocal}=usePage(),src=identity?.profile?.avatar??identity?.defaultAvatar,custom=Boolean(identity?.profile?.avatar),undo=local.personaUndo,name=assistantNameIn(soul.assistant_name,currentLanguage())
 const pick=async(reset:boolean)=>{
  try{setLocal('personaError',undefined);const view=await api?.welcome?.avatar?.(reset);if(!view)return;const image=reset?null:view.profile?.avatar??null;if(!reset&&!image)return;await command('persona.avatar.set',{image})}
  catch(error){setLocal('personaError',personaError(error));throw error}
 }
 return <div className="persona-hero">{src&&<img className="persona-avatar" src={src} alt={t('{0} 的头像',name)}/>}<div className="persona-hero-text"><strong>{name}</strong>{api?.welcome?.avatar&&<div className="preference-actions"><Action className="ghost" actionKey="persona:avatar" action={()=>pick(false)}>{t('换头像')}</Action>{custom&&<Action className="ghost" actionKey="persona:avatar" action={()=>pick(true)}>{t('用默认头像')}</Action>}</div>}{local.personaError&&<p className="soul-error" role="alert">{shown(local.personaError)}</p>}{undo&&<p className="persona-undo" role="status">{t('已换成 {0}',undo.label)} <Action className="ghost" actionKey="persona:undo" action={async()=>{try{setLocal('personaError',undefined);await command('persona.apply',{...undo.previous,...(typeof undo.version==='number'?{expected_version:undo.version}:{})});if(typeof undo.previous.preset==='string')personaPresetChosen(undo.previous.preset);setLocal('personaUndo',undefined)}catch(error){setLocal('personaError',personaError(error));throw error}}}>{t('撤销')}</Action></p>}</div></div>
}

/**
 * The four reviewed templates, each with its portrait. A template fills name, style and template at once and puts its
 * portrait in place of one the user picked (Nova brings back the built-in one); the accent colour follows it unless a
 * colour was chosen by hand. Nova stays stored as the default name, so it reads 诺诺 or Nova by language.
 */
function PersonaTemplates({soul}:any){
 const apply=usePersonaApply(soul),{setLocal}=usePage(),language=currentLanguage()
 const current=(id:string)=>soul.preset===id||(!soul.preset&&id==='nova'&&!soul.role?.trim()&&(soul.assistant_name||'Nova')==='Nova')
 // A row with nothing to choose between is noise: it appears once there is a second template.
 if(PERSONA_PRESETS.length<2)return null
 return <div className="soul-row persona-templates"><h4>{t('换个样子')}</h4><div className="persona-template-list" role="list">{PERSONA_PRESETS.map((preset:any)=>{const name=presetName(preset,language);return <Action key={preset.id} role="listitem" className={current(preset.id)?'persona-template selected':'persona-template'} aria-pressed={current(preset.id)} actionKey={`persona:preset:${preset.id}`} action={async()=>{try{setLocal('personaError',undefined);await apply({assistant_name:presetStoredName(preset,language),style:presetStyle(preset,language),preset:preset.id},name,null);personaPresetChosen(preset.id)}catch(error){setLocal('personaError',personaError(error));throw error}}}>{PERSONA_PORTRAITS[preset.id]&&<img className="persona-template-portrait" src={PERSONA_PORTRAITS[preset.id]} alt="" aria-hidden="true"/>}{name}</Action>})}</div></div>
}

type Strength='off'|'light'|'standard'
/** The one reply each level would give, so the setting shows what it does (the same lines as mobile). */
function strengthLine(soul:any,strength:Strength){
 if(strength==='off')return t('明天上午 10 点提醒你交报销。')
 if(strength==='light')return t('明天上午 10 点提醒你交报销，记下了。')
 const id=soul.preset??((soul.assistant_name||'Nova').trim()==='Nova'?'nova':null)
 return id==='nova'?t('好的，明天上午 10 点提醒你交报销，到时候我叫你。'):id==='sprig'?t('记下了，明天上午 10 点提醒你交报销，先把票据理一理就好。'):id==='mallow'?t('好哒，明天上午 10 点提醒你交报销，别担心，我记着呢。'):id==='pip'?t('收到！明天上午 10 点提醒你交报销，票据别忘了带。'):t('明天上午 10 点提醒你交报销，记下了。会按你设的性格来说。')
}
/** How much personality shows. Names always apply; 不加 sends no style at all. Stored in the runtime, shared with the phone. */
function PersonaStrength({soul}:any){
 const {command,execute,local,setLocal,connected}=usePage(),value:Strength=['off','light','standard'].includes(soul.strength)?soul.strength:'light'
 const choose=(strength:Strength)=>execute('persona:strength',async()=>{try{setLocal('personaStrengthError',undefined);await command('persona.configure',{strength,expected_version:soul.version})}catch(error){setLocal('personaStrengthError',personaError(error));throw error}})
 return <div className="soul-row persona-strength"><h4>{t('个性浓度')}</h4><Segmented<Strength> role="group" label={t('个性浓度')} value={value} onChange={strength=>{if(connected)void choose(strength)}} options={[{value:'off',label:t('不加')},{value:'light',label:t('一点点')},{value:'standard',label:t('满满')}]}/><p className="persona-strength-example">{strengthLine(soul,value)}</p>{local.personaStrengthError&&<p className="soul-error" role="alert">{shown(local.personaStrengthError)}</p>}</div>
}

/** One line in, a whole style out: the system writes the setting and speaks one line in it before anything changes. */
function PersonaIdea({soul}:any){
 const {command,local,setLocal}=usePage(),idea=local.personaIdea??{hint:''},apply=usePersonaApply(soul),name=soul.assistant_name||'Nova'
 const draft=async()=>{try{const result=await command('persona.draft',{language:currentLanguage(),assistant_name:name,hint:idea.hint.trim()});setLocal('personaIdea',{...idea,result,error:''})}catch(error){setLocal('personaIdea',{...idea,error:personaError(error)});throw error}}
 return <div className="soul-row persona-idea"><h4>{t('用一句话描述它')}</h4><Field label="一句话描述" value={idea.hint} maxLength={120} placeholder={t('比如：毒舌但心软的猫；像老派绅士一样讲究')} onChange={(hint:string)=>setLocal('personaIdea',{hint,error:''})}/><div className="preference-actions"><Action actionKey="persona:draft" disabled={!idea.hint.trim()} action={draft}>{t(idea.result?'换一个':'生成')}</Action></div>{idea.error&&<p className="soul-error" role="alert">{shown(idea.error)}</p>}{idea.result&&<div className="persona-preview"><p className="persona-sample">“{idea.result.sample}”</p><details><summary>{t('看看完整设定')}</summary><p className="soul-role">{idea.result.style}</p></details><div className="preference-actions"><Action className="page-add" actionKey="persona:use" action={async()=>{await apply({assistant_name:name,style:idea.result.style,preset:null},name);setLocal('personaIdea',undefined)}}>{t('就用这个')}</Action></div></div>}</div>
}

/** Sharing lives one level down: export what is here, or read someone else's persona and preview it before it applies. */
function PersonaFiles({soul}:any){
 const {command,local,setLocal}=usePage(),input=useRef<HTMLInputElement>(null),preview=local.personaImport,apply=usePersonaApply(soul),name=soul.assistant_name||'Nova'
 const exportFile=async()=>{
  const read=await command('persona.avatar.get',{})
  const blob=new Blob([exportPersona({name,style:soul.role??'',avatar:read?.avatar?.image??undefined})],{type:'application/json'}),url=URL.createObjectURL(blob),link=document.createElement('a')
  link.href=url;link.download=`${name}.nova-persona`;link.click();setTimeout(()=>URL.revokeObjectURL(url),1000)
 }
 const read=async(file:File|undefined)=>{
  if(!file)return
  // The size is checked before the file is read, so a huge file never reaches memory.
  try{if(file.size>PERSONA_FILE_MAX_BYTES)throw Error('persona_file_too_large');const persona=parsePersonaFile(await file.text(),currentLanguage());setLocal('personaImport',{persona});if(persona.style){const result=await command('persona.draft',{language:currentLanguage(),assistant_name:persona.name,style:persona.style});setLocal('personaImport',{persona,sample:result?.sample})}}
  catch(error){setLocal('personaImport',{error:personaError(error)})}
 }
 const use=async()=>{try{await apply({assistant_name:preview.persona.name,style:preview.persona.style,preset:null},preview.persona.name,preview.persona.avatar);setLocal('personaImport',undefined)}catch(error){setLocal('personaImport',{...preview,error:personaError(error)});throw error}}
 return <div className="soul-row persona-files"><h4>{t('分享')}</h4><div className="preference-actions"><Action className="ghost" actionKey="persona:export" action={exportFile}>{t('导出人设')}</Action><Action className="ghost" action={()=>input.current?.click()}>{t('导入人设…')}</Action><input ref={input} type="file" accept=".nova-persona,application/json" hidden onChange={event=>{void read(event.target.files?.[0]);event.target.value=''}}/></div>{preview?.error&&<p className="soul-error" role="alert">{shown(preview.error)}</p>}{preview?.persona&&<div className="persona-preview">{preview.persona.avatar&&<img className="persona-avatar" src={preview.persona.avatar} alt=""/>}<strong>{preview.persona.name}</strong>{preview.sample&&<p className="persona-sample">“{preview.sample}”</p>}{preview.persona.style&&<details><summary>{t('看看完整设定')}</summary><p className="soul-role">{preview.persona.style}</p></details>}<div className="preference-actions"><Action className="page-add" actionKey="persona:import" action={use}>{t('用这个人设')}</Action><Action action={()=>setLocal('personaImport',undefined)}>{t('取消')}</Action></div></div>}</div>
}

/** Both names live in the runtime, so the model, every client and this page read the same value. */
function NameRow({title,field,value,shownValue,empty,label,edit,saveLabel,cancelLabel,maxLength,required=false}:any){
 const {c,command,local,setLocal,pending,execute}=usePage(),draft=local[field],key=`identity:${field}`,busy=pending.has(key),ready=!required||Boolean(draft?.text.trim())
 const save=async()=>{try{await command('identity.configure',{[field]:draft.text.trim()});setLocal(field,undefined)}catch(error:any){setLocal(field,{...draft,error:message('保存失败：{0}',error?.message??'')});throw error}}
 return <div className="soul-row"><h4>{t(title)}</h4>{draft===undefined?<><p className={value?undefined:'soul-placeholder'}>{value?shownValue??value:shownValue??t(empty)}</p><Action className="ghost" disabled={c.ordinarySpace===false} action={()=>setLocal(field,{text:value??'',error:''})}>{t(edit)}</Action></>:<form onSubmit={event=>{event.preventDefault();if(ready&&!busy)void execute(key,save)}}><Field label={label} value={draft.text} maxLength={maxLength} required={required} disabled={busy} onChange={(text:string)=>setLocal(field,{text,error:''})}/>{draft.error&&<p className="soul-error" role="alert">{shown(draft.error)}</p>}<div className="preference-actions"><Action actionKey={key} disabled={!ready} action={save}>{t(saveLabel)}</Action><Action disabled={busy} action={()=>setLocal(field,undefined)}>{t(cancelLabel)}</Action></div></form>}</div>
}
