// Writes the display contract (runtime/src/personal-agent/display-contract.ts) as JSON Schema for
// non-TypeScript clients. Reads a compiled build so it never touches a shared runtime/dist:
//   node runtime/scripts/export-display-contract.mjs --dist <isolated-root>/runtime/dist
// The display-contract runtime test fails when the checked-in files drift from the Zod schemas.
import {mkdir, writeFile} from 'node:fs/promises'
import {isAbsolute, resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

const args = process.argv.slice(2)
const distArg = args.includes('--dist') ? args[args.indexOf('--dist') + 1] : undefined
if (args.includes('--dist') && !distArg) throw Error('Usage: export-display-contract.mjs [--dist <compiled runtime dist>]')
const dist = distArg ? (isAbsolute(distArg) ? distArg : resolve(distArg)) : resolve(import.meta.dirname, '../dist')
const {displayContractJsonSchemas} = await import(pathToFileURL(resolve(dist, 'src/personal-agent/display-contract.js')).href)
const target = resolve(import.meta.dirname, '../../tests/fixtures/personal-agent/v1/contract')
await mkdir(target, {recursive: true})
for (const [name, schema] of Object.entries(displayContractJsonSchemas())) {
  await writeFile(resolve(target, name), `${JSON.stringify(schema, null, 2)}\n`, 'utf8')
}
