import {isEndpointSecret, isClearableSecret} from '../src/renderer/compatible-providers.mjs'
import test from 'node:test'
import assert from 'node:assert/strict'
import vm from 'node:vm'
import {readFile} from 'node:fs/promises'
import {startupFailureCode, reportStartupFailure} from '../src/main/desktop-startup.mjs'
import {classifyBackendFailure, createBackendSupervisor, createBackendDiagnosticCollector} from '../src/main/backend-supervisor.mjs'
import {codingBackendStatus} from '../src/main/coding-settings.mjs'
const source = await readFile(new URL('../src/main/main.mjs', import.meta.url), 'utf8')

test('startup stage diagnostics log one safe marker per real stage change', () => {
  const body = source.slice(
    source.indexOf('const STARTUP_DIAGNOSTIC_STAGES'),
    source.indexOf('async function paintStartup('),
  )
  const logs = [], orb = [], settings = []
  const context = vm.createContext({
    startup: {stage: 'configuration', code: null},
    backendStatus: {state: 'starting'},
    sendToOrb: (channel, payload) => orb.push([channel, payload]),
    sendToSettings: (channel, payload) => settings.push([channel, payload]),
    settingsView: () => ({view: true}),
    console: {error: message => logs.push(message)},
  })
  vm.runInContext(body, context)
  context.publishStartup('configuration')
  assert.deepEqual(logs, [])
  context.publishStartup('ready')
  context.publishStartup('ready')
  assert.deepEqual(logs, ['[desktop-diagnostic] startup_stage=ready'])
  context.publishStartup('failed', '/Users/example/token=secret')
  assert.deepEqual(logs, [
    '[desktop-diagnostic] startup_stage=ready',
    '[desktop-diagnostic] startup_stage=failed',
  ])
  context.publishStartup('token=secret')
  assert.equal(logs.length, 2)
  assert.doesNotMatch(logs.join('\n'), /Users|token|secret/u)
  assert.equal(context.startup.stage, 'token=secret')
  assert.equal(context.startup.code, null)
  assert.equal(orb.length, 5)
  assert.equal(settings.length, 5)
  assert.deepEqual(JSON.parse(JSON.stringify(orb.at(-1))), [
    'nova:backend-status',
    {state: 'starting', startup: {stage: 'token=secret', code: null}},
  ])
})

test('the first paint fence accepts a visible same-stage spinner and requires credential prose',async()=>{
  const body=source.slice(source.indexOf('async function paintStartup('),source.indexOf('async function accessCredentials('))
  const node=(stage,visible)=>({dataset:{stage},visible,getClientRects(){return this.visible?[{}]:[]}})
  const notice=node('configuration',false),spinner=node('configuration',true),welcome=node('configuration',false),clip=node('configuration',false)
  const nodes={'#startup-notice':notice,'#welcome-screen .welcome-spinner':spinner,'#welcome-screen .welcome-portrait[data-clip]':clip,'#welcome-screen [data-welcome-status]':welcome}
  let frames=0
  const renderer=vm.createContext({document:{visibilityState:'visible',querySelector:selector=>nodes[selector],querySelectorAll:selector=>selector.split(',').map(part=>nodes[part.trim()]).filter(Boolean)},requestAnimationFrame:fn=>{frames++;fn()}})
  const window={isDestroyed:()=>false,isVisible:()=>true,isMinimized:()=>false,webContents:{executeJavaScript:code=>vm.runInContext(code,renderer)}}
  const context=vm.createContext({publishStartup:()=>{},presentationMode:'workbench',mainWindow:window,settingsWindow:null,classifyBackendFailure,setTimeout,clearTimeout})
  vm.runInContext(body,context)
  await context.paintStartup('configuration');assert.equal(frames,2)
  spinner.visible=false
  await assert.rejects(context.paintStartup('configuration'),error=>error.code==='startup_presentation_required')
  // The idle clip stands in for the hidden spinner, but never for credential prose.
  clip.visible=true;await context.paintStartup('configuration')
  clip.dataset.stage='credentials'
  await assert.rejects(context.paintStartup('credentials'),error=>error.code==='startup_presentation_required')
  clip.visible=false
  spinner.visible=true;spinner.dataset.stage='backend'
  await assert.rejects(context.paintStartup('configuration'),error=>error.code==='startup_presentation_required')
  spinner.dataset.stage='credentials'
  await assert.rejects(context.paintStartup('credentials'),error=>error.code==='startup_presentation_required')
  welcome.dataset.stage='credentials';welcome.visible=true
  await context.paintStartup('credentials')
  renderer.document.visibilityState='hidden'
  await assert.rejects(context.paintStartup('credentials'),error=>error.code==='startup_presentation_required')
})

test('closing settings releases recording and clears UI ownership after phone migration', () => {
  const open = source.indexOf('function openSettingsWindow(')
  const begin = source.indexOf("window.on('closed', () => {", open)
  const body = source.slice(begin, source.indexOf('\n  })', begin) + 5)
  const handlers = new Map()
  let released = 0, resets = 0, previewsStopped = 0
  const context = vm.createContext({
    window: {on: (event, callback) => handlers.set(event, callback)},
    endVoiceprintRecording: () => { released++ },
    voicePreview: {dispose: () => { previewsStopped++ }},
    settingsGuard: {reset() { resets++ }}, settingsWindow: {}, pendingSettingsCategory: 'connections',
  })
  vm.runInContext(body, context)
  assert.equal(typeof handlers.get('closed'), 'function')
  assert.doesNotThrow(() => handlers.get('closed')())
  assert.equal(released, 1)
  assert.equal(previewsStopped, 1, 'a voice preview in flight ends with the window')
  assert.equal(resets, 1, 'nothing unsaved outlives the window')
  assert.equal(context.settingsWindow, null)
  assert.equal(context.pendingSettingsCategory, null)
})

test('settings public projection never opens the keychain or capability files', () => {
  const body = source.slice(source.indexOf('function settingsView()'), source.indexOf('async function loadMemoryBoardExport()'))
  const touched = () => {throw Error('keychain/file access')}
  const context = vm.createContext({configuredSpaceModelsPath: () => null, settingsRestartPending: false, activeTaskCount: 0, settingsAutoAppliedEpoch: 0, settingsPendingEpoch: 0, capabilityEditorCache:null, skillsCache:[], runtimeCapabilities:null, settingsWindow:{}, settingsGeneration:1, currentSettings:{},
    secretCodec:{available:touched}, capabilityDocumentRevision:touched, decryptSecretsForSpawn:touched,
    readCapabilityDocument:touched, resolveSecretConfiguration:()=>({secretsPresent:{},secretSources:{}}),foreignTtsKeys:()=>[],process:{env:{}},developmentEnv:{},
    secretsPresent:()=>({}), publicSettings:()=>({}), codexStatus:{},frontendUsage:{snapshot:()=>({})},VISION_MODELS:[],MODEL_CATALOG:{},backendStatus:{state:'stopped'},
    settingsApplyStatus:'idle',settingsRecoveryAvailable:false,managedWorkspacesView:()=>({}),microphoneStatus:'unknown',wakeWord:null,desktopConfig:null,dataRootNotice:null,
    hasPlaintextSecret:()=>false,keyringAvailable:null,startup:{stage:'configuration',code:null},
    // Executable presence only: never reads the keychain, credentials or capability files.
    codingBackendStatus})
  vm.runInContext(body, context)
  assert.equal(context.settingsView().keyringAvailable, null)
})

test('unreadable stored credentials never become silent omissions', () => {
  const body = source.slice(source.indexOf('function decryptSecretsForSpawn('), source.indexOf('async function prepareDesktopConfiguration('))
  for (const reason of ['denied','cancelled','corrupt']) {
    const context=vm.createContext({isEndpointSecret,isClearableSecret,secretsPresent:()=>({modelApiKey:true}),SECRET_KEYS:['modelApiKey'],readSecret:()=>null,
      secretValueIsSafe:()=>true,classifyBackendFailure,resolveSecretConfiguration:()=>({secrets:{}}),process:{env:{}},developmentEnv:{},console})
    vm.runInContext(body,context)
    assert.throws(()=>context.decryptSecretsForSpawn({},{}), error=>error.code==='credential_access_failed',reason)
  }
})

test('credential and state failures are bounded terminal states, with explicit retry', async () => {
  for(const code of ['credential_access_failed','state_permissions','state_busy','state_lock_failed','personal_store_locked','workspace_not_found','filesystem_permissions','credential_invalid','startup_presentation_required']) {
    let attempts=0, schedules=0
    const supervisor=createBackendSupervisor({start:async()=>{attempts++;throw classifyBackendFailure(code)},stopBackend:async()=>{},onStatus:()=>{},schedule:()=>{schedules++;return 1}})
    await supervisor.start();assert.equal(supervisor.status().diagnostic,code);assert.equal(schedules,0)
    await supervisor.retry();assert.equal(attempts,2)
    if(!['credential_access_failed','credential_invalid','startup_presentation_required'].includes(code)) {const collector=createBackendDiagnosticCollector();collector.push(`[runtime-diagnostic] ${code}\n`);assert.equal(collector.failure().code,code)}
  }
})

test('startup filesystem errors expose categories, never raw paths', () => {
  assert.equal(startupFailureCode({code:'workspace_not_found',message:'/private/token'}),'workspace_not_found')
  for(const code of ['EACCES','EPERM','EROFS'])assert.equal(startupFailureCode({code,message:'/private/token'}),'filesystem_permissions')
})

test('credential notice owns one 10 second timer and clears it on completion', async () => {
  const {createStartupNotice}=await import('../src/renderer/startup-notice.mjs')
  const timers=new Map(), rendered=[];let id=0
  const notice=createStartupNotice({render:value=>rendered.push(value),schedule:(fn,ms)=>{assert.equal(ms,10000);timers.set(++id,fn);return id},cancel:id=>timers.delete(id)})
  notice.update({stage:'credentials'});notice.update({stage:'credentials'})
  assert.equal(timers.size,1);assert.match(rendered.at(-1),/系统授权/)
  const callback=[...timers.values()][0];callback();assert.match(rendered.at(-1),/仍在等待/)
  notice.update({stage:'ready'});assert.equal(timers.size,0);assert.equal(rendered.at(-1),'')
})

test('credential operations paint before access, serialize, latch failure and allow explicit retry', async () => {
  const body=source.slice(source.indexOf('async function accessCredentials('),source.indexOf('function refreshCapabilityEditor('))
  const calls=[];let release
  const context=vm.createContext({credentialQueue:Promise.resolve(),credentialFailure:null,keyringAvailable:null,startup:{stage:'backend'},
    secretCodec:{available:()=>{calls.push('codec');return true}},paintStartup:async()=>{calls.push('paint');context.startup={stage:'credentials'}},
    publishStartup:(stage,code)=>{calls.push(stage);context.startup={stage,code}},backendStatus:{state:'stopped'},startupFailureCode,classifyBackendFailure})
  vm.runInContext(body,context)
  const first=context.accessCredentials(async()=>{calls.push('first');await new Promise(resolve=>release=resolve);throw classifyBackendFailure('credential_access_failed')})
  const second=context.accessCredentials(()=>calls.push('second'))
  await new Promise(resolve=>setImmediate(resolve));assert.deepEqual(calls,['paint','codec','first'])
  release();await assert.rejects(first);await assert.rejects(second)
  assert.equal(calls.includes('second'),false)
  await context.accessCredentials(()=>calls.push('retry'),{retry:true});assert.equal(calls.at(-2),'retry')
  context.secretCodec.available=()=>{throw Error('private keychain error')}
  await assert.rejects(context.accessCredentials(()=>{}, {retry:true}),error=>error.code==='credential_access_failed')
})

test('retry validates settings sender, serializes refresh, and never reconstructs shell', async () => {
  const {createLifecycleCoordinator}=await import('../src/main/desktop-startup.mjs')
  const {coordinateBackendRetry}=await import('../src/main/workspace-actions.mjs')
  const start=source.indexOf("  ipcMain.handle('nova:backend:retry'")
  const body=source.slice(start,source.indexOf('\n  })',start)+5)+'\n'+source.slice(source.indexOf('function retryBackendStartup()'),source.indexOf('let hiddenStartupRetry'))
  let handler, release;const events=[],sender={}
  const context=vm.createContext({ipcMain:{handle:(_name,fn)=>handler=fn},settingsWindow:{webContents:sender},settingsRecoveryAvailable:false,
    paintStartup:async()=>{},settingsView:()=>({}),coordinateBackendRetry,lifecycleCoordinator:createLifecycleCoordinator(),credentialQueue:Promise.resolve(),credentialFailure:null,configurationReady:false,
    refreshDesktopConfiguration:async()=>{events.push('configuration');await new Promise(resolve=>release=resolve)},
    managedWorkspaceBackendRecovery:{retry:async()=>{events.push('backend');return {status:'retried'}}},publishStartup:()=>{},reportStartupFailure})
  vm.runInContext(body,context)
  await assert.rejects(handler({sender:{}}));await assert.rejects(handler({sender},1))
  const first=handler({sender});assert.equal((await handler({sender})).operationStatus,'busy')
  await new Promise(resolve=>setImmediate(resolve));assert.deepEqual(events,['configuration']);release();assert.equal((await first).operationStatus,'retried');assert.deepEqual(events,['configuration','backend'])
  context.refreshDesktopConfiguration=async()=>{throw {code:'EACCES'}}
  assert.equal((await handler({sender})).operationStatus,'failed');assert.equal(events.length,2)
})

test('paint fence uses only an already visible workbench or settings and never changes presentation', async () => {
  const body=source.slice(source.indexOf('async function paintStartup('),source.indexOf('async function accessCredentials('))
  const calls=[];let acknowledge,timeout
  const window={isDestroyed:()=>false,isVisible:()=>true,isMinimized:()=>false,webContents:{executeJavaScript:()=>new Promise(resolve=>acknowledge=resolve)}}
  const context=vm.createContext({publishStartup:phase=>calls.push(phase),requestPresentation:()=>{throw Error('presentation changed')},
    presentationMode:'workbench',mainWindow:window,settingsWindow:null,classifyBackendFailure,
    setTimeout:fn=>{timeout=fn;return 1},clearTimeout:()=>{}})
  vm.runInContext(body,context)
  let painted=false;const pending=context.paintStartup('credentials').then(()=>{painted=true})
  assert.deepEqual(calls,['credentials']);assert.equal(painted,false)
  acknowledge(true);await pending;assert.equal(painted,true)
  for(const mode of ['background','orb']) {
    context.presentationMode=mode
    await assert.rejects(context.paintStartup('credentials'),error=>error.code==='startup_presentation_required')
  }
  context.settingsWindow={...window}
  const settingsPaint=context.paintStartup('credentials');acknowledge(true);await settingsPaint
  const unpainted=context.paintStartup('credentials');acknowledge(false);await assert.rejects(unpainted,error=>error.code==='startup_presentation_required')
  const failed=context.paintStartup('credentials');timeout();await assert.rejects(failed,error=>error.code==='startup_presentation_required')
  context.settingsWindow.webContents={executeJavaScript:async()=>{throw Error('private renderer details')}}
  await assert.rejects(context.paintStartup('credentials'),error=>error.code==='startup_presentation_required')
})

test('explicit missing or invalid workspaces fail before mutation; state permission errors survive', async () => {
  const {prepareDesktopStartup}=await import('../src/main/desktop-startup.mjs')
  const {posix}=await import('node:path')
  const {mkdtemp,writeFile,rm}=await import('node:fs/promises')
  const {tmpdir}=await import('node:os')
  const root=await mkdtemp(posix.join(tmpdir(),'nova-startup-path-'))
  try {
    const file=posix.join(root,'file');await writeFile(file,'fixture')
    let mutations=0
    const base={environment:{},home:root,platform:'linux',arch:'x64',pathApi:posix,canonicalizePath:value=>value,canonicalizeExecutable:()=>null,
      mkdir:async()=>{mutations++},inspectCodex:()=>null}
    for(const [workspace,code]of [[posix.join(root,'missing'),'workspace_not_found'],[file,'workspace_invalid']]) {
      await assert.rejects(prepareDesktopStartup({...base,settings:{codexWorkspace:workspace}}),error=>error.code===code)
    }
    assert.equal(mutations,0)
    for(const code of ['EACCES','EROFS'])await assert.rejects(prepareDesktopStartup({...base,settings:{},mkdir:async()=>{throw {code}}}),error=>startupFailureCode(error)==='filesystem_permissions')
  } finally {await rm(root,{recursive:true,force:true})}
})

test('a second launch shows the primary workbench; settings is queued until protocol is ready', () => {
  const start=source.indexOf("  app.on('second-instance'")
  const body=source.slice(start,source.indexOf('\n  })',start)+5)
  const calls=[];let handler
  const context=vm.createContext({wakeWord:null,app:{on:(_name,fn)=>handler=fn},requestPresentation:mode=>calls.push(mode),
    mainWindow:{show:()=>calls.push('show'),focus:()=>calls.push('focus')},shouldOpenSettings:argv=>argv.includes('--settings'),activeLaunchId:null,
    openSettingsRequested:false,openSettingsWindow:id=>calls.push(id)})
  vm.runInContext(body,context)
  handler(null,[]);assert.deepEqual(calls,['workbench','show','focus'])
  handler(null,['--settings']);assert.equal(context.openSettingsRequested,true)
  context.activeLaunchId='launch';handler(null,['--settings']);assert.equal(calls.at(-1),'launch')
  assert.match(source,/else if \(!app.requestSingleInstanceLock\(\)\) \{\s*app.quit\(\)/)
})

test('opening settings to inspect credentials cannot erase a retained startup failure', async () => {
  const body=source.slice(source.indexOf('async function accessCredentials('),source.indexOf('async function refreshSettingsCapabilities('))
  const context=vm.createContext({credentialQueue:Promise.resolve(),credentialFailure:null,keyringAvailable:null,startup:{stage:'failed',code:'workspace_not_found'},
    secretCodec:{available:()=>true},backendStatus:{state:'stopped'},paintStartup:async()=>{},publishStartup:(stage,code)=>{context.startup={stage,code}},startupFailureCode,classifyBackendFailure})
  vm.runInContext(body,context)
  await context.accessCredentials(()=>({}))
  assert.equal(context.startup.stage,'failed');assert.equal(context.startup.code,'workspace_not_found')
})


test('credential failures and nonstartup operations preserve settled status', async () => {
  const body=source.slice(source.indexOf('async function accessCredentials('),source.indexOf('async function refreshSettingsCapabilities('))
  for(const state of ['stopped','connected'])for(const outcome of ['success','operation_error','credential_error','paint_error']) {
    const previous={stage:state==='connected'?'ready':'failed',code:state==='connected'?null:'workspace_not_found'}
    const context=vm.createContext({credentialQueue:Promise.resolve(),credentialFailure:null,keyringAvailable:null,startup:previous,
      secretCodec:{available:()=>true},backendStatus:{state},paintStartup:async()=>{context.startup={stage:'credentials'};if(outcome==='paint_error')throw classifyBackendFailure('startup_presentation_required')},
      publishStartup:(stage,code=null)=>{context.startup={stage,code}},startupFailureCode,classifyBackendFailure})
    vm.runInContext(body,context)
    const result=context.accessCredentials(()=>{if(outcome==='operation_error')throw Error('private validation detail');if(outcome==='credential_error')throw classifyBackendFailure('credential_access_failed')})
    if(outcome==='success')await result;else await assert.rejects(result)
    assert.deepEqual(context.startup,previous,`${state}/${outcome}`)
    assert.equal(!!context.credentialFailure,outcome==='credential_error')
  }
})

test('a never-started real supervisor can retry once through existing recovery', async () => {
  const {createManagedWorkspaceBackendRecovery}=await import('../src/main/workspace-actions.mjs')
  let starts=0
  const supervisor=createBackendSupervisor({start:async()=>{starts++;return {backend:{},connection:{endpoint:'ws://127.0.0.1:1',token:'fixture'}}},stopBackend:async()=>{},onStatus:()=>{}})
  const recovery=createManagedWorkspaceBackendRecovery({getCapabilities:()=>({health:'ready'}),refreshCapabilities:async()=>({health:'ready'}),
    startBackend:()=>supervisor.start(),restartBackend:()=>supervisor.restart(),retryBackend:()=>supervisor.retry(),stopBackend:()=>supervisor.stop()})
  assert.equal(supervisor.status().state,'stopped');assert.equal((await recovery.retry()).status,'retried')
  assert.equal(starts,1);assert.equal(supervisor.status().state,'connected');await supervisor.stop()
})

test('generic assembly failure still schedules automatic recovery', async () => {
  let scheduled=0
  const supervisor=createBackendSupervisor({start:async()=>{throw classifyBackendFailure('assembly_failed')},stopBackend:async()=>{},onStatus:()=>{},schedule:()=>{scheduled++;return 1},cancel:()=>{}})
  await supervisor.start();assert.equal(supervisor.status().state,'reconnecting');assert.equal(scheduled,1);await supervisor.stop()
})


test('configuration commits keep startup readiness independent of unrelated device services', async () => {
  const body=source.slice(source.indexOf('async function commitDesktopConfiguration('),source.indexOf('async function discardDesktopConfiguration('))
  const {publicManagedWorkspaceCapabilities}=await import('../src/main/workspace-actions.mjs')
  const context=vm.createContext({managedWorkspaceMaintenance:null,readManagedWorkspaceCapabilities:async()=>publicManagedWorkspaceCapabilities(),managedWorkspaceBackendRecovery:{observe:async()=>{}},managedWorkspaceCapabilities:publicManagedWorkspaceCapabilities(),projectNativeAuthorityPresent:false,closeMaintenanceBounded:async()=>{},configurationReady:false,settingsReady:true,desktopConfig:null,codexStatus:null,
    startup:{stage:'ready'},backendStatus:{state:'connected'}})
  vm.runInContext(body,context)
  await context.commitDesktopConfiguration({maintenance:null,config:{},codexStatus:{}})
  await new Promise(resolve=>setImmediate(resolve));assert.equal(context.startup.stage,'ready')
  context.backendStatus={state:'unavailable'}
  await context.commitDesktopConfiguration({maintenance:null,config:{},codexStatus:{}})
  const prepare=source.slice(source.indexOf('async function prepareDesktopConfiguration('),source.indexOf('async function commitDesktopConfiguration('))
  assert.doesNotMatch(prepare,/paintStartup|requestPresentation|showInactive/)
})

test('supervisor reconnecting status is nonterminal and does not offer competing startup retry', () => {
  const start=source.lastIndexOf('    onStatus: status => {')
  const handler=source.slice(start+'    onStatus: '.length,source.indexOf('\n    },\n  })',start)+6)
  const context=vm.createContext({computerOverlay:null,resetTrayUnreadForBackend:()=>{},clearTrayPreviews:()=>{},tray:null,backendStatus:{state:'connected'},backendGeneration:0,runtimeCapabilities:null,
    sendToSettings:()=>{},settingsView:()=>({}),sendToOrb:()=>{},smokeChannel:null,backendEverConnected:false,
    publishStartup:(stage,code)=>{context.startup={stage,code}},startup:{stage:'ready'},telemetry:{foreground:async()=>{}},askTelemetry:async()=>{},applyPendingSettingsWhenIdle:()=>{}})
  const receive=vm.runInContext(`(${handler})`,context)
  receive({state:'reconnecting',diagnostic:'assembly_failed'})
  assert.equal(context.startup.stage,'backend','a launch that never connected is still starting, not reconnecting')
  assert.equal(context.startup.code,'assembly_failed')
  receive({state:'connected'})
  assert.equal(context.startup.stage,'ready')
  receive({state:'reconnecting',diagnostic:'backend_disconnected'})
  assert.equal(context.startup.stage,'reconnecting','only a lost connection is a reconnect')
})

test('recovery retry clears a prior credential failure before restarting restored settings', async () => {
  const start=source.indexOf("  ipcMain.handle('nova:backend:retry'")
  const body=source.slice(start,source.indexOf('\n  })',start)+5)
  let handler;const sender={}
  const context=vm.createContext({ipcMain:{handle:(_name,fn)=>handler=fn},settingsWindow:{webContents:sender},settingsRecoveryAvailable:true,
    credentialQueue:Promise.resolve(),credentialFailure:classifyBackendFailure('credential_access_failed'),currentSettings:{},lifecycleCoordinator:{},
    applySettingsTransaction:async options=>{await options.write();return {operationStatus:'applied'}},settingsView:()=>({}),
    rollbackSettings:async()=>assert.equal(context.credentialFailure,null),publishCommittedSettings:()=>{},prepareDesktopConfiguration:()=>{},
    commitDesktopConfiguration:()=>{},discardDesktopConfiguration:()=>{},restartSettingsBackend:()=>{},completeSettings:()=>{},publishSettingsApplyStatus:()=>{}})
  vm.runInContext(body,context)
  assert.equal((await handler({sender})).operationStatus,'applied')
})

test('normal startup waits for the window show event before requiring a visible paint', async () => {
  const start = source.indexOf('  const windowShown =')
  const end = source.indexOf('  configureWorkbenchNativeDrag(', start)
  const listeners = new Map()
  const context = vm.createContext({windowsPresentation:null,mainWindow:{isVisible:()=>false,once:(event,callback)=>listeners.set(event,callback)}})
  const shown = vm.runInContext(`${source.slice(start,end)};windowShown`,context)
  let resolved = false
  shown.then(()=>{resolved=true})
  await Promise.resolve()
  assert.equal(resolved,false)
  listeners.get('show')()
  await shown
  assert.equal(resolved,true)
  assert.match(source,/await Promise\.all\(\[rendererLoaded, windowShown\]\)\s+activeLaunchId/)
})

test('readiness deadline is armed immediately before fork after asynchronous preparation', () => {
  const launch = source.slice(source.indexOf('async function launchBackend('),source.indexOf('function initializeDesktopBootstrap('))
  assert.match(launch,/deferTimeout: true/)
  assert.match(launch,/listener\.startTimeout\(\)\s+spawnedBackend = utilityProcess\.fork/)
  assert.ok(launch.indexOf('await feishuSetupOwner.release()') < launch.indexOf('listener.startTimeout()'))
})

test('window show fence follows the active Windows shell and observes an early close', async () => {
  const start = source.indexOf('  const windowShown =')
  const end = source.indexOf('  configureWorkbenchNativeDrag(',start)
  const shell = () => {const listeners = new Map();return {isVisible:()=>false,once:(event,callback)=>listeners.set(event,callback),emit:event=>listeners.get(event)?.()}}
  const orb = shell(), workbench = shell()
  const context = vm.createContext({windowsPresentation:{windows:[orb,workbench]},mainWindow:orb})
  const shown = vm.runInContext(`${source.slice(start,end)};windowShown`,context)
  context.mainWindow = workbench
  workbench.emit('show')
  await shown
  const closing = shell()
  const closedContext = vm.createContext({windowsPresentation:null,mainWindow:closing})
  const closed = vm.runInContext(`${source.slice(start,end)};windowShown`,closedContext)
  closing.emit('closed')
  await assert.rejects(closed,/startup_window_closed/)
})

test('startup notice displays fixed actionable memory configuration hints, never raw fields', async () => {
  const {startupMessage} = await import('../src/renderer/startup-notice.mjs')
  const privateDetail = 'Bearer short https://private.invalid?token=secret consumer:private'
  for (const [code, variables, hint] of [
    ['memory_provider_conflict', ['MEMORY_PROVIDER', 'MEMORY_RECALL_ENGINE'], /请移除旧的 MEMORY_PROVIDER/u],
    ['memory_configuration_invalid', ['MEMORY_EXTRACTORS', 'MEMORY_CONNECTION'], /格式与连接模式/u],
  ]) {
    const message = startupMessage({stage: 'failed', message: privateDetail,
      startupConfiguration: {code, variables, hint: privateDetail}})
    assert.ok(message.includes(code))
    for (const name of variables) assert.ok(message.includes(name))
    assert.match(message, hint)
    assert.doesNotMatch(message, /Bearer|private|secret|consumer/u)
  }
  for (const configuration of [{code: privateDetail, variables: ['MEMORY_PROVIDER']},
    {code: 'memory_configuration_invalid', variables: [privateDetail]}]) {
    assert.equal(startupMessage({stage: 'failed', startupConfiguration: configuration}), 'NearSide 没能启动。到设置里检查模型密钥和工作区，再点「重启」。')
  }
})

test('main publishes structured startup configuration from supervisor without adding raw diagnostics', () => {
  assert.match(source, /publishStartup\('failed', status\.diagnostic, status\.startupConfiguration\)/u)
  const body = source.slice(source.indexOf('const STARTUP_DIAGNOSTIC_STAGES'), source.indexOf('async function paintStartup('))
  const context = vm.createContext({startup: {stage: 'backend'}, backendStatus: {}, sendToOrb: () => {}, sendToSettings: () => {}, settingsView: () => ({}), console: {error: () => {}}})
  vm.runInContext(body, context)
  const configuration = {code: 'memory_configuration_invalid', variables: ['MEMORY_RECALL_ENGINE']}
  context.publishStartup('failed', 'configuration_required', configuration)
  assert.deepEqual(JSON.parse(JSON.stringify(context.startup.startupConfiguration)), configuration)
})
