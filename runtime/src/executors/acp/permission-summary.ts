import {lstatSync,realpathSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {basename,dirname,isAbsolute,join,relative,resolve} from 'node:path'

const object=(value:unknown):Record<string,unknown>=>value!==null&&typeof value==='object'&&!Array.isArray(value)?value as Record<string,unknown>:{}
const escapes=(rel:string)=>isAbsolute(rel)||rel.split(/[\\/]/u)[0]==='..'
/** realpath of the deepest existing ancestor plus the not-yet-existing tail, so symlinks cannot be used to leave the workspace. null = unresolvable (e.g. dangling symlink). */
function realish(path:string):string|null {
  let head=path,tail=''
  for(;;){
    try{lstatSync(head);break}catch{ /* missing: climb */ }
    const up=dirname(head);if(up===head)return null;tail=join(basename(head),tail);head=up
  }
  try{return join(realpathSync.native(head),tail)}catch{return null}
}
/** Fail-closed: anything that is not provably inside the (real) workspace — `~`, `file:` URIs, drive paths, `..`, symlink escapes — is outside. */
export function insideWorkspace(cwd:string,value:string):boolean {
  if(value.trim()===''||value.includes('\0'))return false
  if(value==='~'||value.startsWith('~/')||value.startsWith('~\\'))return false
  let path=value
  if(/^file:/iu.test(value)){try{path=fileURLToPath(value)}catch{return false}}
  else if(/^[A-Za-z][A-Za-z0-9+.-]+:\/\//u.test(value))return false
  if(/^[A-Za-z]:[\\/]/u.test(path)&&process.platform!=='win32')return false
  if(path.split(/[\\/]/u).includes('..'))return false
  const root=realish(resolve(cwd)),target=realish(resolve(cwd,path))
  return root!==null&&target!==null&&!escapes(relative(root,target))
}
/** Collects every string in the structured input (bounded); null when the shape is too large or deep to trust. */
function strings(value:unknown,out:string[]=[],depth=0):string[]|null {
  if(typeof value==='string'){if(value.length>4096)return null;out.push(value);return out}
  if(value===null||value===undefined||typeof value==='number'||typeof value==='boolean')return out
  if(depth>=6||typeof value!=='object')return null
  const items=Object.values(value as object)
  if(items.length>200)return null
  for(const item of items)if(!strings(item,out,depth+1))return null
  return out
}

/** Longest approval text shown; a request that does not fit is refused rather than shown in part. */
export const PERMISSION_SUMMARY_LIMIT=2000

/**
 * Only structured operation fields enter the approval UI; never serialize raw ACP input.
 * `complete` is false when the request cannot be shown in full; `contained` is false when any target leaves the workspace.
 */
export function permissionSummary(tool:unknown,cwd:string,scrub:(text:string)=>string):{text:string;complete:boolean;contained:boolean} {
  const call=object(tool),input=object(call.rawInput)
  const displayPath=(value:string)=>{
    if(!isAbsolute(value)&&! /^[A-Za-z]:[\\/]/u.test(value))return value
    const path=relative(cwd,value)
    if(path==='')return '.'
    if(escapes(path))return '~'
    return path
  }
  const locations=Array.isArray(call.locations)?call.locations:[]
  // Every string the agent supplied is both shown and checked, so whatever escalates a request is visible to the approver.
  const found=strings([call.rawInput,locations.map(location=>object(location).path)]),targets=found??[]
  const command=typeof input.command==='string'?input.command:''
  const safe=(text:string)=>scrub(text).replace(/(?<![\w:])(?:[A-Za-z]:[\\/]|\/)[^\s"'<>`|;,)\]}]+/gu,displayPath).replace(/[\x00-\x1f\x7f]/gu,' ')
  const kind=typeof call.kind==='string'?call.kind:'other'
  // Titles may contain raw JSON from adapters. They are not an approval data source.
  const target=[...new Set(targets.map(path=>safe(displayPath(path))))].join(', ')
  const text=[`动作：${safe(kind)}`,target?`目标：${target}`:'',command?`命令：${safe(command)}`:''].filter(Boolean).join('\n')
  return {text:text.slice(0,PERMISSION_SUMMARY_LIMIT),complete:found!==null&&text.length<=PERMISSION_SUMMARY_LIMIT,contained:!command&&found!==null&&found.length>0&&found.every(value=>insideWorkspace(cwd,value))}
}
