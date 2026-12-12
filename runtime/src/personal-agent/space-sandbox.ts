import {existsSync,realpathSync} from 'node:fs'
import {homedir,tmpdir} from 'node:os'
import {basename,dirname,isAbsolute,join,resolve,sep} from 'node:path'

/**
 * OS-level confinement for the shell of a task delegated from another device (docs/specs/space-task-sandbox.md).
 * Approvals decide whether a command runs; this decides what it can touch once it does. macOS only: elsewhere a
 * delegated shell keeps the approval layer alone and its result says `sandbox: 'unavailable'`.
 */
export interface ShellSandbox {
 /** Subpaths a command may write. Everything else is read-only. */
 readonly writable:readonly string[]
 /** Subpaths a command may not read (credentials and NearSide's own state). */
 readonly deniedReads:readonly string[]
 /** Subpaths whose contents no command may read or list (an unattended run: every user's files); names stay visible. */
 readonly confinedReads?:readonly string[]
 /** Subpaths readable inside the confined ones (scratch, toolchains, tool caches); secrets and the data root stay denied. */
 readonly toolReadable?:readonly string[]
 /** Subpaths readable again inside a denied or confined one (the project, when it sits under NearSide's directory). */
 readonly readable:readonly string[]
 /** The task's mode was read-only when the command started. */
 readonly readOnly:boolean
}

export const SANDBOX_EXEC='/usr/bin/sandbox-exec'
export function shellSandboxAvailable(platform:NodeJS.Platform=process.platform,exists:(path:string)=>boolean=existsSync):boolean{
 return platform==='darwin'&&exists(SANDBOX_EXEC)
}

/** Resolved through links, so /tmp and /var match the /private paths the kernel checks. */
function real(path:string):string{try{return realpathSync(path)}catch{return path}}

/**
 * The scratch folders a delegated task may always write: the user's temporary folder and the system ones, resolved
 * through links (/tmp is /private/tmp on macOS). The sandbox keeps them writable; a file tool writing inside one is
 * not "outside the project" either (feedback 12-10: a scratch file needs no approval card).
 */
export function scratchDirs(temporary:string=tmpdir(),platform:NodeJS.Platform=process.platform):string[]{
 // Windows has no system scratch folders of that name: `/var/tmp` would resolve to a folder on the current drive.
 return [...new Set((platform==='win32'?[temporary]:[temporary,'/tmp','/private/tmp','/var/tmp','/private/var/tmp']).map(real))]
}
/** Whether `resolved` (a path already resolved through links) lies strictly inside one of the scratch folders. */
export function inScratch(resolved:string,temporary?:string):boolean{
 if(!isAbsolute(resolved))return false
 const path=resolve(resolved)
 return scratchDirs(temporary).some(dir=>path.startsWith(dir.endsWith(sep)?dir:dir+sep))
}

/**
 * Where package managers keep caches: a sandboxed `npm install` still needs them. Not in read-only mode. Named tool
 * caches only: the rest of ~/Library/Caches (other apps, NearSide's own build caches) stays read-only.
 */
const CACHE_DIRS=['.npm','.cache','.pnpm-store','.yarn','.bun/install/cache','.cargo/registry','go/pkg/mod',
 ...['pnpm','Yarn','pip','go-build','node-gyp','ms-playwright','Homebrew','CocoaPods','org.swift.swiftpm'].map(dir=>`Library/Caches/${dir}`)]
/** Never readable from a delegated command: keys, cloud and git credentials, keychains, NearSide's own data. */
const SECRET_DIRS=['.ssh','.aws','.gnupg','.kube','.docker','.config/gh','.config/gcloud','.netrc','.git-credentials','Library/Keychains','.nova-personal-agent','.nova-audio-agent','.nearside-server',
 // The desktop app's profiles (clients/desktop/src/main/desktop-identity.mjs): settings, keys in safeStorage, its runtime home.
 ...['Nova Personal Agent','@nova-personal-agent/desktop','Nova Audio Agent Ambient Orb','@nova-audio-agent/ambient-orb'].map(dir=>`Library/Application Support/${dir}`)]

/**
 * Where per-user toolchains keep what runs (binaries, runtimes), not what the user writes: an unattended run whose
 * home is confined still needs to start node, python or cargo. Sources and credentials beside them (`~/go/src`,
 * `~/.cargo/credentials.toml`) stay out.
 */
const TOOLCHAIN_DIRS=['.nvm','.volta','.fnm','.bun/bin','.deno/bin','.cargo/bin','.rustup','.pyenv','.asdf','.local/bin','.local/pipx','.local/share/pipx','.local/share/mise','go/bin','.sdkman']
/** Tool caches a confined run may read back. Not all of ~/.cache: tokens live there too (Hugging Face's, for one). */
const READ_CACHES=[...CACHE_DIRS.filter(dir=>dir!=='.cache'),...['pip','uv','node-gyp','ms-playwright','go-build','pnpm','yarn','deno','pypoetry'].map(dir=>`.cache/${dir}`)]

/** Folders in home that hold the user's own files: a PATH entry inside one opens nothing. */
const PERSONAL_DIRS=new Set(['Desktop','Documents','Downloads','Pictures','Movies','Music','Public'])
/**
 * What PATH entries in home need (a conda env, a version manager, ~/Library/pnpm): the entry itself, and for a
 * `<prefix>/bin` the libraries of that prefix. Never home itself, a personal folder or a secret one.
 */
function pathInstalls(home:string,path:string|undefined):string[]{
 const out:string[]=[],secrets=SECRET_DIRS.map(dir=>join(home,dir))
 const inside=(path:string,root:string)=>path===root||path.startsWith(root+sep)
 for(const raw of (path??'').split(':')){
  if(!isAbsolute(raw))continue
  // Through links too: a linked bin folder is read where it really is.
  const entry=real(resolve(raw))
  if(!entry.startsWith(home+sep)||PERSONAL_DIRS.has(entry.slice(home.length+1).split(sep)[0]!)||secrets.some(dir=>inside(entry,dir)||inside(dir,entry)))continue
  out.push(entry)
  const prefix=dirname(entry)
  if(basename(entry)==='bin'&&prefix!==home)out.push(join(prefix,'lib'),join(prefix,'libexec'))
 }
 return out
}

/** A data root that is home itself (or above it) would hide everything; the named secret folders still cover it then. */
function dataRoot(path:string|undefined,home:string):string[]{
 if(!path)return []
 const root=real(path)
 return root===home||home.startsWith(root.endsWith(sep)?root:root+sep)||root===sep?[]:[root]
}
/**
 * `dataRoot`: the runtime's own data directory (`dirname(host.options.path)`), which `--home` or a custom data dir moves.
 * `confineReads`: nobody is there to approve anything (a scheduled run), so the user's files are not readable at all:
 * only the project, scratch folders, toolchains and tool caches are, besides the system itself.
 */
export function spaceShellSandbox(input:{project:string;readOnly:boolean;dataRoot?:string;home?:string;temporary?:string;confineReads?:boolean;path?:string}):ShellSandbox{
 const home=real(input.home??homedir()),project=real(input.project)
 const scratch=scratchDirs(input.temporary),caches=CACHE_DIRS.map(dir=>join(home,dir))
 return {
  readOnly:input.readOnly,
  // A confined run writes only the caches it may read: a token under ~/.cache is not overwritten either.
  writable:input.readOnly?scratch:[project,...scratch,...(input.confineReads?READ_CACHES.map(dir=>join(home,dir)):caches)],
  deniedReads:[...SECRET_DIRS.map(dir=>join(home,dir)),...dataRoot(input.dataRoot,home)],
  ...(input.confineReads?{confinedReads:[...new Set(['/Users','/Volumes',home])]}:{}),
  ...(input.confineReads?{toolReadable:[...new Set([...scratch,...READ_CACHES.map(dir=>join(home,dir)),...TOOLCHAIN_DIRS.map(dir=>join(home,dir)),...pathInstalls(home,input.path??process.env.PATH)])]}:{}),
  readable:[project],
 }
}

const literal=(path:string)=>`"${path.replace(/\\/gu,'\\\\').replace(/"/gu,'\\"')}"`
const paths=(list:readonly string[])=>list.map(path=>`(subpath ${literal(path)})`).join(' ')

/**
 * A Seatbelt profile. Among rules on the same operation the later wins, so the order is: allow everything, deny every
 * write, allow the writable paths, hide the contents of confined folders and give the tool paths back, deny the secret
 * reads (and writes), then give the project back. A rule naming one operation (file-read-data) outranks a wildcard one
 * (file-read*) whatever the order, so a confined profile repeats each read rule by name. Confinement hides data, not
 * metadata: path lookups and getcwd still work through /Users. Devices stay writable.
 */
export function seatbeltProfile(sandbox:ShellSandbox):string{
 const confined=sandbox.confinedReads??[],tools=sandbox.toolReadable??[]
 const named=(rule:string)=>confined.length?[rule]:[]
 return [
  '(version 1)',
  '(allow default)',
  '(deny file-write*)',
  `(allow file-write* ${paths(sandbox.writable)} (subpath "/dev"))`,
  ...named(`(deny file-read-data ${paths(confined)})`),
  ...(confined.length&&tools.length?[`(allow file-read* ${paths(tools)})`,`(allow file-read-data ${paths(tools)})`]:[]),
  `(deny file-read* file-write* ${paths(sandbox.deniedReads)})`,
  ...named(`(deny file-read-data ${paths(sandbox.deniedReads)})`),
  `(allow file-read* ${paths(sandbox.readable)})`,
  ...named(`(allow file-read-data ${paths(sandbox.readable)})`),
  // Read-only: the project stays unwritable even where it sits inside a scratch folder.
  sandbox.readOnly?`(deny file-write* ${paths(sandbox.readable)})`:`(allow file-write* ${paths(sandbox.readable)})`,
  '',
 ].join('\n')
}
