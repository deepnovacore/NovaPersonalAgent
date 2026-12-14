import assert from 'node:assert/strict'
import { test } from 'node:test'
import {
  SensitiveContentPolicy,
  SensitivePathPolicy,
} from '../src/memory/sensitivity.js'

test('screens pasted private keys, including truncated blocks, without hiding public keys', () => {
  const policy = new SensitiveContentPolicy()
  for (const kind of ['PRIVATE KEY', 'RSA PRIVATE KEY', 'EC PRIVATE KEY', 'OPENSSH PRIVATE KEY', 'ENCRYPTED PRIVATE KEY']) {
    const block = `-----BEGIN ${kind}-----\nfixture-private-material\n-----END ${kind}-----`
    assert.deepEqual(policy.scrub('detail', block), {kind: 'rejected'})
    assert.deepEqual(policy.scrub('detail', `-----BEGIN ${kind}-----\nfixture-private-material`), {kind: 'rejected'})
    const mixed = policy.scrub('detail', `Deployment note\n${block}\nFollow up tomorrow`)
    assert.equal(mixed.kind, 'redacted')
    if (mixed.kind === 'redacted') assert.equal(mixed.value, 'Deployment note\n[redacted]\nFollow up tomorrow')
  }
  assert.deepEqual(policy.scrub('detail', '-----BEGIN PUBLIC KEY-----\nfixture-public-material\n-----END PUBLIC KEY-----'), {kind: 'clean'})
})

test('a key labelled in two words or with a full-width colon is redacted, and Hugging Face and RunPod keys by their prefix', () => {
  const policy = new SensitiveContentPolicy()
  const key = 'FIXTURE0FIXTURE0FIXTURE0'
  for (const [text, value] of [
    [`otto\n\nrunpod api key: ${key}`, 'otto\n\nrunpod [redacted]'],
    [`Access  Token = ${key} 留着`, 'Access  [redacted] 留着'],
    [`api_key: Bearer ${key} 用这个`, '[redacted] 用这个'],
    [`api\u00a0key: Bearer ${key} 用这个`, '[redacted] 用这个'],
    [`飞书 client secret：${key}`, '飞书 [redacted]'],
    [`token：${key} 明天过期`, '[redacted] 明天过期'],
    ['用这个 hf_FIXTUREFIXTUREFIXTUREFIXTURE0000 上传', '用这个 [redacted] 上传'],
    ['RunPod rpa_FIXTUREFIXTUREFIXTURE00', 'RunPod [redacted]'],
  ] as const) assert.deepEqual(policy.scrub('timeline', text), {kind: 'redacted', value, matches: 1}, text)
  // Talking about keys without giving one stays clean, so the message still reaches the timeline.
  for (const text of ['需要提供地址和 key', '申请 AWS 的 api key 再说', 'private key: 不要发群里', 'token：明天给你', 'api key: not required',
    'api key: [REDACTED]，明天轮换', '请看 hf_hub_download 示例', '设置 HF_HUB_DISABLE_TELEMETRY=1']) assert.deepEqual(policy.scrub('timeline', text), {kind: 'clean'}, text)
})

test('every GitHub token prefix is redacted',()=>{
  const policy=new SensitiveContentPolicy()
  for(const prefix of ['ghp','gho','ghu','ghs','ghr','github_pat'])assert.deepEqual(policy.scrub('detail',`see ${prefix}_FIXTUREFIXTURE0000 here`),{kind:'redacted',value:'see [redacted] here',matches:1})
})

test('denies sensitive paths without returning their labels', () => {
  const policy = new SensitivePathPolicy()
  const path = '/repo/.env.production'

  assert.ok(!policy.allows(path), 'denied path was allowed')
  assert.ok(policy.redactLabel(path) === null, 'denied label was returned')
})

test('denies credential files nested under git metadata', () => {
  const policy = new SensitivePathPolicy()
  const path = '/repo/.git/credentials'

  assert.ok(!policy.allows(path), 'nested credential file was allowed')
  assert.ok(policy.redactLabel(path) === null, 'nested credential label was returned')
})

test('allows an ordinary absolute repository file with a normalized label', () => {
  const policy = new SensitivePathPolicy()

  assert.ok(policy.allows('/repo/src/../src/index.ts'), 'ordinary repository file was denied')
  assert.equal(policy.redactLabel('/repo/src/../src/index.ts'), 'index.ts')
})

test('denies configured roots before returning a display label', () => {
  const policy = new SensitivePathPolicy({deniedRoots: ['/repo/private']})
  const path = '/repo/private/notes.txt'

  assert.ok(!policy.allows(path), 'configured denied root was allowed')
  assert.ok(policy.redactLabel(path) === null, 'configured denied root label was returned')
})

test('configured-root text matching normalizes separators and preserves component boundaries', () => {
  const policy = new SensitivePathPolicy({deniedRoots: ['/private/My Folder']})
  const denied = '/private//My Folder/Nested/file-marker.txt'
  const allowed = '/private/My Folderish/notes.txt'

  const scrubbed = policy.scrubText('summary', `opened ${denied} successfully`)
  assert.notEqual(scrubbed.kind, 'clean')
  if (scrubbed.kind === 'redacted') {
    assert.equal(scrubbed.value.includes('/private//My Folder'), false)
    assert.equal(scrubbed.value.includes('file-marker.txt'), false)
  }
  assert.deepEqual(policy.scrubText('summary', `opened ${allowed} successfully`), {kind: 'clean'})
})

test('later absolute traversal tokens cannot hide whitespace-bearing denied roots', () => {
  const policy = new SensitivePathPolicy({deniedRoots: ['/private/My Folder']})
  const cases = [
    {
      root: '/private/My Folder',
      marker: 'literal-raw-marker.txt',
    },
    {
      root: '/private//My Folder',
      marker: 'repeated-raw-marker.txt',
    },
  ] as const

  const results = cases.map(fixture => ({
    fixture,
    result: policy.scrubText(
      'summary',
      `opened ${fixture.root}/${fixture.marker} and /../../safe`,
    ),
  }))

  assert.deepEqual(
    results.map(({result}) => result.kind === 'clean'),
    [false, false],
    'literal and repeated-separator denied roots were missed',
  )
  for (const {fixture, result} of results) {
    if (result.kind !== 'redacted') continue
    assert.equal(result.value.includes(fixture.root), false)
    assert.equal(result.value.includes(fixture.marker), false)
  }
})

test('same-candidate traversal cannot erase an encountered whitespace-bearing denied root', () => {
  const policy = new SensitivePathPolicy({deniedRoots: ['/private/My Folder']})
  assert.equal(
    policy.allows('/private/My Folder/raw-marker.txt/../../safe'),
    true,
    'filesystem reachability must still use the fully normalized path',
  )
  const cases = [
    {
      root: '/private/My Folder',
      marker: 'literal-direct-raw-marker.txt',
    },
    {
      root: '/private//My Folder',
      marker: 'repeated-direct-raw-marker.txt',
    },
  ] as const

  const results = cases.map(fixture => ({
    fixture,
    result: policy.scrubText(
      'summary',
      `opened ${fixture.root}/${fixture.marker}/../../safe`,
    ),
  }))

  assert.deepEqual(
    results.map(({result}) => result.kind === 'clean'),
    [false, false],
    'traversal erased literal or repeated-separator denied-root prefixes',
  )
  for (const {fixture, result} of results) {
    if (result.kind !== 'redacted') continue
    assert.equal(result.value.includes(fixture.root), false)
    assert.equal(result.value.includes(fixture.marker), false)
  }
})

test('denies descendants whose names begin with parent traversal characters', () => {
  const policy = new SensitivePathPolicy({deniedRoots: ['/repo/private']})
  const path = '/repo/private/..vault/notes.md'

  assert.ok(!policy.allows(path), 'denied-root descendant was allowed')
  assert.ok(policy.redactLabel(path) === null, 'denied-root descendant label was returned')
})

test('denies concatenated credential filenames without returning their labels', () => {
  const policy = new SensitivePathPolicy()
  const path = '/repo/config/accessToken.json'

  assert.ok(!policy.allows(path), 'concatenated credential filename was allowed')
  assert.ok(policy.redactLabel(path) === null, 'concatenated credential label was returned')
})

test('allows ordinary filenames that merely contain a credential word fragment', () => {
  const policy = new SensitivePathPolicy()

  assert.ok(policy.allows('/repo/src/tokenizer.ts'), 'ordinary filename was denied')
  assert.equal(policy.redactLabel('/repo/src/tokenizer.ts'), 'tokenizer.ts')
})

test('denies relative paths without exposing their labels', () => {
  const policy = new SensitivePathPolicy()
  const path = 'relative/token.txt'

  assert.ok(!policy.allows(path), 'relative path was allowed')
  assert.ok(policy.redactLabel(path) === null, 'relative label was returned')
})

test('redacts credentials in episode summaries before persistence', () => {
  const policy = new SensitiveContentPolicy()
  const providerKey = 'sk-abc123XYZsecretsecret'
  const jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signature'
  const result = policy.scrub(
    'summary',
    `deployed with ${providerKey} and Authorization: Bearer ${jwt}`,
  )

  assert.equal(result.kind, 'redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(providerKey), 'provider key was returned')
  assert.ok(!result.value.includes(jwt), 'authorization value was returned')
  assert.ok(result.value.includes('deployed with'), 'safe surrounding text was discarded')
  assert.equal(result.matches, 2)
})

test('redacts complete authorization header values for every scheme', () => {
  const policy = new SensitiveContentPolicy()
  const basicCredential = 'dXNlcjpjcmVkZW50aWFsLXZhbHVlLTEyMzQ1'
  const digestCredential = 'credential-response-value-12345'
  const proxyCredential = 'cHJveHktY3JlZGVudGlhbC12YWx1ZS0xMjM0NQ=='
  const values = [
    `Authorization: Basic ${basicCredential}`,
    `Authorization: Digest username="user", response="${digestCredential}"`,
    `Proxy-Authorization: Basic ${proxyCredential}`,
  ]

  for (const value of values) {
    const result = policy.scrub('detail', `before\n${value}\nafter`)
    assert.ok(result.kind === 'redacted', 'authorization header was not redacted')
    if (result.kind !== 'redacted') continue
    assert.ok(!result.value.includes(basicCredential), 'basic credential was returned')
    assert.ok(!result.value.includes(digestCredential), 'digest credential was returned')
    assert.ok(!result.value.includes(proxyCredential), 'proxy credential was returned')
    assert.ok(result.value.includes('before\n'), 'text before authorization header was discarded')
    assert.ok(result.value.includes('\nafter'), 'text after authorization header was discarded')
  }
})

test('redacts every credential span in a field', () => {
  const policy = new SensitiveContentPolicy()
  const firstSecret = 'sk-abc123XYZsecretsecret'
  const secondSecret = 'token: abcdefghijklmnopqrstuvwxyz123456'
  const result = policy.scrub('summary', `first ${firstSecret}; second ${secondSecret}; complete`)

  assert.equal(result.kind, 'redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(firstSecret), 'first credential was returned')
  assert.ok(!result.value.includes(secondSecret), 'second credential was returned')
  assert.ok(
    result.value === 'first [redacted]; second [redacted]; complete',
    'credential spans were not replaced with the redaction marker',
  )
  assert.equal(result.matches, 2)
})

test('redacts private URLs carrying query credentials', () => {
  const policy = new SensitiveContentPolicy()
  const privateUrl = 'https://service.example/v1?accessToken=credential-value-12345&mode=sync'
  const result = policy.scrub('detail', `calling ${privateUrl} completed`)

  assert.equal(result.kind, 'redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(privateUrl), 'private URL was returned')
  assert.ok(result.value === 'calling [redacted] completed', 'private URL was not redacted as one span')
})

test('redacts private URLs carrying client secret query credentials', () => {
  const policy = new SensitiveContentPolicy()
  const privateUrl = 'https://service.example/v1?client_secret=credential-value-12345&mode=sync'
  const result = policy.scrub('detail', `calling ${privateUrl} completed`)

  assert.equal(result.kind, 'redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(privateUrl), 'private URL was returned')
  assert.ok(result.value === 'calling [redacted] completed', 'private URL was not redacted as one span')
})

test('redacts private URLs carrying userinfo credentials', () => {
  const policy = new SensitiveContentPolicy()
  const privateUrl = 'https://deploy-user:credential-value-12345@service.example/v1/status'
  const result = policy.scrub('detail', `calling ${privateUrl} completed`)

  assert.equal(result.kind, 'redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(privateUrl), 'private URL was returned')
  assert.ok(result.value === 'calling [redacted] completed', 'private URL was not redacted as one span')
})

test('redacts cookie header values through end-of-line while retaining adjacent safe text', () => {
  const policy = new SensitiveContentPolicy()
  const cookie = 'Cookie: session=credential-value-12345; preference=compact'
  const result = policy.scrub('detail', `request sent with ${cookie}\nrequest completed`)

  assert.equal(result.kind, 'redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(cookie), 'cookie header was returned')
  assert.ok(
    result.value === 'request sent with Cookie: [redacted]\nrequest completed',
    'cookie header was not redacted through its complete line',
  )
})

test('redacts quoted credential keys in JSON-like content', () => {
  const policy = new SensitiveContentPolicy()
  const credential = 'credential-value-12345'
  const result = policy.scrub('detail', `deployed {"password": "${credential}", "secret": "${credential}", "token": "${credential}"}`)

  assert.ok(result.kind === 'redacted', 'quoted credential keys were not redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(credential), 'quoted credential value was returned')
})

test('redacts quoted Chinese credential keys in JSON-like content', () => {
  const policy = new SensitiveContentPolicy()
  const credential = 'credential-value-12345'
  const result = policy.scrub('detail', `deployed {"密码": "${credential}"}`)

  assert.ok(result.kind === 'redacted', 'quoted Chinese credential key was not redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(credential), 'quoted Chinese credential value was returned')
})

test('redacts multiline quoted Chinese credential keys in JSON-like content', () => {
  const policy = new SensitiveContentPolicy()
  const credential = 'credential-value-12345'
  const result = policy.scrub('detail', `deployed {"密码"\n: "${credential}"}`)

  assert.ok(result.kind === 'redacted', 'multiline quoted Chinese credential key was not redacted')
  if (result.kind !== 'redacted') return
  assert.ok(!result.value.includes(credential), 'multiline quoted Chinese credential value was returned')
})

test('returns clean fields byte-identically', () => {
  const policy = new SensitiveContentPolicy()
  const value = 'commit 0123456789abcdef0123456789abcdef01234567 completed successfully with a detailed explanation'

  assert.deepEqual(policy.scrub('summary', value), {kind: 'clean'})
})

test('rejects a field when a redaction leaves no meaningful content', () => {
  const policy = new SensitiveContentPolicy()

  assert.deepEqual(policy.scrub('summary', 'password=only-secret-value-12345'), {kind: 'rejected'})
})

test('rejects a bare cookie header after its value is redacted', () => {
  const policy = new SensitiveContentPolicy()

  assert.deepEqual(policy.scrub('detail', 'Cookie: session=credential-value-12345'), {kind: 'rejected'})
})

test('rejects a bare set-cookie header after its value is redacted', () => {
  const policy = new SensitiveContentPolicy()

  assert.deepEqual(policy.scrub('detail', 'Set-Cookie: session=credential-value-12345'), {kind: 'rejected'})
})

test('does not redact the safe line after an empty cookie header', () => {
  const policy = new SensitiveContentPolicy()

  assert.deepEqual(policy.scrub('detail', 'Cookie:\nafter'), {kind: 'clean'})
})

test('does not redact the safe line after an empty set-cookie header', () => {
  const policy = new SensitiveContentPolicy()

  assert.deepEqual(policy.scrub('detail', 'Set-Cookie:\nafter'), {kind: 'clean'})
})

test('does not redact the safe line after empty authorization headers', () => {
  const policy = new SensitiveContentPolicy()

  assert.deepEqual(policy.scrub('detail', 'Authorization:\nafter'), {kind: 'clean'})
  assert.deepEqual(policy.scrub('detail', 'Proxy-Authorization:\nafter'), {kind: 'clean'})
})

test('query-level URL redaction never exposes a credential that whole-URL screening would catch', async () => {
  const {redactUrlQueryCredentials} = await import('../src/memory/sensitivity.js')
  const policy = new SensitiveContentPolicy()
  const screened = (text: string) => {
    const pre = redactUrlQueryCredentials(text), result = policy.scrub('executor_observation', pre)
    return result.kind === 'clean' ? pre : result.kind === 'redacted' ? result.value : '[redacted]'
  }
  assert.equal(screened('see https://example.test/read?token=abc&view=summary now'), 'see https://example.test/read?token=[REDACTED]&view=summary now')
  assert.equal(screened('https://example.test/?token=a&token=second-secret&view=1'), 'https://example.test/?token=[REDACTED]&token=[REDACTED]&view=1')
  for (const leaky of [
    'https://example.test/?token=first#access%5Ftoken=second-secret',
    'https://example.test/?view=1#token=second-secret',
    'https://example.test/?access%5Ftoken=second-secret',
    'https://user:second-secret@example.test/?token=first',
  ]) assert.doesNotMatch(screened(`result ${leaky} done`), /second-secret/u, leaky)
})

test('Chinese credential labels and formatted card numbers are redacted before model use',()=>{
 const policy=new SensitiveContentPolicy();
 for(const text of ['项目启动，密码是 `test-only-pass-123`','配置：密钥：test-only-key-123','备用金卡号：1234 5678 9012 3456，待登记','任务说明 client_secret="test-only-client-123"']){
  const result=policy.scrub('content',text);assert.equal(result.kind,'redacted');if(result.kind==='redacted'){assert(!result.value.includes('test-only'));assert(!result.value.includes('1234 5678'))}
 }
 assert.equal(policy.scrub('content','讨论模型的密钥管理方案').kind,'clean');
});


test('document paths and SHA256 fingerprints are not opaque credentials',()=>{const policy=new SensitiveContentPolicy();assert.equal(policy.scrub('locator','/private/tmp/nova-canonical-directory-12345678901234567890/README.md').kind,'clean');assert.equal(policy.scrub('knowledge','a1'.repeat(32)).kind,'clean')});

test('space-delimited credentials and card security codes are redacted',()=>{const policy=new SensitiveContentPolicy();for(const value of ['密码 TestOnly7!','CVC：123','CVV=123','安全码 123'])assert.notEqual(policy.scrub('profile',value).kind,'clean');assert.equal(policy.scrub('profile','讨论密码管理方案').kind,'clean')});

test('explicit multiline credentials preserve safe context',()=>{const policy=new SensitiveContentPolicy();const result=policy.scrub('profile','项目讨论\n密码：\nTestOnly7!\n后续安排');assert.equal(result.kind,'redacted');if(result.kind==='redacted'){assert(result.value.includes('项目讨论'));assert(result.value.includes('后续安排'));assert(!result.value.includes('TestOnly'));assert.equal(policy.scrub('profile',result.value).kind,'clean')}});

test('Profile preserves ordinary context without guessing credentials',()=>{const policy=new SensitiveContentPolicy();for(const text of ['发布服务 service.example.com/tool ，入口 https://example.test/project ，备用 10.2.3.4:8080 ，联系 person@example.test','aB7x'.repeat(30),'TestOnly7!Pass!'])assert.equal(policy.scrub('profile',text).kind,'clean');assert.notEqual(policy.scrub('profile','api_key=test-only-credential-123').kind,'clean')});
