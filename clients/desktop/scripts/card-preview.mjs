// Development-only: serves the timeline and profile pages with sample data and reloads on every source change.
//   npm run preview:cards --workspace @nova-personal-agent/desktop -- [--port 4173] [--data /absolute/private.json]
// `--data` takes a snapshot-shaped file or a live acceptance report; it is copied into the output directory, never the repository.
import {createHash} from 'node:crypto'
import {copyFile,mkdir,mkdtemp,rm,writeFile} from 'node:fs/promises'
import {homedir} from 'node:os'
import {dirname,join,resolve} from 'node:path'
import {fileURLToPath} from 'node:url'
import esbuild from 'esbuild'
import {canonical,inside,repo} from '../../../runtime/scripts/live/timeline-profile-common.mjs'

const here=dirname(fileURLToPath(import.meta.url))
const args=process.argv.slice(2),flag=name=>{const at=args.indexOf('--'+name);return at<0?undefined:args[at+1]}
const port=Number(flag('port')??process.env.PORT??4173),data=flag('data')
// Namespaced by worktree and port so concurrent previews never share mutable output.
const base=process.env.NOVA_PREVIEW_OUT,chosen=base??join(homedir(),'.cache','nova-build','card-preview',createHash('sha256').update(here).digest('hex').slice(0,12)+'-'+port)
// The output holds a copy of the private data file: neither may sit in the repository. Only the default namespaced directory is
// ever emptied; inside a directory named by NOVA_PREVIEW_OUT each run gets a new empty subdirectory, so nothing already there
// (a symlink, an earlier run's data.json) is followed, overwritten or served.
if(inside(canonical(chosen),repo)||data&&inside(canonical(data),repo)){console.error('ERROR the preview output and --data file must be outside the repository');process.exit(2)}
// Emptying the default directory would delete a data file kept inside it.
if(!base&&data&&inside(canonical(data),canonical(chosen))){console.error('ERROR --data may not be inside the preview output '+chosen);process.exit(2)}
if(!base)await rm(chosen,{recursive:true,force:true})
await mkdir(chosen,{recursive:true})
const out=base?await mkdtemp(join(chosen,'run-')):chosen
await writeFile(join(out,'index.html'),'<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Card preview</title><link rel="stylesheet" href="entry.css"><style>html,body{overflow:auto!important;height:auto!important}</style></head><body><div id="root"></div><script type="module" src="entry.js"></script></body></html>')
if(data)await copyFile(resolve(data),join(out,'data.json'))
const context=await esbuild.context({entryPoints:[join(here,'card-preview','entry.tsx')],bundle:true,format:'esm',outdir:out,jsx:'automatic',sourcemap:'inline',loader:{'.png':'dataurl','.svg':'dataurl','.webp':'dataurl','.woff2':'dataurl'},define:{'process.env.NODE_ENV':'"development"',PREVIEW_DEFAULT_DATA:JSON.stringify(data?'file':'sample')},logLevel:'info'})
await context.watch()
await context.serve({servedir:out,host:'127.0.0.1',port})
console.log('Card preview: http://127.0.0.1:'+port+'/'+(data?'?data=file':''))
