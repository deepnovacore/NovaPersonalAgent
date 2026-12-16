import {createSharedIdeas} from './shared-ideas.mjs'
import {installExperienceIpc} from './experience-ipc.mjs'
import {completeConfiguredExperience} from './experience-model.mjs'
import {probeNativeVoice} from './native-voice-service.mjs'
import {ChatGptAccounts} from './chatgpt-auth.mjs'
import {chatGptId, localCredentials, planCredentialWrites, spaceCredentialsKey, unmanagedCredentials} from './space-credentials.mjs'
import {createChatGptBroker,applyChatGptEnvironment} from './chatgpt-broker.mjs'
import {createGitHubAuth} from './github-cli.mjs'
import {isClearableSecret} from '../renderer/compatible-providers.mjs'
import {installWelcomeIpc} from './welcome-ipc.mjs'
import {createWelcomeStore} from './welcome-store.mjs'
import {createVisor} from './visor.mjs'
import {artifactThumbnail} from './artifact-thumbnail.mjs'
import {createComputerOverlay} from './computer-overlay.mjs'
import {parseVoicePreset, exportVoicePreset, MAX_PRESET_BYTES} from '../renderer/voice-preset.mjs'
import {deleteVoiceprint, registerVoiceprint, voiceprintHealth} from './voiceprint.mjs'
import {probeAcceptanceGate,acceptanceRuntimeHash,appendAcceptanceCounts, allowAcceptanceLoopback, installAcceptanceGate, assertOriginalProfilePaths, assertAcceptanceUrl} from '@nova-personal-agent/runtime/desktop'
import {captureNativeWorkbench,waitForNativeWorkbench,installAcceptanceWindowGate,installAcceptanceSessionGate,acceptanceWakeSettings,acceptanceBackendSettings,waitForAcceptanceRuntimeGate} from './workbench-native-acceptance.mjs'
import {writeFileSync as writeAcceptanceFile} from 'node:fs'
import {updateTrayUnread, resetTrayUnreadForBackend, trayClickAction, trayIconFile as trayIconFileFor, normalizeTrayPreviews} from './tray-unread.mjs'
import {createTrayPreview} from './tray-preview.mjs'
import {createSystemNotifier} from './system-notifier.mjs'
import {createFeishuSetupOwner} from './feishu-setup.mjs'
import {setLanguage, currentLanguage, preferredLanguage, t} from '../renderer/locale.mjs'
import {languageArgument, syncInterfaceLanguage} from './interface-language.mjs'
import {createBackendControl, classifyBackendFailure, configWarnings, startupErrors, createBackendDiagnosticCollector, createBackendSupervisor} from './backend-supervisor.mjs'
import {codingBackendStatus, codingBlockedByCodex} from './coding-settings.mjs'
import {ensureBuiltInSkills, listSkills} from './skills-dir.mjs'
import {createLifecycleCoordinator, canonicalInstalledExecutable, canonicalInstalledInvocation, inspectCodexVersion, prepareDesktopStartup, reportStartupFailure, startupFailureCode, createConfigurationAttempt, runConfigurationStage, configurationTimeout} from './desktop-startup.mjs'
import {FeishuConnector, MODEL_CATALOG, VISION_MODELS, environmentContract} from '@nova-personal-agent/runtime/desktop'
import {configureDesktopIdentity, DESKTOP_APP_ID, DESKTOP_PRODUCT_NAME} from './desktop-identity.mjs'
import {checkDataRootStartup, legacyDataRootNotice} from './local-data.mjs'
import {backgroundLabel, createBackgroundService, serviceHomeFor} from './background-service.mjs'
import {claimDesktopPresence, handoffEnvironment, handoffLocks, handoffOwnedBy, inheritableNames, removeHandoffOwner, writeHandoffOwner, readPendingCredentialWrites, removeHandoff, waitForRuntimeRelease, writeHandoff, writePrivateFile} from './shared-host.mjs'
import {createFrontendUsage} from './frontend-usage.mjs'
import {createTelemetry, telemetryCrash, telemetryOsMajor, telemetryPlatform, telemetryPost, TELEMETRY_DOCS_URL} from './telemetry.mjs'
import {createKnowledgeActions} from './knowledge-actions.mjs'
import {createSpaceActions} from './space-actions.mjs'
import {createSpaceApproval} from './space-approval.mjs'
import {createLocalModelService} from './local-models/service.mjs'
import {configureLocalEnvironment} from './local-models/settings.mjs'
import {activeMcpMenuRows} from './orb-menu.mjs'
import {parseSettingsCommit, validatePreparedSettings, prepareCapabilityCommit, readCapabilityDocument, readCapabilityEditor, publicCapabilityProbe, capabilityEnvironment, assertEditorSafe, referencedCapabilitySecrets, capabilityPath, capabilityDocumentRevision, invalidCommit} from './capabilities-settings.mjs'
import {parseCapabilityRegistry} from '@nova-personal-agent/runtime/desktop'
import { WakeWordRuntime } from './wake-word/runtime.mjs'
import {
  app,
  BaseWindow,
  BrowserWindow,
  clipboard,
  dialog,
  desktopCapturer,
  globalShortcut,
  ipcMain,
  Menu,
  nativeImage,
  nativeTheme,
  net,
  Notification,
  protocol,
  safeStorage,
  session,
  screen,
  shell,
  systemPreferences,
  Tray,
  utilityProcess,
  WebContentsView,
} from 'electron'
import {
  describeHostBlockingEnvironment,
  inspectProjectNativeHostFromResources,
  ManagedWorkspaceMaintenanceService,
} from '@nova-personal-agent/runtime/desktop'
import { randomBytes } from 'node:crypto'
import { mkdir, rename, unlink, writeFile, open } from 'node:fs/promises'
import { spawnSync } from 'node:child_process'
import { accessSync, constants, existsSync, readFileSync, realpathSync, statSync, writeFileSync, writeSync } from 'node:fs'
import { homedir, release as osRelease } from 'node:os'
import path, { dirname, resolve } from 'node:path'
const nodePath = path
import { fileURLToPath, pathToFileURL } from 'node:url'
import { parseEnv } from 'node:util'

import {
  backendLaunchSpec,
  resolveSecretConfiguration,
  foreignTtsKeys,
  withoutForeignTtsKeys,
  SECRET_ENV_MAP,
  createReadinessListener,
  nodeRuntimeEntry,
  searchProxyUrlFromRules,
  selectedBackend,
  shutdownBackend,
  shutdownBackendBestEffort,
  watchBackendExit,
  waitForBackendReadiness,
} from './backend.mjs'
import { configureDevelopmentDockIcon } from './app-icon.mjs'
import {
  createDebugBoardRequester,
  formatMemoryBoardExport,
} from './debug-board-client.mjs'
import { buildRendererAssetGraph, installAppProtocol, loadAppWindow, registerAppScheme } from './app-protocol.mjs'
import { startWithSelectedCamera } from './camera-source.mjs'
import { createDragController } from './drag-controller.mjs'
import { configureWorkbenchNativeDrag } from './workbench-drag.mjs'
import { createWorkbenchFrame } from './workbench-frame.mjs'
import { appMenuTemplate, presentationItems } from './app-menu.mjs'
import { assistantNameIn } from '../renderer/persona-file.mjs'
import { createWindowsPresentationWindows } from './windows-presentation.mjs'
import { executorResultDialogOptions, executorResultMenuTemplate } from './executor-result.mjs'
import { shouldOpenSettings } from './launch-command.mjs'
import { createNativeAudioManager } from './native-audio.mjs'
import {
  ensurePrivateProjectDirectories,
  repairProjectDirectory,
} from './project-directories.mjs'
import {
  createReleaseSmokeChannel,
  releaseSmokeSourceRollbackExitCode,
} from './release-smoke-channel.mjs'
import {
  createSafeStorageCodec,
  backendSettings,
  createSettingsWriter,
  saveSettingsRecovery, restoreSettingsRecovery, clearSettingsRecovery,
  hasPlaintextSecret,
  loadSettings,
  normalizeSettings,
  startupPresentation,
  orbSettings,
  publicSettings,
  readSecret,
  saveSettings,
  SECRET_KEYS,
  secretsPresent,
  secretValueIsSafe,
} from './settings-store.mjs'
import {
  applySettingsTransaction,
  coordinateCodexRescan,
} from './settings-apply.mjs'
import {
  coordinateBackendRetry,
  createManagedWorkspaceBackendRecovery,
  createWorkspaceActions,
  publicManagedWorkspaceCapabilities,
} from './workspace-actions.mjs'
import {
  clampWindowPosition,
  createOrbWindowController,
  loadWindowPosition,
  saveWindowPosition,
  validDragDelta,
} from './window-position.mjs'
import {
  allowRendererNavigation,
  apiKeyWindowOpenHandler,
  feishuVerificationUrl,
  connectorAuthorizationUrl,
  newsArticleUrl,
  boardWindowOptions,
  browserWindowOptions,
  configureWindowSecurity,
  createBootstrapAccess,
  resolveCameraPermission,
  resolveMicrophonePermission,
  settingsWindowOptions,
  setupWindowOptions,
  validateBootstrap,
} from './security.mjs'
import {probeApiKey, probeKeyForSettings, canProbeKey} from './key-probe.mjs'
import {createVoicePreviewService} from './voice-preview.mjs'
import {planSecretChange, rotationPayload} from './credential-hot-apply.mjs'
import {SETUP_KEYS, setupCommit} from './setup-choice.mjs'
import {selectedTextLlmProvider} from './settings-defaults.mjs'
import {bindWindowShortcuts} from './window-shortcuts.mjs'
import {createCloseGuard} from './close-guard.mjs'
import { validReleaseCameraResult } from '../renderer/release-camera-contract.mjs'
import { isValidCategory } from '../renderer/settings-categories.mjs'

configureDesktopIdentity(app, {log: message => console.error(`[desktop-identity] ${message}`)})
const acceptance = installAcceptanceGate()
let acceptanceFailure=false
if(acceptance)assertOriginalProfilePaths({userData:app.getPath('userData'),blackboardPath:process.env.BLACKBOARD_PATH},{userData:acceptance.originalUserData,blackboardPath:acceptance.originalBlackboardPath})
registerAppScheme(protocol)

// Windows groups taskbar/notification identity by AppUserModelID; a no-op
// everywhere else, so it is set unconditionally rather than gated by platform.
// It matches electron-builder's appId so the installer's Start-menu shortcut carries the same identity.
app.setAppUserModelId(DESKTOP_APP_ID)

// Wayland has no global window positioning, so the orb is pinned to X11
// (XWayland handles Wayland sessions transparently). These switches must be
// appended before the app is ready; Chromium reads them once at startup.
if (process.platform === 'linux') {
  app.commandLine.appendSwitch('ozone-platform', 'x11')
  app.commandLine.appendSwitch('enable-transparent-visuals')
}

const here = dirname(fileURLToPath(import.meta.url))
const packageRoot = resolve(here, '../..')
const developmentEnvFile = resolve(packageRoot, '../../.env')
const developmentEnv = !app.isPackaged && existsSync(developmentEnvFile)
  ? parseEnv(readFileSync(developmentEnvFile, 'utf8')) : {}
const loadModelRuntime = () => import('@nova-personal-agent/runtime')
const githubAuth = createGitHubAuth()
const loadDataSpaceRuntime = () => import('@nova-personal-agent/runtime/data-space')
// Preserve paths and launch flags already normalized by the source launcher.
for (const name of Object.values(SECRET_ENV_MAP)) {
  if (developmentEnv[name] !== undefined) process.env[name] = developmentEnv[name]
}
const rendererRoot = resolve(process.env.NOVA_DESKTOP_RENDERER_OUTPUT_ROOT ?? resolve(packageRoot, 'build/renderer'))
const preload = resolve(packageRoot, 'src/preload/preload.cjs')
const WINDOW_SIZE = Object.freeze({ width: 160, height: 160 })
// Long-standing Chromium/X11 quirk: the ARGB visual backing a transparent,
// frameless window isn't reliably available the instant 'ready' fires, so
// window creation is delayed a beat on linux only.
const LINUX_WINDOW_DELAY_MS = 300
const RELEASE_CAMERA_SMOKE_MODE = 'installed-file-v1'
const RELEASE_CAMERA_PASSED_EXIT_CODE = 76
const RELEASE_CAMERA_PENDING_EXIT_CODE = 75
const opaque = process.env.NOVA_ORB_OPAQUE === '1'

let computerLaunchEnvironment = {}
let backend = null
let backendSupervisor = null
let backendStatus = Object.freeze({
  state: 'stopped', connection: null, retryInMs: null, diagnostic: null,
})
let backendGeneration = 0
let settingsGeneration = 0
let voiceprintRecording = false
let voiceprintBusy = false
let voiceprintGateReady = null
let voiceprintRecordingTimer = null
function endVoiceprintRecording() {
  voiceprintRecording = false
  clearTimeout(voiceprintRecordingTimer)
  voiceprintGateReady?.(false)
  voiceprintGateReady = null
  sendToOrb('nova:voiceprint:recording', false)
}

let launchGeneration = 0
let runtimeCapabilities = null
let capabilityEditorCache = null
// Listed from disk only when the settings panel asks (nova:settings:get); settingsView() itself never reads files.
let skillsCache = []
const feishuSetupOwner = createFeishuSetupOwner({Connector: FeishuConnector})
let backendControl = null
/** 17 §5: whether the running backend got a key for the Space's credentials log. */
let spaceCredentialsEnabled = false
let settingsApplyStatus = 'idle'
let settingsRestartPending = false
// Tasks the workbench reports as running; null until this connection's first full snapshot has been reported.
let activeTaskCount = null
// Each change that waits for a fresh backend (a save, another device's model choice) is one epoch; the system applies
// each epoch by itself at most once, so an apply that keeps failing never loops.
let settingsPendingEpoch = 0, settingsAutoAppliedEpoch = 0, settingsAutoApplyTimer = null
function settingsChangeWaiting() {
  settingsPendingEpoch += 1
  applyPendingSettingsWhenIdle()
}
/**
 * A saved setting that needs a fresh backend is the system's to apply: at once when nothing is running, otherwise as
 * soon as the last task ends. Another operation holding the lifecycle (the save itself, a maintenance run) is waited out.
 */
function applyPendingSettingsWhenIdle() {
  clearTimeout(settingsAutoApplyTimer)
  settingsAutoApplyTimer = null
  const wanted = () => settingsRestartPending && settingsAutoAppliedEpoch !== settingsPendingEpoch && !app.isQuitting
  const idle = () => activeTaskCount === 0 && backendStatus.state === 'connected'
  // A restart reads credentials, which needs a visible notice: with only the orb (or nothing) on screen it waits
  // for the workbench or settings to come back rather than spending its one try.
  const presentable = () => [settingsWindow, presentationMode === 'workbench' ? mainWindow : null]
    .some(window => window && !window.isDestroyed() && window.isVisible() && !window.isMinimized())
  if (!wanted() || !idle() || !presentable()) return
  settingsAutoApplyTimer = setTimeout(() => {
    settingsAutoApplyTimer = null
    if (!wanted() || !idle() || !presentable()) return
    if (lifecycleCoordinator.busy) { applyPendingSettingsWhenIdle(); return }
    settingsAutoAppliedEpoch = settingsPendingEpoch
    void applyDesktopSettings({settingsPatch: {}}, true)
      .catch(() => undefined)
      .then(() => sendToSettings('nova:settings:changed', settingsView()))
  }, 1500)
}
let spaceModelsCache = null
let ownSpaceModelsVersion = null
let spaceModelsAppliedVersion = null
let settingsRecoveryAvailable = false
let visor = null
let computerOverlay = null
let visorAI = {state:'idle',muted:false,activated:false}
let mainWindow = null
let windowsPresentation = null
let boardWindow = null
let clearingConversation = null
let settingsWindow = null
const voicePreview = createVoicePreviewService({
  previewSpeech: input => import('@nova-personal-agent/runtime/desktop').then(runtime => runtime.previewSpeech(input)),
  saved: () => currentSettings,
  savedWithSecrets: () => accessCredentials(() => ({settings: currentSettings, secrets: decryptSecretsForSpawn(currentSettings, secretCodec)})),
  operatorEnvironment: () => process.env,
})
let localModelService = null
// Past the supervisor's own SIGTERM grace, so a normal stop is never cut short.
const ENGINE_STOP_DEADLINE_MS = 6000
let setupWindow = null
let pendingSettingsCategory = null
let wakeWord = null
// The assistant's name as last read from the local profile; the wake phrases follow it.
let wakeName = 'NearSide'
let tray = null
let presentationMode = 'workbench'
function enterBackground(){
  presentationMode='background'
  mainWindow?.hide();wakeWord?.stop();wakeWord?.reset()
  nativeAudio?.setPlaybackMuted(true)
  void nativeAudio?.deactivate().catch(()=>{})
}
let trayUnread = 0
// The latest unread conversations the workbench reported, for the macOS hover card; whether the icon shows them waiting.
let trayPreviews = []
let trayPreview = null
let trayIconUnread = false
function setTrayIconUnread(unread) {
  if (!tray || process.platform !== 'darwin' || trayIconUnread === unread) return
  trayIconUnread = unread
  tray.setImage(trayImage(unread))
}
function clearTrayPreviews() {
  trayPreviews = []
  trayPreview?.update([], 0)
  setTrayIconUnread(false)
}
function refreshTray() {
  const count = backendStatus.state === 'connected' ? trayUnread : 0, previews = count ? trayPreviews : []
  updateTrayUnread(tray, count, process.platform, previews)
  setTrayIconUnread(count > 0)
  trayPreview?.update(previews, count)
}
const requestPresentation = (mode, options = {}) => {
  if(mode==='background'){enterBackground();presentationChanged()}
  sendToOrb('nova:personal:presentation-request',mode,options.attention===true,options.conversationId==='chat:main'?'chat:main':undefined)
}
let bootstrap = null
let activeLaunchId = null
let openSettingsRequested = shouldOpenSettings(process.argv)
let nativeAudio = null
let nativeBinary = null
let projectNativeHost
let projectNativeAuthorityPresent = false
let managedWorkspaceMaintenance = null
let managedWorkspaceCapabilities = publicManagedWorkspaceCapabilities()
// Only the newest configuration attempt may commit. A timed-out or superseded
// attempt keeps running in the background, so its results are discarded and its
// maintenance store is closed instead of being installed globally.
let activeConfigurationAttempt = null
const CONFIGURATION_CLOSE_TIMEOUT_MS = 2_000
let quitDrain = null
let quitDrained = false
let releaseSmokeChannel = null
// Settings and debug boards are main-owned IPC surfaces. Neither relays through
// the orb renderer or shares the realtime voice socket.
const frontendUsage = createFrontendUsage({file: resolve(app.getPath('userData'), 'frontend-usage.json')})
// The statistics address is written by the renderer build (empty in public source); acceptance and smoke runs never send or ask.
const telemetryQuiet = Boolean(acceptance || process.env.RELEASE_SMOKE || process.env.RELEASE_CAMERA_SMOKE || process.argv.includes('--nova-source-startup-smoke-v1'))
const telemetry = createTelemetry({
  url: telemetryQuiet ? '' : (() => { try { return JSON.parse(readFileSync(resolve(rendererRoot, 'build-config.json'), 'utf8')).telemetryUrl ?? '' } catch { return '' } })(),
  directory: resolve(app.getPath('userData'), 'telemetry'),
  post: (url, body) => telemetryPost(url, body, (...args) => net.fetch(...args)),
  envelope: () => ({
    platform: telemetryPlatform(process.platform),
    app_version: app.getVersion().match(/^\d+\.\d+\.\d+/u)?.[0] ?? app.getVersion(),
    os_major: telemetryOsMajor(process.platform === 'darwin' ? process.getSystemVersion() : osRelease()),
    lang: currentLanguage() === 'en' ? 'en' : 'zh',
  }),
  onChange: () => sendToSettings('nova:telemetry:changed'),
})
// A monitor only observes: whatever Electron does with an uncaught error stays unchanged.
process.on('uncaughtExceptionMonitor', error => { try { telemetry.count('crash', telemetryCrash(error, packageRoot), {flush: true}) } catch {} })
let telemetryAsked = false
// Once, after first-run setup, when the workbench is in front: the same choice the phone asks.
async function askTelemetry() {
  if (telemetryAsked || !telemetry.shouldAsk() || !mainWindow || mainWindow.isDestroyed() || !mainWindow.isVisible()) return
  telemetryAsked = true
  const {response} = await dialog.showMessageBox(mainWindow, {
    type: 'none', buttons: [t('发送使用统计'), t('不用了')], defaultId: 0, cancelId: 1, noLink: true,
    title: t('帮 NearSide 变得更好？'), message: t('帮 NearSide 变得更好？'),
    detail: [t('发送匿名的使用统计和错误类型，帮我们找到 bug、决定先做什么。'), '', `✓ ${t('功能用了几次、哪里出错、响应快不快')}`, `✕ ${t('对话、记忆、文件、照片、联系人，或任何你写的文字')}`, '', t('每天另有一次活跃信号，只含随机编号、版本和平台。两项都可在 设置 › 隐私与数据 中更改。')].join('\n'),
  }).catch(() => ({response: 1}))
  // Closing without a choice is no; usage stays off and the question is not asked again.
  if (response === 0) telemetry.setUsage(true)
  else telemetry.markAsked()
}
let usageRefreshTimer
let usageRefreshInFlight=false
let usageRefreshAgain=false
function refreshRuntimeUsage() {
 if(usageRefreshInFlight){usageRefreshAgain=true;return}
 if(usageRefreshTimer)return
 usageRefreshTimer=setTimeout(async()=>{
  usageRefreshTimer=undefined
  const control=backendControl
  if(!control)return
  usageRefreshInFlight=true
  try{const snapshot=await control.request('usage.snapshot',{});if(control===backendControl&&frontendUsage.setRuntimeSnapshot(snapshot))sendToSettings('nova:settings:changed',settingsView())}catch{/* Retain the last known projection while the backend starts or stops. */}
  finally{usageRefreshInFlight=false;if(usageRefreshAgain){usageRefreshAgain=false;refreshRuntimeUsage()}}
 },250)
}

let startup = Object.freeze({stage: 'configuration', code: null})
// "Connection lost" is only true after a connection existed; a backend that keeps failing to start is still starting.
let backendEverConnected = false
let settingsReady = false
let configurationReady = false
let keyringAvailable = null
let credentialFailure = null
let credentialQueue = Promise.resolve()
let currentSettings = null
let desktopConfig = null
let codexStatus = Object.freeze({
  status: 'missing', invocation: null, path: null, prefixArgs: null,
  source: null, version: null,
})
const secretCodec = createSafeStorageCodec(safeStorage)
const sharedIdeas = createSharedIdeas()
const requestBoardSnapshot = createDebugBoardRequester()
let microphoneStatus = 'checking'
let microphoneSystemStatus = 'unknown'
const MICROPHONE_STATUSES = new Set([
  'granted',
  'permission_denied',
  'restricted',
  'no_input_device',
  'device_busy',
  'capture_unavailable',
  'audio_pipeline_error',
])
const lifecycleCoordinator = createLifecycleCoordinator({
  onChange: () => sendToSettings('nova:settings:changed', settingsView()),
})

// Every push to the orb goes through here. `mainWindow` is never nulled — the orb has no
// 'closed' handler because it is not meant to close before the app quits — so a send after
// the window is gone would throw "Object has been destroyed" out of whatever callback made
// it, uncaught, in the main process. One guard, one place.
function sendToWindow(window, channel, ...args) {
  if (window && !window.isDestroyed()) window.webContents.send(channel, ...args)
}

function sendToOrb(channel, ...args) {
  sendToWindow(mainWindow, channel, ...args)
}

/** The engine crashed and could not be brought back; conversations fail until the user acts. */
function notifyLocalEngineFailure() {
  if (app.isQuitting || !Notification.isSupported()) return
  const notification = new Notification({title: t('本地模型已停止'), body: t('本地模型多次意外退出，对话暂时无法回复。点击查看模型设置。')})
  notification.on('click', () => { if (activeLaunchId !== null) openSettingsWindow(activeLaunchId, {category: 'models'}) })
  try { notification.show() } catch { /* The settings panel shows the same state. */ }
}

function localModels() {
  localModelService ??= createLocalModelService({
    userData: app.getPath('userData'),
    isPackaged: app.isPackaged,
    resourcesPath: process.resourcesPath,
    packageRoot,
    // Electron's fetch follows the system proxy, which mainland users often need for model mirrors.
    fetchImpl: (...args) => net.fetch(...args),
    // Mirror order follows the interface language: ModelScope first for Chinese, Hugging Face for English.
    language: () => currentLanguage(),
    notify: event => sendToSettings('nova:local-models:event', event),
    onEngineFailure: notifyLocalEngineFailure,
    log: (code, detail) => console.error(`[desktop-diagnostic] ${code}`, JSON.stringify(detail ?? {})),
  })
  // The last line of defence for app.exit() and fatal errors, which skip the drain in before-quit.
  process.once('exit', () => localModelService?.killNow())
  return localModelService
}

function sendToSettings(channel, ...args) {
  sendToWindow(settingsWindow, channel, ...args)
  if (channel === 'nova:settings:changed') sendToWindow(setupWindow, 'nova:setup:changed', setupView())
}

// First-run projection: which pipeline is chosen, which of its keys exist, and what the last launch lacked.
let setupAvatarUrl
function setupAvatar() {
  setupAvatarUrl ??= 'data:image/png;base64,' + readFileSync(new URL('./nova-avatar.png', import.meta.url)).toString('base64')
  return setupAvatarUrl
}
function setupView() {
  const {secretsPresent: present} = settingsView()
  return Object.freeze({
    pipelineMode: currentSettings.pipelineMode,
    cascadedLlmProvider: currentSettings.cascadedLlmProvider,
    secretsPresent: Object.fromEntries(SETUP_KEYS.map(key => [key, present[key] === true])),
    missing: runtimeCapabilities?.reason === 'configuration_required' ? runtimeCapabilities.missing ?? [] : [],
    backendStatus: backendStatus.state,
    companionForm: currentSettings.companionForm === 'orb' ? 'orb' : 'pet',
    defaultAvatar: setupAvatar(),
  })
}

function openSetupWindow() {
  if (!activeLaunchId) return
  if (setupWindow) {
    setupWindow.show()
    setupWindow.focus()
    return
  }
  const window = new BrowserWindow(localizedWindowOptions(setupWindowOptions(preload, activeLaunchId)))
  window.webContents.setWindowOpenHandler(apiKeyWindowOpenHandler(url => shell.openExternal(url)))
  window.webContents.on('will-navigate', (event, url) => {
    if (!allowRendererNavigation(url)) event.preventDefault()
  })
  window.once('ready-to-show', () => window.show())
  window.on('closed', () => { setupWindow = null })
  setupWindow = window
  return window.loadURL('nova://orb/setup.html')
}

function windowPositionFile() {
  return resolve(app.getPath('userData'), 'ambient-orb-window-position.json')
}

function settingsFile() {
  return resolve(app.getPath('userData'), 'ambient-orb-settings.json')
}

function managedWorkspacesView() {
  return Object.freeze({
    health: managedWorkspaceCapabilities.health,
    current: managedWorkspaceCapabilities.current,
    all: managedWorkspaceCapabilities.all,
    recoveryStatus: managedWorkspaceBackendRecovery.status(),
    lifecycleBusy: lifecycleCoordinator.busy,
  })
}

function configuredSpaceModelsPath() {
  return process.env.NOVA_SPACE_HOST_CONFIG || null
}

function projectSpaceModels(value) {
  if (!value || !Number.isSafeInteger(value.version) || value.version < 0
    || !Number.isSafeInteger(value.applied_version) || value.applied_version < 0
    || !['space', 'environment'].includes(value.source) || typeof value.locked !== 'boolean'
    || !value.routes || typeof value.routes !== 'object' || Array.isArray(value.routes)) throw invalidCommit()
  const routes = normalizeSettings({modelRoutes: value.routes}).modelRoutes
  validatePreparedSettings({modelRoutes: value.routes}, {modelRoutes: routes})
  return {version: value.version, applied_version: value.applied_version, routes,
    source: value.source, locked: value.locked}
}

// Disk reads keep settings usable while the child is disconnected; only Runtime writes this file.
async function refreshSpaceModels({seed = false, status = true} = {}) {
  const configPath = configuredSpaceModelsPath()
  if (!configPath) { spaceModelsCache = null; spaceModelsAppliedVersion = null; return }
  try {
    const runtime = await loadDataSpaceRuntime()
    runtime.readHostSpaceConfig(configPath)
    const operatorRoutes = process.env.MODEL_ROUTES?.trim()
    if (seed && !operatorRoutes) await runtime.seedHostModelRoutes(configPath, currentSettings.modelRoutes)
    const stored = operatorRoutes ? {version: 0, routes: {}} : runtime.readHostModelRoutes(configPath) ?? {version: 0, routes: {}}
    if (seed) spaceModelsAppliedVersion = stored.version
    let value = {version: stored.version, applied_version: spaceModelsAppliedVersion ?? stored.version,
      routes: operatorRoutes ? JSON.parse(operatorRoutes) : stored.routes,
      locked: Boolean(operatorRoutes), source: operatorRoutes ? 'environment' : 'space'}
    const owner = backendControl
    if (status && owner) {
      try {
        const reported = await owner.request('space.models.status', {})
        if (owner === backendControl && configPath === configuredSpaceModelsPath() && !reported?.error) value = reported
      } catch { /* A stopped child does not make its saved model selection unreadable. */ }
    }
    if (configPath === configuredSpaceModelsPath()) spaceModelsCache = projectSpaceModels(value)
  } catch {
    spaceModelsCache = {routes: {}, locked: true, source: 'unavailable'}
    if (seed) throw classifyBackendFailure('configuration_required')
  }
}

async function applySpaceModelRoutes(commit) {
  const coordinated = await lifecycleCoordinator.run('settings_save', async () => {
    try {
      const {modelRoutes, hostModelRoutesVersion, ...mirrors} = commit.settingsPatch
      if (commit.capabilitiesDocument !== undefined || !modelRoutes || typeof modelRoutes !== 'object' || Array.isArray(modelRoutes)
        || !Number.isSafeInteger(hostModelRoutesVersion) || hostModelRoutesVersion < 0) throw invalidCommit()
      const route = modelRoutes.conversationText
      const allowed = route ? {cascadedLlmProvider: route.provider, cascadedLlmModels: {[route.provider]: route.model}} : {}
      if (Object.keys(mirrors).some(key => !Object.hasOwn(allowed, key))) throw invalidCommit()
      validatePreparedSettings(mirrors, allowed)
      const routes = normalizeSettings({modelRoutes}).modelRoutes
      validatePreparedSettings({modelRoutes}, {modelRoutes: routes})
      if (!spaceModelsCache || spaceModelsCache.locked || process.env.MODEL_ROUTES?.trim()) throw invalidCommit(t('模型选择由启动配置管理，当前只读。'))
      const owner = backendControl
      if (!owner) throw invalidCommit(t('请连接后台后再保存模型选择。'))
      const result = await owner.request('space.models.configure', {expected_version: hostModelRoutesVersion, routes: modelRoutes})
      if (owner !== backendControl) throw new Error('backend changed')
      if (result?.error) {
        if (result.error === 'model_provider_unconfigured') throw invalidCommit(t('请先保存模型密钥并重启后台，再保存模型选择。'))
        if (result.error === 'version_conflict') throw invalidCommit(t('模型选择已在其他设备修改，请重新读取后再保存。'))
        throw invalidCommit(t('模型选择未保存，请检查配置后重试。'))
      }
      if (!Number.isSafeInteger(result?.version) || result.version <= hostModelRoutesVersion) throw new Error('invalid model settings reply')
      settingsRestartPending = true
      // Counted before any view goes out, so the page says it will apply by itself; the backend's echo of this same
      // version is not counted again.
      ownSpaceModelsVersion = result.version
      settingsChangeWaiting()
      publishSettingsApplyStatus('pending_restart')
      await refreshSpaceModels()
      sendToSettings('nova:settings:changed', settingsView())
      return {saved: true, restarted: false, operationStatus: 'pending_restart', rejectedSecrets: []}
    } catch (error) {
      await refreshSpaceModels()
      return {saved: false, restarted: false, operationStatus: error?.code === 'invalid_settings_commit' ? 'invalid' : 'failed',
        rejectedSecrets: [], ...(error?.code === 'invalid_settings_commit' ? {problems: error.problems} : {})}
    }
  })
  return {...settingsView(), ...(coordinated.status === 'busy' ? {saved: false, operationStatus: 'busy'} : coordinated.value)}
}

// The single shape the settings panel is ever told. Key material is reduced to
// presence booleans and source labels here, never plaintext;
// `keyringAvailable` is what turns the plaintext warning line on. It answers
// for the file as it stands, not merely for today's keyring: an entry written
// while no keyring existed is still readable by anyone, so the warning stays up
// until the next save re-seals it.
function settingsView() {
  const capabilities = capabilityEditorCache?.view ?? {document: null, problems: ['credentials_not_checked']}
  const {secretsPresent: effectivePresence, secretSources} = resolveSecretConfiguration(
    {}, process.env, developmentEnv)
  for (const [key, present] of Object.entries(secretsPresent(currentSettings))) {
    if (isClearableSecret(key) && currentSettings.secrets?.[key]?.enc === 'cleared') { effectivePresence[key]=false; secretSources[key]='cleared'; continue }
    if (present && (isClearableSecret(key) || secretSources[key] !== 'dotenv')) {
      effectivePresence[key] = true
      secretSources[key] = 'settings'
    }
  }
  // Launch and preview drop these, so the page must not call them configured.
  for (const key of foreignTtsKeys(secretSources, currentSettings, process.env, developmentEnv)) { effectivePresence[key] = false; delete secretSources[key] }
  return {
    capabilitiesDocument: capabilities.document,
    capabilitiesRevision: capabilities.revision ?? null,
    capabilities: {...capabilities, document: undefined, revision: undefined, diskGeneration: settingsGeneration, runtime: runtimeCapabilities},
    ...publicSettings(currentSettings),
    ...(configuredSpaceModelsPath() ? {modelRoutes: spaceModelsCache?.routes ?? {}, hostModelRoutes: spaceModelsCache ?? {locked: true, source: 'unavailable'}} : {}),
    codexStatus,
    codingBackends: codingBackendStatus(currentSettings, process.env),
    skills: skillsCache,
    frontendUsage: frontendUsage.snapshot(),
    visionModels: VISION_MODELS,
    modelCatalog: MODEL_CATALOG,
    backendStatus: backendStatus.state,
    backendDiagnostic: backendStatus.diagnostic,
    backendRetryInMs: backendStatus.retryInMs,
    startup,
    settingsApplyStatus,
    settingsRestartPending,
    activeTasks: activeTaskCount ?? 0,
    settingsAutoApply: settingsAutoAppliedEpoch === settingsPendingEpoch ? 'tried' : 'waiting',
    settingsRecoveryAvailable,
    managedWorkspaces: managedWorkspacesView(),
    microphoneStatus,
    wakeWord: wakeWord?.snapshot(),
    effectivePaths: desktopConfig ? Object.freeze({
      stateRoot: desktopConfig.stateRoot,
      managedRoot: desktopConfig.managedRoot,
      workspace: desktopConfig.workspace,
    }) : null,
    dataRootNotice,
    secretsPresent: effectivePresence,
    secretSources,
    keyringAvailable: hasPlaintextSecret(currentSettings) ? false : keyringAvailable,
  }
}

// Only fixed stage names may reach the log; codes, paths and payloads never do.
const STARTUP_DIAGNOSTIC_STAGES = Object.freeze(new Set([
  'configuration', 'backend', 'failed', 'ready',
]))

function publishStartup(stage, code = null, startupConfiguration = null) {
  const changed = startup.stage !== stage
  startup = Object.freeze({stage, code, ...(startupConfiguration ? {startupConfiguration} : {})})
  if (changed && STARTUP_DIAGNOSTIC_STAGES.has(stage)) {
    console.error(`[desktop-diagnostic] startup_stage=${stage}`)
  }
  sendToOrb('nova:backend-status', {...backendStatus, startup})
  sendToSettings('nova:settings:changed', settingsView())
}

/**
 * A start that needed the credential notice while only the orb (or nothing) was showing stops with
 * startup_presentation_required. It is the system's job to finish it: as soon as the workbench or settings
 * window is in front again (or the welcome screen moves on to a step that can show it), try once more instead of
 * leaving a retry button for the user.
 */
/** The one retry path, for the settings button and for the system's own resume: configuration first, then the backend. */
function retryBackendStartup() {
  return coordinateBackendRetry({
    coordinator: lifecycleCoordinator,
    retry: async () => {
      await credentialQueue
      credentialFailure = null
      try {
        if (!configurationReady) {
          await paintStartup('configuration')
          await refreshDesktopConfiguration()
        }
        return await managedWorkspaceBackendRecovery.retry()
      } catch (error) {
        publishStartup('failed', reportStartupFailure(error))
        return {status: 'failed'}
      }
    },
  })
}

let hiddenStartupRetry = null
function resumeHiddenStartup() {
  applyPendingSettingsWhenIdle()
  // The first start reports through `startup` (the supervisor never ran); a later one through the supervisor's status.
  const blocked = () => (startup.stage === 'failed' && startup.code === 'startup_presentation_required')
    || (backendStatus.state === 'unavailable' && backendStatus.diagnostic === 'startup_presentation_required')
  if (hiddenStartupRetry || !blocked()) return
  hiddenStartupRetry = setTimeout(() => {
    hiddenStartupRetry = null
    // Another operation holding the lifecycle answers busy: try again once it has had a moment to finish.
    if (blocked()) void retryBackendStartup().then(result => { if (result?.status === 'busy') setTimeout(resumeHiddenStartup, 1000) }, error => publishStartup('failed', startupFailureCode(error)))
  }, 300)
}

async function paintStartup(stage) {
  publishStartup(stage)
  const visible = window => window && !window.isDestroyed() && window.isVisible() && !window.isMinimized()
  const window = visible(settingsWindow) ? settingsWindow
    : presentationMode === 'workbench' && visible(mainWindow) ? mainWindow : null
  if (!window) throw classifyBackendFailure('startup_presentation_required')
  // Routine startup may paint only progress; credential access still requires its notice.
  const selector = window === settingsWindow ? '#startup-status'
    // The default Star Beast's idle clip replaces the spinner as the progress indicator.
    : ['configuration', 'backend'].includes(stage) ? '#startup-notice, #welcome-screen .welcome-spinner, #welcome-screen .welcome-portrait[data-clip]'
    : '#startup-notice, #welcome-screen [data-welcome-status]'
  // Bound only the asynchronous paint fence, never the synchronous OS credential call.
  let timer
  try {
    const painted = await Promise.race([
      window.webContents.executeJavaScript(`new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => {
        const notices = [...document.querySelectorAll(${JSON.stringify(selector)})]
        resolve(document.visibilityState === 'visible' && notices.some(notice => notice.dataset.stage === ${JSON.stringify(stage)} && notice.getClientRects().length > 0))
      })))`),
      new Promise((_, reject) => { timer = setTimeout(() => reject(classifyBackendFailure('startup_presentation_required')), 1500) }),
    ])
    if (painted !== true || !visible(window) || (window === mainWindow && presentationMode !== 'workbench')) throw classifyBackendFailure('startup_presentation_required')
  } catch { throw classifyBackendFailure('startup_presentation_required') }
  finally { clearTimeout(timer) }
}

async function accessCredentials(operation, {retry = false, startupAttempt = false} = {}) {
  const run = credentialQueue.then(async () => {
    if (retry) credentialFailure = null
    if (credentialFailure) throw credentialFailure
    const previous = startup
    try {
      await paintStartup('credentials')
      try { keyringAvailable = secretCodec.available() }
      catch { throw classifyBackendFailure('credential_access_failed') }
      const result = await operation()
      if (startup.stage === 'credentials') {
        if (startupAttempt && backendStatus.state === 'starting') publishStartup('backend')
        else if (backendStatus.state === 'connected') publishStartup('ready')
        else publishStartup(previous.stage, previous.code, previous.startupConfiguration)
      }
      return result
    } catch (error) {
      if (['credential_access_failed', 'credential_invalid'].includes(error?.code)) credentialFailure = error
      if (startup.stage === 'credentials') publishStartup(previous.stage, previous.code, previous.startupConfiguration)
      throw error
    }
  })
  credentialQueue = run.then(() => undefined, () => undefined)
  return run
}

async function refreshSettingsCapabilities() {
  if (backendStatus.state === 'starting' || credentialFailure) return
  try { await accessCredentials(() => refreshCapabilityEditor(decryptSecretsForSpawn(currentSettings, secretCodec))) }
  catch { /* The bounded credential failure remains visible; never project unread secrets. */ }
}

function refreshCapabilityEditor(secrets) {
  try {
    const document = readCapabilityDocument(currentSettings, process.env)
    const view = readCapabilityEditor(currentSettings, capabilityEnvironment(currentSettings, secrets, process.env, document), Object.values(secrets))
    capabilityEditorCache = {view}
  } catch { capabilityEditorCache = {view: {document: null, problems: ['file_unreadable_or_invalid_json']}} }
}

async function loadMemoryBoardExport() {
  if (backendStatus.state !== 'connected' || !backendStatus.connection) {
    return {error: 'unavailable'}
  }
  const connection = backendStatus.connection
  const generation = backendGeneration
  let snapshot
  try {
    snapshot = await requestBoardSnapshot(connection, {
      board: 'memory',
      detail: 'full',
    })
  } catch (error) {
    return {error: error?.code === 'timeout' ? 'timeout' : 'unavailable'}
  }
  if (backendStatus.connection !== connection || backendGeneration !== generation) {
    return {error: 'unavailable'}
  }
  return formatMemoryBoardExport(snapshot)
}

function publishSettingsApplyStatus(status) {
  settingsApplyStatus = status
  sendToSettings('nova:settings:changed', settingsView())
  // Every save, rollback or recovery ends on a settled status; renderers then switch in place.
  if (!['saving', 'refreshing', 'restarting'].includes(status)) setTimeout(applySavedInterfaceLanguage)
}

// One writer for the whole process, so overlapping panel changes queue instead
// of racing: each patch is merged against the state the previous write
// committed, not against the snapshot its handler happened to start from.
const settingsWriter = createSettingsWriter({
  getCurrent: () => currentSettings,
  commit: next => {
    currentSettings = next
  },
  save: next => saveSettings(settingsFile(), next),
  codec: secretCodec,
})

function publishCommittedSettings() {
  capabilityEditorCache = null
  if(presentationMode!=='background')wakeWord?.configure(acceptanceWakeSettings(currentSettings,!!acceptance))
  settingsGeneration += 1
  sendToOrb('nova:settings:changed', orbSettings(currentSettings))
  sendToSettings('nova:settings:changed', settingsView())
}

async function rollbackSettings(refresh = true) {
  // Restore only after the child using these files is confirmed stopped. This
  // also guards retries after a previous stop failed or journal cleanup failed.
  if (settingsRecoveryAvailable && backendSupervisor) {
    await backendSupervisor.stop()
    if (backendSupervisor.status().state !== 'stopped') throw new Error('backend termination unconfirmed')
  }
  const restored = await restoreSettingsRecovery(settingsFile())
  if (restored === null) return
  currentSettings = restored
  settingsRecoveryAvailable = true
  if (refresh) await refreshDesktopConfiguration()
}

/** Deliver the new-session coding default to the running backend; running work keeps its backend. */
async function applyLiveCodingBackend(backend) {
  if (!backendControl || runtimeCapabilities?.modules?.coding?.enabled === false) return
  const reply = await backendControl.request('coding.default.set', {backend})
  if (reply?.backend !== backend) throw new Error('coding default update failed')
}

/** Hands replaced keys to the running backend. Values travel only over the private control channel and are never returned. */
async function applyLiveCredentials(plan, {reverse = false} = {}) {
  if (plan.rotations.length === 0) return
  if (!backendControl) throw new Error('credential update failed')
  const payload = rotationPayload(reverse ? {rotations: plan.rotations.map(({from, to}) => ({from: to, to: from}))} : plan)
  const reply = await backendControl.request('credentials.rotate', payload)
  if (reply?.applied !== payload.rotations.length) throw new Error('credential update failed')
}

async function rollbackLiveSettings(previousSettings, secretPlan) {
  // A live default change never replaced capability files or stopped work, even if delivery failed.
  if (secretPlan) await applyLiveCredentials(secretPlan, {reverse: true}).catch(() => undefined)
  if (previousSettings.codingBackend !== currentSettings.codingBackend) await applyLiveCodingBackend(previousSettings.codingBackend)
  await saveSettings(settingsFile(), previousSettings)
  currentSettings = previousSettings
  await completeSettings()
}

async function completeSettings() {
  await clearSettingsRecovery(settingsFile())
  settingsRecoveryAvailable = false
  void refreshHandoff()
}

// nearside-server sharing this data root (NEARSIDE_SHARED_HOST=1) runs with what the last launch handed it.
let localDataRoot = null
let handoffInputs = null
let handoffCredentialsKey = null
// 'ready' once this launch registered the job; 'failed' when launchd refused it. Read by the settings page.
let backgroundRegistration = null
// 退出并停止后台: asked for here, done only once the quit really proceeds (an unsaved-settings prompt may cancel it).
let stopBackgroundOnQuit = false
// Set once that quit is under way: nothing may register the job again in this process.
let backgroundStoppedForQuit = false
function quitStoppingBackground() {
  stopBackgroundOnQuit = true
  app.quit()
}
/**
 * In the quit's drain, in the handoff queue so no registration can land after it: the job goes, and so does the
 * handoff it would run on, so even a job launchd will not unload stays on standby.
 */
/** This profile's name on the shared service home's handoff files. */
const handoffOwner = () => backgroundLabel(app.getPath('userData'))
function stopBackgroundForQuit() {
  backgroundStoppedForQuit = true
  handoffQueue = handoffQueue.catch(() => {}).then(async () => {
    try { if (await backgroundService()?.sync(false) === false) console.error('[desktop-diagnostic] background_service_remove_failed') }
    catch { console.error('[desktop-diagnostic] background_service_remove_failed') }
    const home = serviceHome()
    // A file that will not go must not cost the quit its backend drain; another profile's handoff is left alone.
    if (!handoffOwnedBy(home, handoffOwner())) return
    const queued = existsSync(nodePath.join(home, 'handoff-credentials.pending.json'))
    for (const name of ['handoff.env', 'handoff-credentials.json', ...(queued ? [] : ['handoff.owner'])]) {
      try { removeHandoff(nodePath.join(home, name)) } catch { console.error('[desktop-diagnostic] handoff_remove_failed') }
    }
  })
  return handoffQueue
}
/** The settings page's view of the handoff; never carries secrets. */
async function backgroundStatus() {
  const supported = process.platform === 'darwin', enabled = supported && currentSettings?.backgroundHandoff === true
  let limitation = null
  // The conversation model, not any local lane: a local support model with a cloud task model still works in the background.
  if (enabled && currentSettings?.modelService === 'local' && currentSettings?.localModels?.stages?.task === 'local') limitation = 'local'
  else if (enabled && existsSync(chatGptFile())) {
    try { if ((await getChatGptAccounts()).view().useModels) limitation = 'chatgpt' } catch { /* unknown: say nothing */ }
  }
  let lastRun = null
  try {
    const value = JSON.parse(readFileSync(nodePath.join(serviceHome(), 'background-state.json'), 'utf8'))?.last_run
    if (typeof value?.from === 'string' && typeof value?.to === 'string') lastRun = {from: value.from, to: value.to}
  } catch { /* never ran */ }
  // 'waiting': nothing to hand over until NearSide has started once (for example while no model is set up).
  return {supported, enabled, state: !enabled ? 'off' : backgroundRegistration ?? (handoffInputs ? 'preparing' : 'waiting'), limitation, lastRun,
    dataRoot: localDataRoot, serviceHome: serviceHome()}
}
// This profile's service home: the handoff, its credential snapshot and the queue live there, never shared across profiles.
const serviceHome = () => serviceHomeFor({packaged: app.isPackaged, userData: app.getPath('userData')})
// The LaunchAgent this app registers for the handoff (macOS; nearside-server remains the headless-only option).
let backgroundServiceHandle
function backgroundService() {
  if (backgroundServiceHandle !== undefined) return backgroundServiceHandle
  try {
    backgroundServiceHandle = createBackgroundService({userData: app.getPath('userData'), home: homedir(), serviceHome: serviceHome(),
      executable: process.execPath, desktopEntry: nodeRuntimeEntry({isPackaged: app.isPackaged, appPath: app.getAppPath(), packageRoot}),
      resourcesPath: app.isPackaged ? process.resourcesPath : realpathSync(resolve(packageRoot, 'build')), path: process.env.PATH})
  } catch {
    // Not cached: a source build whose build/ appears later (or any passing failure) is tried again next time.
    return null
  }
  return backgroundServiceHandle
}
// Serialized: an older refresh must never land after a newer one (or after the user turned the handoff off).
let handoffQueue = Promise.resolve()
function refreshHandoff() {
  handoffQueue = handoffQueue.then(writeHandoffNow, writeHandoffNow)
  return handoffQueue
}
async function writeHandoffNow() {
  try {
    if (acceptance) return
    const home = serviceHome(), path = nodePath.join(home, 'handoff.env'), credentialsPath = nodePath.join(home, 'handoff-credentials.json')
    const disabled = () => {
      if (currentSettings?.backgroundHandoff) return false
      // Off: the job goes first, then the secrets it would have read (only this profile's: another may hand off here).
      // The owner mark stays while a queue this profile has not imported yet is still there, so the next start reads it.
      if (handoffOwnedBy(home, handoffOwner())) { removeHandoff(path); removeHandoff(credentialsPath); if (!existsSync(nodePath.join(home, 'handoff-credentials.pending.json'))) removeHandoffOwner(home) }
      return true
    }
    // Off: the job goes as soon as nothing is left for it to read.
    if (disabled()) {
      if (await backgroundService()?.sync(false) === false) console.error('[desktop-diagnostic] background_service_remove_failed')
      return
    }
    if (!handoffInputs) return
    const settings = currentSettings
    // Directly, not through accessCredentials: that one needs a painted window, and this also runs when the app is hidden
    // (a tray quit, a token rotated in the background). The launch already passed the keychain, so nothing prompts here.
    const decryptedSecrets = decryptSecretsForSpawn(settings, secretCodec)
    let capabilitiesDocument
    // A registry that cannot be read fails the handoff (below), so the switch turns back off instead of waiting forever.
    capabilitiesDocument = readCapabilityDocument(settings, process.env)
    // Pure: the same launch environment, with placeholders for the per-launch handshake the service never uses.
    const launch = backendLaunchSpec({...handoffInputs, token: '0'.repeat(32), readyEndpoint: '127.0.0.1:9', parentEnv: process.env,
      settings, decryptedSecrets, capabilitiesDocument, resolvedConfig: desktopConfig})
    if (handoffInputs.codingUnavailable) launch.env.CODING_MODULE_ENABLED = 'false'
    const env = handoffEnvironment(launch.env, handoffCredentialsKey ? {NOVA_SPACE_CREDENTIALS_KEY: handoffCredentialsKey} : {},
      {inherited: process.env, allow: inheritableNames(environmentContract, capabilitiesDocument)})
    // A token borrowed from the gh CLI is promised to stay in memory; the service's own gh login is used instead.
    if (settings.githubAuth === 'gh') delete env.NOVA_GITHUB_TOKEN
    const credentials = handoffCredentialsKey && spaceCredentialsEnabled
      ? {values: await localSpaceCredentials({direct: true}), unmanaged: unmanagedCredentials({githubAuth: settings.githubAuth})} : null
    // Checked again after the awaits: the user may have turned the handoff off meanwhile.
    if (disabled()) {
      if (await backgroundService()?.sync(false) === false) console.error('[desktop-diagnostic] background_service_remove_failed')
      return
    }
    // Taking the service home over (from another profile, or an unmarked one): its queue and its credential snapshot are
    // never this profile's, and they go before this profile's environment is written beside them.
    if (!handoffOwnedBy(home, handoffOwner(), {strict: true})) {
      removeHandoff(nodePath.join(home, 'handoff-credentials.pending.json')); removeHandoff(credentialsPath)
    }
    const {skipped} = writeHandoff(path, env)
    writeHandoffOwner(home, handoffOwner())
    if (credentials) writePrivateFile(credentialsPath, JSON.stringify(credentials))
    else removeHandoff(credentialsPath)
    // After the handoff exists, so the job never starts without one; unchanged and loaded, it is left running.
    if (backgroundStoppedForQuit) return
    const service = backgroundService()
    const registered = service ? await service.sync(true) : false
    backgroundRegistration = registered ? 'ready' : 'failed'
    if (!registered) console.error('[desktop-diagnostic] background_service_register_failed')
    if (skipped.length > 0) console.error(`[desktop-diagnostic] handoff_skipped count=${skipped.length}`)
  } catch {
    if (currentSettings?.backgroundHandoff) backgroundRegistration = 'failed'
    console.error('[desktop-diagnostic] handoff_write_failed')
  }
}

/** Stores what the Space wrote while the service held the root (sealed, in settings), then drops the queue. */
async function importHandoffCredentialWrites() {
  const pending = nodePath.join(serviceHome(), 'handoff-credentials.pending.json')
  const writes = readPendingCredentialWrites(pending)
  if (writes === null) { console.error('[desktop-diagnostic] handoff_credentials_unreadable'); return false }
  if (writes.length === 0) return true
  try {
    for (const values of writes) await applySpaceCredentialWrite(values, {beforeLaunch: true})
    removeHandoff(pending)
    return true
  } catch {
    // Kept for the next start; meanwhile this launch does not sync credentials (17 §5) rather than publish older ones.
    console.error('[desktop-diagnostic] handoff_credentials_import_failed')
    return false
  }
}

/**
 * Before the runtime drains for an app quit with the handoff on: a last export (a token may have rotated since the
 * previous one), then the Builds the drain stops are marked for the service to resume. Null when there is nothing to do,
 * so an ordinary quit starts draining at once.
 */
function armHandoffForQuit() {
  if (acceptance || !currentSettings?.backgroundHandoff) return null
  const control = backendControl
  return Promise.race([refreshHandoff(), wait(5000)])
    .then(() => control?.request('handoff.arm', {}, {timeoutMs: 2000}))
    .catch(() => {})
}

async function restartSettingsBackend(committedConfiguration) {
  const externalWorkspaceReset = committedConfiguration?.externalWorkspaceReset === true
  const recovery = externalWorkspaceReset
    ? await managedWorkspaceBackendRecovery.retry()
    : await managedWorkspaceBackendRecovery.restart()
  if (recovery.status !== (externalWorkspaceReset ? 'retried' : 'restarted')
    || backendSupervisor?.status().state !== 'connected') {
    throw new Error('backend activation unavailable')
  }
}

// The orb is a single fixed size, so "which display's work area applies"
// depends only on where the candidate position would put its center.
function clampToNearestWorkArea(candidate) {
  const center = {
    x: candidate.x + Math.floor(WINDOW_SIZE.width / 2),
    y: candidate.y + Math.floor(WINDOW_SIZE.height / 2),
  }
  const workArea = screen.getDisplayNearestPoint(center).workArea
  return clampWindowPosition(candidate, WINDOW_SIZE, workArea)
}

// The scheduler is injectable so a future test can drive this without a real
// 300 ms sleep; production always calls it with the default setTimeout.
function wait(ms, schedule = setTimeout) {
  return new Promise(resolve => schedule(resolve, ms))
}

function localizedWindowOptions(options) {
  return {...options, ...(options.title ? {title: t(options.title)} : {}), webPreferences: {...options.webPreferences, additionalArguments: [languageArgument(currentLanguage())]}}
}

async function createWindow(launchId) {
  const options = localizedWindowOptions(browserWindowOptions(preload, launchId, { opaque }))
  if (process.platform === 'win32') {
    windowsPresentation = createWindowsPresentationWindows({
      BaseWindow, WebContentsView, options,
      workbenchBackground: nativeTheme.shouldUseDarkColors ? '#0f1216' : '#f4f5f7',
    })
  }
  const window = windowsPresentation?.orb ?? new BrowserWindow(options)
  const positionFile = windowPositionFile()
  const primary = screen.getPrimaryDisplay().workArea
  const fallback = { x: primary.x + primary.width - 208, y: primary.y + 24 }
  const saved = await loadWindowPosition(positionFile)
  const candidate = saved || fallback
  const position = clampToNearestWorkArea(candidate)
  window.setPosition(position.x, position.y)
  window.setAlwaysOnTop(true, 'floating')
  if(acceptance)installAcceptanceWindowGate(window,assertAcceptanceUrl)
  configureWindowSecurity(window, () => voiceprintRecording ? settingsWindow?.webContents : null)
  if (windowsPresentation) {
    window.webContents.once('did-finish-load', () => windowsPresentation.activeWindow.showInactive())
  } else window.once('ready-to-show', () => window.showInactive())
  return window
}

function openMemoryBoard(launchId) {
  if (boardWindow) {
    boardWindow.show()
    boardWindow.focus()
    return
  }
  const window = new BrowserWindow(localizedWindowOptions(boardWindowOptions(preload, launchId)))
  // webContents-level walls only: the shared session's permission handlers stay
  // bound to the orb window, so the microphone grant is not rebound to the board.
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  window.webContents.on('will-navigate', (event, url) => {
    if (!allowRendererNavigation(url)) event.preventDefault()
  })
  window.once('ready-to-show', () => window.show())
  window.on('closed', () => {
    boardWindow = null
  })
  boardWindow = window
  void window.loadURL('nova://orb/memory-board.html')
}

function revealSettingsWindow() {
  // macOS restores a minimized window on show; other platforms may not, leaving a question attached to it unseen.
  if (settingsWindow.isMinimized()) settingsWindow.restore()
  settingsWindow.show()
  settingsWindow.focus()
  // Only now can it show the credential notice a blocked start or a pending setting waits for.
  resumeHiddenStartup()
}

// Unattended runs close windows themselves and must never wait for an answer.
const settingsGuard = createCloseGuard({
  enabled: () => Boolean(settingsWindow) && !app.isQuitting && !sourceStartupSmoke && !acceptance && releaseSmokeChannel === null,
  ask: async () => {
    revealSettingsWindow()
    const choice = await dialog.showMessageBox(settingsWindow, {
      type: 'question', message: t("有改动没能保存"),
      buttons: [t("保存并关闭"), t("继续编辑"), t("放弃更改")], defaultId: 0, cancelId: 1, noLink: true,
    })
    return ['save', 'cancel', 'discard'][choice.response] ?? 'cancel'
  },
  requestSave: id => sendToSettings('nova:settings:save-request', id),
})

function openSettingsWindow(launchId, { category } = {}) {
  // Other devices' usage arrives through the Space without a local usage event: read it again whenever settings open.
  refreshRuntimeUsage()
  if (settingsWindow) {
    revealSettingsWindow()
    void refreshManagedWorkspaceCapabilities().then(refreshSettingsCapabilities).then(() => {
      sendToSettings('nova:settings:changed', settingsFocusView(category))
    })
    return
  }
  // Held for the cold-open path, where no push can reach the panel yet.
  pendingSettingsCategory = category ?? null
  const window = new BrowserWindow(localizedWindowOptions(settingsWindowOptions(preload, launchId, screen.getDisplayNearestPoint(screen.getCursorScreenPoint()).workAreaSize)))
  // The shared session keeps its orb owner; it grants audio to this exact panel
  // only while main has an active voiceprint recording lease.
  window.webContents.setWindowOpenHandler(apiKeyWindowOpenHandler(url => shell.openExternal(url)))
  window.webContents.on('will-navigate', (event, url) => {
    if (!allowRendererNavigation(url)) event.preventDefault()
  })
  window.once('ready-to-show', () => { window.show(); resumeHiddenStartup() })
  // However it comes back (Dock, Mission Control, a click), a settings window in front can show the notice a
  // blocked start or a pending setting waits for.
  window.on('focus', resumeHiddenStartup)
  window.on('restore', resumeHiddenStartup)
  window.on('close', event => {
    if (!settingsGuard.blocks()) return
    event.preventDefault()
    void settingsGuard.confirm().then(proceed => { if (proceed && !window.isDestroyed()) window.destroy() })
  })
  window.webContents.on('render-process-gone', () => settingsGuard.reset())
  window.on('closed', () => {
    endVoiceprintRecording()
    voicePreview.dispose()
    settingsGuard.reset()
    settingsWindow = null
    pendingSettingsCategory = null
  })
  settingsWindow = window
  void refreshManagedWorkspaceCapabilities().then(() => {
    sendToSettings('nova:settings:changed', settingsFocusView(category))
  })
  return window.loadURL('nova://orb/settings.html')
}

async function verifySettingsRenderer() {
  const ready = await settingsWindow.webContents.executeJavaScript(`(async () => {
    if (location.href !== 'nova://orb/settings.html'
      || typeof window.novaPersonalAgentDesktop?.settings?.get !== 'function'
      || document.querySelectorAll('#language option').length !== 2) return false
    const view = await window.novaPersonalAgentDesktop.settings.get()
    if (!['en', 'zh-CN'].includes(view.language)) return false
    const general = document.querySelector('#category-general')
    const usage = document.querySelector('#category-usage')
    if (!general || !usage) return false
    // React commits category changes after the click handler returns.
    const select = async button => { button.click(); await new Promise(resolve => setTimeout(resolve, 0)) }
    await select(usage)
    const switched = usage.getAttribute('aria-current') === 'true'
      && document.querySelector('#language-section').hidden
    await select(general)
    return switched && general.getAttribute('aria-current') === 'true'
      && !document.querySelector('#language-section').hidden
  })()`)
  if (!ready) throw new Error('settings_renderer_unavailable')
  process.stdout.write('[desktop-smoke] settings_ready\n')
}

// The orb's MCP submenu asks for a category; every other caller omits it and
// gets the panel's own default. Rides the existing push rather than a new
// channel, so the preload surface stays exactly as wide as it was.
function settingsFocusView(category) {
  return category ? { ...settingsView(), focusCategory: category } : settingsView()
}

// A native menu snapshots its template at popup time and cannot show a hover
// tooltip on every platform, so the live MCP status hangs off a submenu built
// from whatever the last backend status reported. Carries no separator of its
// own: the orb template's single separator is a structural contract.
function activeMcpSubmenu(launchId) {
  return activeMcpMenuRows(runtimeCapabilities).map(row => (row.enabled
    ? { label: row.label, click: () => openSettingsWindow(launchId, { category: 'capabilities' }) }
    : { label: row.label, enabled: false }))
}

// Sleep is an orb state; the workbench has no bubble to rest in.
function sleepOrb() {
  if (presentationMode === 'orb') wakeWord?.sleep('bubble')
}

async function applyDesktopSettings(payload, restart = false) {
  // Plaintext keys travel from the panel into the writer, and are decrypted
  // only in main for validation or backend spawn. Public settings replies
  // contain presence flags and rejected key names, never secret values.
  if (typeof restart !== 'boolean') throw new Error('invalid restart mode')
  if (configuredSpaceModelsPath() && payload?.settingsPatch && Object.hasOwn(payload.settingsPatch, 'modelRoutes')) {
    try { return await applySpaceModelRoutes(parseSettingsCommit(payload)) }
    catch { return {...settingsView(), saved: false, operationStatus: 'invalid', rejectedSecrets: []} }
  }
  const pendingRestart = settingsRestartPending
  const previousSettings = currentSettings
  const recoveryPending = settingsRecoveryAvailable
  let capabilitiesChanged = false
  // Saved keys are compared by what the backend would actually use, so a replaced key can be handed over live
  // while everything else in the settings still decides whether a restart is needed.
  let beforeSecrets, secretPlan = {changed: [], rotations: [], needsRestart: false}, liveCredentialsFailed = false
  const withoutSecrets = settings => { const {secrets: _secrets, ...rest} = backendSettings(settings); return JSON.stringify(rest) }
  const liveReady = () => backendControl !== null && backendStatus.state === 'connected'
  // The coding default is delivered live, except when it decides whether Coding runs at all:
  // the launch environment turns the module on or off, so only a restart can apply that.
  const codexReadiness = () => ({codexConfigurationError: desktopConfig?.codexConfigurationError, codexStatus})
  const codingAvailabilityChanged = () => codingBlockedByCodex(previousSettings.codingBackend, codexReadiness())
    !== codingBlockedByCodex(currentSettings.codingBackend, codexReadiness())
  const changesRequireRestart = () => restart || recoveryPending || capabilitiesChanged || codingAvailabilityChanged()
    || withoutSecrets(previousSettings) !== withoutSecrets(currentSettings)
    || secretPlan.needsRestart || (secretPlan.rotations.length > 0 && !liveReady())
  let applied = await applySettingsTransaction({
    deferRestart: !restart,
    needsBackendRestart: () => pendingRestart || changesRequireRestart(),
    applyLive: async () => {
      if (previousSettings.codingBackend !== currentSettings.codingBackend && !codingAvailabilityChanged()) await applyLiveCodingBackend(currentSettings.codingBackend)
      // A failed hand-over keeps the saved key and asks for a restart instead of discarding the save.
      if (liveReady()) await applyLiveCredentials(secretPlan).catch(() => { liveCredentialsFailed = true })
    },
    coordinator: lifecycleCoordinator,
    patch: payload,
    write: async value => {
      try {
        if (settingsRecoveryAvailable) await rollbackSettings(false)
        const commit = parseSettingsCommit(value)
        capabilitiesChanged = commit.capabilitiesDocument !== undefined
        try { beforeSecrets = await accessCredentials(() => decryptSecretsForSpawn(currentSettings, secretCodec)) } catch { beforeSecrets = undefined }
        let afterSecrets
        // Read before the synchronous commit, and apart from the launched token: a failed save must not change that one,
        // and a switched gh login must show up as a change that needs a restart.
        const auth = (commit.settingsPatch?.githubAuth ?? currentSettings.githubAuth) === 'gh' ? await githubAuth.draft({githubAuth: 'gh'}) : undefined
        const written = await accessCredentials(() => settingsWriter(commit.settingsPatch ?? {}, next => {
          validatePreparedSettings(commit.settingsPatch, publicSettings(next))
          if ([resolve(settingsFile()), resolve(`${settingsFile()}.recovery`)].includes(capabilityPath(next, process.env))) throw invalidCommit('capability_settings_path_conflict')
          const document = commit.capabilitiesDocument ?? readCapabilityDocument(next, process.env)
          const secrets = decryptSecretsForSpawn(next, secretCodec, auth)
          afterSecrets = secrets
          return prepareCapabilityCommit({settings: next, sourceSettings: currentSettings, document: commit.capabilitiesDocument, expectedRevision: commit.capabilitiesBaseRevision,
            environment: capabilityEnvironment(next, secrets, process.env, document), knownSecrets: Object.values(secrets),
            beforeWrite: async capability => {
              await saveSettingsRecovery(settingsFile(), currentSettings, capability)
              settingsRecoveryAvailable = true
            }})
        }), {retry: true})
        secretPlan = !afterSecrets ? {changed: [], rotations: [], needsRestart: false}
          : !beforeSecrets ? {changed: ['unknown'], rotations: [], needsRestart: true}
          : planSecretChange(beforeSecrets, afterSecrets)
        return written
      } catch (error) {
        console.error('[desktop-diagnostic] settings_save_failure')
        throw error
      }
    },
    publishCommitted: publishCommittedSettings,
    rollback: () => changesRequireRestart() ? rollbackSettings() : rollbackLiveSettings(previousSettings, secretPlan),
    complete: completeSettings,
    prepareConfiguration: async () => {
      try {
        return await prepareDesktopConfiguration()
      } catch (error) {
        console.error(`[desktop-diagnostic] settings_apply_failure type=${error.name}`)
        throw error
      }
    },
    commitConfiguration: commitDesktopConfiguration,
    discardConfiguration: discardDesktopConfiguration,
    restartBackend: restartSettingsBackend,
    publishStatus: publishSettingsApplyStatus,
  })
  if (liveCredentialsFailed && applied.operationStatus === 'applied') {
    applied = Object.freeze({...applied, operationStatus: 'pending_restart'})
    publishSettingsApplyStatus('pending_restart')
  }
  if (applied.operationStatus === 'pending_restart') settingsRestartPending = true
  else if (applied.operationStatus === 'applied') settingsRestartPending = false
  if (['applied', 'pending_restart'].includes(applied.operationStatus)) await refreshSettingsCapabilities()
  if (configuredSpaceModelsPath()) {
    await refreshSpaceModels()
    if (spaceModelsCache?.source === 'space' && spaceModelsCache.version !== spaceModelsCache.applied_version) {
      settingsRestartPending = true
      publishSettingsApplyStatus('pending_restart')
    }
  }
  // Any save that leaves a restart waiting (here, a key synced from the Space, the handoff import) is one epoch the
  // system applies by itself. Counted before the view is built, so the reply already says it will apply.
  if (!restart && applied.operationStatus === 'pending_restart') settingsChangeWaiting()
  return {...settingsView(), ...applied}
}

/** A saved language reaches main, the tray and every open renderer without restarting the app. */
function applySavedInterfaceLanguage() {
  const windows = [mainWindow, boardWindow, setupWindow, settingsWindow, ...(visor?.windows() ?? []), ...(computerOverlay?.windows() ?? [])]
  syncInterfaceLanguage({
    language: currentSettings.language, current: currentLanguage, setLanguage,
    contents: windows.filter(window => window && !window.isDestroyed()).map(window => window.webContents),
    onChanged: () => { tray?.setContextMenu(trayMenu()); refreshAppMenu() },
  })
}

function visorUsage() {
  const usage = frontendUsage.snapshot()
  return {requests:usage.requests,costCny:usage.costCny,costUsd:usage.costUsd,reportedCostReports:usage.reportedCostReports,estimatedCostReports:usage.estimatedCostReports,pricedReports:usage.pricedReports,
    unpricedReports:usage.unpricedReports,missingReports:usage.missingReports,
    rows:usage.rows.map(row=>({inputTokens:row.inputTokens,outputTokens:row.outputTokens}))}
}

function initializeVisor(launchId) {
  visor = createVisor({file:resolve(app.getPath('userData'),'nova-visor.json'),
    partition:`nova-orb-${launchId}`,preload:resolve(packageRoot,'src/preload/visor.cjs'),
    readAI:()=>({...visorAI,backend:backendStatus.state,model:currentSettings?.pipelineMode==='cascaded' ? currentSettings?.cascadedLlmModels?.[currentSettings?.cascadedLlmProvider] : currentSettings?.integratedModel,
      usage:visorUsage()}),
    onOrb:()=>requestPresentation('orb'),
    onError:message=>console.error(`[nova-visor] ${message}`),
  })
  const settingsSender = event => settingsWindow && event.sender===settingsWindow.webContents && event.senderFrame===event.sender.mainFrame
  const visorSender = event => visor?.owns(event.sender) && event.senderFrame===event.sender.mainFrame
  ipcMain.handle('nova:visor:get',event=>{
    if (!settingsSender(event) && !visorSender(event)) throw new Error('Visor access denied')
    return visor.snapshot()
  })
  ipcMain.handle('nova:visor:configure',(event,patch)=>{
    if (!settingsSender(event) && !(visor?.controlsOwns(event.sender) && event.senderFrame===event.sender.mainFrame)) throw new Error('Visor controls denied')
    return visor.configure(patch)
  })
  ipcMain.handle('nova:visor:orb',event=>{
    if (!visor?.controlsOwns(event.sender) || event.senderFrame!==event.sender.mainFrame) throw new Error('Visor controls denied')
    visor.showOrb()
  })
  ipcMain.on('nova:visor:state',(event,value)=>{
    if (event.sender!==mainWindow?.webContents || event.senderFrame!==event.sender.mainFrame || !value || typeof value.state!=='string' || value.state.length>40) return
    visorAI={state:value.state,muted:value.muted===true,activated:value.activated===true}
  })
  sendToOrb('nova:visor:refresh')
  if (!sourceStartupSmoke) {
    visor.start()
    if (!globalShortcut.register('CommandOrControl+Shift+J',toggleVisor)) console.warn('[nova-visor] Shortcut unavailable; use Themes or tray menu')
  }
}

function initializeComputerOverlay(launchId) {
  computerOverlay = createComputerOverlay({partition:`nova-orb-${launchId}`,preload:resolve(packageRoot,'src/preload/computer-overlay.cjs'),
    onStop:id=>sendToOrb('nova:computer-overlay:stop-request',id),
    onError:message=>console.error(`[nova-computer-overlay] ${message}`)})
  const orbSender = event => event.sender===mainWindow?.webContents && event.senderFrame===event.sender.mainFrame
  ipcMain.on('nova:computer-overlay:frame',(event,frame)=>{if (orbSender(event)) computerOverlay.update(frame)})
  ipcMain.on('nova:computer-overlay:clear',event=>{if (orbSender(event)) computerOverlay.clear()})
  ipcMain.handle('nova:computer-overlay:get',event=>{
    if (!computerOverlay.owns(event.sender) || event.senderFrame!==event.sender.mainFrame) throw new Error('Computer Use overlay access denied')
    return computerOverlay.snapshot()
  })
  ipcMain.handle('nova:computer-overlay:stop',event=>{
    if (!computerOverlay.barOwns(event.sender) || event.senderFrame!==event.sender.mainFrame) throw new Error('Computer Use overlay access denied')
    computerOverlay.stop()
  })
  // The indicator only reflects a live renderer; a reload or crash must not leave the screen marked as controlled.
  mainWindow?.webContents.on('did-start-loading',()=>computerOverlay?.clear())
  mainWindow?.webContents.on('render-process-gone',()=>computerOverlay?.clear())
}

function toggleVisor() {
  try { visor?.toggle() } catch { dialog.showErrorBox('NearSide Visor', t('无法保存主题设置，请检查本地文件权限。')) }
}

function showOrbMenu(launchId) {
  Menu.buildFromTemplate([
    { label: t('NearSide Visor · 展开 / 收起'), click: toggleVisor },
    { label: t("显示模式"), submenu: [
      ...presentationItems(presentationMode, mode => requestPresentation(mode)),
    ] },
    { label: t("记忆面板"), click: () => openMemoryBoard(launchId) },
    { label: t("设置…"), click: () => openSettingsWindow(launchId) },
    { label: t("MCP 服务"), submenu: activeMcpSubmenu(launchId) },
    { label: t("重启后台"), enabled: settingsReady && !lifecycleCoordinator.busy, click: async () => {
      try {
        const result = await applyDesktopSettings({settingsPatch: {}}, true)
        if (result.operationStatus === 'applied') return
        dialog.showErrorBox(t("后台未重启"), result.operationStatus === 'busy'
          ? t("另一项操作正在进行，请稍后重试。") : t("重启失败，请打开设置检查配置。"))
      } catch {
        dialog.showErrorBox(t("后台未重启"), t("重启失败，请打开设置检查配置。"))
      }
    } },
    { type: 'separator' },
    { label: t("退出 NearSide"), ...(process.platform === 'darwin' && currentSettings?.backgroundHandoff === true ? {sublabel: t("后台会接着做")} : {}), click: () => app.quit() },
    ...(process.platform === 'darwin' && currentSettings?.backgroundHandoff === true ? [{ label: t("退出并停止后台"), click: () => { void quitStoppingBackground() } }] : []),
  ]).popup({ window: mainWindow })
}

// One rendering per status-area convention: macOS gets a template image (18pt, @1x/@2x) that the menu bar tints
// for light and dark, with a variant while something is unread; the GTK and Ayatana status areas get 22, and the
// Windows notification area 32. Feeding a 16px image to Windows is how a tray icon ends up a blurry smudge.
// Same two-sided resolution as `nativeBinary`: packaged, the tray PNGs ride in
// as extraResources next to the native helper rather than inside the asar;
// unpacked, they are read straight out of the repo's resources/ tree.
function trayIconFile(unread = false) {
  // Anything that is neither macOS nor Windows (a BSD Electron build) gets the
  // linux rendering: those desktops run the same GTK/Ayatana status area.
  const file = trayIconFileFor(process.platform, unread)
  return app.isPackaged
    ? resolve(process.resourcesPath, 'tray', file)
    : resolve(packageRoot, 'resources/tray', file)
}

// `createFromPath` reports failure by returning an empty image rather than by
// throwing, so a missing or unreadable file has to be caught on isEmpty() — an
// existsSync check alone would hand Electron a blank Tray and no explanation.
// The 1x1 transparent pixel is what keeps the menu reachable in that case: an
// invisible tray entry is still better than a crash on startup.
function trayImage(unread = false) {
  const file = trayIconFile(unread)
  if (existsSync(file)) {
    const image = nativeImage.createFromPath(file)
    if (!image.isEmpty()) {
      if (process.platform === 'darwin') image.setTemplateImage(true)
      return image
    }
  }
  console.warn(`[nova-personal-agent-desktop] tray icon unreadable, falling back to a blank pixel: ${file}`)
  return nativeImage.createFromDataURL(
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL6WQAAAABJRU5ErkJggg==',
  )
}

function hideOrb() {
  requestPresentation('background')
}

// OS notifications for proactive messages that land while the workbench is not in front of the user.
const systemNotifier = createSystemNotifier({
  Notification, platform: process.platform, shell, translate: t,
  isEnabled: () => currentSettings.systemNotifications !== false,
  windowState: () => ({visible: Boolean(mainWindow?.isVisible()) && presentationMode === 'workbench', focused: Boolean(mainWindow?.isFocused())}),
  activate: options => { requestPresentation('workbench', options) },
  log: message => console.warn(`[nova-personal-agent-desktop] ${message}`),
  // A reminder's Done / Snooze goes back to the workbench, which owns the life.mutate command and the todo's version.
  reminderAction: action => { sendToOrb('nova:personal:reminder-action', action) },
  // The OS refused a banner after show() returned: the workbench resends the same list with its next snapshot.
  reminderFailed: () => { sendToOrb('nova:personal:reminder-failed') },
})

// macOS only: Windows and Linux keep their frameless workbench without a menu bar.
function refreshAppMenu() {
  if (process.platform !== 'darwin') return
  const launched = () => activeLaunchId !== null
  Menu.setApplicationMenu(Menu.buildFromTemplate(appMenuTemplate({
    productName: DESKTOP_PRODUCT_NAME, ready: launched(), presentation: presentationMode, background: currentSettings?.backgroundHandoff === true,
    actions: {
      about: () => app.showAboutPanel(),
      settings: () => { if (launched()) openSettingsWindow(activeLaunchId) },
      // Cmd+N from any window (settings in front) brings the workbench forward; the orb switches to it otherwise.
      newTask: () => { if (presentationMode === 'workbench') { mainWindow?.show(); mainWindow?.focus() } sendToOrb('nova:menu:command', 'new-task') },
      presentation: choosePresentation,
      visor: toggleVisor,
      memoryBoard: () => { if (launched()) openMemoryBoard(activeLaunchId) },
      microphone: () => sendToOrb('nova:microphone:toggle'),
      sleep: sleepOrb,
      quitStoppingBackground: () => { void quitStoppingBackground() },
    },
  })))
}

/** The mode just changed (from any of its doors): keep every menu's check mark true, and the first time the window goes away, say how to call it back. */
function presentationChanged() {
  tray?.setContextMenu(trayMenu())
  refreshAppMenu()
  if (presentationMode === 'background') showBackgroundHint()
}

/** A native radio checks itself on click; if the switch is then refused, the menus are put back to the real mode. */
function choosePresentation(mode) {
  requestPresentation(mode)
  setTimeout(() => { tray?.setContextMenu(trayMenu()); refreshAppMenu() }, 2000)
}

let backgroundHintShown = false

function showBackgroundHint() {
  if (backgroundHintShown || app.isQuitting || !Notification.isSupported()) return
  const marker = resolve(app.getPath('userData'), 'background-hint-shown')
  if (existsSync(marker)) return
  backgroundHintShown = true
  const notification = new Notification({
    title: t('{0}还在后台', assistantNameIn(wakeName, currentLanguage())),
    body: t(process.platform === 'darwin' ? '点菜单栏的图标，或按 ⌘⇧Space 叫回来。' : '点托盘图标，或按 Ctrl+Shift+Space 叫回来。'),
    silent: true,
  })
  notification.on('click', () => requestPresentation('workbench'))
  // Remembered only once it was really on screen; a failed show tries again next time.
  notification.on('show', () => { try { writeFileSync(marker, '', {mode: 0o600, flag: 'wx'}) } catch { /* already there, or shown again next launch */ } })
  try { notification.show() } catch { backgroundHintShown = false }
}

function trayMenu() {
  return Menu.buildFromTemplate([
    ...presentationItems(presentationMode, choosePresentation),
    { type: 'separator' },
    { label: t("退出"), ...(process.platform === 'darwin' && currentSettings?.backgroundHandoff === true ? {sublabel: t("后台会接着做")} : {}), click: () => app.quit() },
    ...(process.platform === 'darwin' && currentSettings?.backgroundHandoff === true ? [{ label: t("退出并停止后台"), click: () => { void quitStoppingBackground() } }] : []),
  ])
}

function createTray() {
  const next = new Tray(trayImage())
  next.setToolTip(DESKTOP_PRODUCT_NAME)
  next.setContextMenu(trayMenu())
  next.on('click', () => {
    const action = trayClickAction(backendStatus.state === 'connected' ? trayUnread : 0, Boolean(mainWindow?.isVisible()))
    if (action === 'hide') hideOrb()
    else requestPresentation('workbench', {attention: action === 'attention'})
  })
  return next
}

// Main-only decryption for launch, prepared-save validation, explicit probes,
// and an explicitly refreshed settings projection. Plaintext stays local to those calls;
// the panel projection caches only examined public data for its settings generation.
// Unreadable or invalid entries stop the attempt with a bounded, non-retrying error.
function decryptSecretsForSpawn(settings, codec, auth) {
  const decrypted = decryptSavedSecrets(settings, codec)
  return (auth ?? githubAuth).apply(settings, withoutForeignTtsKeys(resolveSecretConfiguration(decrypted, process.env, developmentEnv), settings, process.env, developmentEnv))
}
/** The saved secret slots only, never the environment or a dotenv file. */
function decryptSavedSecrets(settings, codec) {
  const present = secretsPresent(settings)
  const decrypted = {}
  for (const key of SECRET_KEYS) {
    if (isClearableSecret(key) && settings.secrets?.[key]?.enc === 'cleared') { decrypted[key]=''; continue }
    if (!present[key]) continue
    const plaintext = readSecret(settings, key, codec)
    if (typeof plaintext !== 'string' || !plaintext) {
      console.error(`[desktop-diagnostic] settings_secret_unreadable key=${key}`)
      throw classifyBackendFailure('credential_access_failed')
    } else if (!secretValueIsSafe(plaintext)) {
      console.error(`[desktop-diagnostic] settings_secret_invalid key=${key}`)
      throw classifyBackendFailure('credential_invalid')
    } else {
      decrypted[key] = plaintext
    }
  }
  return decrypted
}

let chatGptAccounts, chatGptBroker
const chatGptFile = () => resolve(app.getPath('userData'), 'chatgpt-accounts.enc')
// 17 §5: the Space's credentials log runs in the runtime; main owns what it syncs (saved keys, ChatGPT accounts).
const spaceCredentialsKeyFile = () => path.join(app.getPath('userData'), 'space-credentials.key')
async function localSpaceCredentials({direct = false} = {}) {
  // 17 §2: what this desktop saved, not keys it only finds in its shell environment.
  const secrets = direct ? decryptSavedSecrets(currentSettings, secretCodec) : await accessCredentials(() => decryptSavedSecrets(currentSettings, secretCodec))
  const chatgpt = existsSync(chatGptFile()) ? (await getChatGptAccounts()).syncRecords() : []
  return localCredentials({secrets, githubAuth: currentSettings.githubAuth, chatgpt})
}
/**
 * Tells the runtime this desktop's synced credentials; `answer` answers one of its writes ({ack} or {failed}). True once
 * the runtime took them: until then its credentials log does not sync at all.
 */
async function pushSpaceCredentials(answer = {}) {
  const control = backendControl
  if (!control || !spaceCredentialsEnabled) return false
  let ok = false
  try {
    const reply = await control.request('space.credentials.local', {values: await localSpaceCredentials(), unmanaged: unmanagedCredentials({githubAuth: currentSettings.githubAuth}), ...answer})
    ok = reply?.ok === true
  } catch { /* reported below */ }
  if (!ok) console.error('[desktop-diagnostic] space_credentials_push_failed')
  // A rotated token or a sign-out must reach the service's snapshot too, or a takeover would publish the old one.
  if (currentSettings?.backgroundHandoff) void refreshHandoff()
  return ok
}
/**
 * `beforeLaunch`: the backend is not running yet (the handoff import), so the keys are written straight to the settings
 * file: this launch reads them, nothing waits for a restart, and no settings transaction (which a restart may be
 * holding) is entered.
 */
async function applySpaceCredentialWrite(values, {beforeLaunch = false} = {}) {
  // Synced keys are only ever stored sealed: with the keychain gone, no answer, and the write is tried again.
  if (!secretCodec.available()) throw Error('secure_storage_unavailable')
  const accounts = existsSync(chatGptFile()) || Object.keys(values).some(key => key.startsWith('chatgpt.')) ? await getChatGptAccounts() : null
  const current = Object.fromEntries((accounts?.syncRecords() ?? []).map(account => [account.subject, account]))
  const plan = planCredentialWrites(values, {githubAuth: currentSettings.githubAuth, current})
  if (Object.keys(plan.secrets).length > 0 && beforeLaunch) {
    await accessCredentials(() => settingsWriter({secrets: plan.secrets}), {startupAttempt: true})
  } else if (Object.keys(plan.secrets).length > 0) {
    const result = await applyDesktopSettings({settingsPatch: {secrets: plan.secrets}})
    if (result?.saved === false) throw Error('space_credentials_save_failed')
  }
  if (accounts && (plan.upsert.length > 0 || plan.remove.length > 0)) await accounts.applySynced(plan.upsert, plan.remove)
}
async function writeSpaceCredentials({id, values}) {
  try {
    await applySpaceCredentialWrite(values)
    sendToSettings('nova:settings:changed', settingsView())
    await pushSpaceCredentials({ack: id})
  } catch {
    // Answered with what is stored now (part of it may be): the log applies the rest again next round.
    console.error('[desktop-diagnostic] space_credentials_write_failed')
    await pushSpaceCredentials({failed: id})
  }
}
/** 17 §4: before a ChatGPT refresh, whether this desktop refreshes or another device already did. */
async function claimSpaceCredentialRefresh(account) {
  const control = backendControl
  if (!spaceCredentialsEnabled) return 'refresh'
  // The runtime decides (it knows whether this desktop is in a Space and with whom); while it is restarting a
  // refresh here could race another device's with the same rotating token, so this one fails and is retried.
  if (!control || backendStatus.state !== 'connected') throw Error('credential_refresh_unavailable')
  const reply = await control.request('space.credentials.claim', {credential: chatGptId(account.subject)}, {timeoutMs: 60_000})
  if (reply?.decision === 'refresh' || reply?.decision === 'updated') return reply.decision
  throw Error('credential_refresh_unavailable')
}

async function getChatGptAccounts() {
  chatGptAccounts ??= new ChatGptAccounts({file:chatGptFile(),codec:secretCodec,openBrowser:url=>shell.openExternal(url),onAccountChanged:()=>chatGptBroker?.cancel(),fetcher:(...args)=>net.fetch(...args),
    beforeRefresh:claimSpaceCredentialRefresh,onSaved:()=>void pushSpaceCredentials()})
  await chatGptAccounts.load()
  return chatGptAccounts
}

function beginConfigurationAttempt() {
  if (activeConfigurationAttempt !== null) activeConfigurationAttempt.abort()
  activeConfigurationAttempt = createConfigurationAttempt()
  return activeConfigurationAttempt
}

function configurationAttemptCurrent(attempt) {
  return attempt !== null && attempt === activeConfigurationAttempt && attempt.current()
}

// Stage identifiers are fixed, non-secret labels. They replace the previous
// silent spinner so a stuck configuration wait names the directory or service
// it is waiting on, and the timeout below reports the same stage.
function publishConfigurationStage(stage) {
  if (configurationReady) return
  publishStartup('configuration', `configuration_wait_${stage}`)
}

async function closeMaintenanceBounded(maintenance) {
  if (maintenance === null || maintenance === undefined) return
  let timer
  await Promise.race([
    Promise.resolve().then(() => maintenance.close()).catch(() => undefined),
    new Promise(resolve => { timer = setTimeout(resolve, CONFIGURATION_CLOSE_TIMEOUT_MS); timer.unref?.() }),
  ]).finally(() => { if (timer !== undefined) clearTimeout(timer) })
}

async function prepareDesktopConfiguration(attempt = beginConfigurationAttempt()) {
  // Loading the native host is synchronous and cannot be preempted by a JS timer.
  if (projectNativeHost === undefined) {
    const projectNativeLoad = inspectProjectNativeHostFromResources({
      resourcesPath: app.isPackaged ? process.resourcesPath : realpathSync(resolve(packageRoot, 'build')),
      platform: process.platform,
      arch: process.arch,
      electronAbi: process.versions.modules,
    })
    projectNativeHost = projectNativeLoad.host
    projectNativeAuthorityPresent = projectNativeLoad.status !== 'absent'
  }
  const prepared = await prepareDesktopStartup({
    settings: currentSettings,
    environment: process.env,
    home: homedir(),
    platform: process.platform,
    arch: process.arch,
    pathApi: path,
    canonicalizePath: value => resolve(value),
    canonicalizeExecutable: value => canonicalInstalledExecutable(value, {
      platform: process.platform,
      realpath: realpathSync,
      stat: statSync,
      access: executable => accessSync(executable, constants.X_OK),
    }),
    canonicalizeInvocation: candidate => canonicalInstalledInvocation(candidate, {
      platform: process.platform,
      arch: process.arch,
      pathApi: path,
      realpath: realpathSync,
      stat: statSync,
      access: executable => accessSync(executable, constants.X_OK),
      readFile: readFileSync,
    }),
    mkdir,
    inspectCodex: invocation => inspectCodexVersion(invocation, {
      environment: process.env,
      run: spawnSync,
    }),
    ensureDirectories: config => ensurePrivateProjectDirectories({
      config,
      home: homedir(),
      platform: process.platform,
      nativeHost: projectNativeHost,
      pathApi: path,
      mkdir,
    }),
    // Each real wait boundary runs through the same attempt and budget, so the
    // displayed stage, the deadline being enforced, and error.stage all agree.
    runStage: (stage, operation) => runConfigurationStage(attempt, stage, operation, {
      onStage: publishConfigurationStage,
    }),
  })
  const maintenance = projectNativeHost === null
    ? null
    : await runConfigurationStage(attempt, 'maintenance', () =>
      ManagedWorkspaceMaintenanceService.openFromDesktop({
        stateRoot: prepared.config.stateRoot,
        managedRoot: prepared.config.managedRoot,
        nativeHost: projectNativeHost,
      }), {
      onStage: publishConfigurationStage,
      // A store opened after the attempt lost ownership is closed here, so it cannot
      // keep a transaction lock or be installed as the active maintenance service.
      onLateResult: service => closeMaintenanceBounded(service),
    })
  return Object.freeze({...prepared, maintenance, attempt})
}

async function readManagedWorkspaceCapabilities(maintenance) {
  if (maintenance === null) return publicManagedWorkspaceCapabilities()
  try {
    return publicManagedWorkspaceCapabilities(await maintenance.capabilities())
  } catch {
    return publicManagedWorkspaceCapabilities()
  }
}

async function commitDesktopConfiguration(prepared) {
  const attempt = prepared.attempt ?? null
  const stage = (name, operation, options = {}) => attempt === null
    ? operation()
    : runConfigurationStage(attempt, name, operation, {onStage: publishConfigurationStage, ...options})
  const current = () => attempt === null || configurationAttemptCurrent(attempt)
  let reconciliation = null
  let capabilities
  try {
    reconciliation = prepared.maintenance === null
      ? null
      : await stage('reconcile', () => prepared.maintenance.reconcileExternalCleanup())
    if (!current()) throw configurationTimeout('commit')
    capabilities = await stage('capabilities', () => readManagedWorkspaceCapabilities(prepared.maintenance))
    if (!current()) throw configurationTimeout('commit')
    // Observe before installing anything: a recovery hazard must not leave the
    // previous attempt's configuration half-committed when this wait times out.
    await stage('recovery', () => managedWorkspaceBackendRecovery.observe(
      capabilities,
      projectNativeAuthorityPresent,
    ))
    if (!current()) throw configurationTimeout('commit')
  } catch (error) {
    // A superseded attempt is reported as a retriable timeout, and its store is
    // closed here so it cannot keep a lock or be installed later.
    if (error?.code === 'configuration_superseded') {
      await discardDesktopConfiguration(prepared)
      throw configurationTimeout('commit')
    }
    throw error
  }
  // Point of no return: everything below is synchronous, so a later timeout
  // cannot observe a partially installed configuration.
  const previousMaintenance = managedWorkspaceMaintenance
  desktopConfig = prepared.config
  codexStatus = prepared.codexStatus
  managedWorkspaceMaintenance = prepared.maintenance
  managedWorkspaceCapabilities = capabilities
  configurationReady = true
  settingsReady = true
  await closeMaintenanceBounded(previousMaintenance)
  return Object.freeze({
    externalWorkspaceReset: reconciliation?.status === 'reconciled'
      && reconciliation.active_workspace_reset === true,
  })
}

async function discardDesktopConfiguration(prepared) {
  prepared?.attempt?.abort?.()
  const maintenance = prepared?.maintenance
  if (maintenance !== null && maintenance !== undefined
    && maintenance !== managedWorkspaceMaintenance) {
    await closeMaintenanceBounded(maintenance)
  }
}

async function refreshDesktopConfiguration() {
  const attempt = beginConfigurationAttempt()
  let prepared
  try {
    prepared = await prepareDesktopConfiguration(attempt)
    return await commitDesktopConfiguration(prepared)
  } catch (error) {
    attempt.abort(error)
    if (prepared !== undefined) await discardDesktopConfiguration(prepared)
    throw error
  }
}

async function refreshManagedWorkspaceCapabilities() {
  const maintenance = managedWorkspaceMaintenance
  if (maintenance === null) {
    managedWorkspaceCapabilities = publicManagedWorkspaceCapabilities()
    await managedWorkspaceBackendRecovery.observe(
      managedWorkspaceCapabilities,
      projectNativeAuthorityPresent,
    )
    return managedWorkspaceCapabilities
  }
  const capabilities = await readManagedWorkspaceCapabilities(maintenance)
  if (maintenance !== managedWorkspaceMaintenance) return managedWorkspaceCapabilities
  managedWorkspaceCapabilities = capabilities
  await managedWorkspaceBackendRecovery.observe(
    managedWorkspaceCapabilities,
    projectNativeAuthorityPresent,
  )
  return managedWorkspaceCapabilities
}

const managedWorkspaceBackendRecovery = createManagedWorkspaceBackendRecovery({
  getCapabilities: () => managedWorkspaceCapabilities,
  hasMaintenanceAuthority: () => projectNativeAuthorityPresent,
  refreshCapabilities: refreshManagedWorkspaceCapabilities,
  startBackend: async () => {
    if (!backendSupervisor) throw new Error('backend supervisor unavailable')
    await backendSupervisor.start()
  },
  restartBackend: async () => {
    if (!backendSupervisor) throw new Error('backend supervisor unavailable')
    await backendSupervisor.restart()
  },
  retryBackend: async () => {
    if (!backendSupervisor) throw new Error('backend supervisor unavailable')
    await backendSupervisor.retry()
    return backendSupervisor.status().state === 'connected'
  },
  stopBackend: async () => {
    if (!backendSupervisor) return true
    await backendSupervisor.stop()
    return backendSupervisor.status().state === 'stopped'
  },
})

const workspaceActions = createWorkspaceActions({
  coordinator: lifecycleCoordinator,
  getMaintenance: () => managedWorkspaceMaintenance,
  getWindow: () => settingsWindow,
  showMessageBox: (window, options) => window
    ? dialog.showMessageBox(window, options)
    : dialog.showMessageBox(options),
  openPath: value => shell.openPath(value),
  stopBackendCleanly: async () => {
    if (!backendSupervisor) return false
    await backendSupervisor.stop()
    return backendSupervisor.status().state === 'stopped'
  },
  restartBackendBounded: async () => {
    if (settingsRecoveryAvailable || !backendSupervisor) return false
    await backendSupervisor.restart()
    return backendSupervisor.status().state === 'connected'
  },
})

async function launchBackend(smokeChannel, onExit) {
  await refreshSpaceModels({seed: true, status: false})
  capabilityEditorCache = null
  let launchDocument
  try { launchDocument = readCapabilityDocument(currentSettings, process.env) }
  catch { throw classifyBackendFailure('configuration_required') }
  const codingEnabled = !acceptance && launchDocument?.modules?.coding?.enabled !== false
  // Coding readiness follows the selected backend. With Codex selected but no usable Codex CLI,
  // including an unfinished manual path, the runtime starts with the coding module off. ACP
  // backends never need the Codex CLI; their binary and login are checked by the task preflight.
  const codingUnavailable = codingEnabled && codingBlockedByCodex(currentSettings?.codingBackend,
    {codexConfigurationError: desktopConfig?.codexConfigurationError, codexStatus})
  const token = randomBytes(16).toString('hex')
  const workspace = desktopConfig?.workspace || process.cwd()
  let spawnedBackend = null
  // The listener owns the handshake, so it must be bound before the backend can
  // dial it; the readiness timeout still kills a backend that never arrives.
  const listener = createReadinessListener({
    token,
    // Restoring local memory and the knowledge index can exceed the empty-state deadline.
    timeoutMs: 60_000,
    deferTimeout: true,
    onTimeout: () => {
      if (spawnedBackend) void shutdownBackendBestEffort(spawnedBackend)
    },
  })
  let ready
  const diagnostic = createBackendDiagnosticCollector()
  try {
    // First, before any secret is read for this launch: a nearside-server sharing this root must have drained, and what
    // the Space wrote while it held the root must be stored, so this launch starts from the newest values.
    let credentialsImported = true
    if (localDataRoot && !acceptance) {
      // Never start without exclusive ownership: another desktop holds the root, or the service has not drained yet.
      if (!claimDesktopPresence(localDataRoot)) throw classifyBackendFailure('personal_store_locked')
      const released = await waitForRuntimeRelease(handoffLocks(localDataRoot, process.env), {
        onWaiting: () => { console.error('[desktop-diagnostic] waiting_for_shared_host_handoff'); publishStartup('backend', 'handoff') }})
      if (!released) {
        console.error('[desktop-diagnostic] shared_host_handoff_timeout')
        throw classifyBackendFailure('backend_start_timeout')
      }
      // Only a profile that hands off to the background reads its queue: two installed profiles share one service home.
      if (currentSettings?.backgroundHandoff === true && handoffOwnedBy(serviceHome(), handoffOwner(), {strict: true})) credentialsImported = await importHandoffCredentialWrites()
    }
    await githubAuth.refresh(currentSettings)
    const decryptedSecrets = await accessCredentials(() => decryptSecretsForSpawn(currentSettings, secretCodec), {startupAttempt: true})
    refreshCapabilityEditor(decryptedSecrets)
    const capabilitiesDocument = launchDocument
    const diskGeneration = settingsGeneration
    const generation = ++launchGeneration
    runtimeCapabilities = null
    let searchProxyUrl = ''
    try {
      const proxyRules = acceptance ? '' : await mainWindow?.webContents.session.resolveProxy(
        'https://api.tavily.com/search',
      )
      searchProxyUrl = searchProxyUrlFromRules(proxyRules)
    } catch {
      // Proxy discovery is best-effort. Explicit HTTP(S)_PROXY values still flow through parentEnv.
    }
    const spec = backendLaunchSpec({
      newsLanguage: preferredLanguage(app.getPreferredSystemLanguages()),
      nodeEntry: nodeRuntimeEntry({
        isPackaged: app.isPackaged,
        appPath: app.getAppPath(),
        packageRoot,
      }),
      nodeResourcesPath: app.isPackaged
        ? process.resourcesPath
        : realpathSync(resolve(packageRoot, 'build')),
      workspace,
      token,
      readyEndpoint: await listener.endpoint,
      parentEnv: process.env,
      settings: acceptanceBackendSettings(currentSettings,acceptance),
      decryptedSecrets,
      capabilitiesDocument,
      resolvedConfig: desktopConfig,
      searchProxyUrl,
    })
    if (!acceptance && existsSync(chatGptFile())) {
      const accounts = await getChatGptAccounts()
      const view = accounts.view()
      if (view.useModels || view.useCodex) {
        chatGptBroker ??= await createChatGptBroker({accounts,fetcher:(...args)=>net.fetch(...args)})
        applyChatGptEnvironment(spec.env,view,chatGptBroker)
      }
    }
    // 17 §5: sealed by the keychain here, handed to the runtime only; without a keychain credentials do not sync.
    // Under accessCredentials, so a keychain prompt shows the credentials stage instead of looking stuck on configuration.
    delete spec.env.NOVA_SPACE_CREDENTIALS_KEY
    // Not after a failed import: this device would publish values older than what the Space already has.
    const credentialsKey = acceptance || !credentialsImported ? null : await accessCredentials(() => spaceCredentialsKey(spaceCredentialsKeyFile(), secretCodec), {startupAttempt: true}).catch(() => null)
    if (credentialsKey) spec.env.NOVA_SPACE_CREDENTIALS_KEY = credentialsKey
    handoffCredentialsKey = credentialsKey
    handoffInputs = {newsLanguage: currentSettings.language ?? preferredLanguage(app.getPreferredSystemLanguages()),
      nodeEntry: spec.entry, nodeResourcesPath: spec.env.CODEX_RESOURCES_PATH, workspace, searchProxyUrl, codingUnavailable}
    // After the import, so the snapshot carries what the service received while the desktop was closed.
    void refreshHandoff()
    spaceCredentialsEnabled = credentialsKey !== null
    // Tell the runtime this desktop's credentials once per launch (17 §5), retried until it took them: a first push lost
    // to a busy control port or a keychain prompt would otherwise keep the Space's credentials from syncing all launch.
    let credentialsAnnounced = false, credentialsRetry = null
    const announceCredentials = (delay = 2000) => {
      if (credentialsAnnounced || launchGeneration !== generation) return
      credentialsAnnounced = true
      void pushSpaceCredentials().then(ok => {
        if (ok || backend !== spawnedBackend || launchGeneration !== generation) return
        credentialsAnnounced = false
        clearTimeout(credentialsRetry)
        credentialsRetry = setTimeout(() => announceCredentials(Math.min(delay * 2, 60_000)), delay)
        credentialsRetry.unref?.()
      })
    }
    // The tool profile and engine address follow the local-model settings only, never an inherited environment.
    delete spec.env.CONVERSATION_TOOL_PROFILE
    delete spec.env.LOCAL_ENGINE_BASE_URL
    if (!acceptance && currentSettings?.modelService === 'local') {
      // A Host Space keeps its routes in its own document; local lanes are merged over them.
      const hostRoutes = spec.env.NOVA_SPACE_HOST_CONFIG && !spec.env.MODEL_ROUTES?.trim()
        ? await loadDataSpaceRuntime().then(runtime => runtime.readHostModelRoutes(spec.env.NOVA_SPACE_HOST_CONFIG)?.routes ?? {}).catch(() => null)
        : undefined
      await configureLocalEnvironment(spec.env, currentSettings, {hostRoutes, loadRuntime: loadModelRuntime,
        // A launch that outlives the start of a quit must not load a model the quit would then wait for.
        engine: async options => quitDrain ? null : localModels().llmEndpoint(currentSettings, options)})
    } else if (!acceptance && !quitDrain) await localModels().llmEndpoint(currentSettings)
    computerLaunchEnvironment = spec.env
    if (codingUnavailable) spec.env.CODING_MODULE_ENABLED = 'false'
    const blocking = describeHostBlockingEnvironment(spec.env, true)
    if (blocking && blocking.missing.length > 0) {
      runtimeCapabilities = Object.freeze({state: 'startup_failed', toolCount: null, toolBudget: 24,
        reason: 'configuration_required', pipeline: blocking.pipeline, missing: blocking.missing, generation, diskGeneration})
      // The startup screen offers the ways to connect a model (experience code, own key, local model, later);
      // the key window opens from there or from Settings instead of popping up by itself.
      throw classifyBackendFailure('configuration_required')
    }
    await feishuSetupOwner.release()
    if(acceptance&&(spec.env.NOVA_WORKBENCH_ACCEPTANCE_MANIFEST!==process.env.NOVA_WORKBENCH_ACCEPTANCE_MANIFEST||spec.env.NOVA_WORKBENCH_ACCEPTANCE_REPORT!==process.env.NOVA_WORKBENCH_ACCEPTANCE_REPORT))throw Error('acceptance_child_environment_missing')
    // A nearside-server sharing this root drains once it sees the presence lock; its runtime lock goes last.
    // OS authorization and configuration work must not consume the child startup budget.
    listener.startTimeout()
    spawnedBackend = utilityProcess.fork(spec.entry, acceptance?[...spec.argv,'--nova-workbench-acceptance-required']:spec.argv, {
      cwd: workspace,
      env: spec.env,
      stdio: spec.stdio,
      serviceName: 'NearSide Runtime',
    })
    const acceptanceProof=acceptance?waitForAcceptanceRuntimeGate(spawnedBackend,{buildCommit:acceptance.buildCommit,runtimeHash:acceptanceRuntimeHash(spec.entry)}):Promise.resolve()
    backend = spawnedBackend
    backendControl?.close()
    backendControl = createBackendControl(spawnedBackend, {onSpaceModelsChanged: () => {
      if (backend !== spawnedBackend || launchGeneration !== generation) return
      settingsRestartPending = true
      publishSettingsApplyStatus('pending_restart')
      void refreshSpaceModels().then(() => { if (spaceModelsCache?.version !== ownSpaceModelsVersion) settingsChangeWaiting(); sendToSettings('nova:settings:changed', settingsView()) })
    }, onUsage: () => {
      if (backend !== spawnedBackend || launchGeneration !== generation) return
      refreshRuntimeUsage()
    }, onCredentialsWrite: request => {
      if (backend !== spawnedBackend || launchGeneration !== generation) return
      void writeSpaceCredentials(request)
    }, onStatus: status => {
      if (backend !== spawnedBackend || launchGeneration !== generation) return
      // The runtime's control port is up.
      announceCredentials()
      refreshRuntimeUsage()
      diagnostic.pushCapabilityStatus(status)
      runtimeCapabilities = {...status, generation, diskGeneration, state: backendStatus.state === 'connected' ? 'running' : status.state}
      sendToSettings('nova:settings:changed', settingsView())
    }})
    spawnedBackend.stderr?.on('data', chunk => {
      for (const warning of configWarnings(chunk.toString('utf8'))) console.error(warning)
      for (const failure of startupErrors(chunk.toString('utf8'))) console.error(failure)
      const code = diagnostic.push(chunk.toString('utf8'))
      if (code) console.error(`[backend-diagnostic] ${code}`)
    })
    spawnedBackend.stdout?.on('data', chunk => {
      const code = diagnostic.push(chunk.toString('utf8'))
      if (code) console.error(`[backend-diagnostic] ${code}`)
    })
    spawnedBackend.once('exit', code => {
      const safeCode = Number.isInteger(code) ? code.toString() : 'none'
      console.error(`[backend-process-exit] code=${safeCode}`)
    })
    // Covers both deaths: the child that exits, and the utility process that never
    // starts. Either way the handshake is failed now
    // instead of waiting out the timeout, and `launchBackend` rejects, which the
    // whenReady().catch() below turns into a quit exactly as a timeout does.
    watchBackendExit(spawnedBackend, {
      closeReadiness: listener.close,
      onExit: reason => {
        if (backend === spawnedBackend) backend = null
        void reason
        onExit(diagnostic.failure())
      },
    })
    ;[ready] = await Promise.all([waitForBackendReadiness(spawnedBackend, listener.readiness, diagnostic),acceptanceProof])
    if(acceptance)appendAcceptanceCounts('runtime_gate_verified',{verified:1})
  } finally {
    listener.close()
  }
  const validated = validateBootstrap({ endpoint: ready.endpoint, token })
  allowAcceptanceLoopback(validated.endpoint)
  smokeChannel?.ready({endpoint: validated.endpoint, token: validated.token})
  return Object.freeze({backend: spawnedBackend, connection: validated})
}

function initializeDesktopBootstrap(cameraSource) {
  nativeBinary = app.isPackaged
    ? resolve(process.resourcesPath, 'native/macos_voice_io')
    : resolve(packageRoot, 'build/macos_voice_io')
  const nativeAvailable = process.platform === 'darwin' && existsSync(nativeBinary)
  nativeAudio = nativeAvailable ? createNativeAudioManager({
    binary: nativeBinary,
    onEvent: event => sendToOrb('nova:native-audio:event', event),
  }) : null
  nativeAudio?.setCaptureEpoch(wakeWord?.epoch ?? 0)
  bootstrap = Object.freeze({
    startupPresentation: sourceStartupSmoke || acceptance ? 'workbench' : startupPresentation(currentSettings, process.argv),
    audioMode: 'inactive',
    startMuted: !app.isPackaged && process.env.DEV_START_MUTED === '1',
    nativeAvailable,
    platform: process.platform,
    opaque,
    cameraSource,
    settings: orbSettings(currentSettings),
  })
}

async function loadStartupSettings() {
  try {
    const recovered = await restoreSettingsRecovery(settingsFile())
    settingsRecoveryAvailable = recovered !== null
    currentSettings = recovered ?? await loadSettings(settingsFile(), app.getPreferredSystemLanguages())
    if (recovered) publishSettingsApplyStatus('recovery_pending')
    return true
  } catch (error) {
    if (error?.code === 'embedding_provider_invalid') throw error
    // Recovery failed and the user may still restore the previous file; do not rewrite it here.
    currentSettings = await loadSettings(settingsFile(), app.getPreferredSystemLanguages(), {initialize: false})
    settingsRecoveryAvailable = true
    publishSettingsApplyStatus('recovery_failed')
    openSettingsRequested = true
    return false
  }
}

let dataRootNotice = null

/**
 * Startup never moves data: it only resolves the data root. A pending move journal (an interrupted
 * `nearside migrate-data`) stops the app here, before settings are read or any backend starts.
 */
function prepareLocalData() {
  const gate = checkDataRootStartup({home: homedir()})
  if (!gate.ok) {
    dialog.showErrorBox('NearSide cannot start',
      `Moving your local data from\n${gate.legacyRoot}\nto\n${gate.root}\nis running or did not finish. Nothing has been deleted. `
      + `Keep NearSide closed and let \`nearside migrate-data\` finish, or run it again in a terminal to finish or roll it back.`
      + `\n\n${gate.lock ? `Migration lock: ${gate.lock}` : `Migration journal: ${gate.journal}`}`)
    app.exit(1)
    return false
  }
  dataRootNotice = legacyDataRootNotice({home: homedir()})
  localDataRoot = gate.root
  // Held until the app exits: a nearside-server sharing this root stays on standby (or hands the root back) meanwhile.
  if (!claimDesktopPresence(gate.root)) console.error('[desktop-diagnostic] desktop_presence_unavailable')
  return true
}

async function startSelectedCamera(camera, smokeChannel) {
  if (!prepareLocalData()) return
  settingsReady = await loadStartupSettings()
  setLanguage(currentSettings.language)
  refreshAppMenu()
  initializeDesktopBootstrap(camera.source)
  const launchId = randomBytes(8).toString('hex')
  if (process.platform === 'linux') await wait(LINUX_WINDOW_DELAY_MS)
  mainWindow = await createWindow(launchId)
  wakeWord = new WakeWordRuntime({
    modelRoot: resolve(app.getPath('userData'), 'models/wake-word'),
    show: () => { if(presentationMode !== 'background'){ mainWindow?.show(); mainWindow?.focus() } },
    // An idle timeout no longer clears the screen: the renderer sees the same
    // 'sleeping' state arrive on nova:wake-word:changed and shrinks the window
    // to a bubble through nova:orb:dormant, so the window must stay visible for
    // there to be anything to shrink. Only an explicit hide still hides.
    hide: reason => { if (reason === 'manual') mainWindow?.hide() },
    changed: value => {
      nativeAudio?.setCaptureEpoch(value.epoch)
      sendToOrb('nova:wake-word:changed', value)
      sendToSettings('nova:settings:changed', settingsView())
    },
  })
  // The saved name is read before the detector first starts, so a renamed assistant never starts as NearSide and restarts.
  const savedProfile = await createWelcomeStore(app.getPath('userData') + '/welcome-profile.json').get().catch(() => null)
  if (savedProfile?.assistantName) wakeName = savedProfile.assistantName
  wakeWord.setName(wakeName)
  // The welcome steps and a window brought back can show the credential notice again; a start that stopped for want of it resumes.
  mainWindow.on('focus', resumeHiddenStartup)
  wakeWord.configure(acceptanceWakeSettings(currentSettings,!!acceptance))

  let personalCollapsed = false
  let personalBounds = null
  let wantedMaximized = null, savesInFlight = 0, autoFilling = false
  let initialOrbBounds = mainWindow.getBounds()
  const workbenchFrame = createWorkbenchFrame({
    getBounds: () => mainWindow.getBounds(),
    setBounds: bounds => mainWindow.setBounds(bounds),
    getWorkArea: bounds => screen.getDisplayMatching(bounds).workArea,
    onChange: value => {
      publishMaximized()
      // The automatic fill on expand is not a user choice and must not touch the stored preference.
      if (autoFilling || !settingsReady) return
      // currentSettings only advances when a write commits, so deduplicating against it would drop a choice made while an earlier save is still in flight.
      if (savesInFlight === 0 && currentSettings.workbenchMaximized === value) return
      wantedMaximized = value
      savesInFlight++
      settingsWriter({workbenchMaximized: value}, undefined, {preserveSecrets: true}).catch(error => {
        console.error(`[desktop-diagnostic] workbench_maximized_save_failure type=${error.name}`)
      }).finally(() => { if (--savesInFlight === 0) wantedMaximized = null })
    },
  })
  let lastMaximized = null
  const publishMaximized = () => {
    const value = workbenchFrame.maximized
    if (value === lastMaximized) return
    lastMaximized = value
    sendToOrb('nova:personal:maximized', value)
  }
  mainWindow.on?.('resize', publishMaximized)
  const setPersonalCollapsed = value => {
    if (value === personalCollapsed && personalBounds !== null) return
    const wasVisible = windowsPresentation && mainWindow.isVisible()
    if (value) {
      personalBounds = workbenchFrame.naturalBounds()
      // A maximized Windows shell stays maximized while hidden: its restore rectangle is kept as the stable
      // baseline, because writing the rounded DIP readback back would grow it by a pixel on every cycle at fractional DPI.
      if (!(windowsPresentation && workbenchFrame.maximized)) workbenchFrame.forget()
      if (windowsPresentation) mainWindow = windowsPresentation.select(true)
      personalCollapsed = true
      mainWindow.setResizable(false)
      mainWindow.setMinimumSize(1, 1)
      mainWindow.setAlwaysOnTop(true, 'floating')
      mainWindow.setHasShadow(false)
      mainWindow.setBounds(initialOrbBounds)
      orbWindow.sync()
    } else {
      if(personalCollapsed)initialOrbBounds=mainWindow.getBounds()
      if (windowsPresentation) mainWindow = windowsPresentation.select(false)
      personalCollapsed = false
      const area = screen.getDisplayNearestPoint(screen.getCursorScreenPoint()).workArea
      const width = Math.min(1120, area.width), height = Math.min(780, area.height)
      mainWindow.setMaximumSize(10000, 10000)
      mainWindow.setResizable(true)
      mainWindow.setMinimumSize(Math.min(660, area.width), Math.min(520, area.height))
      mainWindow.setAlwaysOnTop(false)
      // Windows uses an opaque shell with a thick frame; macOS can derive the
      // system shadow directly from the existing transparent, rounded content.
      mainWindow.setHasShadow(true)
      // A dedicated Windows shell retains its bounds. Reapplying its rounded
      // DIP readback on every mode switch would gradually grow it at 175% DPI.
      if (!windowsPresentation || personalBounds === null) mainWindow.setBounds(personalBounds ?? {x:area.x+Math.round((area.width-width)/2),y:area.y+Math.round((area.height-height)/2),width,height})
      personalBounds = mainWindow.getBounds()
      const wantMaximized = (wantedMaximized ?? currentSettings?.workbenchMaximized) !== false
      if (wantMaximized !== workbenchFrame.maximized) {
        autoFilling = true
        try { workbenchFrame.toggleMaximize() } finally { autoFilling = false }
      }
    }
    publishMaximized()
    sendToOrb('nova:personal:collapsed', value)
    if (windowsPresentation && wasVisible) mainWindow.showInactive()
  }
  ipcMain.handle('nova:personal:presentation-error', (event, message) => {
    if(event.sender !== mainWindow.webContents || typeof message !== 'string' || message.length > 2000) throw new Error('presentation error rejected')
    return dialog.showMessageBox({type:'error',title:DESKTOP_PRODUCT_NAME,message})
  })
  ipcMain.handle('nova:personal:presentation', async (event, mode, activate=true) => {
    if(event.sender !== mainWindow.webContents || !['background','workbench','orb'].includes(mode) || typeof activate!=='boolean') throw new Error('presentation request rejected')
    if(mode === 'background'){enterBackground();presentationChanged();return}
    const waitForShow=()=>activate&&!mainWindow.isVisible()?new Promise(resolve=>mainWindow.once('show',()=>resolve())):undefined
    // Other platforms keep the existing show fence before changing bounds.
    let shown=process.platform==='win32'?undefined:waitForShow()
    const wasBackground=presentationMode==='background'
    presentationMode=mode
    presentationChanged()
    setPersonalCollapsed(mode === 'orb')
    // Select the destination shell first. configure() can show it too, so fence
    // before wake configuration can trigger the native show/dormancy reset.
    if(process.platform==='win32')shown=waitForShow()
    if (settingsReady) {
      await settingsWriter({lastPresentation: mode}, undefined, {preserveSecrets: true}).catch(error => {
        console.error(`[desktop-diagnostic] presentation_save_failure type=${error.name}`)
      })
    }
    if(wasBackground)wakeWord?.configure(acceptanceWakeSettings(currentSettings,!!acceptance))
    // Sleep is an orb state: a workbench reached from a sleeping orb must hear its voice session, not the wake detector.
    if(mode==='workbench'&&['sleeping','blocked'].includes(wakeWord?.state))wakeWord.wake({show:false})
    if(mode==='workbench')resumeHiddenStartup()
    if(activate){mainWindow.show();mainWindow.focus();return shown}
  })
  ipcMain.handle('nova:personal:notify', (event, payload) => {
    if (event.sender !== mainWindow.webContents) throw new Error('notify request rejected')
    return systemNotifier.notify(payload)
  })
  ipcMain.handle('nova:personal:remind', (event, payload) => {
    if (event.sender !== mainWindow.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error('remind request rejected')
    return systemNotifier.remind(payload)
  })
  const settingsSender = event => (event.sender === mainWindow?.webContents || event.sender === settingsWindow?.webContents) && event.senderFrame === event.sender.mainFrame
  ipcMain.handle('nova:settings:background-status', event => {
    if (!settingsSender(event)) throw new Error('background status rejected')
    return backgroundStatus()
  })
  // Applies at once, like the notification switch: on registers the job, off removes it and the files it would read.
  // One change at a time, in the order asked: a disable can never be overtaken by an enable still writing.
  let backgroundToggles = Promise.resolve()
  ipcMain.handle('nova:settings:background-enabled', (event, value) => {
    if (!settingsSender(event)) throw new Error('background setting rejected')
    if (typeof value !== 'boolean' || process.platform !== 'darwin') throw new Error('invalid background setting')
    const run = backgroundToggles.catch(() => {}).then(async () => {
      if ((currentSettings.backgroundHandoff === true) !== value) await accessCredentials(() => settingsWriter({backgroundHandoff: value}, undefined, {preserveSecrets: true}))
      backgroundRegistration = null
      await refreshHandoff()
      let failure
      if (value && backgroundRegistration === 'failed') {
        // Back to off, so the switch never claims a background that is not there.
        await accessCredentials(() => settingsWriter({backgroundHandoff: false}, undefined, {preserveSecrets: true}))
        await refreshHandoff()
        failure = 'register_failed'
      }
      tray?.setContextMenu(trayMenu())
      refreshAppMenu()
      return {...await backgroundStatus(), ...(failure ? {failure} : {})}
    })
    backgroundToggles = run
    return run
  })
  ipcMain.handle('nova:personal:notifications-status', event => {
    if ((event.sender !== mainWindow.webContents && event.sender !== settingsWindow?.webContents) || event.senderFrame !== event.sender.mainFrame) throw new Error('notifications status rejected')
    return {...systemNotifier.status(), platform: process.platform}
  })
  ipcMain.handle('nova:personal:notifications-enabled', async (event, value) => {
    if ((event.sender !== mainWindow.webContents && event.sender !== settingsWindow?.webContents) || event.senderFrame !== event.sender.mainFrame) throw new Error('notifications setting rejected')
    if (typeof value !== 'boolean') throw new Error('invalid notifications setting')
    if ((currentSettings.systemNotifications !== false) !== value) await accessCredentials(() => settingsWriter({systemNotifications: value}, undefined, {preserveSecrets: true}))
    return currentSettings.systemNotifications !== false
  })
  const telemetrySender = event => (event.sender === mainWindow.webContents || event.sender === settingsWindow?.webContents) && event.senderFrame === event.sender.mainFrame
  ipcMain.handle('nova:telemetry:state', event => {
    if (!telemetrySender(event)) throw new Error('telemetry request rejected')
    return telemetry.view()
  })
  ipcMain.handle('nova:telemetry:set', (event, key, value) => {
    if (!telemetrySender(event) || !['dailyActive', 'usage'].includes(key) || typeof value !== 'boolean') throw new Error('telemetry setting rejected')
    if (telemetry.configured) key === 'usage' ? telemetry.setUsage(value) : telemetry.setDailyActive(value)
    return telemetry.view()
  })
  ipcMain.handle('nova:telemetry:preview', event => {
    if (!telemetrySender(event)) throw new Error('telemetry request rejected')
    return telemetry.preview()
  })
  ipcMain.handle('nova:telemetry:docs', async event => {
    if (!telemetrySender(event)) throw new Error('telemetry request rejected')
    await shell.openExternal(TELEMETRY_DOCS_URL)
  })
  ipcMain.handle('nova:personal:notifications-settings', event => {
    if ((event.sender !== mainWindow.webContents && event.sender !== settingsWindow?.webContents) || event.senderFrame !== event.sender.mainFrame) throw new Error('notifications settings rejected')
    return systemNotifier.openSystemSettings()
  })
  ipcMain.handle('nova:personal:active-tasks', (event, value) => {
    // null: the workbench cannot see this computer's tasks right now (an experience Space is in front); nothing counts as idle.
    if (event.sender !== mainWindow.webContents || event.senderFrame !== event.sender.mainFrame || (value !== null && (!Number.isSafeInteger(value) || value < 0 || value > 100000))) throw new Error('active task report rejected')
    if (value === activeTaskCount) return
    activeTaskCount = value
    sendToSettings('nova:settings:changed', settingsView())
    applyPendingSettingsWhenIdle()
  })
  ipcMain.handle('nova:personal:unread', (event, value) => {
    if (event.sender !== mainWindow.webContents || !Number.isSafeInteger(value) || value < 0 || value > 1000000) throw new Error('unread request rejected')
    trayUnread = value
    refreshTray()
  })
  ipcMain.handle('nova:personal:unread-preview', (event, value) => {
    if (event.sender !== mainWindow.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error('unread preview rejected')
    trayPreviews = normalizeTrayPreviews(value)
    refreshTray()
  })
  // The live switch lives in the runtime; this only reads and persists the value the next backend starts with.
  ipcMain.handle('nova:personal:local-tool-approval', async (event, mode) => {
    if (event.sender !== mainWindow.webContents) throw new Error('approval request rejected')
    if (mode === undefined) return currentSettings.localToolApproval
    if (mode !== 'ask' && mode !== 'never') throw new Error('invalid approval mode')
    if (currentSettings.localToolApproval !== mode) await accessCredentials(() => settingsWriter({localToolApproval: mode}, undefined, {preserveSecrets: true}))
    return currentSettings.localToolApproval
  })
  ipcMain.handle('nova:personal:wake', event => {
    if (event.sender !== mainWindow.webContents) throw new Error('wake request rejected')
    if(presentationMode !== 'background') wakeWord?.wake()
  })
  ipcMain.handle('nova:personal:feishu-verification', async (event, value) => {
    if (event.sender !== mainWindow.webContents && event.sender !== settingsWindow?.webContents) throw new Error('authorization request rejected')
    await shell.openExternal(feishuVerificationUrl(value))
  })
  ipcMain.handle('nova:personal:connector-authorization', async (event, value) => {
    if (event.sender !== mainWindow.webContents && event.sender !== settingsWindow?.webContents) throw new Error('authorization request rejected')
    await shell.openExternal(connectorAuthorizationUrl(value))
  })
  ipcMain.handle('nova:personal:shared-ideas', (event, language) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error('shared ideas request rejected')
    return sharedIdeas(language)
  })
  ipcMain.handle('nova:personal:article', async (event, value) => {
    if (event.sender !== mainWindow.webContents) throw new Error('article request rejected')
    await shell.openExternal(newsArticleUrl(value))
  })
  ipcMain.handle('nova:artifact:thumbnail', async (event, preview) => {
    if (event.sender !== mainWindow.webContents) throw new Error('thumbnail request rejected')
    return artifactThumbnail(preview)
  })
  ipcMain.handle('nova:orch:workspace-directory',async event=>{
    if(event.sender!==mainWindow.webContents)throw new Error('directory request rejected')
    const result=await dialog.showOpenDialog(mainWindow,{title:t('选择工作区目录'),properties:['openDirectory']})
    return result.canceled?null:result.filePaths[0]??null
  })
  ipcMain.handle('nova:personal:directory', async event => {
    if (event.sender !== mainWindow.webContents && event.sender !== settingsWindow?.webContents) throw new Error('directory request rejected')
    const result = await dialog.showOpenDialog(event.sender === settingsWindow?.webContents ? settingsWindow : mainWindow, {title:'选择允许 NearSide 读取的目录', properties:['openDirectory']})
    return result.canceled ? null : result.filePaths[0] ?? null
  })
  ipcMain.handle('nova:personal:build-directory',async event=>{
    if(event.sender!==mainWindow.webContents)throw new Error('directory request rejected')
    const result=await dialog.showOpenDialog(mainWindow,{title:t('选择本地 Build 项目目录'),properties:['openDirectory']})
    return result.canceled?null:result.filePaths[0]??null
  })
  const bindPresentationClose = mainWindow => {
    mainWindow.on('close', event => {
      if (app.isQuitting) return
      event.preventDefault()
      requestPresentation('background')
    })
  }
  for (const window of windowsPresentation?.windows ?? [mainWindow]) bindPresentationClose(window)
  const orbWindow = createOrbWindowController({
    getBounds: () => personalCollapsed ? mainWindow.getBounds() : initialOrbBounds,
    setBounds: bounds => { if (personalCollapsed) mainWindow.setBounds(bounds) },
    getZoomFactor: () => mainWindow.webContents.getZoomFactor(),
    getScaleFactor: () => screen.getDisplayNearestPoint(
      screen.getCursorScreenPoint(),
    ).scaleFactor,
    getWorkAreaForPoint: point => screen.getDisplayNearestPoint(point).workArea,
    onConfirmationPlacement: placement => sendToOrb('nova:confirmation-placement', placement),
    onBubbleLayout: layout => sendToOrb('nova:bubble-layout', layout),
  })

  // Whatever the renderer believed while the window was hidden was ignored
  // above, so the window comes back at its natural size and the renderer's next
  // render reconciles it. Registered here rather than in the wake-word `show`
  // callback because that one can fire from configure() before `orbWindow` is
  // assigned, which would throw on a const in its temporal dead zone.
  const bindPresentationShow = mainWindow => {
    mainWindow.on('show', () => { if (personalCollapsed) orbWindow.setDormant(false) })
    mainWindow.on('show', () => { if (backendEverConnected) void askTelemetry() })
  }
  for (const window of windowsPresentation?.windows ?? [mainWindow]) bindPresentationShow(window)
  for (const window of windowsPresentation?.windows ?? [mainWindow]) bindWindowShortcuts(window, {toggleMicrophone: () => sendToOrb('nova:microphone:toggle'), sleep: sleepOrb})
  setPersonalCollapsed(false)

  const windowShown = new Promise((resolveShown, rejectShown) => {
    if (mainWindow.isVisible()) {
      resolveShown()
      return
    }
    for (const window of windowsPresentation?.windows ?? [mainWindow]) {
      window.once('show', () => { if (window === mainWindow) resolveShown() })
      window.once('closed', () => { if (window === mainWindow) rejectShown(new Error('startup_window_closed')) })
    }
  })
  windowShown.catch(() => {})

  configureWorkbenchNativeDrag({
    window: mainWindow,
    platform: process.platform,
    isCollapsed: () => personalCollapsed,
    frame: workbenchFrame,
  })

  const dragController = createDragController({
    getCursor: () => screen.getCursorScreenPoint(),
    getWindowPosition: () => {
      const [x, y] = mainWindow.getPosition()
      return { x, y }
    },
    setWindowPosition: position => mainWindow.setPosition(position.x, position.y),
    clamp: candidate => orbWindow.clampDragPosition(candidate),
  })
  // The workbench strip drags through the same cursor-poll math but must not touch the orb's clamp or saved position.
  const workbenchDragController = createDragController({
    getCursor: () => screen.getCursorScreenPoint(),
    getWindowPosition: () => {
      const [x, y] = mainWindow.getPosition()
      return { x, y }
    },
    setWindowPosition: position => mainWindow.setPosition(position.x, position.y),
    clamp: candidate => ({ x: candidate.x, y: Math.max(screen.getDisplayNearestPoint(screen.getCursorScreenPoint()).workArea.y, candidate.y) }),
  })
  let activeDrag = null
  mainWindow.webContents.on('zoom-changed', () => {
    setTimeout(() => orbWindow.sync(), 0)
  })
  const readBootstrap = createBootstrapAccess(bootstrap, mainWindow.webContents)
  ipcMain.handle('nova:camera:devices', async event => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents || !mainWindow) throw new Error('camera devices rejected')
    const id = randomBytes(12).toString('hex')
    const renderer = mainWindow.webContents
    return new Promise(resolve => {
      const done = rows => { clearTimeout(timer); ipcMain.removeListener('nova:camera:devices-result', receive); resolve(rows) }
      const receive = (reply, value) => {
        if (reply.sender !== renderer || value?.id !== id) return
        done((Array.isArray(value.devices) ? value.devices : []).slice(0, 32).filter(item => typeof item.deviceId === 'string' && item.deviceId.length <= 256 && !/[\x00-\x1f]/u.test(item.deviceId)).map((item, index) => ({deviceId: item.deviceId, label: typeof item.label === 'string' ? item.label.slice(0, 128) : t("摄像头 {0}", index + 1)})))
      }
      const timer = setTimeout(() => done([]), 5000)
      ipcMain.on('nova:camera:devices-result', receive)
      renderer.send('nova:camera:enumerate', id)
    })
  })
  ipcMain.handle('nova:camera:permission', async event => {
    if ((!mainWindow || event.sender !== mainWindow.webContents) && (!settingsWindow || event.sender !== settingsWindow.webContents)) {
      throw new Error('camera permission request rejected')
    }
    return resolveCameraPermission(camera.source, {
      platform: process.platform,
      systemPreferences,
    })
  })
  ipcMain.handle('nova:microphone:permission', async event => {
    if (!mainWindow || event.sender !== mainWindow.webContents) {
      throw new Error('microphone permission request rejected')
    }
    // Only a grant is stable. A denial or restriction can be lifted in System Settings while
    // the app runs, so it is read again on every request instead of being cached forever.
    if (microphoneSystemStatus === 'granted') {
      return Object.freeze({ status: microphoneSystemStatus })
    }
    const result = await resolveMicrophonePermission({
      platform: process.platform,
      systemPreferences,
    })
    if (['granted', 'denied', 'restricted'].includes(result.status)) {
      microphoneSystemStatus = result.status
    }
    return result
  })
  ipcMain.on('nova:microphone:status', (event, status) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) return
    if (!MICROPHONE_STATUSES.has(status)) return
    microphoneStatus = status
    sendToSettings('nova:settings:changed', settingsView())
  })
  ipcMain.on('nova:orb-menu:show', event => {
    if (mainWindow && event.sender === mainWindow.webContents) showOrbMenu(launchId)
  })
  ipcMain.on('nova:setup:open', event => {
    if (mainWindow && event.sender === mainWindow.webContents) void openSetupWindow()
  })
  ipcMain.handle('nova:setup:status', event => {
    if (!setupWindow || event.sender !== setupWindow.webContents) throw new Error('setup request rejected')
    return setupView()
  })
  ipcMain.handle('nova:setup:test-key', (event, key, value) => {
    if (!setupWindow || event.sender !== setupWindow.webContents) throw new Error('setup request rejected')
    if (!SETUP_KEYS.includes(key)) throw new Error('setup request rejected')
    return probeApiKey(key, value)
  })
  ipcMain.handle('nova:setup:save', async (event, choice) => {
    if (!setupWindow || event.sender !== setupWindow.webContents) throw new Error('setup request rejected')
    const result = await applyDesktopSettings(setupCommit(choice, selectedTextLlmProvider({...currentSettings, pipelineMode: choice?.pipelineMode}, settingsView().secretsPresent)), true)
    return Object.freeze({
      saved: result?.saved !== false,
      rejectedSecrets: Array.isArray(result?.rejectedSecrets) ? result.rejectedSecrets.filter(key => SETUP_KEYS.includes(key)) : [],
    })
  })
  ipcMain.on('nova:settings:open', (event, category) => {
    if (mainWindow && event.sender === mainWindow.webContents) openSettingsWindow(launchId, isValidCategory(category) ? {category} : {})
  })
  ipcMain.handle('nova:memory-board:request', async (event, detail) => {
    if (!boardWindow || event.sender !== boardWindow.webContents) {
      throw new Error('memory board request rejected')
    }
    if (backendStatus.state !== 'connected' || !backendStatus.connection) {
      return { error: 'unavailable' }
    }
    const connection = backendStatus.connection
    const generation = backendGeneration
    try {
      const snapshot = await requestBoardSnapshot(connection, {
        board: 'memory',
        detail: detail === 'full' ? 'full' : 'compact',
        ...(detail && typeof detail === 'object' ? {channel: detail.channel, before_seq: detail.before_seq, ...(detail.query === undefined ? {} : {query: detail.query})} : {}),
      })
      if (backendStatus.connection !== connection || backendGeneration !== generation) {
        return { error: 'unavailable' }
      }
      return { ...snapshot, backend_generation: generation }
    } catch (error) {
      return {error: error?.code === 'timeout' ? 'timeout' : 'unavailable'}
    }
  })
  ipcMain.handle('nova:memory-board:clear', async (event, ...args) => {
    if (!boardWindow || event.sender !== boardWindow.webContents || args.length !== 0) {
      throw new Error('memory board clear rejected')
    }
    if (clearingConversation) return clearingConversation
    const owner = backendControl, generation = backendGeneration, window = boardWindow
    if (!owner || backendStatus.state !== 'connected') return {error: 'unavailable'}
    clearingConversation = (async () => {
      try {
        const choice = await dialog.showMessageBox(window, {
          type: 'question', title: t("清除近期会话记录"),
          message: t("清除近期对话、摘要和会话中的任务记录？"),
          detail: t("后台任务会继续运行，旧任务结果不会重新写入本次会话。长期个人记忆不受影响。"),
          buttons: [t("取消"), t("清除记录")], defaultId: 0, cancelId: 0, noLink: true,
        })
        if (choice.response !== 1) return {canceled: true}
        if (owner !== backendControl || generation !== backendGeneration || window !== boardWindow || window.isDestroyed()) return {error: 'unavailable'}
        const result = await owner.request('conversation.clear', {}, {timeoutMs: 60000})
        if (owner !== backendControl || generation !== backendGeneration) return {error: 'unavailable'}
        return result?.cleared === true ? {cleared: true} : {error: 'clear_failed'}
      } catch { return {error: 'unavailable'} }
    })().finally(() => { clearingConversation = null })
    return clearingConversation
  })
  ipcMain.handle('nova:memory-board:copy-json', async event => {
    if (!boardWindow || event.sender !== boardWindow.webContents) {
      throw new Error('memory board copy rejected')
    }
    const formatted = await loadMemoryBoardExport()
    if (formatted.error) return formatted
    try {
      clipboard.writeText(formatted.body)
    } catch {
      return {error: 'unavailable'}
    }
    return {copied: true}
  })
  ipcMain.handle('nova:memory-board:export', async event => {
    if (!boardWindow || event.sender !== boardWindow.webContents) {
      throw new Error('memory board export rejected')
    }
    const formatted = await loadMemoryBoardExport()
    if (formatted.error) return formatted
    const { canceled, filePath } = await dialog.showSaveDialog(boardWindow, {
      defaultPath: `memory-board-${formatted.stamp}.json`,
      filters: [{ name: 'JSON', extensions: ['json'] }],
    })
    if (canceled || !filePath) return { canceled: true }
    const temporary = `${filePath}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`
    try {
      await writeFile(temporary, formatted.body, { encoding: 'utf8', mode: 0o600 })
      await rename(temporary, filePath)
    } finally {
      await unlink(temporary).catch(() => {})
    }
    return { saved: filePath }
  })
  ipcMain.on('nova:voiceprint:gate-ready', event => {
    if (mainWindow && event.sender === mainWindow.webContents) voiceprintGateReady?.(true)
  })
  ipcMain.handle('nova:settings:voiceprint', async (event, input) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents || !input || typeof input !== 'object') throw new Error('voiceprint request rejected')
    if (input.action === 'health') return {healthy: await voiceprintHealth(input.uploadUrl, (url, init) => net.fetch(url, init))}
    if (input.action === 'stop') {endVoiceprintRecording(); return {ok:true}}
    if (input.action === 'start') {
      if (voiceprintRecording || voiceprintBusy) return {error:'voiceprint_busy'}
      const {secrets,uploadUrl} = await accessCredentials(() => {
        const settings = currentSettings
        return {secrets: decryptSecretsForSpawn(settings, secretCodec),uploadUrl: settings.voiceprintUploadUrl}
      })
      if (!secrets.doubaoBigmodelApiKey || !uploadUrl) return {error:'voiceprint_configuration_required'}
      if (!await voiceprintHealth(uploadUrl, (url, init) => net.fetch(url, init))) return {error:'voiceprint_unhealthy'}
      if (voiceprintRecording || voiceprintBusy || settingsWindow?.webContents !== event.sender) return {error:'voiceprint_busy'}
      voiceprintRecording = true
      voiceprintRecordingTimer = setTimeout(endVoiceprintRecording, 40000)
      const ready = await new Promise(resolve => {
        voiceprintGateReady = resolve
        sendToOrb('nova:voiceprint:recording', true)
        const timeout = setTimeout(() => resolve(false), 3000)
        timeout.unref()
      })
      voiceprintGateReady = null
      if (!ready || !voiceprintRecording) {endVoiceprintRecording(); return {error:'voiceprint_busy'}}
      const permission = await resolveMicrophonePermission({platform:process.platform,systemPreferences})
      if (['denied','restricted'].includes(permission.status)) {endVoiceprintRecording(); return {error:'voiceprint_microphone_denied'}}
      return {ok:true}
    }
    if (input.action !== 'register' || voiceprintBusy) return {error:'voiceprint_busy'}
    voiceprintBusy = true
    const fetcher = (url, init) => net.fetch(url, init)
    const speechKey = settings => {
      const secrets = decryptSecretsForSpawn(settings, secretCodec)
      return secrets.doubaoBigmodelApiKey
    }
    try {
      // Main owns the upload target: only the saved URL receives audio.
      const {uploadUrl,apiKey,previousId} = await accessCredentials(() => {
        const settings = currentSettings
        return {uploadUrl: settings.voiceprintUploadUrl,apiKey: speechKey(settings),previousId: settings.voiceprintId}
      })
      if (!uploadUrl || !apiKey) return {error:'voiceprint_configuration_required'}
      if (!await voiceprintHealth(uploadUrl, fetcher)) return {error:'voiceprint_unhealthy'}
      const result = await registerVoiceprint({audio:input.audio,uploadUrl,apiKey,fetcher})
      // Discarding the new record must not lose it silently: a failed delete hands the ID back.
      const discard = async error => {
        try {await deleteVoiceprint({id:result.id,apiKey,fetcher}); return {error}} catch {return {error,orphanedId:result.id}}
      }
      // A key saved mid-registration moves to another Volcengine app; never keep an ID from the old one.
      let currentKey
      try { currentKey = await accessCredentials(() => speechKey(currentSettings)) }
      catch { return discard('voiceprint_request_failed') }
      if (currentKey !== apiKey) return discard('voiceprint_settings_changed')
      // Commit before deleting the old record, so saved settings never name a deleted SpeakId.
      // Saved preferences may differ from the running backend until restart.
      // Always retire that backend before deleting a replaced voiceprint.
      const committed = await applyDesktopSettings({settingsPatch:{voiceprintId:result.id,voiceprintName:result.name,voiceprintEnabled:false}}, Boolean(previousId))
        .catch(() => null)
      if (committed?.saved !== true || currentSettings.voiceprintId !== result.id) {
        // saved:false can follow a successful disk write and failed rollback.
        // Uncertain recovery must keep the record, including when the transaction throws.
        if (!committed || committed.operationStatus === 'recovery_failed' || currentSettings.voiceprintId === result.id) {
          return {error:'voiceprint_recovery_required',retainedId:result.id}
        }
        return discard('voiceprint_request_failed')
      }
      let previousDeleteFailed = false
      if (previousId && previousId !== result.id) {
        try {await deleteVoiceprint({id:previousId,apiKey,fetcher})} catch {previousDeleteFailed = true}
      }
      return {id:result.id,...(previousDeleteFailed ? {previousDeleteFailed:previousId} : {})}
    } catch (error) {
      const known = ['voiceprint_busy','voiceprint_configuration_required','voiceprint_audio_invalid','voiceprint_rate_limited','voiceprint_provider_failed','voiceprint_response_invalid','voiceprint_request_failed']
      return {error:known.includes(error.message) ? error.message : 'voiceprint_request_failed'}
    } finally {voiceprintBusy = false; endVoiceprintRecording()}
  })
  ipcMain.handle('nova:settings:native-voice', async (event, provider) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw Error('settings request rejected')
    const snapshot=await accessCredentials(()=>({settings:currentSettings,secrets:decryptSecretsForSpawn(currentSettings,secretCodec)}))
    return probeNativeVoice(provider,snapshot.settings,snapshot.secrets)
  })
  ipcMain.handle('nova:settings:get', async event => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) {
      throw new Error('settings request rejected')
    }
    await refreshManagedWorkspaceCapabilities()
    await refreshSettingsCapabilities()
    await refreshSpaceModels()
    ensureBuiltInSkills();skillsCache = listSkills()
    // A cold open cannot be told which category to show by a push: the panel
    // subscribes only after its module evaluates, and this reply is the first
    // thing it is guaranteed to receive. Consumed once so a later plain open
    // does not inherit it.
    const category = pendingSettingsCategory
    pendingSettingsCategory = null
    return settingsFocusView(category)
  })
  ipcMain.handle('nova:chatgpt:action', async (event, action, value) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw Error('ChatGPT request rejected')
    const accounts = await getChatGptAccounts()
    if (action === 'status') return accounts.view()
    if (action === 'login') return accounts.login(typeof value === 'string' ? value : null)
    if (action === 'cancel') { accounts.cancel(); return accounts.view() }
    if (action === 'models') return accounts.models()
    if (action === 'usage') { await shell.openExternal('https://chatgpt.com/settings/usage'); return accounts.view() }
    if (action === 'logout') {chatGptBroker?.cancel();return accounts.logout()}
    if (action === 'configure') {
      if (!value || typeof value !== 'object' || Array.isArray(value) || Object.keys(value).some(k=>!['active','useModels','useCodex','model'].includes(k))) throw Error('ChatGPT configuration rejected')
      chatGptBroker?.cancel()
      const result = await accounts.configure(value)
      const recovery = await managedWorkspaceBackendRecovery.restart()
      return {...result,restartRequired:recovery.status !== 'restarted'}
    }
    throw Error('ChatGPT action rejected')
  })
  ipcMain.handle('nova:codex:rescan', async event => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) {
      throw new Error('Codex rescan rejected')
    }
    if (settingsRecoveryAvailable) return {...settingsView(), operationStatus: 'recovery_pending'}
    return coordinateCodexRescan({
      coordinator: lifecycleCoordinator,
      currentConfiguration: () => Object.freeze({config: desktopConfig, codexStatus}),
      prepareConfiguration: prepareDesktopConfiguration,
      commitConfiguration: commitDesktopConfiguration,
      discardConfiguration: discardDesktopConfiguration,
      restartBackend: async () => {
        if (!backendSupervisor) return
        const recovery = await managedWorkspaceBackendRecovery.restart()
        if (recovery.status !== 'restarted'
          || backendSupervisor.status().state !== 'connected') {
          throw new Error('backend restart unavailable')
        }
      },
      recoverBackend: async () => {
        if (!backendSupervisor) return
        const recovery = await managedWorkspaceBackendRecovery.retry()
        if (recovery.status !== 'retried'
          || backendSupervisor.status().state !== 'connected') {
          throw new Error('backend recovery unavailable')
        }
      },
      view: settingsView,
    })
  })
  ipcMain.handle('nova:backend:retry', async (event, ...args) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents || args.length !== 0) {
      throw new Error('backend retry rejected')
    }
    if (settingsRecoveryAvailable) {
      const applied = await applySettingsTransaction({
        coordinator: lifecycleCoordinator, patch: null,
        write: async () => { await credentialQueue; credentialFailure = null; await rollbackSettings(); return currentSettings },
        publishCommitted: publishCommittedSettings,
        prepareConfiguration: prepareDesktopConfiguration,
        commitConfiguration: commitDesktopConfiguration,
        discardConfiguration: discardDesktopConfiguration,
        restartBackend: restartSettingsBackend,
        rollback: rollbackSettings, complete: completeSettings,
        publishStatus: publishSettingsApplyStatus,
      })
      return {...settingsView(), ...applied}
    }
    const recovery = await retryBackendStartup()
    return recovery.status === 'busy'
      ? {...settingsView(), operationStatus: 'busy'}
      : {...settingsView(), operationStatus: recovery.status}
  })
  ipcMain.handle('nova:microphone:retry', event => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) {
      throw new Error('microphone retry rejected')
    }
    microphoneStatus = 'checking'
    sendToOrb('nova:microphone:retry')
    return settingsView()
  })
  ipcMain.handle('nova:projects:repair', async (event, root) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) {
      throw new Error('Projects repair rejected')
    }
    return repairProjectDirectory({
      root,
      config: desktopConfig,
      nativeHost: projectNativeHost,
      pathApi: path,
    })
  })
  const workspaceActionReply = async action => {
    const result = await action()
    await refreshManagedWorkspaceCapabilities()
    sendToSettings('nova:settings:changed', settingsView())
    return Object.freeze({status: result.status, managedWorkspaces: managedWorkspacesView()})
  }
  ipcMain.handle('nova:workspaces:open-current', async (event, ...args) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents || args.length !== 0) {
      throw new Error('workspace open rejected')
    }
    return workspaceActionReply(() => workspaceActions.openCurrent())
  })
  ipcMain.handle('nova:workspaces:clear-current', async (event, ...args) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents || args.length !== 0) {
      throw new Error('workspace clear rejected')
    }
    return workspaceActionReply(() => workspaceActions.clearCurrent())
  })
  ipcMain.handle('nova:workspaces:clear-all', async (event, ...args) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents || args.length !== 0) {
      throw new Error('workspace clear rejected')
    }
    return workspaceActionReply(() => workspaceActions.clearAll())
  })
  ipcMain.handle('nova:settings:feishu', async (event, payload) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw new Error('IM request rejected')
    const allowed = ['notifications.status', 'notifications.configure', 'notifications.retry', 'feishu.notification.login', 'feishu.notification.configure', 'feishu.status', 'feishu.app.start', 'feishu.app.status', 'feishu.app.cancel', 'feishu.app.bind', 'feishu.login', 'feishu.complete', 'feishu.chats', 'feishu.configure', 'feishu.consent', 'feishu.sync', 'feishu.sync.configure', 'feishu.pause', 'feishu.resume', 'feishu.disconnect', 'feishu.delete', 'feishu.bot.configure']
    if (!payload || Object.getPrototypeOf(payload) !== Object.prototype || Object.keys(payload).sort().join(',') !== 'method,params'
      || !allowed.includes(payload.method) || !payload.params || Object.getPrototypeOf(payload.params) !== Object.prototype
      || JSON.stringify(payload.params).length > 16384) throw new Error('IM request rejected')
    const owner = backendControl, generation = settingsGeneration
    if (backendStatus.state === 'configuration_required' && !backend) {
      const result = await feishuSetupOwner.request(payload.method, payload.params)
      if (generation !== settingsGeneration || backendStatus.state !== 'configuration_required') throw new Error('IM connection changed')
      return result
    }
    if (!owner) throw new Error('IM connection unavailable')
    const result = await owner.request(payload.method, payload.params, {timeoutMs: 180000})
    if (owner !== backendControl || generation !== settingsGeneration) throw new Error('IM connection changed')
    return result
  })
  ipcMain.handle('nova:settings:personal', async (event, payload) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw new Error('connections request rejected')
    const allowed = ['state', 'identity.configure', 'sources.add', 'sources.authorize_computer', 'sources.priority.add', 'sources.priority.remove', 'sources.consent', 'sources.pause', 'sources.resume', 'sources.sync', 'sources.disconnect', 'sources.delete', 'connector.status', 'connector.link', 'connector.complete', 'connector.scopes', 'connector.configure', 'connector.consent', 'connector.sync', 'connector.pause', 'connector.resume', 'connector.disconnect', 'connector.delete', 'connector.local_status', 'connector.local_connect', 'connector.local_access', 'connector.mail_status', 'connector.mail_connect', 'connector.mail_access', 'connector.github_connect', 'discovery.configure', 'news.configure']
    if (!payload || Object.getPrototypeOf(payload) !== Object.prototype || Object.keys(payload).sort().join(',') !== 'method,params'
      || !allowed.includes(payload.method) || !payload.params || Object.getPrototypeOf(payload.params) !== Object.prototype
      || JSON.stringify(payload.params).length > 16384) throw new Error('connections request rejected')
    if (['sources.add','sources.authorize_computer'].includes(payload.method) && payload.params.consent === true && runtimeCapabilities?.modules?.knowledge?.enabled !== true) {
      const document = readCapabilityDocument(currentSettings, process.env)
      await applyDesktopSettings({settingsPatch:{},capabilitiesDocument:{...document,modules:{...document.modules,knowledge:{...document.modules?.knowledge,enabled:true}}},capabilitiesBaseRevision:capabilityDocumentRevision(currentSettings, process.env)},true)
    }
    const owner = backendControl, generation = settingsGeneration
    if (!owner) throw new Error('connections unavailable')
    const result = await owner.request(payload.method, payload.params, {timeoutMs: 180000})
    if (owner !== backendControl || generation !== settingsGeneration) throw new Error('connections changed')
    return result
  })
  ipcMain.handle('nova:knowledge:action', async (event, payload) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw new Error('knowledge action rejected')
    const owner = backendControl, generation = settingsGeneration
    const knowledgeActions = createKnowledgeActions({
      pick: properties => dialog.showOpenDialog(settingsWindow, {title: t("导入知识库"), properties}),
      request: (method, params) => {
        if (!owner || owner !== backendControl || generation !== settingsGeneration
          || runtimeCapabilities?.modules?.knowledge?.enabled !== true) throw new Error('knowledge unavailable')
        return owner.request(method, params, {timeoutMs: 180000})
      },
    })
    try { return await knowledgeActions.run(payload) }
    catch { return {error: 'knowledge_unavailable_or_invalid_request'} }
  })
  ipcMain.handle('nova:capabilities:probe', async (event, payload) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw new Error('capability probe rejected')
    try {
      if (!payload || typeof payload !== 'object' || Object.keys(payload).sort().join(',') !== 'document,server' || typeof payload.server !== 'string') throw new Error('invalid')
      const auth = await githubAuth.draft(currentSettings)
      const secrets = await accessCredentials(() => decryptSecretsForSpawn(currentSettings, secretCodec, auth), {retry: true})
      assertEditorSafe(payload.document, Object.values(secrets))
      const environment = capabilityEnvironment(currentSettings, secrets, process.env, payload.document)
      const registry = parseCapabilityRegistry(payload.document, environment)
      const config = payload.server === '$search' ? {...registry.modules.search.mcp, enabled: true, transport: 'streamable-http', tools: {}, exposeTo: {frontbrain: false, codex: false}} : registry.mcpServers[payload.server]
      if (!config || config.enabled === false) return {status: 'disabled', tools: []}
      const coordinated = await lifecycleCoordinator.run('capabilities_probe', () => publicCapabilityProbe(config, undefined, [...Object.values(secrets), ...referencedCapabilitySecrets(payload.document, environment)]))
      return coordinated.status === 'busy' ? {status: 'busy', tools: []} : coordinated.value
    } catch { return {status: 'failed', reason: 'invalid_capabilities_configuration', tools: []} }
  })
  ipcMain.on('nova:wake-word:report', (event, value) => {
    if (event.sender === mainWindow?.webContents) wakeWord?.report(value)
  })
  ipcMain.on('nova:wake-word:audio', (event, value) => {
    if (presentationMode !== 'background' && event.sender === mainWindow?.webContents) wakeWord?.accept(value)
  })
  ipcMain.on('nova:wake-word:sleep', (event, ...args) => {
    if (mainWindow && event.sender === mainWindow.webContents && args.length === 0) sleepOrb()
  })
  ipcMain.on('nova:wake-word:wake', (event, ...args) => {
    if (presentationMode !== 'background' && mainWindow && event.sender === mainWindow.webContents && args.length === 0) wakeWord?.wake()
  })
  ipcMain.on('nova:wake-word:activity', event => {
    if (event.sender === mainWindow?.webContents || event.sender === settingsWindow?.webContents) wakeWord?.activity()
  })
  ipcMain.handle('nova:wake-word:retry', event => {
    if (event.sender !== settingsWindow?.webContents) throw new Error('wake word retry rejected')
    if(!acceptance&&presentationMode!=='background')wakeWord?.start()
    return settingsView()
  })
  // 15 §P5: cross-device approval cards are answered from the chat window.
  // 15 §P4: a delegated task card's buttons (cancel, "换一台", redo, start after a long wait).
  ipcMain.handle('nova:space:task', async (event, payload) => {
    if (event.sender !== mainWindow?.webContents) throw new Error('space task rejected')
    const owner = backendControl
    if (!owner || payload === null || typeof payload !== 'object' || Array.isArray(payload)) return {error: 'unavailable'}
    const {action, task, device, start} = payload
    try { return await owner.request('space.task', {action, task, ...(typeof device === 'string' ? {device} : {}), ...(typeof start === 'boolean' ? {start} : {})}, {timeoutMs: 15000}) }
    catch { return {error: 'unavailable'} }
  })
  ipcMain.handle('nova:space:approval', async (event, payload) => {
    if (event.sender !== mainWindow?.webContents) throw new Error('space approval rejected')
    const owner = backendControl
    const approval = createSpaceApproval({
      request: params => {
        if (!owner || owner !== backendControl) throw new Error('space unavailable')
        return owner.request('space.approval.answer', params, {timeoutMs: 15000})
      },
    })
    try { return await approval.answer(payload) }
    catch { return {error: 'unavailable'} }
  })
  ipcMain.handle('nova:space:action', async (event, payload) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw new Error('space action rejected')
    const owner = backendControl
    const spaceActions = createSpaceActions({
      request: params => {
        if (!owner || owner !== backendControl) throw new Error('space unavailable')
        return owner.request('space.action', params, {timeoutMs: 60000})
      },
    })
    try { return await spaceActions.run(payload) }
    catch (error) { return {error: error?.message === 'space action rejected' ? 'invalid_action' : 'space_unavailable'} }
  })
  ipcMain.handle('nova:local-models:command', async (event, command, id) => {
    if (event.sender !== settingsWindow?.webContents) throw new Error('local model command rejected')
    const service = localModels()
    if (command === 'view') return service.view()
    if (typeof id !== 'string' || id.length > 64) throw new Error('invalid local model')
    try {
      if (command === 'download') service.download(id)
      else if (command === 'cancel') service.cancel(id)
      else if (command === 'remove') await service.remove(id)
      else throw new Error('invalid local model command')
    } catch (error) {
      return {...await service.view(), error: error.code ?? 'failed', message: error.message}
    }
    return service.view()
  })
  ipcMain.handle('nova:settings:voice-preset', async (event, action, settings) => {
    if (event.sender !== settingsWindow?.webContents) throw new Error('voice preset rejected')
    try {
      const filters = [{name: 'JSON', extensions: ['json']}]
      if (action === 'import') {
        const choice = await dialog.showOpenDialog(settingsWindow, {properties: ['openFile'], filters})
        if (choice.canceled || !choice.filePaths[0]) return {canceled: true}
        const file = await open(choice.filePaths[0], 'r')
        try {
          const bytes = Buffer.alloc(MAX_PRESET_BYTES + 1)
          const {bytesRead} = await file.read(bytes, 0, bytes.length, 0)
          if (bytesRead > MAX_PRESET_BYTES) throw new Error('invalid_voice_preset')
          return parseVoicePreset(bytes.subarray(0, bytesRead).toString('utf8'))
        } finally { await file.close() }
      }
      if (action !== 'export') throw new Error('invalid_voice_preset')
      const raw = exportVoicePreset(settings)
      const choice = await dialog.showSaveDialog(settingsWindow, {defaultPath: 'nova-voice-preset.json', filters})
      if (choice.canceled || !choice.filePath) return {canceled: true}
      await writeFile(choice.filePath, raw, {mode: 0o600})
      return {ok: true}
    } catch { return {error: 'invalid_voice_preset'} }
  })
  // Tests one key from the settings page: the typed value, or the saved one decrypted here. Replies carry a status only.
  ipcMain.handle('nova:settings:test-key', async (event, key, value) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw new Error('settings update rejected')
    if (typeof key !== 'string' || !SECRET_KEYS.includes(key) || (value !== undefined && typeof value !== 'string')) throw new Error('settings update rejected')
    if (!canProbeKey(key)) return Object.freeze({status: 'unsupported'})
    let candidate = typeof value === 'string' ? value : ''
    if (candidate.trim() === '') {
      try { candidate = (await accessCredentials(() => decryptSecretsForSpawn(currentSettings, secretCodec)))[key] ?? '' }
      catch { return Object.freeze({status: 'unreadable'}) }
    }
    return probeKeyForSettings(key, candidate)
  })
  // Plays an unsaved voice from the settings form: one preview at a time, replies are audio or a closed code.
  ipcMain.handle('nova:settings:preview-voice', async (event, draft, text) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw new Error('voice preview rejected')
    return voicePreview.preview(draft, text)
  })
  ipcMain.handle('nova:settings:cancel-preview-voice', event => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) throw new Error('voice preview rejected')
    voicePreview.cancel()
  })
  ipcMain.on('nova:settings:dirty', (event, value) => {
    if (settingsWindow && event.sender === settingsWindow.webContents) settingsGuard.markDirty(value)
  })
  ipcMain.on('nova:settings:save-result', (event, id, value) => {
    if (settingsWindow && event.sender === settingsWindow.webContents) settingsGuard.saved(id, value)
  })
  ipcMain.handle('nova:settings:set', async (event, payload, restart = false) => {
    if (!settingsWindow || event.sender !== settingsWindow.webContents) {
      throw new Error('settings update rejected')
    }
    const result = await applyDesktopSettings(payload, restart)
    // A key saved here goes to the Space's credentials log (17 §3.1).
    if (result?.saved !== false && (payload?.settingsPatch?.secrets || payload?.settingsPatch?.githubAuth !== undefined)) void pushSpaceCredentials()
    return result
  })
  // Renderers ask on start and on focus, so a window that missed a pushed change catches up.
  ipcMain.handle('nova:language:get', () => currentLanguage())
  installWelcomeIpc({ipcMain,app,dialog,nativeImage,systemPreferences,shell,desktopCapturer,windows:()=>[mainWindow,settingsWindow],environment:()=>computerLaunchEnvironment,backendReady:()=>backendStatus.state==='connected',onProfile:profile=>{wakeName=profile?.assistantName||'NearSide';wakeWord?.setName(wakeName);resumeHiddenStartup()}})
  installExperienceIpc({ipcMain,app,windows:()=>[mainWindow,settingsWindow],codec:secretCodec,loadRuntime:loadDataSpaceRuntime,fetcher:(...args)=>net.fetch(...args),complete:async(messages,signal)=>{
    const configuration=await accessCredentials(()=>({settings:{...backendSettings(currentSettings),...(spaceModelsCache?.routes?{modelRoutes:spaceModelsCache.routes}:{})},secrets:decryptSecretsForSpawn(currentSettings,secretCodec),environment:process.env}))
    return completeConfiguredExperience({...configuration,loadRuntime:loadModelRuntime,
      configureLocal:env=>configureLocalEnvironment(env,currentSettings,{loadRuntime:loadModelRuntime,engine:async({blocked})=>blocked?null:localModels().runningEndpoint(currentSettings)})},messages,signal)
  }})
  ipcMain.handle('nova:bootstrap', event => {
    // The renderer binds its backend-exit listener only after this reply lands, so a push
    // sent before then has nobody to reach. Riding the verdict on the very payload the
    // renderer is already awaiting removes the ordering question entirely. Read here, at
    // invoke time — the frozen startup payload predates every death it would have to report.
    return {
      ...readBootstrap(event.sender),
      wakeWord: wakeWord?.snapshot(),
      backend: backendStatus.connection,
      backendStatus: backendStatus.state,
      startup,
    }
  })
  ipcMain.handle('nova:native-audio:capture', async (event, enabled) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) {
      throw new Error('native capture request rejected')
    }
    if (enabled === true && presentationMode === 'background') throw new Error('capture disabled in background')
    if (enabled !== true) {
      return nativeAudio?.deactivate() || Object.freeze({ audioMode: 'inactive' })
    }
    if(acceptance)return Object.freeze({audioMode:'inactive'})
    return nativeAudio?.activate() || Object.freeze({ audioMode: 'browser_aec' })
  })
  ipcMain.handle('nova:native-audio:playback-muted', (event, muted) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) {
      throw new Error('native playback mute request rejected')
    }
    return nativeAudio?.setPlaybackMuted(presentationMode === 'background' || muted === true) ?? true
  })
  ipcMain.on('nova:native-audio:play', (event, payload) => {
    if (presentationMode !== 'background' && mainWindow && event.sender === mainWindow.webContents && payload) {
      nativeAudio?.play(payload.pcm, payload.utteranceId, payload.generationEpoch)
    }
  })
  ipcMain.on('nova:native-audio:terminal', (event, payload) => {
    if (mainWindow && event.sender === mainWindow.webContents && payload) {
      nativeAudio?.terminal(payload.utteranceId, payload.generationEpoch)
    }
  })
  ipcMain.handle('nova:native-audio:clear', async (event, payload) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) {
      throw new Error('native clear request rejected')
    }
    if (payload === null) return nativeAudio?.clear() || false
    if (
      !payload
      || typeof payload.utteranceId !== 'string'
      || !payload.utteranceId
      || payload.utteranceId.length > 256
      || !Number.isInteger(payload.generationEpoch)
      || payload.generationEpoch < 1
    ) {
      throw new Error('native clear identity rejected')
    }
    return nativeAudio?.clear(payload.utteranceId, payload.generationEpoch)
      || Object.freeze({ playedMs: 0 })
  })
  ipcMain.on('nova:confirmation-mode', (event, active) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) return
    if (typeof active !== 'boolean') return
    orbWindow.setConfirmationMode(active)
  })
  // The renderer owns the dormancy decision because it is the only side that
  // sees all three inputs at once — the derived orb state, the wake-word state,
  // and the pointer. Main owns only the resulting bounds.
  ipcMain.on('nova:orb:dormant', (event, active) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) return
    if (typeof active !== 'boolean') return
    // A hidden window is gone, not resting. The renderer cannot tell the two
    // apart — it receives the same 'sleeping' wake state whether the idle timer
    // fired or the user hit the tray, and Electron keeps reporting the document
    // as visible while the window is hidden — so the side that actually called
    // hide() has to make the call. Shrinking a hidden window would only surface
    // later as a bubble that pops to full size on the next show.
    if (!mainWindow.isVisible()) return
    orbWindow.setDormant(active)
  })
  ipcMain.handle('nova:bubbles:reserve', async (event, rows, taskRows = 0) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) {
      throw new Error('bubble bounds request rejected')
    }
    if (!Number.isInteger(rows) || rows < 0 || rows > 6 || !Number.isInteger(taskRows) || taskRows < 0 || taskRows > 5) {
      throw new Error('bubble rows rejected')
    }
    return orbWindow.reserveBubbleArea(rows, taskRows)
  })
  ipcMain.handle('nova:executor-result:open', async (event, value) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) {
      throw new Error('executor result request rejected')
    }
    const template = executorResultMenuTemplate(value, async result => {
      if (!mainWindow || mainWindow.isDestroyed()) return
      const response = await dialog.showMessageBox(mainWindow, executorResultDialogOptions(result))
      if (response.response === 0) openMemoryBoard(launchId)
    })
    if (template === null || template.length === 0) throw new Error('executor result rejected')
    Menu.buildFromTemplate(template).popup({window: mainWindow})
    return true
  })
  ipcMain.on('nova:window:control', (event, action) => {
    if (!mainWindow || event.sender !== mainWindow.webContents || personalCollapsed) return
    if (action === 'minimize') mainWindow.minimize()
    else if (action === 'toggleMaximize') workbenchFrame.toggleMaximize()
    else if (action === 'close') requestPresentation('background')
  })
  ipcMain.on('nova:window-drag:start', event => {
    if (!mainWindow || event.sender !== mainWindow.webContents) return
    if (!personalCollapsed && workbenchFrame.maximized) return
    activeDrag = personalCollapsed ? dragController : workbenchDragController
    activeDrag.start()
  })
  ipcMain.on('nova:window-drag:move', (event, payload) => {
    if (!mainWindow || event.sender !== mainWindow.webContents) return
    // The renderer's pointermove ticks carry a dx/dy shape purely so this
    // stays a bounded, well-formed IPC message; actual movement is derived
    // only from the main process's own cursor poll (dragController.tick),
    // never from renderer-reported coordinates, which drift under mixed-DPI
    // scaling and don't exist at all on Wayland.
    if (!validDragDelta(payload?.dx, payload?.dy)) return
    activeDrag?.tick()
  })
  ipcMain.on('nova:window-drag:end', event => {
    if (!mainWindow || event.sender !== mainWindow.webContents) return
    const finished = activeDrag
    activeDrag = null
    if (!finished) return
    const { moved, position } = finished.end()
    if (finished !== dragController || !moved || !position) return
    const naturalPosition = orbWindow.finishDrag(position)
    void saveWindowPosition(windowPositionFile(), naturalPosition).catch(error => {
      console.error(`[desktop-diagnostic] window_position_save_failure type=${error.name}`)
    })
  })
  const rendererLoaded = loadAppWindow(mainWindow, {
    rendererRoot,
    fetchFile: (file, options) => net.fetch(pathToFileURL(file).href, options),
    cameraFile: camera.source === 'file' ? camera.file : undefined,
    fetchCameraFile: (url, init) => net.fetch(url, init),
  })
  // Secondary windows share this session's protocol. Do not expose their
  // launch id or open them until the asynchronous asset graph is registered.
  await Promise.all([rendererLoaded, windowShown])
  activeLaunchId = launchId
  refreshAppMenu()
  initializeVisor(launchId)
  initializeComputerOverlay(launchId)
  if (settingsReady) {
    try { await lifecycleCoordinator.run('startup', async () => {
      await paintStartup('configuration')
      await refreshDesktopConfiguration()
    }) }
    catch (error) {
      publishStartup('failed', reportStartupFailure(error))
      // A fresh profile meets the assistant first, so the progress cannot paint yet: the system resumes the start once
      // the welcome screen moves on (resumeHiddenStartup). That is no startup failure, for the smokes either.
      const resumable = startupFailureCode(error) === 'startup_presentation_required'
      const unattended = sourceStartupSmoke || smokeChannel !== null
      if ((unattended && !resumable) || acceptance) throw error
      // A smoke has no one to move the welcome screen on: it finishes the configuration the start would resume.
      if (unattended) await lifecycleCoordinator.run('startup', () => refreshDesktopConfiguration())
    }
  } else publishStartup('failed', 'settings_recovery_failed')
  if (sourceStartupSmoke) {
    await openSettingsWindow(launchId)
    await verifySettingsRenderer()
    await Promise.all([rendererLoaded, windowShown])
    sourceSmokeStage('window_ready')
    process.stdout.write('[desktop-smoke] source_window_ready\n', () => {
      sourceSmokeStage('quit_requested')
      app.quit()
    })
    return
  }
  void rendererLoaded.then(() => {
    if (smokeChannel === null
      && backendStatus.state === 'connected' && backendStatus.connection) {
      sendToOrb('nova:backend-ready', backendStatus.connection)
    // 'stopped' also covers "never started yet" (the module's initial value);
    // neither that nor 'starting' is a real exit, so neither raises the banner.
    } else if (backendStatus.state !== 'starting' && backendStatus.state !== 'stopped') sendToOrb('nova:backend-exit')
  }).catch(() => {
    console.error(`${DESKTOP_PRODUCT_NAME} renderer failed to load`)
    app.quit()
  })
  tray = createTray()
  // macOS: hovering the icon shows the latest unread conversations in a small card under it.
  if (process.platform === 'darwin') trayPreview = createTrayPreview({BrowserWindow, screen, tray, language: () => currentLanguage() === 'en' ? 'en' : 'zh'})
  const shortcutRegistered = globalShortcut.register('CommandOrControl+Shift+Space', () => {
    mainWindow?.isVisible() ? hideOrb() : requestPresentation('workbench')
  })
  // Wayland/XWayland sessions may silently refuse global shortcuts; surface
  // that instead of leaving the user to wonder why the hotkey never fires.
  if (!shortcutRegistered) {
    console.warn('[nova-personal-agent-desktop] global shortcut unavailable on this session')
  }
  backendSupervisor = createBackendSupervisor({
    start: onExit => launchBackend(smokeChannel, onExit),
    stopBackend: async child => {
      backendControl?.close()
      await shutdownBackend(child)
      if (backend === child) backend = null
    },
    onStatus: status => {
      const previousConnection = backendStatus.connection
      resetTrayUnreadForBackend(tray, backendStatus, status)
      if (status.state !== 'connected' || status.connection !== previousConnection) clearTrayPreviews()
      backendStatus = status
      // A new connection starts without a task count: nothing is applied on its behalf until the workbench reports one.
      if (status.state !== 'connected' || status.connection !== previousConnection) activeTaskCount = null
      if (status.state === 'connected' && status.connection !== previousConnection) {
        backendGeneration += 1
        if (runtimeCapabilities) runtimeCapabilities = {...runtimeCapabilities, state: 'running'}
      }
      if (runtimeCapabilities?.state === 'running' && status.state !== 'connected') runtimeCapabilities = {...runtimeCapabilities, state: 'stopped'}
      sendToSettings('nova:settings:changed', settingsView())
      if (status.state === 'connected') { backendEverConnected = true; publishStartup('ready'); void telemetry.foreground(); void askTelemetry(); applyPendingSettingsWhenIdle() }
      else if (status.state === 'reconnecting') publishStartup(backendEverConnected ? 'reconnecting' : 'backend', status.diagnostic)
      else if (!['starting', 'stopped'].includes(status.state)) publishStartup('failed', status.diagnostic, status.startupConfiguration)
      sendToOrb('nova:backend-status', {...status, startup})
      if (smokeChannel === null && status.state === 'connected' && status.connection) {
        sendToOrb('nova:backend-ready', status.connection)
      } else if (status.state !== 'starting' && status.state !== 'stopped') {
        sendToOrb('nova:backend-exit')
      }
      // The runtime owns the lease; without a connected runtime nothing is acting on the screen.
      if (status.state !== 'connected') computerOverlay?.clear()
    },
  })
  if (settingsReady && configurationReady) void managedWorkspaceBackendRecovery.start()
    .catch(error => publishStartup('failed', startupFailureCode(error)))
  if (openSettingsRequested) {
    openSettingsRequested = false
    await openSettingsWindow(launchId)
    if (smokeChannel !== null) await verifySettingsRenderer()
  }
  if (!settingsReady) {
    void dialog.showMessageBox(mainWindow, {
      type: 'error', message: t("设置恢复未完成，后端尚未启动"),
      detail: t("恢复记录已保留：{0}.recovery\n请修复该文件或配置冲突，再在设置中点击“恢复上次可用设置”。", settingsFile()),
      buttons: [t("打开配置目录"), t("稍后处理")], cancelId: 1,
    }).then(result => {
      if (result.response === 0) return shell.openPath(dirname(settingsFile()))
    }).catch(() => console.error('[desktop-diagnostic] settings_recovery_help_unavailable'))
  }
}

async function start() {
  selectedBackend(process.env, { isPackaged: app.isPackaged })
  releaseSmokeChannel = createReleaseSmokeChannel({
    environment: process.env,
    isPackaged: app.isPackaged,
    onQuit: () => app.quit(),
  })
  return startWithSelectedCamera({
    environment: process.env,
    start: camera => startSelectedCamera(camera, releaseSmokeChannel),
  })
}

async function runInstalledFileCameraSmoke() {
  return startWithSelectedCamera({
    environment: process.env,
    start: async camera => {
      if (camera.source !== 'file') throw new Error('release camera smoke rejected')
      const window = new BrowserWindow(browserWindowOptions(
        preload,
        `release-camera-${randomBytes(4).toString('hex')}`,
        {opaque: true},
      ))
      configureWindowSecurity(window)
      let handler
      let timer
      const result = new Promise((resolveResult, rejectResult) => {
        timer = setTimeout(() => rejectResult(new Error('release camera smoke rejected')), 10_000)
        handler = (event, value) => {
          if (event.sender !== window.webContents || !validReleaseCameraResult(value)) return
          clearTimeout(timer)
          resolveResult(value)
        }
        ipcMain.on('nova:release-camera:result', handler)
      })
      try {
        installAppProtocol(window.webContents.session.protocol, {
          rendererRoot,
          rendererFiles: await buildRendererAssetGraph(rendererRoot, undefined, ['/release-camera.html']),
          fetchFile: (file, options) => net.fetch(pathToFileURL(file).href, options),
          cameraFile: camera.file,
          fetchCameraFile: (url, init) => net.fetch(url, init),
        })
        await window.loadURL('nova://orb/release-camera.html')
        return await result
      } finally {
        if (timer !== undefined) clearTimeout(timer)
        if (handler !== undefined) ipcMain.removeListener('nova:release-camera:result', handler)
        if (!window.isDestroyed()) window.destroy()
      }
    },
  })
}

function finishInstalledFileCameraSmoke(result) {
  if (result === 'passed') {
    app.exit(RELEASE_CAMERA_PASSED_EXIT_CODE)
  } else if (result === 'chromium_codec_unavailable') {
    app.exit(RELEASE_CAMERA_PENDING_EXIT_CODE)
  } else {
    app.exit(1)
  }
}

const installedFileCameraSmoke = app.isPackaged
  && process.env.RELEASE_CAMERA_SMOKE === RELEASE_CAMERA_SMOKE_MODE
const packagedSourceRollbackUnavailable = app.isPackaged
  && process.env.BACKEND === 'python'
const sourceStartupSmoke = !app.isPackaged
  && process.argv.includes('--nova-source-startup-smoke-v1')

if (packagedSourceRollbackUnavailable) {
  const sourceRollbackExitCode = releaseSmokeSourceRollbackExitCode({
    environment: process.env,
    isPackaged: app.isPackaged,
  })
  if (sourceRollbackExitCode === null) {
    process.stderr.write(
      '[desktop-diagnostic] source_rollback_unavailable\n',
      () => app.exit(0),
    )
  } else app.exit(sourceRollbackExitCode)
} else if (!app.requestSingleInstanceLock()) {
  app.quit()
} else if (installedFileCameraSmoke) {
  app.whenReady().then(runInstalledFileCameraSmoke).then(
    finishInstalledFileCameraSmoke,
    () => finishInstalledFileCameraSmoke('capture_failed'),
  )
} else {
  // macOS reopens the existing process through activate, not second-instance.
  app.on('activate', () => {
    if (!app.isQuitting && mainWindow && !mainWindow.isDestroyed() && !mainWindow.isVisible()) requestPresentation('workbench')
  })
  app.on('second-instance', (_event, argv) => {
    wakeWord?.wake()
    requestPresentation('workbench')
    mainWindow?.show()
    mainWindow?.focus()
    if (!shouldOpenSettings(argv)) return
    if (activeLaunchId === null) {
      openSettingsRequested = true
      return
    }
    openSettingsWindow(activeLaunchId)
  })
  app.whenReady().then(async () => {
    if(acceptance){installAcceptanceSessionGate(session.defaultSession,assertAcceptanceUrl);await probeAcceptanceGate()}
    configureDevelopmentDockIcon({
      app,
      platform: process.platform,
      iconFile: resolve(packageRoot, 'resources/icon-source/1024x1024.png'),
    })
    const started=start()
    if(acceptance&&!acceptance.keepOpen)void started.then(async()=>{
      await waitForNativeWorkbench(mainWindow)
      const initial=await captureNativeWorkbench(mainWindow,acceptance.outputDirectory,'initial')
      await new Promise(resolve=>setTimeout(resolve,acceptance.runCapSeconds*1000))
      const result=await captureNativeWorkbench(mainWindow,acceptance.outputDirectory)
      result.screenshots.unshift(...initial.screenshots)
      writeAcceptanceFile(resolve(acceptance.outputDirectory,'capture.json'),JSON.stringify(result),{mode:0o600})
      app.quit()
    }).catch(()=>{acceptanceFailure=true;appendAcceptanceCounts('capture_failed',{failed:1});app.quit()})
    return started
  }).catch(async error => {
    // start() can fail before the language is applied; resolve the saved preference first so the
    // one message that matters most is not stuck in the default language. Never write here.
    try { setLanguage((await loadSettings(settingsFile(), app.getPreferredSystemLanguages(), {initialize: false})).language) } catch { /* keep the default */ }
    reportStartupFailure(error, {
      showError: sourceStartupSmoke || acceptance || releaseSmokeChannel !== null ? undefined : message => dialog.showErrorBox(t("启动失败"), t("{0}\n设置文件：{1}（如有 .recovery 文件也需检查）", message, settingsFile())),
    })
    app.quit()
  })
}

function sourceSmokeStage(stage) {
  if (sourceStartupSmoke) writeSync(2, `[desktop-smoke] ${stage} elapsed_ms=${Math.round(process.uptime() * 1000)}\n`)
}

app.on('will-quit', () => sourceSmokeStage('will_quit'))
app.on('quit', () => sourceSmokeStage('quit'))

let quitAfterSettings = null
app.on('before-quit', event => {
  // Asked before anything is torn down, so 继续编辑 leaves NearSide exactly as it was.
  if (!app.isQuitting && settingsGuard.blocks()) {
    event.preventDefault()
    const asked = settingsWindow
    // Joins a question already open for closing the window; one quit follows it however often quit was pressed.
    if (!quitAfterSettings) void (quitAfterSettings = settingsGuard.confirm()).then(proceed => {
      quitAfterSettings = null
      if (!proceed) { stopBackgroundOnQuit = false; return }
      if (asked && !asked.isDestroyed()) asked.destroy()
      app.quit()
    })
    return
  }
  chatGptAccounts?.cancel()
  chatGptBroker?.close()
  sourceSmokeStage('before_quit')
  if (quitDrained) return
  app.isQuitting = true
  visor?.dispose()
  computerOverlay?.dispose()
  releaseSmokeChannel?.close()
  globalShortcut.unregisterAll()
  wakeWord?.stop()
  void nativeAudio?.deactivate()
  if (quitDrain) { event.preventDefault(); return }
  // Setup-only Feishu also owns subprocesses and must drain on quit.
  // Hold the quit while the backend drains on the stdin-EOF sentinel: a bare
  // kill would cut the session off mid-teardown, and on Windows there is no
  // graceful signal at all. Resume normal window shutdown after the drain;
  // app.exit bypasses that ordering and can hang in Windows native teardown.
  event.preventDefault()
  const stopBackend = () => backendSupervisor
    ? backendSupervisor.stop()
    : backend ? shutdownBackendBestEffort(backend) : Promise.resolve()
  const handoffArm = stopBackgroundOnQuit ? stopBackgroundForQuit() : armHandoffForQuit()
  const backendDrain = handoffArm ? handoffArm.then(stopBackend) : stopBackend()
  const maintenance = managedWorkspaceMaintenance
  managedWorkspaceMaintenance = null
  const maintenanceDrain = Promise.race([Promise.resolve().then(async () => {
    sourceSmokeStage('maintenance_closing')
    await maintenance?.close()
    sourceSmokeStage('maintenance_closed')
  }), wait(3000).then(() => sourceSmokeStage('maintenance_deadline'))])
  // Stopping the local LLM now also abandons a model load that a pending backend launch is waiting on,
  // which would otherwise hold the drain for the full load timeout.
  const engine = localModelService
  const engineStop = engine && Promise.race([Promise.resolve(engine.stop()).catch(() => {}), wait(ENGINE_STOP_DEADLINE_MS).then(() => engine.killNow())])
  const engineDrain = backendDrain.finally(() => engineStop)
  const drain = Promise.all([engineDrain, maintenanceDrain, feishuSetupOwner.release()])
  const resumeQuit = () => { quitDrained = true; sourceSmokeStage('quit_resumed'); app.quit() }
  quitDrain = drain.then(resumeQuit, resumeQuit)
})

app.on('window-all-closed', event => event.preventDefault?.())
app.on('browser-window-focus', () => void telemetry.foreground())
app.on('will-quit', () => telemetry.flush())

app.on('will-quit',()=>{if(acceptanceFailure)app.exit(1)})
