import React,{useCallback,useEffect,useRef,useState} from 'react'
import {createPortal} from 'react-dom'
import {Trash2} from 'lucide-react'
import {t} from '../../locale.mjs'

/**
 * Undo instead of confirm (the desktop port of mobile's PendingDelete). A delete takes effect on screen at once and is
 * written only after the undo window: when it times out, when the next delete starts, when the window closes or when
 * the page that owns it goes away. Undo inside the window writes nothing. Only deletes the owner can take back belong
 * here; removing a device, leaving a Space or erasing server data keep their explicit confirmation.
 */
export const PENDING_DELETE_MS=6000

export type PendingDeleteRequest={
 /** What is hidden while the delete waits, e.g. `schedule:<id>`. */
 key:string
 /** The name in the notice: 已删除「title」. */
 title:string
 /** The real delete. A throw (or rejection) brings the item back with a "not deleted" notice. */
 commit:()=>unknown
 /** For a change already applied on screen (e.g. a staged settings edit): puts it back. */
 undo?:()=>void
 /** One extra quiet line in the notice. */
 detail?:string
 /** Show the key again once written: for a thing that stays and fills up anew (a history, a catalog entry). */
 reveal?:boolean
}

type Entry=PendingDeleteRequest&{generation:number}

/** Every live owner, so closing the window writes what the user saw disappear. */
const owners=new Set<()=>Promise<void>>()
let listening=false
function listen(){
 if(listening||typeof window==='undefined')return
 listening=true
 const flushAll=()=>{for(const flush of [...owners])void flush()}
 window.addEventListener('pagehide',flushAll)
 window.addEventListener('beforeunload',flushAll)
}

const editable=(node:EventTarget|null)=>node instanceof HTMLElement&&(node.isContentEditable||['INPUT','TEXTAREA','SELECT'].includes(node.tagName))

export function usePendingDelete({windowMs=PENDING_DELETE_MS,onError}:{windowMs?:number,onError?:(error:unknown)=>void}={}){
 const [hidden,setHidden]=useState<ReadonlySet<string>>(()=>new Set())
 // The undo notice and a failed earlier delete are separate: one failing never hides the next one's undo.
 const [notice,setNotice]=useState<{kind:'undo',entry:Entry}|null>(null),[failed,setFailed]=useState<string|null>(null)
 const pending=useRef<Entry|null>(null),timer=useRef<ReturnType<typeof setTimeout>|null>(null),writing=useRef<Promise<void>|null>(null)
 const generations=useRef(new Map<string,number>()),live=useRef(true),failTimer=useRef<ReturnType<typeof setTimeout>|null>(null),errorRef=useRef(onError)
 errorRef.current=onError
 const show=useCallback((key:string)=>{if(live.current)setHidden(current=>{if(!current.has(key))return current;const next=new Set(current);next.delete(key);return next})},[])
 const flush=useCallback(async()=>{
  if(timer.current){clearTimeout(timer.current);timer.current=null}
  const entry=pending.current,earlier=writing.current
  pending.current=null
  if(!entry)return earlier??undefined
  if(live.current)setNotice(current=>current?.kind==='undo'&&current.entry===entry?null:current)
  const latest=()=>generations.current.get(entry.key)===entry.generation
  const run=async()=>{
   if(earlier)await earlier.catch(()=>{})
   try{await entry.commit();if(latest()&&entry.reveal)show(entry.key)}
   catch(error){
    if(latest()){show(entry.key);entry.undo?.()}
    if(live.current){setFailed(entry.title);if(failTimer.current)clearTimeout(failTimer.current);failTimer.current=setTimeout(()=>{if(live.current)setFailed(null)},windowMs)}
    errorRef.current?.(error)
   }
  }
  const promise=writing.current=run()
  await promise
  if(writing.current===promise)writing.current=null
 },[show,windowMs])
 const remove=useCallback((request:PendingDeleteRequest)=>{
  void flush()
  const generation=(generations.current.get(request.key)??0)+1;generations.current.set(request.key,generation)
  const entry:Entry={...request,generation}
  pending.current=entry
  setHidden(current=>new Set(current).add(request.key))
  setNotice({kind:'undo',entry})
  timer.current=setTimeout(()=>void flush(),windowMs)
 },[flush,windowMs])
 const undo=useCallback(()=>{
  const entry=pending.current;if(!entry)return
  if(timer.current){clearTimeout(timer.current);timer.current=null}
  pending.current=null
  show(entry.key);entry.undo?.()
  setNotice(current=>current?.kind==='undo'&&current.entry===entry?null:current)
 },[show])
 useEffect(()=>{
  live.current=true;listen();owners.add(flush)
  return()=>{owners.delete(flush);live.current=false;if(failTimer.current)clearTimeout(failTimer.current);void flush()}
 },[flush])
 // ⌘Z / Ctrl+Z takes the delete back while its notice is up; a text field keeps its own undo.
 const undoing=notice?.kind==='undo'
 useEffect(()=>{
  if(!undoing)return
  const key=(event:KeyboardEvent)=>{if(event.key.toLowerCase()!=='z'||event.shiftKey||event.altKey||!(event.metaKey||event.ctrlKey)||editable(event.target))return;event.preventDefault();undo()}
  document.addEventListener('keydown',key)
  return()=>document.removeEventListener('keydown',key)
 },[undoing,undo])
 const isHidden=useCallback((key:string)=>hidden.has(key),[hidden])
 const node=<UndoNotice notice={notice} failed={failed} onUndo={undo}/>
 return {isHidden,hidden,remove,undo,flush,pending:notice?.kind==='undo'?notice.entry.key:null,notice:node}
}

/** One notice at the bottom of the window: 已删除「X」 · 撤销. A polite status, never a dialog that takes focus. */
function UndoNotice({notice,failed,onUndo}:{notice:any,failed:string|null,onUndo:()=>void}){
 const undoBody=notice?.kind==='undo'?<div className="nv-undo-notice" data-tone="neutral">
  <Trash2 size={14} aria-hidden="true"/>
  <span className="nv-undo-copy"><span className="nv-undo-title">{t('已删除「{0}」',notice.entry.title)}</span>{notice.entry.detail&&<small className="nv-undo-detail">{notice.entry.detail}</small>}</span>
  <button type="button" className="nv-undo-action" onClick={onUndo} aria-keyshortcuts="Meta+Z Control+Z">{t('撤销')}</button>
 </div>:null
 const failedBody=failed!==null?<div className="nv-undo-notice" data-tone="error">
  <span className="nv-undo-copy"><span className="nv-undo-title">{t('没删掉，已放回')}</span><small className="nv-undo-detail">{t('稍后再试一次')}</small></span>
 </div>:null
 const region=<div className="nv-undo-region" role="status" aria-live="polite">{failedBody}{undoBody}</div>
 return typeof document==='undefined'?region:createPortal(region,document.body)
}
