#!/usr/bin/env node
import {main} from '../src/command.mjs'
import {languageOf, resolveHome} from '../src/home.mjs'
import {translator} from '../src/i18n.mjs'
try { process.exitCode = await main(process.argv.slice(2)) }
catch (error) {
  // Configuration errors carry fixed, path-free messages; anything else stays redacted.
  const argv = process.argv.slice(2)
  const t = translator(languageOf(resolveHome(argv[0] === '--home' ? argv[1] : undefined)))
  console.error(error?.name === 'ServerConfigurationError'
    ? t(`配置错误：${error.zh ?? error.message}（运行 nearside-server doctor）`, `Configuration error: ${error.message} (run nearside-server doctor)`)
    : '[runtime-diagnostic] command_failed')
  process.exitCode = 2
}
// A shared-root turn may keep native handles after its owners drained; its exit is what releases the turn lock.
if (process.env.NEARSIDE_SHARED_TURN === '1') process.exit(process.exitCode)
