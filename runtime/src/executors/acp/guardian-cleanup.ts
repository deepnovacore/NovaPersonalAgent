/** Failed process enumeration must not skip escalation for the already-owned process group. */
export async function cleanupAcpGuardian(scope:{signal:(signal:'SIGTERM'|'SIGKILL')=>Promise<void>},group:(signal:'SIGTERM'|'SIGKILL')=>void,pause:()=>Promise<void>=()=>new Promise(resolve=>setTimeout(resolve,500))):Promise<void> {
  let failure:unknown
  for(const signal of ['SIGTERM','SIGKILL'] as const){
    try{group(signal)}catch(error){failure=error}
    try{await scope.signal(signal)}catch(error){failure=error}
    if(signal==='SIGTERM')await pause()
  }
  if(failure)throw failure instanceof Error?failure:Error('guardian_cleanup_failed')
}
