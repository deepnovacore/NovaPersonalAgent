import {useEffect,useState} from 'react'
import {portraitFor,onStillReady} from '../persona-stills.mjs'
/** A persona portrait that holds its first frame under Reduce Motion, redrawn once that frame is ready. */
export function usePortrait(){
 const [,redraw]=useState(0)
 useEffect(()=>onStillReady(()=>redraw(value=>value+1)),[])
 return portraitFor as (url:string|undefined)=>string|undefined
}
