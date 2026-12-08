/**
 * First frames of the animated persona portraits, drawn at run time from the approved files (nothing new is shipped):
 * under Reduce Motion a portrait holds its first frame, as on the phone. Until the frame is ready the animated file is
 * returned, so a portrait never goes blank.
 */
const stills=new Map(),waiting=new Map()
const listeners=new Set()
export const reducedMotion=()=>Boolean(globalThis.matchMedia?.('(prefers-reduced-motion: reduce)')?.matches)
/** The still for `url` when Reduce Motion is on (once drawn), otherwise `url` itself. */
export function portraitFor(url){
 if(!url||!reducedMotion())return url
 const still=stills.get(url)
 if(still)return still
 draw(url)
 return url
}
/** Called whenever a new still is ready, so a view can draw again. */
export function onStillReady(listener){listeners.add(listener);return()=>{listeners.delete(listener)}}
function draw(url){
 if(waiting.has(url)||typeof Image==='undefined'||typeof document==='undefined')return
 const image=new Image()
 waiting.set(url,image)
 image.onload=()=>{
  try{const canvas=document.createElement('canvas');canvas.width=image.naturalWidth;canvas.height=image.naturalHeight;canvas.getContext('2d')?.drawImage(image,0,0);stills.set(url,canvas.toDataURL('image/png'));for(const listener of [...listeners])listener()}
  catch{/* keep the file itself */}
 }
 image.src=url
}
