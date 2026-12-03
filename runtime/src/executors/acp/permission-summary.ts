import {isAbsolute,relative} from 'node:path'

const object=(value:unknown):Record<string,unknown>=>value!==null&&typeof value==='object'&&!Array.isArray(value)?value as Record<string,unknown>:{}
/** Longest approval text shown; a request that does not fit is refused rather than shown in part. */
export const PERMISSION_SUMMARY_LIMIT=2000

/**
 * Only structured operation fields enter the approval UI; never serialize raw ACP input.
 * `complete` is false when the request cannot be shown in full; `contained` is false when any target leaves the workspace.
 */
export function permissionSummary(tool:unknown,cwd:string,scrub:(text:string)=>string):{text:string;complete:boolean;contained:boolean} {
  const call=object(tool),input=object(call.rawInput)
  let contained=true
  const displayPath=(value:string)=>{
    if(!isAbsolute(value)&&! /^[A-Za-z]:[\\/]/u.test(value)){if(value.split(/[\\/]/u).includes('..'))contained=false;return value}
    const path=relative(cwd,value)
    if(path==='')return '.'
    if(path.startsWith('../')||isAbsolute(path)){contained=false;return '~'}
    return path
  }
  const locations=Array.isArray(call.locations)?call.locations:[]
  const targets=[...locations.map(location=>object(location).path),input.file_path,input.filePath,input.path,input.target].filter((value):value is string=>typeof value==='string')
  const command=typeof input.command==='string'?input.command:''
  const safe=(text:string)=>scrub(text).replace(/(?<![\w:])(?:[A-Za-z]:[\\/]|\/)[^\s"'<>`|;,)\]}]+/gu,displayPath).replace(/[\x00-\x1f\x7f]/gu,' ')
  const kind=typeof call.kind==='string'?call.kind:'other'
  // Titles may contain raw JSON from adapters. They are not an approval data source.
  const target=[...new Set(targets.map(path=>safe(displayPath(path))))].join(', ')
  const text=[`动作：${safe(kind)}`,target?`目标：${target}`:'',command?`命令：${safe(command)}`:''].filter(Boolean).join('\n')
  return {text:text.slice(0,PERMISSION_SUMMARY_LIMIT),complete:text.length<=PERMISSION_SUMMARY_LIMIT,contained:contained&&!command}
}
