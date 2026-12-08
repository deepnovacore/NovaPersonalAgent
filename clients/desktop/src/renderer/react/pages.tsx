import React,{useCallback,useRef,useState} from 'react'
import {PageContext,type PageProps} from './pages/shared'
import {LifePage} from './pages/life'
import {TimelinePage} from './pages/timeline'
import {AssistantHome} from './pages/assistant-home'
import {MePage} from './pages/me'
import {Segmented} from './ui/kit'
import {t} from '../locale.mjs'
export function WorkspacePage(props:PageProps){
 const [pending,setPending]=useState(new Set<string>()),pendingRef=useRef(new Set<string>()),locals=useRef<any>({}),[,redraw]=useState(0)
 const local=locals.current
 const setLocal=(key:string,value:any)=>{if(value===undefined)delete local[key];else local[key]=value;redraw(v=>v+1)}
 const execute=async(key:any,action:any)=>{const token=key??Symbol();if(pendingRef.current.has(token))return;pendingRef.current.add(token);setPending(new Set(pendingRef.current));try{await props.run(async()=>{await action?.()})}finally{pendingRef.current.delete(token);setPending(new Set(pendingRef.current))}}
 const value={...props,snapshot:props.c.snapshot,connected:props.c.connected,command:(m:string,p?:any)=>props.c.command(m,p),local,setLocal,pending,execute,delegate:props.delegate??((text:string)=>props.discuss([],text)),continueChat:props.continueChat??((text:string)=>props.discuss([],text))}
 return <PageContext.Provider value={value}>{props.page==='timeline'?<TimelinePage/>:props.page==='ideas'||props.page==='goals'?<GoalsAndIdeas page={props.page} select={props.selectPage}/>:props.page==='me'||props.page==='feeds'?<MePage/>:props.page==='assistant'||props.page==='profile'?<AssistantHome/>:null}</PageContext.Provider>
}
/** 目标 holds ideas too, as on the phone; both lists keep every tool they had as tabs of their own. */
function GoalsAndIdeas({page,select}:{page:string,select?:(id:string)=>any}){
 const kind=page==='ideas'?'idea':'goal'
 return <><Segmented className="schedule-tabs" label={t('目标与想法')} value={page==='ideas'?'ideas':'goals'} options={[{value:'goals',label:t('目标')},{value:'ideas',label:t('想法')}]} onChange={value=>select?.(value)}/><LifePage key={kind} kind={kind}/></>
}
export default WorkspacePage
