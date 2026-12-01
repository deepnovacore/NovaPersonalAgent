import {constants} from 'node:fs'
import {access, stat} from 'node:fs/promises'
import {execFile} from 'node:child_process'
import {posix, win32} from 'node:path'
import {promisify} from 'node:util'
import {CONTROL_CHARACTERS} from './settings-defaults.mjs'

const execute = promisify(execFile)
const MAX_TOKEN_LENGTH = 4096

/** A GUI launch has a short PATH, so the usual install locations follow it. */
export function ghCandidates(environment = process.env, platform = process.platform) {
  const name = platform === 'win32' ? 'gh.exe' : 'gh', {delimiter, join} = platform === 'win32' ? win32 : posix
  const path = (environment.PATH ?? environment.Path ?? '').split(delimiter).filter(Boolean).map(directory => join(directory, name))
  const common = platform === 'darwin' ? ['/opt/homebrew/bin/gh', '/usr/local/bin/gh']
    : platform === 'win32' ? [join(environment.ProgramFiles ?? 'C:\\Program Files', 'GitHub CLI', name)] : ['/usr/bin/gh', '/usr/local/bin/gh']
  return [...new Set([...path, ...common])]
}

/** gh prefers these over its own login, and the user chose the login, not whatever token is in the environment. */
const AMBIENT_TOKENS = new Set(['GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN'])
const loginEnvironment = environment => Object.fromEntries(Object.entries(environment).filter(([name]) => !AMBIENT_TOKENS.has(name.toUpperCase())))

/** A directory is also "executable", and one named gh must not end the search. */
async function executableFile(path) {
  await access(path, constants.X_OK)
  if (!(await stat(path)).isFile()) throw new Error('not a file')
}

/**
 * Reads the token of the user's own `gh` login, only while the user selected that mode.
 * Any failure is an empty token: the output and the error are never logged or returned.
 */
export async function readGhToken({environment = process.env, platform = process.platform, isExecutable = executableFile, run = execute} = {}) {
  for (const file of ghCandidates(environment, platform)) {
    try { await isExecutable(file) } catch { continue }
    try {
      const {stdout} = await run(file, ['auth', 'token', '--hostname', 'github.com'], {env: loginEnvironment(environment), encoding: 'utf8', timeout: 5000, maxBuffer: 16_384, windowsHide: true})
      const token = String(stdout).trim()
      return token && token.length <= MAX_TOKEN_LENGTH && !CONTROL_CHARACTERS.test(token) && !/\s/u.test(token) ? token : ''
    } catch { return '' }
  }
  return ''
}

/**
 * Holds the gh token in main-process memory; nothing here is written to settings. `refresh` replaces the one the backend
 * launches with; `draft` reads it for a probe or an unsaved commit and leaves the launched one alone.
 */
export function createGitHubAuth({read = readGhToken} = {}) {
  let active = credential('')
  const draft = async settings => credential(settings?.githubAuth === 'gh' ? await read() : '')
  return {
    draft,
    async refresh(settings) { active = await draft(settings) },
    apply: (settings, secrets) => active.apply(settings, secrets),
  }
}
/** In gh mode the saved token is not used, and a missing login masks an inherited value. */
const credential = token => ({apply: (settings, secrets) => settings?.githubAuth === 'gh' ? {...secrets, githubToken: token} : secrets})
