import React,{useEffect,useId,useRef,useState} from 'react'
import {ChevronDown} from 'lucide-react'
import {currentLanguage} from '../../locale.mjs'

/**
 * NearSide UI kit: the few shared pieces every desktop page builds from. Styling lives in ui/kit.css and only reads NearSide
 * tokens; these components own structure and keyboard behaviour so the same thing looks and works the same everywhere.
 */

export type Level='settled'|'resting'|'lifted'
export type Tint='accent'|'amber'|'red'
type SurfaceProps<T extends keyof React.JSX.IntrinsicElements>={as?:T,level?:Level,tint?:Tint|null,shape?:'card'|'sheet'}&React.ComponentPropsWithoutRef<T>

/** A surface at one of the three NovaLevel heights. Done things settle, plain content rests, live or waiting things lift. */
export function Surface<T extends keyof React.JSX.IntrinsicElements='div'>({as,level='resting',tint,shape,className,...props}:SurfaceProps<T>){
 const Tag=(as??'div') as any
 return <Tag {...props} className={`nv-surface${className?` ${className}`:''}`} data-level={level} data-tint={level==='lifted'&&tint?tint:undefined} data-shape={shape==='sheet'?'sheet':undefined}/>
}

export type Tone='neutral'|'accent'|'ok'|'amber'|'red'
export function StatusChip({tone='neutral',className,...props}:{tone?:Tone}&React.HTMLAttributes<HTMLSpanElement>){
 return <span {...props} className={`nv-status${className?` ${className}`:''}`} data-tone={tone}/>
}

export function ProcessChip({className,...props}:React.HTMLAttributes<HTMLSpanElement>){
 return <span {...props} className={`nv-process${className?` ${className}`:''}`}/>
}

export type SegmentOption<V extends string>={value:V,label:React.ReactNode,disabled?:boolean}
/** A tab-like segmented switch; arrow keys move, only the selected segment is a tab stop. */
export function Segmented<V extends string>({options,value,onChange,label,className,role='tablist'}:{options:SegmentOption<V>[],value:V,onChange:(value:V)=>void,label:string,className?:string,role?:'tablist'|'group'}){
 const tabs=role==='tablist'
 const move=(event:React.KeyboardEvent,index:number)=>{
  const step=['ArrowRight','ArrowDown'].includes(event.key)?1:['ArrowLeft','ArrowUp'].includes(event.key)?-1:0
  if(!step)return
  event.preventDefault()
  const enabled=options.filter(option=>!option.disabled);if(!enabled.length)return
  const at=enabled.findIndex(option=>option.value===options[index]!.value),next=enabled[(at+step+enabled.length)%enabled.length]!
  onChange(next.value)
  const node=(event.currentTarget.parentElement?.querySelector(`[data-value="${next.value}"]`) as HTMLElement|null);node?.focus()
 }
 return <div className={`nv-segmented${className?` ${className}`:''}`} role={role} aria-label={label}>{options.map((option,index)=>{const selected=option.value===value;return <button key={option.value} type="button" className="nv-segment" data-value={option.value} role={tabs?'tab':undefined} aria-selected={tabs?selected:undefined} aria-pressed={tabs?undefined:selected} tabIndex={selected?0:-1} disabled={option.disabled} onClick={()=>{if(!selected)onChange(option.value)}} onKeyDown={event=>move(event,index)}>{option.label}</button>})}</div>
}

export type MenuOption<V extends string>={value:V,label:string,caption?:string,icon:React.ReactNode,shortcut?:string,disabled?:boolean}
/**
 * A trigger that shows only the current choice as an icon, and opens a menu of every choice with its name, a one-line
 * caption and shortcut. Enter/Space/ArrowUp open it, arrows move, Escape or a click outside closes it.
 */
export function ChoiceMenu<V extends string>({options,value,onChange,label,disabled,active,triggerProps,side='top'}:{options:MenuOption<V>[],value:V,onChange:(value:V)=>void,label:string,disabled?:boolean,active?:boolean,triggerProps?:React.ButtonHTMLAttributes<HTMLButtonElement>&Record<`data-${string}`,string|undefined>,side?:'top'|'bottom'}){
 const [open,setOpen]=useState(false),anchor=useRef<HTMLSpanElement>(null),trigger=useRef<HTMLButtonElement>(null),id=useId()
 const current=options.find(option=>option.value===value)??options[0]!
 useEffect(()=>{
  if(!open)return
  const first=anchor.current?.querySelector<HTMLElement>('[aria-checked="true"]')??anchor.current?.querySelector<HTMLElement>('[role="menuitemradio"]');first?.focus()
  const away=(event:PointerEvent)=>{if(!anchor.current?.contains(event.target as Node))setOpen(false)}
  document.addEventListener('pointerdown',away);return()=>document.removeEventListener('pointerdown',away)
 },[open])
 useEffect(()=>{if(disabled)setOpen(false)},[disabled])
 const close=(focus=true)=>{setOpen(false);if(focus)trigger.current?.focus()}
 const items=(event:React.KeyboardEvent)=>{
  const list=[...(anchor.current?.querySelectorAll<HTMLElement>('[role="menuitemradio"]:not(:disabled)')??[])],at=list.indexOf(document.activeElement as HTMLElement)
  if(event.key==='Escape'||event.key==='Tab'){event.preventDefault();event.stopPropagation();close();return}
  const step=event.key==='ArrowDown'?1:event.key==='ArrowUp'?-1:0
  if(step&&list.length){event.preventDefault();event.stopPropagation();list[(at+step+list.length)%list.length]!.focus()}
  else if(event.key==='Home'||event.key==='End'){event.preventDefault();list[event.key==='Home'?0:list.length-1]?.focus()}
 }
 return <span ref={anchor} className="nv-menu-anchor">
  <button ref={trigger} type="button" {...triggerProps} className={`nv-icon-button nv-choice${triggerProps?.className?` ${triggerProps.className}`:''}`} aria-label={`${label}${currentLanguage()==='en'?': ':'：'}${current.label}`} aria-haspopup="menu" aria-expanded={open} aria-controls={open?id:undefined} aria-pressed={active?true:undefined} disabled={disabled} title={triggerProps?.title??`${current.label}${current.caption?` · ${current.caption}`:''}`} onClick={()=>setOpen(value=>!value)} onKeyDown={event=>{triggerProps?.onKeyDown?.(event);if(event.defaultPrevented)return;if(event.key==='ArrowUp'||event.key==='ArrowDown'){event.preventDefault();setOpen(true)}}}>
   {current.icon}<ChevronDown className="nv-choice-caret" aria-hidden="true"/>
  </button>
  {open&&<div id={id} className="nv-menu" role="menu" aria-label={label} data-side={side} onKeyDown={items}>{options.map(option=><button key={option.value} type="button" className="nv-menu-item" role="menuitemradio" aria-checked={option.value===value} disabled={option.disabled} onClick={()=>{close();if(option.value!==value)onChange(option.value)}}>{option.icon}<span>{option.label}{option.caption&&<small className="nv-menu-caption">{option.caption}</small>}</span>{option.shortcut?<kbd className="nv-menu-key">{option.shortcut}</kbd>:<span/>}</button>)}</div>}
 </span>
}
