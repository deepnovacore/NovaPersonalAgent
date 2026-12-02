import type {FeishuChatChoice,OrchSnapshot} from './types'

export type Step='connect'|'chats'|'mode'
export type WizardState={step:Step;selected:string[];mode:'suggest'|'observe'|'auto'}
export type WizardAction={type:'next'}|{type:'back'}|{type:'mode';mode:WizardState['mode']}|{type:'all'|'selection';ids:string[]}
export const STEPS:readonly Step[]=['connect','chats','mode']

export const initialWizard=(chats:FeishuChatChoice[]=[],mode:WizardState['mode']='suggest'):WizardState=>({step:'connect',selected:chats.filter(c=>c.selected).map(c=>c.chat_id),mode})
export function canAdvance(state:WizardState,connected:boolean){
 if(state.step==='connect')return connected
 if(state.step==='chats')return state.selected.length>0
 return true
}
export function wizardReducer(state:WizardState,action:WizardAction):WizardState{
 switch(action.type){
  case 'next':{const i=STEPS.indexOf(state.step);return i<STEPS.length-1?{...state,step:STEPS[i+1]}:state}
  case 'back':{const i=STEPS.indexOf(state.step);return i>0?{...state,step:STEPS[i-1]}:state}
  case 'all':return {...state,selected:[...new Set([...state.selected,...action.ids])]}
  case 'selection':return {...state,selected:action.ids}
  case 'mode':return {...state,mode:action.mode}
 }
}
/** Most recently active first; chats without activity sink; the search is a plain substring match, never a regex. */
export function visibleChats(chats:FeishuChatChoice[],query:string){
 const q=query.trim().toLowerCase()
 return chats.filter(c=>!q||c.name.toLowerCase().includes(q)).sort((a,b)=>(Date.parse(b.last_active??'')||0)-(Date.parse(a.last_active??'')||0))
}
/** The page shows the wizard until Feishu has been configured, or when the user chooses to reselect. */
export const needsOnboarding=(orch:OrchSnapshot|null|undefined)=>orch?.feishu.state==='needs_setup'
