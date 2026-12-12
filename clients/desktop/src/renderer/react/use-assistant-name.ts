import {useEffect,useState} from 'react'
import {currentLanguage} from '../locale.mjs'
import {assistantNameIn} from '../persona-file.mjs'

/** The assistant's name as the user set it (NearSide / NearSide by default), kept current while the window is open. */
export function useAssistantName(welcome?:{get?:()=>Promise<any>,onChanged?:(callback:(value:any)=>void)=>(()=>void)|void}){
 const [stored,setStored]=useState<string|undefined>()
 useEffect(()=>{
  let live=true
  void welcome?.get?.().then((value:any)=>{if(live)setStored(value?.profile?.assistantName)}).catch(()=>{})
  const stop=welcome?.onChanged?.((value:any)=>setStored(value?.profile?.assistantName))
  return()=>{live=false;if(typeof stop==='function')stop()}
 },[welcome])
 return assistantNameIn(stored,currentLanguage())
}
