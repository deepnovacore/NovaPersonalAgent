import { basename, isAbsolute, normalize, relative, win32 } from 'node:path'

export type ScrubResult =
  | {readonly kind: 'clean'}
  | {readonly kind: 'redacted'; readonly value: string; readonly matches: number}
  | {readonly kind: 'rejected'}

export interface SensitivePathPolicyOptions {
  readonly deniedRoots?: readonly string[]
}

const credentialComponent = /(?:^|[._-])(?:credential|credentials|secret|secrets|password|passwd|token|tokens|api[-_]?key|private[-_]?key|key|keys)(?:$|[._-])/iu
const privateKeyComponent = /^(?:id_(?:rsa|dsa|ecdsa|ed25519)|.+\.(?:pem|p12|pfx))$/iu
const concatenatedCredentialName = new Set([
  'accesstoken',
  'refreshtoken',
  'clientsecret',
  'apikey',
  'privatekey',
])
const credentialQueryName = new Set([
  'token',
  'secret',
  'password',
  'credential',
  'clientsecret',
  'apikey',
  'accesstoken',
  'refreshtoken',
])
const absolutePathSpan = /(?:[A-Za-z]:[\\/]|\/)[^\s<>"'`()\[\]{},;!?]+/gu
const absolutePathStart = /[A-Za-z]:[\\/]|[\\/]/gu
const absolutePathStartBoundary = /[\s<>"'`()\[\]{},;!?=:]/u
const pathCandidateBoundary = /[\s<>"'`()\[\]{},;!?\\/]/gu

/** Denies locations that must never be discovered or persisted. */
export class SensitivePathPolicy {
  private readonly deniedRoots: readonly string[]
  private readonly deniedTextRoots: readonly string[]
  private readonly deniedLineRoots: readonly string[]

  constructor(options: SensitivePathPolicyOptions = {}) {
    const roots = (options.deniedRoots ?? []).filter(path => isSupportedAbsolute(path))
    this.deniedRoots = roots.map(path => normalizePath(path))
    this.deniedLineRoots = roots
      .filter(root => /\s/u.test(root))
      .map(root => normalizePath(root))
    this.deniedTextRoots = [...new Set(roots.flatMap(root => [
      root,
      root.replaceAll('\\', '/'),
      root.replaceAll('/', '\\'),
    ]))]
  }

  allows(path: string): boolean {
    if (!isSupportedAbsolute(path) || path.includes('\u0000')) return false
    if (path.split(/[\\/]+/u).some(component => isSensitiveComponent(component))) return false

    const normalized = normalizePath(path)
    return !this.deniedRoots.some(root => pathIsWithin(normalized, root))
  }

  redactLabel(path: string): string | null {
    if (!this.allows(path)) return null
    return basenameForPath(normalizePath(path))
  }

  /** Redacts denied absolute path spans embedded in otherwise safe free text. */
  scrubText(_field: string, value: string): ScrubResult {
    let matches = 0
    let scrubbed = value.replace(/^.*$/gmu, line => {
      if (!lineContainsDeniedRoot(line, this.deniedLineRoots)) return line
      matches += 1
      return '[redacted]'
    })
    for (const root of this.deniedTextRoots) {
      if (/\s/u.test(root)) continue
      const configuredRoot = new RegExp(
        `${escapeRegExp(root)}(?:[\\/][^\\s<>"'\`()\\[\\]{},;!?]+)*`,
        'gu',
      )
      scrubbed = scrubbed.replace(configuredRoot, () => {
        matches += 1
        return '[redacted]'
      })
    }
    scrubbed = scrubbed.replace(absolutePathSpan, path => {
      if (this.allows(path)) return path
      matches += 1
      return '[redacted]'
    })
    if (matches === 0) return {kind: 'clean'}
    if (!hasMeaningfulContent(scrubbed)) return {kind: 'rejected'}
    return {kind: 'redacted', value: scrubbed, matches}
  }
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&')
}

function lineContainsDeniedRoot(line: string, deniedRoots: readonly string[]): boolean {
  if (deniedRoots.length === 0) return false
  for (const candidate of boundedAbsolutePathCandidates(line)) {
    const normalized = normalizePath(candidate)
    if (deniedRoots.some(root => pathIsWithin(normalized, root))) return true
  }
  return false
}

/**
 * Emits plausible absolute-path spans without letting later text rewrite an
 * earlier path during normalization. A span never crosses the next absolute
 * path start. Because supported paths may contain spaces, every generic text
 * or component boundary is also exposed as a possible end before the complete
 * span. This keeps later traversal from erasing an already-denied prefix.
 */
function *boundedAbsolutePathCandidates(line: string): Generator<string> {
  const starts: number[] = []
  for (const match of line.matchAll(absolutePathStart)) {
    const start = match.index
    if (start > 0 && !absolutePathStartBoundary.test(line[start - 1] ?? '')) continue
    starts.push(start)
  }

  for (let index = 0; index < starts.length; index += 1) {
    const start = starts[index]
    if (start === undefined) continue
    const end = starts[index + 1]
    const span = line.slice(start, end)
    for (const boundary of span.matchAll(pathCandidateBoundary)) {
      if (boundary.index > 0) yield span.slice(0, boundary.index)
    }
    yield span
  }
}

/** Removes credential-bearing spans while retaining the non-sensitive field context. */
export class SensitiveContentPolicy {
  scrub(field: string, value: string): ScrubResult {
    let matches = 0
    let scrubbed = value
    const lines=value.split('\n'),credentialLines=new Set<number>()
    for(let index=0;index<lines.length;index++){
      const token=lines[index]!.trim()
      // Free-form message bodies may contain bare credentials without a password label.
      // These standalone tokens have no useful role in a personal portrait.
      if(field==='source_processing'&&(/^(?:[A-Za-z_-]+-)?[a-fA-F0-9]{32,}$/u.test(token)||/^(?=.*[A-Za-z])(?=.*\d)(?=.*[!@#$%^&*+=])[A-Za-z\d!@#$%^&*_.+=-]{8,128}$/u.test(token)))credentialLines.add(index)
      if(/^["']?(?:密码|口令|密钥|私钥|访问令牌)["']?\s*[:：=]?\s*$/u.test(token)&&/^[A-Za-z0-9!@#$%^&*_.+=\/-]{3,}$/u.test(lines[index+1]?.trim()??''))credentialLines.add(index+1)
    }
    scrubbed=lines.map((line,index)=>credentialLines.has(index)?(matches++,'[redacted]'):line).join('\n')


    // A pasted or truncated private key is sensitive regardless of its file name.
    scrubbed = scrubbed.replace(/-----BEGIN ((?:[A-Z0-9]+ )*PRIVATE KEY)-----[\s\S]*?(?:-----END \1-----|$)/gu, () => {
      matches += 1
      return '[redacted]'
    })

    scrubbed = scrubbed.replace(/https?:\/\/[^\s<>"']+/giu, match => {
      if (!urlCarriesCredentials(match)) return match
      matches += 1
      return '[redacted]'
    })
    scrubbed = replaceAll(scrubbed, /\b(?:proxy-)?authorization[ \t]*:[ \t]*[^\r\n]+/giu, () => {
      matches += 1
      return '[redacted]'
    })
    scrubbed = scrubbed.replace(/(\b(?:set-cookie|cookie)[ \t]*:[ \t]*)[^\r\n]+/giu, (_match, prefix: string) => {
      matches += 1
      return `${prefix}[redacted]`
    })
    scrubbed = replaceAll(scrubbed, /(?:\b(?:password|passwd|secret|token|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|private[_-]?key)\b|["'](?:password|passwd|secret|token|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|private[_-]?key)["'])\s*(?:=|:)\s*(?!\[REDACTED\](?:[&#\s,;]|$))(?:Bearer\s+(?=[^\s,;]))?(?:"[^"]*"|'[^']*'|[^\s,;]+)/giu, () => {
      matches += 1
      return '[redacted]'
    })
    // The same labels written as two words ("api key") or before a full-width colon. Prose says such things too
    // ("private key: 不要发群里", "api key: not required"), so only a value shaped like a key is taken.
    scrubbed = replaceAll(scrubbed, /\b(?:api|access|refresh|client|private)[\s\u00a0]+(?:key|token|secret)\s*[:=：]\s*(?:Bearer\s+)?(?=[A-Za-z0-9._~+\/=-]*\d)[A-Za-z0-9._~+\/=-]{12,}|\b(?:password|passwd|secret|token|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|private[_-]?key)\s*：\s*(?:Bearer\s+)?(?=[A-Za-z0-9._~+\/=-]*\d)[A-Za-z0-9._~+\/=-]{12,}/giu, () => {
      matches += 1
      return '[redacted]'
    })
    // Hugging Face and RunPod keys: pure alphanumerics after the prefix, unlike identifiers such as hf_hub_download.
    scrubbed = replaceAll(scrubbed, /\b(?:hf_[A-Za-z0-9]{30,}|rpa_[A-Za-z0-9]{20,})\b/gu, () => {
      matches += 1
      return '[redacted]'
    })
    scrubbed = replaceAll(scrubbed, /["']?(?:密码|口令|密钥|私钥|访问令牌|CVC|CVV|PIN|安全码)["']?\s*(?:是|为|=|:|：)\s*(?:`[^`]*`|"[^"]*"|'[^']*'|[^\s,;]+)/gu, () => {
      matches += 1
      return '[redacted]'
    })
    scrubbed = replaceAll(scrubbed, /(?:密码|口令|密钥|私钥|访问令牌|CVC|CVV|安全码)[ \t]+[`"']?[A-Za-z0-9!@#$%^&*_.+=\/-]{3,}[`"']?/giu,()=>{matches++;return '[redacted]'})
    scrubbed = replaceAll(scrubbed, /\b(?:sk|rk|pk|ak|tskey|xox[baprs]|gh[opusr]|github_pat)[_-][A-Za-z0-9][A-Za-z0-9_-]{11,}\b/giu, () => {
      matches += 1
      return '[redacted]'
    })
    scrubbed = scrubbed.replace(/(?:银行卡号|信用卡号|卡号)\s*\d{0,2}\s*[:：=]?\s*(?:\d[ -]?){12,19}/gu, () => {matches += 1; return '[redacted]'})

    scrubbed = replaceAll(scrubbed, /\bBearer\s+[A-Za-z0-9._~+\/-]{8,}\b/giu, () => {
      matches += 1
      return '[redacted]'
    })
    scrubbed = replaceAll(scrubbed, /\beyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\b/gu, () => {
      matches += 1
      return '[redacted]'
    })

    if (matches === 0) return {kind: 'clean'}
    if (!hasMeaningfulContent(scrubbed)) return {kind: 'rejected'}
    return {kind: 'redacted', value: scrubbed, matches}
  }

  /** Normalize split CLI flags only for screening; callers keep the original command/args. */
  scrubCommand(command: string, args: readonly string[] = []): ScrubResult {
    const text = [command, ...args].join(' ').replace(/(--?[A-Za-z][A-Za-z0-9_-]*)\s+(?=\S)/gu, '$1=')
    return this.scrub('command', text)
  }
}

function isSensitiveComponent(component: string): boolean {
  const normalized = component.toLowerCase()
  return normalized.startsWith('.env')
    || normalized === '.ssh'
    || normalized === '.gnupg'
    || credentialComponent.test(normalized)
    || privateKeyComponent.test(normalized)
    || normalized.split(/[._-]+/u).some(part => concatenatedCredentialName.has(part))
}

function isSupportedAbsolute(path: string): boolean {
  return isAbsolute(path) || win32.isAbsolute(path)
}

function normalizePath(path: string): string {
  return win32.isAbsolute(path) ? win32.normalize(path) : normalize(path)
}

function basenameForPath(path: string): string {
  return win32.isAbsolute(path) ? win32.basename(path) : basename(path)
}

function pathIsWithin(candidate: string, root: string): boolean {
  const windowsPath = win32.isAbsolute(candidate) || win32.isAbsolute(root)
  const operations = windowsPath ? win32 : {isAbsolute, relative}
  const relativePath = operations.relative(root, candidate)
  const outsideRoot = relativePath === '..'
    || relativePath.startsWith('../')
    || relativePath.startsWith('..\\')
  return relativePath === '' || (!outsideRoot && !operations.isAbsolute(relativePath))
}

function urlCarriesCredentials(value: string): boolean {
  try {
    const url = new URL(value)
    if (url.username !== '' || url.password !== '') return true
    const credential = (key: string) => credentialQueryName.has(key.replace(/[_-]/gu, '').toLowerCase())
    if ([...new URLSearchParams(url.hash.slice(1)).keys()].some(credential)) return true
    return [...url.searchParams.entries()].some(([key, param]) => credential(key) && param !== REDACTED_QUERY_VALUE)
  } catch {
    return false
  }
}

const REDACTED_QUERY_VALUE = '[REDACTED]'

/**
 * Replace only credential query values so benign fields in a public URL stay readable.
 * URLs with userinfo, a fragment, or encoded keys are left whole for scrub() to redact entirely.
 */
export function redactUrlQueryCredentials(text: string): string {
  return text.replace(/https?:\/\/[^\s<>"']+/giu, match => {
    let url: URL
    try { url = new URL(match) } catch { return match }
    if (url.username !== '' || url.password !== '' || match.includes('#') || /[?&][^=&]*%/u.test(match)) return match
    return match.replace(/([?&])([^=&]+)=([^&]*)/gu, (pair, separator: string, key: string) => (
      credentialQueryName.has(key.replace(/[_-]/gu, '').toLowerCase()) ? `${separator}${key}=${REDACTED_QUERY_VALUE}` : pair
    ))
  })
}

function replaceAll(value: string, pattern: RegExp, replacement: () => string): string {
  return value.replace(pattern, replacement)
}

function hasMeaningfulContent(value: string): boolean {
  const withoutRedactions = value
    .replaceAll('[redacted]', '')
    .replace(/\b(?:set-cookie|cookie)\s*:/giu, '')
  return /[\p{L}\p{N}]/u.test(withoutRedactions)
}
