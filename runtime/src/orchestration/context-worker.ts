import {asPromise} from '../core/guards.js'
import {WorkerTurns, type CodexAppServerTransport} from '../executors/orchestration.js'

export type ContextReply=(prompt:string,signal:AbortSignal)=>Promise<string>
export type WorkerTransport=Pick<CodexAppServerTransport,'run'|'steer'|'close'> & Partial<Pick<CodexAppServerTransport,'preflight'>>

/** An unbound Feishu worker has no process, tool or project connection. */
export function contextWorker(reply:ContextReply,message:(text:string)=>void,idle:()=>void):WorkerTransport {
  const lifetime=new AbortController()
  let turn:AbortController|undefined
  const turns=new WorkerTurns(()=>asPromise(()=>{turn?.abort()}),()=>{ /* no permission turn to invalidate */ })
  return {
    async run(input,_observer,deadline,completion) {
      const limit=completion??deadline
      const signal=AbortSignal.any([lifetime.signal,AbortSignal.timeout(Math.max(1,limit.expiresAtMs-Date.now())),...(limit.signal?[limit.signal]:[])])
      signal.addEventListener('abort',()=>turns.close(),{once:true})
      let final=''
      const history:{instruction:string;answer:string}[]=[]
      try {
        await turns.run(input.workOrder,async prompt=>{
          if(signal.aborted)return {stopReason:'cancelled'}
          const controller=new AbortController()
          turn=controller
          try {
            const next=history.length||prompt!==input.workOrder
              ? input.workOrder+'\nPrior exchanges: '+JSON.stringify(history)+'\n'+prompt
              : input.workOrder
            const answer=(await reply(next,AbortSignal.any([signal,controller.signal]))).trim().slice(0,8000)
            if(signal.aborted||controller.signal.aborted)return {stopReason:'cancelled'}
            if(!answer)throw Error('empty_worker_response')
            final=answer
            message(final)
            history.push({instruction:prompt===input.workOrder?'':prompt.slice(0,4000),answer:final.slice(0,4000)})
            if(history.length>4)history.shift()
            return {stopReason:'end_turn'}
          }catch(error){
            if(signal.aborted||controller.signal.aborted)return {stopReason:'cancelled'}
            throw error
          }finally{turn=undefined}
        },idle)
        if(!signal.aborted&&final)return {classification:'completed',code:'completed',turnStartWritten:true,completion:{status:'completed',final_text:final,internal_activity:0}}
      }catch{ /* model errors settle the task without replaying the request */ }
      return {classification:'refused',code:'turn_failed',turnStartWritten:true,completion:null}
    },
    async steer(input,deadline) {
      const signal=AbortSignal.any([lifetime.signal,AbortSignal.timeout(Math.max(1,deadline.expiresAtMs-Date.now())),...(deadline.signal?[deadline.signal]:[])])
      const written=await turns.input(input.instruction,signal)
      return {written,code:written?'accepted':'no_active_turn'}
    },
    close(){return asPromise(()=>{lifetime.abort();turns.close()})},
  }
}
