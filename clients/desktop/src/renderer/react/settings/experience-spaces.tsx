import React,{useEffect,useRef,useState} from 'react'
import {Button,TextField} from '@radix-ui/themes'
import {Check,CheckCircle2,CircleAlert,User} from 'lucide-react'
import {currentLanguage} from '../../locale.mjs'
/**
 * Experience Spaces state, read once by the settings window and shared by the 体验码 page and the
 * device page (which hides pairing while a persona is active). null means still loading.
 */
export function useExperienceState(experience:any){
 const [state,setState]=useState<any>(experience?null:{available:false})
 useEffect(()=>{if(!experience)return;let current=true;void experience.list().then((value:any)=>{if(current)setState(value)}).catch(()=>{if(current)setState((previous:any)=>previous??{available:false})});const off=experience.onChanged((value:any)=>{if(current&&value.type==='selection')setState(value)});return()=>{current=false;off?.()}},[experience])
 return [state,setState] as const
}
/** Initial for a persona without an avatar image. */
const initial=(name:string)=>Array.from(String(name??'').trim())[0]??'?'
type Notice={area:'code'|'space',tone:'ok'|'error',text:string}
export function ExperienceSpacesPanel({experience,state:[state,setState]}:{experience:any,state:ReturnType<typeof useExperienceState>}){
 const [code,setCode]=useState(''),[busy,setBusy]=useState(false),[notice,setNotice]=useState<Notice|null>(null),options=useRef<(HTMLButtonElement|null)[]>([]),label=(zh:string,en:string)=>currentLanguage()==='en'?en:zh
 if(!state?.available)return null
 // Each action names its own failure, shown next to the controls that started it.
 const run=async(area:Notice['area'],action:()=>Promise<any>,errorMessage:string)=>{setBusy(true);setNotice(null);try{await action()}catch{setNotice({area,tone:'error',text:errorMessage})}finally{setBusy(false)}}
 const redeem=()=>{if(busy||!code.trim())return;void run('code',async()=>{await experience.redeem(code);setCode('');setNotice({area:'code',tone:'ok',text:label('体验码已验证，现在可以开始对话。','Code verified. You can start chatting.')})},label('没有验证成功。请检查体验码、额度或网络后再试。','Could not verify. Check the code, its allowance or your connection, then try again.'))}
 const choose=(id:string|null)=>{if(busy||(state.active??null)===id)return;void run('space',async()=>setState(await experience.select(id)),label('切换失败，请稍后再试。','Could not switch. Try again later.'))}
 const status=(area:Notice['area'])=>notice?.area===area&&<p role="status" data-tone={notice.tone} className="experience-message">{notice.tone==='ok'?<CheckCircle2 size={15} aria-hidden="true"/>:<CircleAlert size={15} aria-hidden="true"/>}<span>{notice.text}</span></p>
 const spaces=[{id:null,name:label('我的空间','My Space'),detail:label('你自己的资料、对话和任务','Your own data, conversations and tasks'),avatar:null},...state.personas.map((persona:any)=>({id:persona.id,name:persona.name,detail:persona.occupation,avatar:persona.avatar}))]
 const selectedIndex=Math.max(0,spaces.findIndex((space:any)=>(state.active??null)===space.id))
 // Radio group keys: an arrow moves focus and switches. Rows use aria-disabled so focus survives the switch.
 const move=(event:React.KeyboardEvent,index:number)=>{
  const step=event.key==='ArrowDown'||event.key==='ArrowRight'?1:event.key==='ArrowUp'||event.key==='ArrowLeft'?-1:0
  if(!step)return
  event.preventDefault();if(busy)return
  const next=(index+step+spaces.length)%spaces.length
  options.current[next]?.focus();choose(spaces[next].id)
 }
 return <div className="experience-page" aria-busy={busy}>
  <section className="experience-block" aria-label={label('体验码','Experience code')}>
   <p className="experience-lead">{label('还没有自己的模型密钥时，用体验码接入作者提供的服务。配置了自己的密钥后会优先使用你的。','Without your own model key, an experience code connects you to the author-provided service. Your own key is used first once it is set.')}</p>
   <form className="experience-code-row" onSubmit={event=>{event.preventDefault();redeem()}}>
    <TextField.Root id="experience-code" size="3" type="password" autoComplete="off" aria-label={label('体验码','Experience code')} placeholder={label('输入体验码','Enter experience code')} value={code} onChange={event=>setCode(event.target.value)} disabled={busy}/>
    <Button type="submit" size="3" disabled={busy||!code.trim()}>{label('验证','Verify')}</Button>
   </form>
   {status('code')}
  </section>
  <section className="experience-block" aria-labelledby="experience-space-title">
   <h3 id="experience-space-title">{label('体验空间','Experience Spaces')}</h3>
   <p className="experience-lead">{label('每个人物有独立的空间，切换后对话和记忆互不影响；你的真实资料始终留在「我的空间」。体验空间只在这台电脑上，不能连接手机。','Each persona has its own Space, so conversations and memory stay apart. Your real data always stays in My Space. Experience Spaces stay on this computer and cannot pair with a phone.')}</p>
   <div className="experience-spaces" role="radiogroup" aria-label={label('当前空间','Current Space')}>
    {spaces.map((space:any,index:number)=>{const selected=(state.active??null)===space.id;return <button key={space.id??'mine'} ref={node=>{options.current[index]=node}} type="button" role="radio" aria-checked={selected} aria-disabled={busy&&!selected||undefined} tabIndex={index===selectedIndex?0:-1} className="experience-space" onClick={()=>choose(space.id)} onKeyDown={event=>move(event,index)}>
     <span className="experience-space-avatar" aria-hidden="true">{space.avatar?<img src={space.avatar} alt=""/>:space.id===null?<User size={18}/>:initial(space.name)}</span>
     <span className="experience-space-copy"><strong>{space.name}</strong>{space.detail&&<small>{space.detail}</small>}</span>
     {selected&&<span className="experience-space-check"><Check size={16} aria-hidden="true"/><span>{label('当前','Current')}</span></span>}
    </button>})}
   </div>
   {status('space')}
  </section></div>
}
