const { contextBridge, ipcRenderer } = require('electron')
// The language the window was launched in; later saved changes arrive through
// onLanguageChanged and are applied in place by the renderer, never by reloading.
const launchLanguage = process.argv.includes('--nova-language=en') ? 'en' : 'zh-CN'
const languageBridge = {
  interfaceLanguage: () => ipcRenderer.invoke('nova:language:get'),
  onLanguageChanged: callback => {
    const listener = (_event, value) => { if (value === 'en' || value === 'zh-CN') callback(value) }
    ipcRenderer.on('nova:language:changed', listener)
    return () => ipcRenderer.removeListener('nova:language:changed', listener)
  },
}

let lastVisorState = null

contextBridge.exposeInMainWorld('novaPersonalAgentDesktop', Object.freeze({
  chatgpt: Object.freeze({action:(action,value)=>ipcRenderer.invoke('nova:chatgpt:action',action,value)}),
  visor: Object.freeze({
    snapshot:()=>ipcRenderer.invoke('nova:visor:get'),
    configure:patch=>ipcRenderer.invoke('nova:visor:configure',patch),
    report:value=>{
      const state = {state:value.state,muted:value.muted===true,activated:value.activated===true}
      const key = JSON.stringify(state)
      if (key === lastVisorState) return
      lastVisorState = key
      ipcRenderer.send('nova:visor:state',state)
    },
    onRefresh:callback=>{const listener=()=>{lastVisorState=null;callback()};ipcRenderer.on('nova:visor:refresh',listener);return ()=>ipcRenderer.removeListener('nova:visor:refresh',listener)},
  }),
  welcome: Object.freeze({
    /** Local models run only on Apple-silicon Macs (main/local-models/service.mjs); the first screen offers them only there. */
    localModels:process.platform==='darwin'&&process.arch==='arm64',
    get:()=>ipcRenderer.invoke('nova:welcome:get'),
    save:patch=>ipcRenderer.invoke('nova:welcome:save',patch),
    avatar:(reset=false)=>ipcRenderer.invoke('nova:welcome:avatar',reset),
    adoptAvatar:image=>ipcRenderer.invoke('nova:welcome:adopt-avatar',image),
    permission:kind=>ipcRenderer.invoke('nova:welcome:permission',kind),
    onChanged:callback=>{const listener=(_event,value)=>callback(value);ipcRenderer.on('nova:welcome:changed',listener);return()=>ipcRenderer.removeListener('nova:welcome:changed',listener)},
  }),
  space: Object.freeze({action:input=>ipcRenderer.invoke('nova:space:action',input),answerApproval:input=>ipcRenderer.invoke('nova:space:approval',input),task:input=>ipcRenderer.invoke('nova:space:task',input)}),
  experience: Object.freeze({
    list:()=>ipcRenderer.invoke('nova:experience:list'),
    select:id=>ipcRenderer.invoke('nova:experience:select',id),
    redeem:code=>ipcRenderer.invoke('nova:experience:redeem',code),
    reveal:()=>ipcRenderer.invoke('nova:experience:reveal'),
    send:request=>ipcRenderer.invoke('nova:experience:send',request),
    onChanged:callback=>{const listener=(_event,value)=>callback(value);ipcRenderer.on('nova:experience:changed',listener);return()=>ipcRenderer.removeListener('nova:experience:changed',listener)},
  }),
  personal: Object.freeze({
    sharedIdeas:language=>ipcRenderer.invoke('nova:personal:shared-ideas',language),
    artifactThumbnail: preview => ipcRenderer.invoke('nova:artifact:thumbnail', preview),
    openArticle: url => ipcRenderer.invoke('nova:personal:article', url),
    chooseBuildDirectory: () => ipcRenderer.invoke('nova:personal:build-directory'),
    chooseWorkspaceDirectory: () => ipcRenderer.invoke('nova:orch:workspace-directory'),
    setUnread: value => ipcRenderer.invoke('nova:personal:unread', value),
    setUnreadPreview: value => ipcRenderer.invoke('nova:personal:unread-preview', value),
    setActiveTasks: value => ipcRenderer.invoke('nova:personal:active-tasks', value),
    notify: payload => ipcRenderer.invoke('nova:personal:notify', payload),
    remind: payload => ipcRenderer.invoke('nova:personal:remind', payload),
    onReminderAction: callback => {
      const listener = (_event, value) => { if (['done','snooze'].includes(value?.action) && typeof value.todo_id === 'string' && typeof value.remind_at === 'string') callback({action: value.action, todo_id: value.todo_id, remind_at: value.remind_at}) }
      ipcRenderer.on('nova:personal:reminder-action', listener)
      return () => ipcRenderer.removeListener('nova:personal:reminder-action', listener)
    },
    onMenuCommand: callback => {
      const listener = (_event, command) => { if (command === 'new-task') callback(command) }
      ipcRenderer.on('nova:menu:command', listener)
      return () => ipcRenderer.removeListener('nova:menu:command', listener)
    },
    onReminderFailed: callback => {
      const listener = () => callback()
      ipcRenderer.on('nova:personal:reminder-failed', listener)
      return () => ipcRenderer.removeListener('nova:personal:reminder-failed', listener)
    },
    wake: () => ipcRenderer.invoke('nova:personal:wake'),
    localToolApproval: mode => ipcRenderer.invoke('nova:personal:local-tool-approval', mode),
    showPresentationError: message => ipcRenderer.invoke('nova:personal:presentation-error', message),
    setPresentation: (mode,activate=true) => ipcRenderer.invoke('nova:personal:presentation', mode,activate),
    onPresentationRequest: callback => {
      const listener = (_event, mode, attention, conversationId) => { if (['background','workbench','orb'].includes(mode)) callback(mode, {attention: attention === true,...(conversationId==='chat:main'?{conversationId}:{})}) }
      ipcRenderer.on('nova:personal:presentation-request', listener)
      return () => ipcRenderer.removeListener('nova:personal:presentation-request', listener)
    },
    onMaximized: callback => {
      const listener = (_event, value) => { if (typeof value === 'boolean') callback(value) }
      ipcRenderer.on('nova:personal:maximized', listener)
      return () => ipcRenderer.removeListener('nova:personal:maximized', listener)
    },
    onCollapsed: callback => {
      const listener = (_event, value) => { if (typeof value === 'boolean') callback(value) }
      ipcRenderer.on('nova:personal:collapsed', listener)
      return () => ipcRenderer.removeListener('nova:personal:collapsed', listener)
    },
  }),
  computerUse: Object.freeze({
    overlay: frame => ipcRenderer.send('nova:computer-overlay:frame', frame),
    clear: () => ipcRenderer.send('nova:computer-overlay:clear'),
    onStop: callback => {
      const listener = (_event, id) => { if (typeof id === 'string') callback(id) }
      ipcRenderer.on('nova:computer-overlay:stop-request', listener)
      return () => ipcRenderer.removeListener('nova:computer-overlay:stop-request', listener)
    },
  }),
  language: launchLanguage,
  ...languageBridge,
  wakeWord: Object.freeze({
    sleep: () => ipcRenderer.send('nova:wake-word:sleep'),
    wake: () => ipcRenderer.send('nova:wake-word:wake'),
    report: value => ipcRenderer.send('nova:wake-word:report', value),
    audio: value => ipcRenderer.send('nova:wake-word:audio', value),
    activity: () => ipcRenderer.send('nova:wake-word:activity'),
    retry: () => ipcRenderer.invoke('nova:wake-word:retry'),
    onChanged: callback => {
      const listener = (_event, value) => callback(value)
      ipcRenderer.on('nova:wake-word:changed', listener)
      return () => ipcRenderer.removeListener('nova:wake-word:changed', listener)
    },
  }),
  bootstrap: () => ipcRenderer.invoke('nova:bootstrap'),
  onBackendExit: callback => {
    if (typeof callback !== 'function') return () => {}
    const listener = () => callback()
    ipcRenderer.on('nova:backend-exit', listener)
    return () => ipcRenderer.removeListener('nova:backend-exit', listener)
  },
  onBackendReady: callback => {
    if (typeof callback !== 'function') return () => {}
    const listener = (_event, connection) => callback(connection)
    ipcRenderer.on('nova:backend-ready', listener)
    return () => ipcRenderer.removeListener('nova:backend-ready', listener)
  },
  onBackendStatus: callback => {
    if (typeof callback !== 'function') return () => {}
    const listener = (_event, status) => callback(status)
    ipcRenderer.on('nova:backend-status', listener)
    return () => ipcRenderer.removeListener('nova:backend-status', listener)
  },
  setup: Object.freeze({
    open: () => ipcRenderer.send('nova:setup:open'),
    status: () => ipcRenderer.invoke('nova:setup:status'),
    // The key travels into main for the probe or the save; replies never carry it back.
    testKey: (key, value) => ipcRenderer.invoke('nova:setup:test-key', key, value),
    save: choice => ipcRenderer.invoke('nova:setup:save', choice),
    onChanged: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = (_event, value) => callback(value)
      ipcRenderer.on('nova:setup:changed', listener)
      return () => ipcRenderer.removeListener('nova:setup:changed', listener)
    },
  }),
  orbMenu: Object.freeze({
    show: () => ipcRenderer.send('nova:orb-menu:show'),
    openSettings: category => ipcRenderer.send('nova:settings:open', category),
  }),
  releaseCamera: Object.freeze({
    report: result => ipcRenderer.send('nova:release-camera:result', result),
  }),
  camera: Object.freeze({
    listDevices: () => ipcRenderer.invoke('nova:camera:devices'),
    onEnumerate: callback => {
      const listener = async (_event, id) => {
        let devices = []
        try { devices = await callback() } catch {}
        ipcRenderer.send('nova:camera:devices-result', {id, devices})
      }
      ipcRenderer.on('nova:camera:enumerate', listener)
      return () => ipcRenderer.removeListener('nova:camera:enumerate', listener)
    },
    /**
     * Resolves to `{status}` (not a bare string), where status is one of
     * 'granted' | 'denied' | 'restricted' | 'unknown'. 'unknown' means the OS
     * cannot pre-query camera access (non-macOS or non-local source). Renderers
     * answer the runtime through `answerCameraPermission()` (renderer/camera.mjs),
     * which maps it to the wire enum.
     * @returns {Promise<{status: 'granted'|'denied'|'restricted'|'unknown'}>}
     */
    requestPermission: () => ipcRenderer.invoke('nova:camera:permission'),
  }),
  microphone: Object.freeze({
    onVoiceprintRecording: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = async (_event, active) => {
        await callback(active === true)
        if (active === true) ipcRenderer.send('nova:voiceprint:gate-ready')
      }
      ipcRenderer.on('nova:voiceprint:recording', listener)
      return () => ipcRenderer.removeListener('nova:voiceprint:recording', listener)
    },
    onToggle: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = () => callback()
      ipcRenderer.on('nova:microphone:toggle', listener)
      return () => ipcRenderer.removeListener('nova:microphone:toggle', listener)
    },
    requestPermission: () => ipcRenderer.invoke('nova:microphone:permission'),
    report: status => ipcRenderer.send('nova:microphone:status', status),
    onRetry: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = () => callback()
      ipcRenderer.on('nova:microphone:retry', listener)
      return () => ipcRenderer.removeListener('nova:microphone:retry', listener)
    },
  }),
  memoryBoard: Object.freeze({
    clear: () => ipcRenderer.invoke('nova:memory-board:clear'),
    request: detail => ipcRenderer.invoke(
      'nova:memory-board:request',
      detail === 'full' || (detail && typeof detail === 'object') ? detail : undefined,
    ),
    copyJson: () => ipcRenderer.invoke('nova:memory-board:copy-json'),
    export: () => ipcRenderer.invoke('nova:memory-board:export'),
  }),
  executorResult: Object.freeze({
    open: result => ipcRenderer.invoke('nova:executor-result:open', result),
  }),
  nativeAudio: Object.freeze({
    setCaptureEnabled: enabled => ipcRenderer.invoke(
      'nova:native-audio:capture',
      enabled === true,
    ),
    setPlaybackMuted: muted => ipcRenderer.invoke(
      'nova:native-audio:playback-muted',
      muted === true,
    ),
    play: (pcm, utteranceId, generationEpoch) => ipcRenderer.send(
      'nova:native-audio:play',
      { pcm, utteranceId, generationEpoch },
    ),
    terminal: (utteranceId, generationEpoch) => ipcRenderer.send(
      'nova:native-audio:terminal',
      { utteranceId, generationEpoch },
    ),
    clear: (utteranceId, generationEpoch) => ipcRenderer.invoke(
      'nova:native-audio:clear',
      utteranceId === undefined && generationEpoch === undefined
        ? null
        : { utteranceId, generationEpoch },
    ),
    onEvent: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = (_event, value) => callback(value)
      ipcRenderer.on('nova:native-audio:event', listener)
      return () => ipcRenderer.removeListener('nova:native-audio:event', listener)
    },
  }),
  windowDrag: Object.freeze({
    native: process.platform === 'win32',
    start: () => ipcRenderer.send('nova:window-drag:start'),
    move: (dx, dy) => ipcRenderer.send('nova:window-drag:move', { dx, dy }),
    end: () => ipcRenderer.send('nova:window-drag:end'),
  }),
  windowControls: Object.freeze({
    minimize: () => ipcRenderer.send('nova:window:control', 'minimize'),
    toggleMaximize: () => ipcRenderer.send('nova:window:control', 'toggleMaximize'),
    close: () => ipcRenderer.send('nova:window:control', 'close'),
  }),
  windowLayout: Object.freeze({
    setConfirmationMode: value => {
      if (typeof value !== 'boolean') return false
      ipcRenderer.send('nova:confirmation-mode', value)
      return true
    },
    setDormant: value => {
      if (typeof value !== 'boolean') return false
      ipcRenderer.send('nova:orb:dormant', value)
      return true
    },
    onConfirmationPlacement: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = (_event, value) => {
        if (value === 'above' || value === 'below') callback(value)
      }
      ipcRenderer.on('nova:confirmation-placement', listener)
      return () => ipcRenderer.removeListener('nova:confirmation-placement', listener)
    },
    reserveBubbleArea: (rows, taskRows = 0) => ipcRenderer.invoke(
      'nova:bubbles:reserve', Number.isInteger(rows) && rows >= 0 && rows <= 6 ? rows : -1,
      Number.isInteger(taskRows) && taskRows >= 0 && taskRows <= 5 ? taskRows : -1,
    ),
    onBubbleLayout: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = (_event, layout) => callback(layout)
      ipcRenderer.on('nova:bubble-layout', listener)
      return () => ipcRenderer.removeListener('nova:bubble-layout', listener)
    },
  }),
  // Daily active signal and usage statistics; main owns the switches, the queue and every send.
  telemetry: Object.freeze({
    state: () => ipcRenderer.invoke('nova:telemetry:state'),
    set: (key, value) => ipcRenderer.invoke('nova:telemetry:set', key, value),
    preview: () => ipcRenderer.invoke('nova:telemetry:preview'),
    openDocs: () => ipcRenderer.invoke('nova:telemetry:docs'),
    onChanged: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = () => callback()
      ipcRenderer.on('nova:telemetry:changed', listener)
      return () => ipcRenderer.removeListener('nova:telemetry:changed', listener)
    },
  }),
  settings: Object.freeze({
    systemNotifications: () => ipcRenderer.invoke('nova:personal:notifications-status'),
    setSystemNotifications: value => ipcRenderer.invoke('nova:personal:notifications-enabled', value),
    backgroundStatus: () => ipcRenderer.invoke('nova:settings:background-status'),
    setBackground: value => ipcRenderer.invoke('nova:settings:background-enabled', value),
    openNotificationSettings: () => ipcRenderer.invoke('nova:personal:notifications-settings'),
    voicePreset: (action, settings) => ipcRenderer.invoke('nova:settings:voice-preset', action, settings),
    nativeVoiceCapabilities: provider => ipcRenderer.invoke('nova:settings:native-voice', provider),
    voiceprint: input => ipcRenderer.invoke('nova:settings:voiceprint', input),
    get: () => ipcRenderer.invoke('nova:settings:get'),
    rescanCodex: () => ipcRenderer.invoke('nova:codex:rescan'),
    retryBackend: () => ipcRenderer.invoke('nova:backend:retry'),
    retryMicrophone: () => ipcRenderer.invoke('nova:microphone:retry'),
    repairProjects: root => ipcRenderer.invoke('nova:projects:repair', root),
    openCurrentManagedWorkspace: () => ipcRenderer.invoke('nova:workspaces:open-current'),
    clearCurrentManagedWorkspace: () => ipcRenderer.invoke('nova:workspaces:clear-current'),
    clearAllManagedWorkspaces: () => ipcRenderer.invoke('nova:workspaces:clear-all'),
    // The payload may carry plaintext key values on their way *into* main; the
    // reply never carries any back out.
    testKey: (key, value) => ipcRenderer.invoke('nova:settings:test-key', key, value),
    previewVoice: (draft, text) => ipcRenderer.invoke('nova:settings:preview-voice', draft, text),
    cancelPreviewVoice: () => ipcRenderer.invoke('nova:settings:cancel-preview-voice'),
    set: commit => ipcRenderer.invoke('nova:settings:set', commit),
    // Only whether something is unsaved leaves the page, never what it is.
    setDirty: value => ipcRenderer.send('nova:settings:dirty', value === true),
    saveResult: (id, value) => ipcRenderer.send('nova:settings:save-result', id, value === true),
    onSaveRequest: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = (_event, id) => callback(id)
      ipcRenderer.on('nova:settings:save-request', listener)
      return () => ipcRenderer.removeListener('nova:settings:save-request', listener)
    },
    restart: () => ipcRenderer.invoke('nova:settings:set', {settingsPatch: {}}, true),
    probeCapabilities: payload => ipcRenderer.invoke('nova:capabilities:probe', payload),
    feishuCommand: (method, params = {}) => ipcRenderer.invoke('nova:settings:feishu', {method, params}),
    personalCommand: (method, params = {}) => ipcRenderer.invoke('nova:settings:personal', {method, params}),
    openConnectorAuthorization: url => ipcRenderer.invoke('nova:personal:connector-authorization', url),
    chooseDirectory: () => ipcRenderer.invoke('nova:personal:directory'),
    openFeishuVerification: url => ipcRenderer.invoke('nova:personal:feishu-verification', url),
    knowledgeAction: payload => ipcRenderer.invoke('nova:knowledge:action', payload),
    localModels: (command, id) => ipcRenderer.invoke('nova:local-models:command', command, id),
    onLocalModelEvent: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = (_event, value) => callback(value)
      ipcRenderer.on('nova:local-models:event', listener)
      return () => ipcRenderer.removeListener('nova:local-models:event', listener)
    },
    onChanged: callback => {
      if (typeof callback !== 'function') return () => {}
      const listener = (_event, value) => callback(value)
      ipcRenderer.on('nova:settings:changed', listener)
      return () => ipcRenderer.removeListener('nova:settings:changed', listener)
    },
  }),
}))
