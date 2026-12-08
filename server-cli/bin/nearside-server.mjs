#!/usr/bin/env node
import {main} from '../src/command.mjs'
try { process.exitCode = await main(process.argv.slice(2)) }
catch (error) {
  // Configuration errors carry fixed, path-free messages; anything else stays redacted.
  console.error(error?.name === 'ServerConfigurationError' ? `配置错误：${error.message}（运行 nearside-server doctor）` : '[runtime-diagnostic] command_failed')
  process.exitCode = 2
}
