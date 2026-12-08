import {NATIVE_VOICE_PROVIDERS} from '../src/renderer/native-voice.mjs'
import * as compatibleProviders from '../src/renderer/compatible-providers.mjs'
import * as voicePreset from '../src/renderer/voice-preset.mjs'
import {createStartupNotice, startupMessage} from '../src/renderer/startup-notice.mjs'
import {t, setLanguage, localizeDocument, currentLanguage, shown} from '../src/renderer/locale.mjs'
import {frontendUsageText, renderFrontendUsage} from '../src/renderer/frontend-usage.mjs'
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import {runInNewContext} from 'node:vm'
import * as settingsCategories from '../src/renderer/settings-categories.mjs'
import * as settingsController from '../src/renderer/settings-controller.mjs'
import * as voiceChoice from '../src/renderer/voice-choice.mjs'
import * as viewPreferences from '../src/renderer/view-preferences.mjs'
import * as iconSprite from '../src/renderer/icon-sprite.mjs'
import {ICON_GLYPHS as iconSpriteGlyphs} from '../src/renderer/icon-artwork.mjs'
const { createSettingsController, mergePatch, settingsButtonState } = settingsController

const html = await readFile(new URL('../src/renderer/settings.html', import.meta.url), 'utf8')
const controllerScript = await readFile(new URL('../src/renderer/settings-controller.mjs', import.meta.url), 'utf8')
const css = await readFile(new URL('../src/renderer/settings.css', import.meta.url), 'utf8')
const mainScript = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')

function deferred() {
  let resolve
  let reject
  const promise = new Promise((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

function publicView(overrides = {}) {
  return {
    saved: true,
    palette: 'ember',
    proactivity: 'balanced',
    codexHeartbeatSeconds: 30,
    pipelineMode: 'integrated',
    startListeningOnLaunch: false,
    backendStatus: 'connected',
    backendRetryInMs: null,
    settingsApplyStatus: 'idle',
    integratedProvider: 'qwen',
    integratedModel: 'qwen-realtime',
    integratedVoice: 'longanqian',
    cascadedEndpointingProvider: 'auto',
    cascadedAsrProvider: 'volcengine',
    cascadedLlmProvider: 'qwen',
    cascadedLlmModels: { qwen: 'qwen-flash', ark: 'ark-pro' },
    cascadedTtsProvider: 'volcengine',
    cascadedTtsVoice: 'uranus',
    secretsPresent: {},
    keyringAvailable: true,
    rejectedSecrets: [],
    ...overrides,
  }
}

test('a save refused during pending recovery preserves drafts and announces the recovery phase', async () => {
  const notices = []
  const controller = createSettingsController({
    api: {set: async () => publicView({saved: false, settingsRecoveryAvailable: true,
      settingsApplyStatus: 'recovery_pending', operationStatus: 'recovery_pending'})},
    render() {}, status() {}, notice: phase => notices.push(phase),
  })
  controller.setView(publicView())
  controller.stage({palette: 'graphite'})
  assert.equal((await controller.save()).saved, false)
  assert.equal(controller.dirty, true)
  assert.deepEqual(notices, ['recovery_pending'])
})

test('public edits stage locally and one save emits one merged patch', async () => {
  const calls = []
  const renders = []
  const controller = createSettingsController({
    api: {set: async patch => {
      calls.push(structuredClone(patch))
      return publicView({...patch, rejectedSecrets: []})
    }},
    render: (view, drafts, state) => renders.push({view, drafts, state}),
    status: () => {},
  })
  controller.setView(publicView())

  controller.stage({pipelineMode: 'cascaded'})
  controller.stage({cascadedLlmModels: {qwen: 'qwen-plus'}})
  controller.stage({cascadedLlmModels: {ark: 'doubao-pro'}})

  assert.equal(calls.length, 0)
  assert.equal(controller.dirty, true)
  assert.equal(renders.at(-1).view.pipelineMode, 'cascaded')
  assert.deepEqual(renders.at(-1).view.cascadedLlmModels, {
    qwen: 'qwen-plus', ark: 'doubao-pro',
  })

  const result = await controller.save({dashscopeApiKey: 'write-only'})
  assert.deepEqual(calls, [{
    pipelineMode: 'cascaded',
    cascadedLlmModels: {qwen: 'qwen-plus', ark: 'doubao-pro'},
    secrets: {dashscopeApiKey: 'write-only'},
  }])
  assert.equal(result.saved, true)
  assert.deepEqual(result.acceptedSecrets, ['dashscopeApiKey'])
  assert.equal(controller.dirty, false)
})

test('a Main live push updates status without replacing staged values', () => {
  const renders = []
  const controller = createSettingsController({
    api: {set: async () => publicView()},
    render: (view, drafts, state) => renders.push({view, drafts, state}),
    status: () => {},
  })
  controller.setView(publicView())
  controller.stage({pipelineMode: 'cascaded', integratedModel: 'typed-locally'})

  controller.syncView(publicView({
    backendStatus: 'starting',
    pipelineMode: 'integrated',
    integratedModel: 'remote-model',
  }))

  assert.equal(renders.at(-1).view.backendStatus, 'starting')
  assert.equal(renders.at(-1).view.pipelineMode, 'cascaded')
  assert.equal(renders.at(-1).view.integratedModel, 'typed-locally')
  assert.deepEqual(renders.at(-1).drafts, {
    pipelineMode: 'cascaded', integratedModel: 'typed-locally',
  })
})

test('an edit made while save is in flight remains dirty after the older response', async () => {
  const response = deferred()
  const calls = []
  const controller = createSettingsController({
    api: {set: patch => {
      calls.push(structuredClone(patch))
      return response.promise
    }},
    render: () => {},
    status: () => {},
  })
  controller.setView(publicView())
  controller.stage({integratedModel: 'first'})
  const saving = controller.save()
  controller.stage({integratedModel: 'second'})
  response.resolve(publicView({integratedModel: 'first'}))

  await saving
  assert.equal(controller.dirty, true)
  assert.equal(controller.snapshot().view.integratedModel, 'second')
  assert.deepEqual(calls, [{integratedModel: 'first'}])
})

test('a capability edit made during save rebases only to its own accepted revision', async () => {
  const response = deferred()
  const calls = []
  const controller = createSettingsController({
    api: {set: patch => { calls.push(structuredClone(patch)); return response.promise }},
    render: () => {}, status: () => {},
  })
  controller.setView(publicView({capabilitiesDocument: {version: 1, frontbrainToolBudget: 4}, capabilitiesRevision: 'base-revision'}))
  controller.stage({capabilitiesDocument: {version: 1, frontbrainToolBudget: 5}})
  const first = controller.save()
  controller.stage({capabilitiesDocument: {version: 1, frontbrainToolBudget: 6}})
  response.resolve(publicView({capabilitiesDocument: {version: 1, frontbrainToolBudget: 5}, capabilitiesRevision: 'saved-revision'}))
  await first
  await controller.save()
  assert.deepEqual(calls.map(call => [call.capabilitiesDocument.frontbrainToolBudget, call.capabilitiesBaseRevision]), [[5, 'base-revision'], [6, 'saved-revision']])
})

test('the Main committed-settings push during save does not block a matching response rebase', async () => {
  const response = deferred()
  const calls = []
  const controller = createSettingsController({
    api: {set: patch => { calls.push(structuredClone(patch)); return response.promise }},
    render: () => {}, status: () => {},
  })
  controller.setView(publicView({capabilitiesDocument: {version: 1, frontbrainToolBudget: 4}, capabilitiesRevision: 'base-revision'}))
  controller.stage({capabilitiesDocument: {version: 1, frontbrainToolBudget: 5}})
  const first = controller.save()
  controller.stage({capabilitiesDocument: {version: 1, frontbrainToolBudget: 6}})
  controller.syncView(publicView({capabilitiesDocument: {version: 1, frontbrainToolBudget: 5}, capabilitiesRevision: 'saved-revision'}))
  response.resolve(publicView({capabilitiesDocument: {version: 1, frontbrainToolBudget: 5}, capabilitiesRevision: 'saved-revision'}))
  await first
  await controller.save()
  assert.equal(calls[1].capabilitiesBaseRevision, 'saved-revision')
})

test('a capability response replaced by an external document never rebases the retained draft', async () => {
  const response = deferred()
  const calls = []
  const controller = createSettingsController({
    api: {set: patch => { calls.push(structuredClone(patch)); return response.promise }},
    render: () => {}, status: () => {},
  })
  controller.setView(publicView({capabilitiesDocument: {version: 1, frontbrainToolBudget: 4}, capabilitiesRevision: 'base-revision'}))
  controller.stage({capabilitiesDocument: {version: 1, frontbrainToolBudget: 5}})
  const first = controller.save()
  controller.stage({capabilitiesDocument: {version: 1, frontbrainToolBudget: 6}})
  controller.syncView(publicView({capabilitiesDocument: {version: 1, frontbrainToolBudget: 7}, capabilitiesRevision: 'external-revision'}))
  response.resolve(publicView({capabilitiesDocument: {version: 1, frontbrainToolBudget: 7}, capabilitiesRevision: 'external-revision'}))
  await first
  await controller.save()
  assert.equal(calls[1].capabilitiesBaseRevision, 'base-revision')
})

test('the complete successful apply sequence clears only the submitted draft', async () => {
  const response = deferred()
  const notices = []
  const calls = []
  const controller = createSettingsController({
    api: {set: patch => { calls.push(structuredClone(patch)); return response.promise }},
    render: () => {},
    status: () => {},
    notice: phase => notices.push(phase),
  })
  controller.setView(publicView())
  controller.stage({palette: 'graphite'})
  assert.equal(calls.length, 0, 'local draft never crosses IPC')
  const saving = controller.save()
  controller.syncView(publicView({settingsApplyStatus: 'saving'}))
  controller.syncView(publicView({settingsApplyStatus: 'restarting', backendStatus: 'starting'}))
  response.resolve(publicView({
    palette: 'graphite', settingsApplyStatus: 'applied', backendStatus: 'connected',
  }))
  assert.equal((await saving).saved, true)
  assert.equal(controller.dirty, false)
  assert.deepEqual(calls, [{palette: 'graphite'}])
  assert.deepEqual(notices, ['restarting', 'complete'])
})

test('an explicitly local-only save does not wait for a backend restart', async () => {
  const notices = []
  const controller = createSettingsController({
    api: {set: async () => publicView({
      wakeWordEnabled: true,
      restarted: false,
      settingsApplyStatus: 'applied',
      backendStatus: 'connected',
    })},
    render: () => {},
    status: () => {},
    notice: phase => notices.push(phase),
  })
  controller.setView(publicView())
  controller.stage({wakeWordEnabled: true})
  assert.equal((await controller.save()).saved, true)
  controller.syncView(publicView({settingsApplyStatus: 'applied', backendStatus: 'connected'}))
  assert.deepEqual(notices, ['complete'])
})

test('a failed restart retains drafts and secrets for recovery', async () => {
  const statuses = []
  const notices = []
  const controller = createSettingsController({
    api: {set: async () => publicView({
      palette: 'graphite',
      saved: false, settingsRecoveryAvailable: true,
      operationStatus: 'restart_failed',
      settingsApplyStatus: 'restart_failed',
    })},
    render: () => {},
    status: value => statuses.push(value),
    notice: phase => notices.push(phase),
  })
  controller.setView(publicView())
  controller.stage({palette: 'graphite'})
  const result = await controller.save({dashscopeApiKey: 'write-only'})
  assert.equal(result.saved, false)
  assert.equal(controller.dirty, true)
  assert.deepEqual(controller.snapshot().drafts, {palette: 'graphite'})
  assert.deepEqual(result.acceptedSecrets, [])
  assert.equal(shown(statuses.at(-1)), '未生效，已保留上次设置；请恢复后端')
  assert.deepEqual(notices, ['restart_failed'])
})

test('apply failure retains submitted leaves and newer edits', async () => {
  const response = deferred()
  const controller = createSettingsController({
    api: {set: () => response.promise},
    render: () => {},
    status: () => {},
  })
  controller.setView(publicView())
  controller.stage({
    palette: 'graphite',
    codexHeartbeatSeconds: 45,
    integratedModel: 'submitted-model',
  })
  const saving = controller.save({dashscopeApiKey: 'write-only'})
  controller.stage({integratedModel: 'newer-model'})
  response.resolve(publicView({
    palette: 'graphite',
    codexHeartbeatSeconds: 30,
    integratedModel: 'submitted-model',
    saved: false, settingsRecoveryAvailable: true,
    operationStatus: 'failed',
    settingsApplyStatus: 'failed',
  }))

  const result = await saving
  assert.equal(result.saved, false)
  assert.deepEqual(result.rejectedPublicFields, [])
  assert.deepEqual(result.acceptedSecrets, [])
  assert.deepEqual(controller.snapshot().drafts, {
    palette: 'graphite',
    codexHeartbeatSeconds: 45,
    integratedModel: 'newer-model',
  })
})

test('accepted leaves clear independently while rejected nested leaves stay dirty', async () => {
  const controller = createSettingsController({
    api: {set: async () => publicView({
      pipelineMode: 'cascaded',
      cascadedLlmModels: {qwen: 'qwen-flash', ark: 'ark-new'},
    })},
    render: () => {},
    status: () => {},
  })
  controller.setView(publicView())
  controller.stage({
    pipelineMode: 'cascaded',
    cascadedLlmModels: {qwen: 'too-long', ark: 'ark-new'},
  })

  const result = await controller.save()

  assert.equal(result.saved, false)
  assert.deepEqual(result.rejectedPublicFields, ['cascadedLlmModels.qwen'])
  assert.deepEqual(controller.snapshot().drafts, {
    cascadedLlmModels: {qwen: 'too-long'},
  })
})

test('a dotted public leaf cannot retain an accepted draft through a nested rejection collision', async () => {
  const controller = createSettingsController({
    api: {set: async () => publicView({
      'profile.name': 'accepted-top-level',
      profile: {name: 'old-nested'},
    })},
    render: () => {},
    status: () => {},
  })
  controller.setView(publicView({
    'profile.name': 'old-top-level',
    profile: {name: 'old-nested'},
  }))
  controller.stage({
    'profile.name': 'accepted-top-level',
    profile: {name: 'rejected-nested'},
  })

  const result = await controller.save()

  assert.equal(result.saved, false)
  assert.deepEqual(result.rejectedPublicFields, ['profile.name'])
  assert.deepEqual(controller.snapshot().drafts, {
    profile: {name: 'rejected-nested'},
  })
})

test('a second save is busy and cannot create another bridge call', async () => {
  const response = deferred()
  const calls = []
  const controller = createSettingsController({
    api: {set: patch => {
      calls.push(structuredClone(patch))
      return response.promise
    }},
    render: () => {},
    status: () => {},
  })
  controller.setView(publicView())
  controller.stage({palette: 'graphite'})
  const first = controller.save()

  assert.deepEqual(await controller.save(), {saved: false, status: 'busy'})
  assert.equal(calls.length, 1)
  response.resolve(publicView({palette: 'graphite'}))
  await first
})

test('secret plaintext and direct secret keys never enter public controller state', async () => {
  const snapshots = []
  const calls = []
  const sentinel = 'secret-sentinel-must-not-render'
  const controller = createSettingsController({
    api: {set: async patch => {
      calls.push(structuredClone(patch))
      return publicView({dashscopeApiKey: sentinel})
    }},
    render: (view, drafts, state) => snapshots.push({view, drafts, state}),
    status: () => {},
  })
  controller.setView(publicView({dashscopeApiKey: sentinel}))
  controller.stage({dashscopeApiKey: sentinel})
  await controller.save({dashscopeApiKey: sentinel})

  assert.deepEqual(calls, [{secrets: {dashscopeApiKey: sentinel}}])
  assert.doesNotMatch(JSON.stringify(controller.snapshot()), /secret-sentinel|dashscopeApiKey/)
  for (const snapshot of snapshots) {
    assert.doesNotMatch(JSON.stringify(snapshot), /secret-sentinel|dashscopeApiKey/)
  }
})

test('presence booleans stay public while hostile presence accessors are never invoked', async () => {
  let getterCalls = 0
  const hostilePresence = {}
  Object.defineProperties(hostilePresence, {
    dashscopeApiKey: {enumerable: true, value: true},
    tavilyApiKey: {enumerable: true, value: false},
    codexApiKey: {enumerable: true, get() { getterCalls += 1; return true }},
  })
  const controller = createSettingsController({
    api: {set: async () => publicView()},
    render: () => {},
    status: () => {},
  })

  controller.setView(publicView({secretsPresent: hostilePresence}))

  assert.equal(getterCalls, 0)
  assert.deepEqual(controller.snapshot().view.secretsPresent, {
    dashscopeApiKey: true, tavilyApiKey: false,
  })
})

test('appearance controls are absent from settings', () => {
  assert.doesNotMatch(html, /id="appearance-section"|name="palette"/)
})

test('the proactivity control offers three tiers with concise descriptions', () => {
  for (const value of ['conservative', 'balanced', 'eager']) {
    assert.match(html, new RegExp(`<input type="radio" name="proactivity" value="${value}"`))
  }
  assert.match(html, /保守/)
  assert.match(html, /均衡/)
  assert.match(html, /积极/)
  const notes = [...html.matchAll(/<span class="option-note">([^<]+)<\/span>/g)].map(m => m[1])
  const proactivityNotes = notes.filter(note => ['优先等待你询问', '仅播报重要进展', '主动播报进展与提醒'].includes(note))
  assert.equal(proactivityNotes.length, 3, 'each tier has a concise description')
})

test('common choices use compact segmented groups without losing radio semantics', () => {
  for (const id of ['proactivity', 'pipeline-mode']) {
    assert.match(html, new RegExp(`<fieldset id="${id}" class="[^"]*segmented[^"]*"`))
  }
  assert.match(css, /\.segmented\s*\{/)
  assert.match(css, /\.segmented label\.choice:has\(:checked\)/)
})

test('the heartbeat slider and model fields carry Main-compatible bounds', () => {
  assert.match(html, /编程执行器播报间隔/)
  assert.match(html, /<input type="range" id="heartbeat" min="15" max="120" step="1"/)
  assert.match(html, /<label for="integratedModel">实时模型<\/label>/)
  assert.match(html, /<select id="integratedModel"/)
  assert.match(html, /<input type="text" id="cascadedLlmModel"[^>]*maxlength="64"/)
})

test('every API key is a password field with a badge, hint, and clear button', () => {
  for (const key of [
    'composioApiKey',
    'githubToken',
    'dashscopeApiKey',
    'stepfunApiKey',
    'openaiApiKey',
    'geminiApiKey',
    'tavilyApiKey',
    'openrouterApiKey',
    'arkApiKey',
    'deepseekApiKey',
    'doubaoBigmodelApiKey',
  ]) {
    assert.match(html, new RegExp(`<input type="password" id="${key}"[^>]*placeholder="输入新密钥；留空保持不变"`))
    assert.match(html, new RegExp(`<span class="badge" id="badge-${key}">未设置</span>`))
    assert.match(html, new RegExp(`<span class="key-usage" id="usage-${key}">`))
    assert.match(html, new RegExp(`<button type="button" class="clear" data-key="${key}">清除(?:并停用)?</button>`))
  }
  assert.match(html, /DashScope/)
  assert.match(html, /StepFun/)
  assert.match(html, /Tavily/)
  assert.match(html, /Codex/)
  assert.match(html, /Ark/)
  assert.match(html, /火山语音/)
  assert.equal((html.match(/type="password"/g) || []).length, 18)
})

test('API keys live in a collapsed semantic disclosure with a readable summary', () => {
  assert.match(html, /<details id="secrets" class="secret-disclosure">/)
  assert.match(html, /<summary>[\s\S]*API 密钥[\s\S]*留空保留[\s\S]*<\/summary>/)
  assert.doesNotMatch(html, /<details id="secrets"[^>]*\sopen(?:\s|>)/)
})

test('the compact theme preserves motion contrast and forced-color accessibility', () => {
  assert.match(css, /color-scheme:\s*light/)
  assert.match(css, /@media \(prefers-color-scheme: dark\)/)
  assert.match(css, /color-scheme:\s*dark/)
  assert.match(css, /@media \(prefers-reduced-motion: reduce\)/)
  assert.match(css, /@media \(prefers-contrast: more\)/)
  assert.match(css, /@media \(forced-colors: active\)/)
})

test('the display section offers step density, collapse timing and the Build reasoning switch', () => {
  const section = html.match(/<section[^>]*id="display-section"[^>]*>([\s\S]*?)<\/section>/)?.[1]
  assert.ok(section, 'display section exists')
  assert.match(section, /<h2>显示<\/h2>/)
  for (const [id, values] of [
    ['display-steps', ['compact', 'standard', 'detailed']],
    ['display-collapse', ['after_reply', 'manual']],
  ]) {
    assert.match(section, new RegExp(`<select id="${id}">`))
    for (const value of values) assert.match(section, new RegExp(`<option value="${value}"`))
  }
  assert.match(section, /<option value="standard" selected>标准<\/option>/)
  assert.match(section, /<option value="after_reply" selected>回答结束后<\/option>/)
  assert.match(section, /<input type="checkbox" role="switch" id="buildReasoning" aria-describedby="build-reasoning-hint">/)
  assert.match(section, /模型思考（Build）/)
  assert.match(section, /可能增加等待时间和模型用量/)
  const general = settingsCategories.SETTINGS_CATEGORIES.find(category => category.id === 'general')
  assert.equal(general.sections.at(-1), 'display-section', 'appended to the general category')
  assert.ok(general.sections.includes('language-section'), 'existing sections stay')
  for (const category of settingsCategories.SETTINGS_CATEGORIES.filter(category => category.id !== 'general')) {
    assert.equal(category.sections.includes('display-section'), false)
  }
})

test('every page loads the shared controls stylesheet before its own stylesheet', async () => {
  const controlsCss = await readFile(new URL('../src/renderer/controls.css', import.meta.url), 'utf8')
  assert.match(controlsCss, /--control-height:\s*36px/)
  assert.match(controlsCss, /--control-radius:\s*10px/)
  assert.match(controlsCss, /border-radius:\s*var\(--control-radius\)/)
  assert.match(controlsCss, /data:image\/svg\+xml/)
  assert.match(controlsCss, /select:hover:not\(:disabled\)/)
  assert.match(controlsCss, /select:focus-visible/)
  assert.match(controlsCss, /select:disabled/)
  assert.match(controlsCss, /select option/)
  assert.match(controlsCss, /@media \(forced-colors: active\)/)
  assert.match(controlsCss, /@media \(prefers-color-scheme: dark\)/)
  for (const [page, pageCss] of [
    ['index.html', 'index.css'],
    ['settings.html', 'settings.css'],
  ]) {
    const source = await readFile(new URL(`../src/renderer/${page}`, import.meta.url), 'utf8')
    const controls = source.indexOf('<link rel="stylesheet" href="./controls.css">')
    const own = source.indexOf(`<link rel="stylesheet" href="./${pageCss}">`)
    assert.ok(controls >= 0, `${page} loads controls.css`)
    assert.ok(own > controls, `${page} loads controls.css before ${pageCss}`)
  }
  // The duplicate late select geometry in settings.css is gone; the shared file owns it.
  assert.doesNotMatch(css, /^select\{/m)
  assert.doesNotMatch(css, /select option\{/m)
})

test('the settings rail, section cards and preference rows follow one pattern', () => {
  assert.match(css, /\.settings-nav \.nav-item \{[^}]*height:\s*40px[^}]*border-radius:\s*10px/)
  assert.match(css, /\.settings-nav \.nav-item\[aria-current="true"\] \{[^}]*background:\s*var\(--nav-active\)/)
  assert.match(css, /\.setting-section,[\s\S]*?border:\s*1px solid var\(--line\)/)
  assert.match(css, /\.setting-section > h2 \{[^}]*font-size:\s*14px[^}]*font-weight:\s*600/)
  assert.match(css, /\.field \{[^}]*display:\s*grid[^}]*grid-template-areas/s)
  assert.match(css, /\.field-stacked/)
  assert.match(css, /\.field > small,[\s\S]*?grid-area:\s*hint/)
  assert.match(css, /\.toggle-row \{[^}]*justify-content:\s*space-between/)
  assert.match(css, /\.toggle-copy/)
  assert.match(css, /@container \(max-width: (760|560)px\)/)
})

test('the display section translations cover every visible string', async context => {
  const section = html.match(/<section[^>]*id="display-section"[^>]*>([\s\S]*?)<\/section>/)?.[1]
  assert.ok(section)
  setLanguage('en'); context.after(() => setLanguage('zh-CN'))
  const texts = [...section.matchAll(/>([^<>]+)</g)].map(match => match[1].trim())
  const attributes = [...section.matchAll(/(?:title|aria-label)="([^"]+)"/g)].map(match => match[1])
  for (const source of [...texts, ...attributes].filter(value => /\p{Script=Han}/u.test(value))) {
    assert.doesNotMatch(t(source), /\p{Script=Han}/u, source)
  }
})

test('automatic discovery hides manual Codex and Projects configuration', () => {
  assert.deepEqual(settingsController.codexModeVisibility?.('auto'), {
    manualConfigurationHidden: true,
    rescanHidden: false,
  })
})

test('manual discovery exposes Codex and Projects configuration without rescan', () => {
  assert.deepEqual(settingsController.codexModeVisibility?.('manual'), {
    manualConfigurationHidden: false,
    rescanHidden: true,
  })
})

test('Codex and Projects is the final collapsed settings disclosure', () => {
  const disclosure = html.match(/<details id="codex-projects"[\s\S]*<\/details>\s*<\/main>/)?.[0]
  assert.ok(disclosure, 'Codex and Projects closes the settings content')
  assert.doesNotMatch(disclosure, /<details id="codex-projects"[^>]*\sopen(?:\s|>)/)
  assert.match(disclosure, /<div id="codex-manual-settings"[^>]*hidden>/)
  assert.match(disclosure, /编程/)
})

test('save and workspace buttons reflect dirtiness, lifecycle, and target eligibility', () => {
  assert.deepEqual(settingsButtonState({
    dirty: true,
    controllerBusy: false,
    lifecycleBusy: false,
    currentManagedAvailable: true,
    allManagedAvailable: true,
  }), {
    saveDisabled: false,
    workspaceDisabled: false,
    currentDisabled: false,
    recoveryDisabled: true,
  })
  assert.deepEqual(settingsButtonState({
    dirty: false,
    controllerBusy: false,
    lifecycleBusy: false,
    currentManagedAvailable: false,
    allManagedAvailable: true,
  }), {
    saveDisabled: true,
    workspaceDisabled: false,
    currentDisabled: true,
    recoveryDisabled: true,
  })
  for (const busyField of ['controllerBusy', 'lifecycleBusy', 'workspaceBusy']) {
    assert.deepEqual(settingsButtonState({
      dirty: true,
      controllerBusy: false,
      lifecycleBusy: false,
      workspaceBusy: false,
      currentManagedAvailable: true,
      allManagedAvailable: true,
      [busyField]: true,
    }), {
      saveDisabled: true,
      workspaceDisabled: true,
      currentDisabled: true,
      recoveryDisabled: true,
    })
  }
  assert.deepEqual(settingsButtonState({
    dirty: false,
    controllerBusy: false,
    lifecycleBusy: false,
    currentManagedAvailable: false,
    allManagedAvailable: false,
  }), {
    saveDisabled: true,
    workspaceDisabled: true,
    currentDisabled: true,
    recoveryDisabled: true,
  })
  assert.deepEqual(settingsButtonState({
    dirty: true,
    controllerBusy: false,
    lifecycleBusy: false,
    managedHealth: 'rollback_pending',
    managedRecoveryStatus: 'required',
    currentManagedAvailable: true,
    allManagedAvailable: true,
  }), {
    saveDisabled: false,
    workspaceDisabled: true,
    currentDisabled: true,
    recoveryDisabled: false,
  })
  for (const managedRecoveryStatus of ['required', 'failed']) {
    assert.deepEqual(settingsButtonState({
      dirty: false,
      controllerBusy: false,
      lifecycleBusy: false,
      managedHealth: 'ready',
      managedRecoveryStatus,
      currentManagedAvailable: true,
      allManagedAvailable: true,
    }), {
      saveDisabled: true,
      workspaceDisabled: true,
      currentDisabled: true,
      recoveryDisabled: false,
    })
  }
})

test('the Orb receives one committed palette notification only inside the save transaction', () => {
  const notifications = mainScript.match(
    /'nova:settings:changed', orbSettings\(currentSettings\)/g,
  ) ?? []
  assert.equal(notifications.length, 1)
  const handler = mainScript.slice(mainScript.indexOf("ipcMain.handle('nova:settings:set'"))
  // The result is returned as is; a saved key is then offered to the Space's credentials log (17 §3.1).
  assert.match(handler.slice(0, handler.indexOf('\n  })')), /const result = await applyDesktopSettings\(payload, restart\)[\s\S]*return result$/)
  const shared = mainScript.slice(mainScript.indexOf('async function applyDesktopSettings('))
  const body = shared.slice(0, shared.indexOf('\n}'))
  assert.match(body, /publishCommitted: publishCommittedSettings/)
  assert.ok(body.indexOf('write: async value') < body.indexOf('publishCommitted:'))
})

test('capability documents replace atomically, preserve original special tool names and server deletion', async () => {
  const {createSettingsController} = await import('../src/renderer/settings-controller.mjs')
  let outbound
  const controller = createSettingsController({api: {set: async patch => {outbound = patch; return {...patch, saved: true, settingsApplyStatus: 'applied'}}}, render: () => {}, status: () => {}})
  controller.setView({capabilitiesDocument: {version: 1, mcpServers: {old: {tools: {}}}}, capabilitiesRevision: 'original-revision'})
  const document = JSON.parse('{"version":1,"mcpServers":{"demo":{"tools":{"__proto__":{"enabled":true},"lookup.raw":{"enabled":true}}}}}')
  controller.stage({capabilitiesDocument: document})
  controller.syncView({capabilitiesDocument: {version: 1, mcpServers: {external: {tools: {}}}}, capabilitiesRevision: 'newer-revision'})
  await controller.save()
  assert.deepEqual(outbound.capabilitiesDocument, document)
  assert.equal(outbound.capabilitiesBaseRevision, 'original-revision')
  assert.equal(Object.hasOwn(outbound.capabilitiesDocument.mcpServers.demo.tools, '__proto__'), true)
  controller.stage({capabilitiesDocument: {version: 1, mcpServers: {}}})
  await controller.save()
  assert.deepEqual(outbound.capabilitiesDocument.mcpServers, {})
})

test('a stale capability document keeps its draft and asks the user to reopen settings', async () => {
  const {createSettingsController} = await import('../src/renderer/settings-controller.mjs')
  let note = ''
  const controller = createSettingsController({
    api: {set: async () => ({saved: false, operationStatus: 'invalid', problems: ['capabilities_document_changed']})},
    render: () => {}, status: value => {note = value},
  })
  controller.setView({capabilitiesDocument: {version: 1}, capabilitiesRevision: 'original-revision'})
  controller.stage({capabilitiesDocument: {version: 1, frontbrainToolBudget: 6}})
  assert.equal((await controller.save()).saved, false)
  assert.equal(controller.snapshot().dirty, true)
  assert.match(shown(note), /关闭并重新打开设置/u)
})

test('every settings block belongs to exactly one sidebar category', () => {
  const sections = settingsCategories.categorySectionIds()
  assert.equal(new Set(sections).size, sections.length, 'no block is claimed twice')
  for (const id of sections) {
    assert.match(html, new RegExp(`id="${id}"`), `${id} exists in the markup`)
  }
  // Every top-level block the panel ships is navigable; one left out of the
  // table would be hidden permanently by applyCategory.
  const blocks = [...html.matchAll(/<(?:section|details) (?:class="[^"]*" )?id="([^"]+)"/g)]
    .map(match => match[1])
    .filter(id => !['integrated-pipeline', 'cascaded-pipeline', 'usage-breakdown', 'phone-advanced', 'proactivity-advanced'].includes(id))
  for (const id of blocks) assert.ok(sections.includes(id), `${id} is missing from a category`)
})

test('the sidebar renders one button per category with the first current', () => {
  assert.match(html, /<nav class="settings-nav" id="settings-nav" aria-label="设置分类">/)
  // Categories with no legacy DOM sections (for example the Space tab, which is
  // rendered by the React settings window) are not part of the static shell.
  for (const category of settingsCategories.SETTINGS_CATEGORIES.filter(category => category.sections.length > 0)) {
    assert.match(html, new RegExp(
      `<button type="button" class="nav-item" id="category-${category.id}" data-category="${category.id}"`,
    ))
    assert.match(html, new RegExp(`${category.label}</button>`))
  }
  assert.match(html, /id="category-general" data-category="general" aria-current="true">/)
  const legacyCategories = settingsCategories.SETTINGS_CATEGORIES.filter(category => category.sections.length > 0)
  assert.equal((html.match(/class="nav-item"/g) || []).length, legacyCategories.length)
  assert.equal((html.match(/class="nav-item"[^>]*tabindex="-1"/g) || []).length, legacyCategories.length - 1)
})

test('sidebar navigation cycles vertically and passes other keys through', () => {
  const {categoryTabForKey} = settingsCategories
  assert.equal(categoryTabForKey('privacy', 'ArrowDown'), 'experience', '体验码 leads the rail when the build offers it')
  const visible = settingsCategories.SETTINGS_CATEGORIES.map(c => c.id).filter(id => id !== 'experience')
  assert.equal(categoryTabForKey('privacy', 'ArrowDown', visible), 'secrets', 'a hidden 体验码 is skipped')
  assert.equal(categoryTabForKey('usage', 'ArrowDown'), 'connectors', 'moves across a group heading')
  assert.equal(categoryTabForKey('experience', 'ArrowUp'), 'privacy', 'wraps backwards')
  assert.equal(categoryTabForKey('privacy', 'ArrowDown'), 'experience', 'wraps forwards')
  assert.equal(categoryTabForKey('secrets', 'Home'), 'experience')
  assert.equal(categoryTabForKey('secrets', 'End'), 'privacy')
  assert.equal(categoryTabForKey('general', 'Tab'), null)
  assert.equal(categoryTabForKey('general', 'Enter'), null)
  assert.equal(categoryTabForKey('unknown-category', 'ArrowDown'), null)
})

test('main serves a held category once and drops it with the window', async () => {
  const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')
  const handler = source.slice(source.indexOf("ipcMain.handle('nova:settings:get'"))
  const body = handler.slice(0, handler.indexOf('\n  })'))

  assert.match(body, /const category = pendingSettingsCategory/)
  assert.match(body, /pendingSettingsCategory = null/, 'the held category is consumed, not sticky')
  assert.match(body, /return settingsFocusView\(category\)/)

  const open = source.slice(source.indexOf('function openSettingsWindow('))
  const openBody = open.slice(0, open.indexOf('\n}\n'))
  assert.match(openBody, /pendingSettingsCategory = category \?\? null/)
  // A closed window must not leave a category waiting for the next plain open.
  assert.match(openBody, /settingsWindow = null\n\s*pendingSettingsCategory = null/)
})

test('native, StepFun and connector secrets retain boolean presence while plaintext stays write only', async () => {
  const keys = ['personaplexRealtimeApiKey', 'stepfunApiKey', 'composioApiKey']
  const plaintext = Object.fromEntries(keys.map(key => [key, `private-value-${key}`]))
  const presence = Object.fromEntries(keys.map(key => [key, true]))
  const sources = Object.fromEntries(keys.map(key => [key, 'environment']))
  const calls = [], renders = []
  const remote = publicView({...plaintext, secrets: plaintext, secretsPresent: presence, secretSources: sources})
  const controller = createSettingsController({
    api: {set: async patch => {calls.push(structuredClone(patch)); return remote}},
    render: (view, drafts) => renders.push({view, drafts}), status() {},
  })
  controller.setView(remote)
  assert.deepEqual(controller.snapshot().view.secretsPresent, presence)
  assert.deepEqual(controller.snapshot().view.secretSources, sources)
  controller.stage({...plaintext, secrets: plaintext})
  assert.deepEqual(controller.snapshot().drafts, {})
  assert.equal((await controller.save(plaintext)).saved, true)
  assert.deepEqual(calls, [{secrets: plaintext}])
  for (const snapshot of [...renders, controller.snapshot()]) {
    assert.doesNotMatch(JSON.stringify(snapshot), /private-value-/)
    for (const key of keys) assert.equal(Object.hasOwn(snapshot.view, key), false)
    assert.equal(Object.hasOwn(snapshot.view, 'secrets'), false)
  }
  controller.syncView(publicView({secretsPresent: {...presence, stepfunApiKey: 'unsafe-plaintext', personaplexRealtimeApiKey: false}}))
  assert.deepEqual(controller.snapshot().view.secretsPresent, {personaplexRealtimeApiKey:false,composioApiKey:true})
})

test('the settings controller announces completion without stale applied-state copy', () => {
  assert.doesNotMatch(controllerScript, /已保存·(?:未生效|后端未启动)/u)
  assert.match(controllerScript, /announce\('complete'\)/)
})

test('failed application exposes recovery without clearing unsaved drafts or accepting secret changes', async () => {
  const {createSettingsController} = await import('../src/renderer/settings-controller.mjs')
  const controller = createSettingsController({
    api: {set: async () => ({integratedModel: 'previous-model', saved: false,
      settingsApplyStatus: 'restart_failed', settingsRecoveryAvailable: true})},
    render: () => {}, status: () => {},
  })
  controller.setView({integratedModel: 'previous-model'})
  controller.stage({integratedModel: 'bad-model'})
  const result = await controller.save({dashscopeApiKey: 'new-key'})
  assert.equal(result.saved, false)
  assert.deepEqual(result.acceptedSecrets, [])
  assert.equal(controller.snapshot().dirty, true)
  assert.equal(controller.snapshot().view.settingsRecoveryAvailable, true)
  assert.equal(controller.snapshot().view.integratedModel, 'bad-model')
})

test('usage stays current through a stale save reply', async () => {
  const response = deferred()
  const renders = []
  const controller = createSettingsController({api: {set: () => response.promise}, render: view => renders.push(view), status: () => {}})
  const usage = {requests: 2, costCny: 0.12, pricedReports: 2, missingReports: 0, unpricedReports: 0, rows: [], priceDate: '2026-09-08'}
  controller.setView(publicView({frontendUsage: {...usage, requests: 1}}))
  controller.stage({palette: 'graphite'})
  const saving = controller.save()
  controller.syncView(publicView({frontendUsage: usage}))
  response.resolve(publicView({frontendUsage: {...usage, requests: 1}, restarted: false}))
  await saving
  assert.equal(renders.at(-1).frontendUsage.requests, 2)
})

test('settings icon-button styling comes from the shared sprite class', () => {
  assert.doesNotMatch(css, /--nav-icon|nav-item::before/)
  assert.match(css, /\.settings-nav \.nav-item \.ui-icon \{[^}]*width:\s*18px/)
})
