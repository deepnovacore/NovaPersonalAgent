import {existsSync,realpathSync} from 'node:fs'
import {homedir,tmpdir} from 'node:os'
import {join,sep} from 'node:path'

/**
 * OS-level confinement for the shell of a task delegated from another device (docs/specs/space-task-sandbox.md).
 * Approvals decide whether a command runs; this decides what it can touch once it does. macOS only: elsewhere a
 * delegated shell keeps the approval layer alone and its result says `sandbox: 'unavailable'`.
 */
export interface ShellSandbox {
 /** Subpaths a command may write. Everything else is read-only. */
 readonly writable:readonly string[]
 /** Subpaths a command may not read (credentials and Nova's own state). */
 readonly deniedReads:readonly string[]
 /** Subpaths readable again inside a denied one (the project, when it sits under Nova's directory). */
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
 * Where package managers keep caches: a sandboxed `npm install` still needs them. Not in read-only mode. Named tool
 * caches only: the rest of ~/Library/Caches (other apps, Nova's own build caches) stays read-only.
 */
const CACHE_DIRS=['.npm','.cache','.pnpm-store','.yarn','.bun/install/cache','.cargo/registry','go/pkg/mod',
 ...['pnpm','Yarn','pip','go-build','node-gyp','ms-playwright','Homebrew','CocoaPods','org.swift.swiftpm'].map(dir=>`Library/Caches/${dir}`)]
/** Never readable from a delegated command: keys, cloud and git credentials, keychains, Nova's own data. */
const SECRET_DIRS=['.ssh','.aws','.gnupg','.kube','.docker','.config/gh','.config/gcloud','.netrc','.git-credentials','Library/Keychains','.nova-personal-agent','.nova-audio-agent','.nearside-server',
 // The desktop app's profiles (clients/desktop/src/main/desktop-identity.mjs): settings, keys in safeStorage, its runtime home.
 ...['Nova Personal Agent','@nova-personal-agent/desktop','Nova Audio Agent Ambient Orb','@nova-audio-agent/ambient-orb'].map(dir=>`Library/Application Support/${dir}`)]

/** A data root that is home itself (or above it) would hide everything; the named secret folders still cover it then. */
function dataRoot(path:string|undefined,home:string):string[]{
 if(!path)return []
 const root=real(path)
 return root===home||home.startsWith(root.endsWith(sep)?root:root+sep)||root===sep?[]:[root]
}
/** `dataRoot`: the runtime's own data directory (`dirname(host.options.path)`), which `--home` or a custom data dir moves. */
export function spaceShellSandbox(input:{project:string;readOnly:boolean;dataRoot?:string;home?:string;temporary?:string}):ShellSandbox{
 const home=real(input.home??homedir()),project=real(input.project),temporary=real(input.temporary??tmpdir())
 const scratch=[temporary,'/private/tmp','/private/var/tmp']
 return {
  readOnly:input.readOnly,
  writable:input.readOnly?scratch:[project,...scratch,...CACHE_DIRS.map(dir=>join(home,dir))],
  deniedReads:[...SECRET_DIRS.map(dir=>join(home,dir)),...dataRoot(input.dataRoot,home)],
  readable:[project],
 }
}

const literal=(path:string)=>`"${path.replace(/\\/gu,'\\\\').replace(/"/gu,'\\"')}"`
const paths=(list:readonly string[])=>list.map(path=>`(subpath ${literal(path)})`).join(' ')

/**
 * A Seatbelt profile. Later rules win, so the order is: allow everything, deny every write, allow the writable
 * paths, deny the secret reads (and writes), then give the project back. Devices (/dev/null, ttys) stay writable.
 */
export function seatbeltProfile(sandbox:ShellSandbox):string{
 return [
  '(version 1)',
  '(allow default)',
  '(deny file-write*)',
  `(allow file-write* ${paths(sandbox.writable)} (subpath "/dev"))`,
  `(deny file-read* file-write* ${paths(sandbox.deniedReads)})`,
  `(allow file-read* ${paths(sandbox.readable)})`,
  // Read-only: the project stays unwritable even where it sits inside a scratch folder.
  sandbox.readOnly?`(deny file-write* ${paths(sandbox.readable)})`:`(allow file-write* ${paths(sandbox.readable)})`,
  '',
 ].join('\n')
}
