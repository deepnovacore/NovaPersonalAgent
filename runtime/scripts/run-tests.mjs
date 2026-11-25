import {readdirSync} from 'node:fs'
import {spawnSync} from 'node:child_process'
import {resolve} from 'node:path'

// Runs the compiled runtime suite without rebuilding it.
// --exclude-prefix <p> (repeatable) skips dist/test files whose name starts with <p>,
// e.g. CI skips `space-` because the space-stack job runs those on every OS.
const args = process.argv.slice(2)
const excluded = []
for (let index = 0; index < args.length; index++) {
  if (args[index] !== '--exclude-prefix' || !args[index + 1]) {
    console.error('Usage: node scripts/run-tests.mjs [--exclude-prefix <name-prefix>]...')
    process.exit(2)
  }
  excluded.push(args[++index])
}
const root = resolve(import.meta.dirname, '..')
// Without exclusions keep the shell-free glob, which stays short on Windows command lines.
const targets = excluded.length === 0
  ? ['dist/test/*.test.js']
  : readdirSync(resolve(root, 'dist/test'))
    .filter(file => file.endsWith('.test.js') && !excluded.some(prefix => file.startsWith(prefix)))
    .sort()
    .map(file => `dist/test/${file}`)
if (targets.length === 0) {
  console.error('No compiled runtime tests found; run `npm run build` first.')
  process.exit(1)
}
const result = spawnSync(process.execPath, ['--test', ...targets], {cwd: root, stdio: 'inherit'})
process.exit(result.status ?? 1)
