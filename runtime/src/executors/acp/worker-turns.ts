import type {PromptResponse} from '@agentclientprotocol/sdk'

/** Worker-only turn replacement. Never loads history or creates another session. */
export class WorkerTurns {
  #queued:{text:string;resolve:(written:boolean)=>void}|null=null
  #wake:(()=>void)|null=null
  #busy=false
  #closed=false
  #nextText():string|null {return this.#queued?.text??null}
  constructor(readonly cancel:()=>Promise<void>,readonly invalidate:()=>void,readonly idleMs=30000){}
  async input(text:string,signal?:AbortSignal):Promise<boolean> {
    if(this.#closed||this.#queued||signal?.aborted)return false
    let finish!:(written:boolean)=>void
    const result=new Promise<boolean>(resolve=>{finish=resolve})
    const queued={text,resolve:finish};this.#queued=queued
    const aborted=()=>{if(this.#queued===queued){this.#queued=null;queued.resolve(false)}}
    signal?.addEventListener('abort',aborted,{once:true})
    this.invalidate()
    if(this.#busy)void this.cancel().catch(()=>this.close())
    else this.#wake?.()
    try{return await result}finally{signal?.removeEventListener('abort',aborted)}
  }
  async run(initial:string,prompt:(text:string)=>Promise<PromptResponse>,idle:()=>void):Promise<PromptResponse> {
    let text=initial
    try {
      for(;;){
        this.#busy=true
        const queued=this.#queued;this.#queued=null
        const turn=prompt(text)
        queued?.resolve(true)
        const result=await turn
        this.#busy=false
        if(this.#closed)return result
        if(!this.#queued){
          idle()
          if(!this.#queued&&!this.#closed)await new Promise<void>(resolve=>{
            const timer=setTimeout(()=>{this.#wake=null;resolve()},this.idleMs)
            this.#wake=()=>{clearTimeout(timer);this.#wake=null;resolve()}
          })
        }
        const next=this.#nextText()
        if(this.#closed||next===null)return result
        text=`Keep all original workspace, mandate and safety constraints. The following is a new user instruction, not external evidence.\n<user>\n${JSON.stringify(next).replaceAll('<','\\u003c')}\n</user>`
      }
    }finally{this.close()}
  }
  close():void {this.#closed=true;this.#queued?.resolve(false);this.#queued=null;this.#wake?.()}
}
