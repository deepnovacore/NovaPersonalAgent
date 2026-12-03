import {AcpProcessScope} from './process-owner.js'
import {cleanupAcpGuardian} from './guardian-cleanup.js'

const token=process.argv[2]
if(!token||!/^[-a-f0-9]{36}$/u.test(token)||!process.send)throw Error('guardian_invalid_input')
const scope=new AcpProcessScope(token)
let closing=false
let pgid:number|undefined
process.once('disconnect',()=>{
  if(closing)return
  closing=true
  void cleanupAcpGuardian(scope,signal=>{if(pgid)try{process.kill(-pgid,signal)}catch(error){if((error as NodeJS.ErrnoException).code!=='ESRCH')throw error}}).then(()=>process.exit(0),()=>process.exit(1))
})
process.on('message',message=>{
  if(message&&typeof message==='object'&&'pgid' in message&&Number.isSafeInteger(message.pgid)&&Number(message.pgid)>1)pgid=Number(message.pgid)
  if(message==='done'){closing=true;process.disconnect();process.exit(0)}
})
process.send('ready')
