/**
 * Orders support-model calls. Foreground work (a profile or todo synthesis the user is waiting on) starts at once;
 * background work starts in order, never while foreground work is in flight, and only while fewer background calls
 * are running than the call's own `width` allows (one unless it says otherwise).
 * Nothing already sent is interrupted. A background task is told whether it had to wait, so it can check again that
 * what it is about to send is still allowed.
 */
export type ModelPriority='foreground'|'background'
export class ModelLane{
 #foreground=0;#background=0;#waiting:{start:()=>void;width:number}[]=[]
 run<T>(priority:ModelPriority,task:(waited:boolean)=>Promise<T>,signal?:AbortSignal,width=1):Promise<T>{
  // A task that throws before returning its promise still gives its place back.
  const settle=async(release:()=>void,waited:boolean)=>{try{return await task(waited)}finally{release();this.#drain()}}
  if(priority==='foreground'){this.#foreground++;return settle(()=>{this.#foreground--},false)}
  width=Math.max(1,Math.floor(width)||1)
  return new Promise<T>((resolve,reject)=>{
   // Admission and the call are one step: nothing can start or abort between taking the place and using it.
   let waited=false
   const entry={width,start:()=>{signal?.removeEventListener('abort',abort);settle(()=>{this.#background--},waited).then(resolve,reject)}}
   const abort=()=>{const index=this.#waiting.indexOf(entry);if(index>=0)this.#waiting.splice(index,1);reject(signal?.reason instanceof Error?signal.reason:Error('model_lane_aborted'));this.#drain()}
   if(signal?.aborted){abort();return}
   signal?.addEventListener('abort',abort,{once:true})
   this.#waiting.push(entry);this.#drain();waited=true
  })
 }
 #drain(){
  // In order: a call that may not start yet holds the ones behind it, so a wide job cannot starve a narrow one.
  while(!this.#foreground&&this.#waiting.length&&this.#background<this.#waiting[0]!.width){this.#background++;this.#waiting.shift()!.start()}
 }
 snapshot(){return {foreground:this.#foreground,background:this.#background,waiting:this.#waiting.length}}
}
