import {CodexTransportError} from '../codex/app-server-transport.js'

function object(value:unknown):Record<string,unknown>|null {
  return value!==null&&typeof value==='object'&&!Array.isArray(value)?value as Record<string,unknown>:null
}

function refuse(reason:string):never {
  throw new CodexTransportError('unsupported_protocol',{method:'session/new',server_code:null,message:`codex_acp_${reason}`})
}

export function verifyCodexWorkerVersion(version:unknown):void {
  if(typeof version!=='string'||!/^\d+\.\d+\.\d+$/u.test(version))refuse('version_unconfirmed')
  const [major=0,minor=0]=version.split('.').map(Number)
  if(major<2||(major===2&&minor<5))refuse('version_too_old')
  // ACP does not expose the reviewer. Only this reviewed release maps read-only to user/readOnly.
  if(version!=='2.5.0')refuse('reviewer_unconfirmed')
}

export function verifyCodexWorkerMode(value:unknown,update=false):void {
  const response=object(value),modes=object(response?.modes)
  const options=Array.isArray(response?.configOptions)?response.configOptions:[]
  const modeOptions=options.map(object).filter(option=>option?.id==='mode'||option?.category==='mode')
  const reviewerOptions=options.map(object).filter(option=>typeof option?.id==='string'&&['reviewer','approvalsReviewer','approvals_reviewer'].includes(option.id)||option?.category==='reviewer')
  const ids=[...(modes&&Object.hasOwn(modes,'currentModeId')?[modes.currentModeId]:[]),...modeOptions.map(option=>option?.currentValue)]
  if(!ids.length&&!update)refuse('mode_unconfirmed')
  if(ids.some(id=>id!=='read-only'))refuse('mode_not_read_only')
  if(reviewerOptions.some(option=>option?.currentValue!=='user'))refuse('reviewer_not_user')
  for(const source of [response,modes,...modeOptions]){
    for(const key of ['approvalsReviewer','reviewer'])if(source&&Object.hasOwn(source,key)&&source[key]!=='user')refuse('reviewer_not_user')
  }
}
