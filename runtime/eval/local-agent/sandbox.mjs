// Model-written commands and files stay in the throwaway project. macOS only: the sandbox allows no network,
// no writes outside the project, no reads under the home directory and no signals to other processes.
import {execFileSync} from 'node:child_process'
import {homedir, userInfo} from 'node:os'

const quote = value => `'${value.replaceAll("'", "'\\''")}'`
const SAFE_ENV = {PATH: '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin', LANG: 'en_US.UTF-8'}

function profile(dir) {
  const literal = JSON.stringify(dir)
  const homes = [...new Set([homedir(), userInfo().homedir])].map(home => `(subpath ${JSON.stringify(home)})`).join(' ')
  return `(version 1)(allow default)(deny network*)(deny signal (target others))(deny file-write*)(allow file-write* (subpath ${literal}) (literal "/dev/null") (literal "/dev/tty"))(deny file-read* ${homes})(allow file-read* (subpath ${literal}))`
}

const environment = dir => ({...SAFE_ENV, HOME: dir, TMPDIR: dir, PYTHONDONTWRITEBYTECODE: '1'})

/** A shell command that runs `command` inside the sandbox with a minimal environment. */
export function sandboxedCommand(dir, command) {
  const variables = Object.entries(environment(dir)).map(([name, value]) => quote(`${name}=${value}`)).join(' ')
  return `/usr/bin/env -i ${variables} /usr/bin/sandbox-exec -p ${quote(profile(dir))} /bin/zsh -f -c ${quote(command)}`
}

/** Runs a checker command on model-written files under the same limits. */
export function runSandboxed(dir, command, args) {
  return execFileSync('/usr/bin/sandbox-exec', ['-p', profile(dir), '/usr/bin/env', command, ...args],
    {cwd: dir, env: environment(dir), encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], timeout: 30_000})
}

/** Refuses to run model output without the sandbox. */
export function requireSandbox() {
  if (process.platform !== 'darwin') throw new Error('the Build evaluation runs model-written commands and needs the macOS sandbox')
}
