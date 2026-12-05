import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {homedir} from 'node:os'
import {mkdir,realpath,rm,stat} from 'node:fs/promises'
import {isAbsolute,join} from 'node:path'
import {githubRepo} from './sources.js'
import type {OrchWorkspace} from './contracts.js'

const exec=promisify(execFile)
export type RepoRef=NonNullable<OrchWorkspace['repo']>
const samePath=(left:string,right:string)=>process.platform==='win32'?left.toLowerCase()===right.toLowerCase():left===right

/** `~`-abbreviated label for display. Paths outside the home directory keep only their last two segments. */
export function displayPath(path:string,home=homedir()):string {
  const parts=path.split(/[\\/]+/u).filter(Boolean)
  const homeParts=home.split(/[\\/]+/u).filter(Boolean)
  const inside=homeParts.length>0&&homeParts.every((part,index)=>parts[index]===part)
  const label=inside?['~',...parts.slice(homeParts.length)].join('/'):`…/${parts.slice(-2).join('/')}`
  return label.slice(0,120)
}

/** Accepts only github.com remotes (https, ssh and scp forms); credentials in the URL are discarded. */
export function remoteRepo(remote:string):RepoRef|null {
  const raw=remote.trim()
  try {
    const scp=/^(?:[\w.-]+@)?github\.com:([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+?)(?:\.git)?\/?$/u.exec(raw)
    if(scp)return githubRepo(`https://github.com/${scp[1]}/${scp[2]}`)
    const url=new URL(raw)
    if((url.protocol==='https:'||url.protocol==='ssh:')&&url.hostname==='github.com')return githubRepo(`https://github.com${url.pathname}`)
  }catch{ /* unsupported remote */ }
  return null
}
export const sameRepo=(left:{owner:string;name:string},right:{owner:string;name:string})=>`${left.owner}/${left.name}`.toLowerCase()===`${right.owner}/${right.name}`.toLowerCase()

const git=(directory:string,args:string[],env:Record<string,string>={})=>exec('git',['-c','core.fsmonitor=false','-C',directory,...args],{timeout:10000,maxBuffer:65536,env:{...process.env,GIT_TERMINAL_PROMPT:'0',GIT_OPTIONAL_LOCKS:'0',...env}})

export async function createWorkerWorktree(directory:string,root:string,workerId:string):Promise<string> {
  if(!/^[0-9a-f-]{36}$/.test(workerId))throw Error('workspace_invalid')
  await mkdir(root,{recursive:true,mode:0o700})
  const path=join(await realpath(root),workerId)
  const hooksDisabled=process.platform==='win32'?'NUL':'/dev/null'
  // Checkout runs before any worker approval exists, so it must stay local: no hooks and no Git LFS downloads.
  await git(directory,['-c',`core.hooksPath=${hooksDisabled}`,'-c','filter.lfs.process=','-c','filter.lfs.smudge=cat','-c','filter.lfs.required=false','worktree','add','--detach',path,'HEAD'],{GIT_LFS_SKIP_SMUDGE:'1'})
  return path
}

/** Best-effort removal of a worker worktree created for a run that never started; the run left nothing worth keeping. */
export async function removeWorkerWorktree(directory:string,path:string):Promise<void> {
  await git(directory,['worktree','remove','--force',path]).catch(()=>undefined)
  await rm(path,{recursive:true,force:true}).catch(()=>undefined)
}

/** Host-side check of a chosen folder: it must exist, be a git repository root and have a github.com `origin`. */
export async function inspectDirectory(input:string):Promise<{directory:string;identity:{dev:number;ino:number};origin:RepoRef}> {
  if(!isAbsolute(input)||/[\x00-\x1f\x7f]/u.test(input)||input.length>4096)throw Error('workspace_invalid')
  let directory:string,info
  try {directory=await realpath(input);info=await stat(directory)}catch{throw Error('workspace_invalid')}
  if(!info.isDirectory())throw Error('workspace_invalid')
  let top:string
  try {top=(await git(directory,['rev-parse','--show-toplevel'])).stdout.trim()}catch{throw Error('workspace_not_git_repo')}
  if(!samePath(await realpath(top).catch(()=>top),directory))throw Error('workspace_not_git_root')
  let remote:string
  try {remote=(await git(directory,['remote','get-url','origin'])).stdout}catch{throw Error('workspace_remote_missing')}
  const origin=remoteRepo(remote)
  if(!origin)throw Error('workspace_remote_unsupported')
  return {directory,identity:{dev:info.dev,ino:info.ino},origin}
}
