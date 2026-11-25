import {spawnSync} from 'node:child_process'
import {readdir} from 'node:fs/promises'
import {resolve} from 'node:path'
const root=resolve(import.meta.dirname,'..')
// react-*.test.mjs files already run through the desktop `node --test test/*.test.mjs` glob.
const tests=(await readdir(resolve(root,'test'))).filter(name=>/^react-.*\.test\.(tsx|ts)$/.test(name)).sort()
// One runner invocation: node --test still isolates each file in its own process (several
// files set DOM globals), but starts them concurrently instead of one tsx boot after another.
const result=spawnSync(process.execPath,['--import','tsx','--test',...tests.map(file=>resolve(root,'test',file))],{cwd:root,stdio:'inherit',env:process.env})
console.log(`${tests.length} React test files; ${result.status===0?'all passed':'failures above'}`)
process.exitCode=result.status??1
