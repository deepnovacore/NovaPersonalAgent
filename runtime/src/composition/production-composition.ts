import {readHostSpaceConfig,scopeHostSpaceSettings} from '../data-space/config.js'
import {UsageLedger} from '../usage/ledger.js'
import {reportUsage} from '../realtime/usage.js'
import {homedir} from 'node:os'
import {resolve} from 'node:path'
import {feishuNotificationAdapter} from '../notifications/adapters/feishu.js';
import {ClientServer} from '../server/client-server.js'
import {ClientPairing} from '../server/client-pairing.js'
import {loadServerConfig} from '../server/server-config.js'
import {acceptanceCapabilityRegistry} from '../desktop/workbench-acceptance.js'
import type {ProjectExecutorAdapter} from '../executors/coding-executor.js'
import {GitHubClient} from '../connectors/github/client.js'
import {MacMailClient} from '../connectors/macos/mail.js'
import {MacCalendarClient} from '../connectors/macos/calendar.js'
import {ComposioConnector} from '../connectors/composio/index.js'
import {ComposioClient} from '../connectors/composio/client.js'
import {scopeApprovalController} from '../personal-agent/approval-scope.js'
import type {PersonalAgentHost} from '../personal-agent/host.js'
import {conversationRuntimeFactory} from '../personal-agent/conversation-runtime.js'
import {join} from 'node:path'
import {FeishuConnector,type FeishuOptions,type FeishuSyncedSelection} from '../connectors/feishu/index.js'
import {createFeishuDirectRunner} from '../connectors/feishu/direct.js'
import {FEISHU_CREDENTIAL_ID,FeishuSpaceSettings,FeishuSyncedCredential} from '../connectors/feishu/synced-credential.js'
import {feishuOrganizeEstimator} from '../connectors/feishu/estimate.js'
import {FEISHU_CHATS_KEY,FEISHU_ESTIMATE_KEY,FEISHU_ESTIMATE_SETTLED,FEISHU_SYNC_KEY} from '../personal-agent/settings-sync.js'
import {desktopCredentials,installCredentialSlot} from '../desktop/space-credentials.js'
import {SubstrateMemoryResource} from '../memory-substrate/resource.js'
import {z} from 'zod'
import {stripLikePython} from '../text/python-text.js'
import {LocalDirectorySources} from '../personal-agent/sources.js'
import {blackboardOptionsFromSettings} from '../memory/blackboard-session.js'
import type {UsageReporter} from '../realtime/usage.js'
import {prepareKnowledge} from '../knowledge/assembly.js'
/** Shared production graph for the Electron child and the headless remote service. */
import {randomUUID} from 'node:crypto'
import {loadCapabilityRegistry} from '../config/capability-registry.js'
import type {CodingBackendId} from '../config/coding-backends.js'
import {prepareExternalMcp} from '../executors/mcp.js'
import {overlaySpaceModelRoutes} from '../data-space/model-settings.js'
import {describeMissingBlockingCredentials, loadSettings, memoryStatus, requireIntegratedRealtime, resolveModelRoute, resolveSelectedModelConnection, resolveToleratingMissingCredentials, withoutUncredentialedModules, type Settings} from '../config/config.js'
import {requireSelectedCascadedLlmConfig, requireSelectedCascadedRealtimeConfig} from '../config/cascaded-realtime-config.js'
import {remoteClientMedia} from '../server/server-config.js'
import type {ClientMedia} from '../server/client-protocol.js'
import {buildDesktopRealtimeComposition, type DesktopConstructionOwnership} from '../desktop/desktop-session.js'
import type {DesktopRealtimeOptions} from '../desktop/desktop-session.js'
import {selectDesktopCameraSource} from '../desktop/desktop-camera-source.js'
import {ChromiumFrameSource} from '../executors/chromium-frame-source.js'
import {RealClock} from '../core/clock.js'
import {HostApprovalController} from '../core/approval.js'
import {MAX_CONCURRENT_WORK} from '../core/work-tools.js'
import {buildProductionRealtimeAssembly, type BuildProductionRealtimeAssemblyOptions} from './cascaded-realtime-assembly.js'
import {createRealtimeTelemetry} from '../realtime/telemetry.js'
import type {ApprovalView as ExecutorApprovalView} from '../core/approval-port.js'
import {buildIntegratedRealtimeAssembly, type IntegratedProviderRegistry} from './cascaded-realtime-assembly.js'

/**
 * Feishu notification bindings follow the published readiness in both directions. The first published value is only
 * a baseline — the restore/open path already synced that binding — so construction never syncs twice.
 */
export function notificationReadinessEdges(sync:()=>void):(ready:boolean)=>void{
  let previous:boolean|undefined
  return ready=>{const initial=previous===undefined;if(ready!==previous&&!initial)sync();previous=ready}
}

export async function buildProductionComposition({token, stop, ownership, onDiagnostic, remote = false, headless = false, createServer, integratedProviders, onKnowledge, onCoding, onUsage: publishUsage, environment: operatorEnvironment = process.env, deviceRuntimeEnabled = false}: {
  /** Receives the live coding resource so the desktop host can change the new-session default. */
  readonly onCoding?: (coding: {updateDefaultBackend?(backend: CodingBackendId): void}) => void
  /** Programmatic opt-in only; no device storage or imports when disabled. */
  readonly deviceRuntimeEnabled?: boolean
  readonly onUsage?: UsageReporter
  readonly token: string
  readonly stop: AbortController
  readonly ownership: DesktopConstructionOwnership
  readonly onDiagnostic: (line: string) => void
  readonly onKnowledge?: (knowledge: NonNullable<Awaited<ReturnType<typeof prepareKnowledge>>>) => void
  readonly remote?: boolean
  /** The desktop's settings without a desktop: no camera, no phone endpoint (shared-root `nearside-server`). */
  readonly headless?: boolean
  readonly environment?: NodeJS.ProcessEnv
  readonly integratedProviders?: IntegratedProviderRegistry
  readonly createServer?: (options: Parameters<NonNullable<DesktopRealtimeOptions['createServer']>>[0], media?: ClientMedia) => ReturnType<NonNullable<DesktopRealtimeOptions['createServer']>>
}) {
  const spaceModelConfigPath = operatorEnvironment.NOVA_SPACE_HOST_CONFIG ? resolve(operatorEnvironment.NOVA_SPACE_HOST_CONFIG) : undefined
  const environment = overlaySpaceModelRoutes(operatorEnvironment, spaceModelConfigPath)
  const baseSettings = loadSettings(environment, !remote)
  const spaceConfigPath=environment.NOVA_SPACE_HOST_CONFIG?resolve(environment.NOVA_SPACE_HOST_CONFIG):undefined
  const spaceConfig=spaceConfigPath?readHostSpaceConfig(spaceConfigPath):undefined
  const loadedSettings = spaceConfig?scopeHostSpaceSettings(baseSettings,spaceConfig):baseSettings
  const media = remote ? remoteClientMedia(loadedSettings) : undefined
  // Malformed provider configuration fails startup here; an unconfigured key only makes voice/text unavailable.
  for (const variable of missingStartupCredentials(loadedSettings, remote)) onDiagnostic(`[runtime-diagnostic] credential_missing variable=${variable}`)
  const usage=new UsageLedger(resolve(loadedSettings.blackboard_path.replace(/^~(?=\/)/u,homedir())+'.usage.sqlite'))
  ownership.own(()=>usage.close())
  const onUsage:UsageReporter=report=>{usage.add(report);reportUsage(publishUsage,report)}
  const configuredCapabilities=loadCapabilityRegistry({environment:remote||headless?{...environment,CAMERA_MODULE_ENABLED:'false'}:environment})
  const acceptanceCapabilities=acceptanceCapabilityRegistry(configuredCapabilities)
  const externalMcp = await prepareExternalMcp(withoutUncredentialedModules(acceptanceCapabilities, loadedSettings), stop.signal)
  const releaseExternal = ownership.own(() => externalMcp.close())
  const capabilities = externalMcp.capabilities
  // This entry owns the concrete Codex package; core gates injected adapters by their declared role.
  const codingSettings = capabilities.modules.coding.enabled ? loadedSettings : {
    ...loadedSettings, executors: loadedSettings.executors.filter(name => name !== 'codex'),
  }
  // A GUI executor whose model connection is not configured is left out; set-but-invalid values still fail below.
  const unconfiguredGui = unconfiguredGuiExecutors(codingSettings, environment)
  for (const variable of unconfiguredGui.missing) onDiagnostic(`[runtime-diagnostic] credential_missing variable=${variable}`)
  for (const name of unconfiguredGui.executors) onDiagnostic(`[runtime-diagnostic] executor_unavailable name=${name} code=credential_missing`)
  await validateUnconfiguredGuiExecutors(unconfiguredGui, environment)
  let settings: Settings = unconfiguredGui.executors.length === 0 ? codingSettings : {
    ...codingSettings, executors: codingSettings.executors.filter(name => !unconfiguredGui.executors.includes(name)),
  }
  for (const override of capabilities.overrides) onDiagnostic(`[capability-override] ${override}`)
  const knowledge = await prepareKnowledge(settings, capabilities, stop.signal,onUsage)
  if (knowledge !== undefined) {
    ownership.own(() => knowledge.close())
    onKnowledge?.(knowledge)
  }
  const clock = new RealClock()
  const telemetry = createRealtimeTelemetry(environment, {clock})
  ownership.own(() => telemetry.close())
  telemetry.record('pipeline.configuration', {
    pipeline: settings.pipeline_mode,
    provider: settings.pipeline_mode === 'cascaded' ? settings.cascade_llm_provider : settings.integrated_provider,
    model: settings.pipeline_mode === 'cascaded'
      ? resolveToleratingMissingCredentials(() => requireSelectedCascadedLlmConfig(settings)).value.config.model
      : settings.integrated_provider === 'stepfun' ? settings.stepfun_realtime_model
      : settings.integrated_provider === 'openai' ? settings.openai_realtime_model
      : settings.integrated_provider === 'gemini' ? settings.gemini_realtime_model : settings.qwen_realtime_model,
    asr: settings.cascade_asr_provider, tts: settings.cascade_tts_provider,
  })
  let publishExecutorApproval: (view: ExecutorApprovalView) => void = () => undefined
  const guiNames = settings.executors.filter(name => name === 'mobile' || name === 'computer' || name === 'browser')
  // Each supervised GUI executor runs one task at a time, so it adds one approval slot instead of taking Codex's.
  const sharedApproval = guiNames.length > 0
    ? new HostApprovalController({clock, idFactory: () => randomUUID(), capacity: MAX_CONCURRENT_WORK + guiNames.length}) : undefined
  let closeSharedApproval = () => { /* No shared resource when GUI executors are disabled. */ }
  if (sharedApproval !== undefined) {
    const unsubscribe = sharedApproval.observe(view => publishExecutorApproval(view))
    closeSharedApproval = () => { sharedApproval.invalidate('shutdown'); unsubscribe() }
    ownership.own(closeSharedApproval)
  }
  const mobile = !settings.executors.includes('mobile') ? undefined : await (async () => {
    const {MobileExecutor, loadMobileConfig} = await import('../executors/mobile.js')
    return new MobileExecutor(loadMobileConfig(environment), sharedApproval!)
  })()
  if (mobile !== undefined) ownership.own(() => mobile.close())
  const computer = !settings.executors.includes('computer') ? undefined : await (async () => {
    const {ComputerExecutor, loadComputerConfig} = await import('../executors/computer.js')
    return new ComputerExecutor(loadComputerConfig(environment), sharedApproval!)
  })()
  if (computer !== undefined) ownership.own(() => computer.close())
  const browser = !settings.executors.includes('browser') ? undefined : await (async () => {
    const {BrowserExecutor, loadBrowserConfig} = await import('../executors/browser.js')
    return new BrowserExecutor(loadBrowserConfig(environment), sharedApproval!)
  })()
  if (browser !== undefined) ownership.own(() => browser.close())
  const guiExecutors = [...(mobile === undefined ? [] : [mobile]),
    ...(computer === undefined ? [] : [computer]), ...(browser === undefined ? [] : [browser])]
  const codexOutcome = !capabilities.modules.coding.enabled || !settings.executors.includes('codex')
    ? null
    : await (async () => {
      const {createCodexAssemblyResource, createProductionCodexHost, resolveCodingHostConfig, prepareManagedCodexMcp,
        createAcpBackendRouting, loadWindowsGuardianFactoryFromResources, CodexHostConfigurationError} = await import('../executors/codex/host.js')
      // Only an absent Codex CLI (no CODEX_BIN path given) makes coding unavailable, not startup. An explicit CODEX_BIN
      // that cannot be used, a missing sandbox probe beside a present CLI, and workspace or native-host errors stay fatal.
      const cliMissing = (error: unknown): boolean => {
        if (!(error instanceof CodexHostConfigurationError) || error.code !== 'codex_host_unavailable') return false
        if (stripLikePython(settings.codex_bin) !== 'codex') return false
        onDiagnostic('[runtime-diagnostic] coding_unavailable code=codex_host_unavailable')
        return true
      }
      try {
        const sourceResourcesPath = environment.CODEX_RESOURCES_PATH
        const codexHost = createProductionCodexHost(settings, {
          ...(sourceResourcesPath === undefined ? {} : {resourcesPath: sourceResourcesPath}),
          onDiagnostic: code => onDiagnostic(`[runtime-diagnostic] ${code}`),
        })
        // Readiness follows the selected default backend: Codex is required only when it is the default.
        const codexConfig = resolveCodingHostConfig(settings, codexHost.catalog)
        if (codexConfig === null) return null
        const resourcesPath = sourceResourcesPath ?? (process as NodeJS.Process & {resourcesPath?: string}).resourcesPath
        const acpProcessFactory = process.platform === 'win32' && resourcesPath !== undefined
          ? loadWindowsGuardianFactoryFromResources({resourcesPath, platform: process.platform, arch: process.arch}) ?? undefined : undefined
        return await createCodexAssemblyResource({
          backends: createAcpBackendRouting({initialBackend: settings.coding_backend, environment, capabilities,
            ...(knowledge === undefined ? {} : {knowledgeEntries: knowledge.codexEntries}),
            approvalMode: settings.codex_approval_mode, workingInterval: codexConfig.workingInterval,
            ...(acpProcessFactory === undefined ? {} : {processFactory: acpProcessFactory})}),
          managedMcp: prepareManagedCodexMcp(capabilities, knowledge?.codexEntries),
          config: codexConfig,
          composition: 'realtime',
          ...(sharedApproval === undefined ? {} : {sharedApprovalController: sharedApproval}),
          transportFactory: codexHost.transportFactory,
          clock,
          idFactory: () => randomUUID().replaceAll('-', ''),
          onDiagnostic: code => {
            telemetry.record('executor.diagnostic', {code})
            onDiagnostic(code)
          },
          codexApprovalBroker: {
            publish: view => { publishExecutorApproval(view) },
          },
          ...(codexHost.projectHost === null ? {} : {projectHost: codexHost.projectHost}),
        })
      } catch (error) {
        if (cliMissing(error)) return 'unavailable' as const
        throw error
      }
    })()
  if (codexOutcome === 'unavailable') settings = {...settings, executors: settings.executors.filter(name => name !== 'codex')}
  const codexResource = codexOutcome === 'unavailable' ? null : codexOutcome
  const releaseCodex = codexResource === null ? undefined : ownership.own(() => codexResource.close())
  if (codexResource !== null) onCoding?.(codexResource)
  const conversationOwner:{host?:PersonalAgentHost}={}
  const camera = remote || headless ? null : selectDesktopCameraSource(environment)
  let playbackEpoch=0
  const nextPlaybackGeneration=()=>++playbackEpoch
  const composition = buildDesktopRealtimeComposition({
    token,
    stop,
    ...(createServer === undefined ? {} : {createServer: options => createServer(options, media)}),
    ...(remote ? {transportFailure: 'disconnect' as const} : {}),
    telemetry,
    progressBubbles: settings.progress_bubbles,
    ...(codexResource?.projectView === null || codexResource === null
      ? {}
      : {projectView: codexResource.projectView}),
    ...((sharedApproval ?? codexResource?.approvalController) == null
      ? {}
      : {approvalView: (sharedApproval ?? codexResource!.approvalController)!.view}),
    buildRealtime: (callbacks, transport) => {
      const frameSource = camera === null ? undefined : new ChromiumFrameSource({
        source: camera.source,
        transport,
        clock,
      })
      const realtimeOptions: BuildProductionRealtimeAssemblyOptions = {
        ...(spaceConfigPath?{spaceHostConfigPath:spaceConfigPath}:{}),
        // Space model routes read the same environment the operator passed, not the process default.
        spaceHostEnvironment: operatorEnvironment,
        // The desktop's ledger carries its Space whatever models are set up (F3).
        spaceLedger: true,
        speechEnvironment: environment,
        textOnly:!remote,
        nextPlaybackGeneration,
        blackboard: blackboardOptionsFromSettings(settings),
        settings,
        ...(onUsage === undefined ? {} : {onUsage}),
        capabilities,
        externalMcp,
        ...(knowledge === undefined ? {} : {knowledge}),
        telemetry,
        onDiagnostic,
        clock,
        ...(frameSource === undefined ? {} : {frameSource}),
        ...(codexResource === null ? {} : {codexResource}),
        ...(guiExecutors.length === 0 ? {} : {executors: guiExecutors, agentDescriptors: guiExecutors.map(executor => executor.descriptor),
          additionalAgentControllers: port => guiExecutors.map(executor => executor.controller(port)), executorApproval: sharedApproval!}),
        ...callbacks,
        ...(codexResource?.approvalController?{executorApproval:scopeApprovalController(codexResource.approvalController,view=>!view.work||!conversationOwner.host?.workConversation(view.work.work_id))}:{}),
      }
      const realtime = buildProductionRealtimeAssembly(realtimeOptions, integratedProviders === undefined ? {} : {
        integrated: options => buildIntegratedRealtimeAssembly(options, integratedProviders),
      })
      ownership.own(() => realtime.stop())
      releaseExternal()
      releaseCodex?.()
      return realtime
    },
  })
  if (knowledge !== undefined) {
    const host = composition.realtime.personalAgent
    let sourceRevision=0
    host.setSources(new LocalDirectorySources({
      path: host.path + '.sources.json', knowledge: knowledge.service,
      priorityWorkspace: async () => codexResource?.mode==='project'
        ? (await (codexResource.adapter as ProjectExecutorAdapter).activeCommittedWorkspace())?.canonical_path??null
        : null,
      processingGrant:(...args)=>composition.realtime.personalMemory?.processingGrant?.(...args),
      onProcessingConsent:async(ids,grant)=>{for(const id of ids)await composition.realtime.personalMemory?.setProcessingConsent?.(id,grant)},
      onChange: changed => changed ? host.sourceChanged({phase:'ready',revision:++sourceRevision}) : host.sourceProgressChanged(),
      onHideEvidenceMany: refs => host.invalidateEvidenceMany(refs),
      onInvalidateMany: async refs => {
        await host.invalidateEvidenceMany(refs)
        const memory = composition.realtime.personalMemory
        if (memory?.forgetSources) await memory.forgetSources(refs)
        else for (const ref of refs) await memory?.forgetSource?.(ref)
        await host.revalidate()
        await host.refreshMemory()
      },
      onInvalidate: async ref => {
        await host.invalidateEvidence(ref)
        await composition.realtime.personalMemory?.forgetSource?.(ref)
        await host.revalidate()
        await host.refreshMemory()
      },
    }))
  }
  const host = composition.realtime.personalAgent
  if (deviceRuntimeEnabled) {
    const {DeviceGateway} = await import('../device/gateway.js')
    const {DeviceLedger} = await import('../device/ledger.js')
    host.options.stopRevoker = new DeviceGateway(new DeviceLedger(host.path + '.device.json'))
    host.options.onDiagnostic = onDiagnostic
  }
  conversationOwner.host=host
  const projectAdapter=codexResource?.mode==='project'?codexResource.adapter as ProjectExecutorAdapter:undefined
  if(projectAdapter?.targetPort)host.setCodingTargets(projectAdapter.targetPort)
  host.setApprovalView(()=>codexResource?.approvalController?.view)
  if(codexResource?.approvalController)ownership.own(codexResource.approvalController.observe(()=>host.connectionChanged()))
  if(projectAdapter)ownership.own(projectAdapter.observeProjectView(view=>host.recordConfirmation('',view)))
  let presentationPaused=false
  ownership.own(host.subscribePresentation(async(mode,seen)=>{
    const broker=codexResource?.approvalController
    if(mode==='background'){broker?.hold('background');projectAdapter?.confirmationController.setBackground(true)}
    else if(!seen){broker?.release('background',{awaitPresentation:true});projectAdapter?.confirmationController.setBackground(false,{awaitPresentation:true})}
    else if(seen?.approval_id&&broker?.view.pending_approval_id===seen.approval_id)broker.release('background')
    if(mode!=='background'&&seen?.proposal_id&&!seen.conversation_id&&projectAdapter?.confirmationController.view.pending_confirmation_id===seen.proposal_id)projectAdapter.confirmationController.setBackground(false)
    if(!seen){const paused=mode==='background';if(paused||presentationPaused)await composition.realtime.service.playbackDisconnected({resumeDelivery:!paused});presentationPaused=paused}
  }))
  host.setConversationRuntime(conversationRuntimeFactory({...(guiExecutors.length ? {executors: guiExecutors, agentDescriptors: guiExecutors.map(executor => executor.descriptor), additionalAgentControllers: port => guiExecutors.map(executor => executor.controller(port)), executorApproval: sharedApproval!} : {}),settings:composition.realtime.core.settings,capabilities,externalMcp,telemetry,mediaStore:composition.realtime.core.mediaStore,
    ...(onUsage===undefined?{}:{onUsage}),
    ...(composition.realtime.core.frameSource?{frameSource:composition.realtime.core.frameSource}:{}),
    blackboard:blackboardOptionsFromSettings(settings),clock,gateway:composition.realtime.core.gateway,
    ...(knowledge?{knowledge}:{}),...(codexResource?{codexResource}:{}),onDiagnostic,
    host,memory:()=>composition.realtime.personalMemory,nextPlaybackGeneration,
    onExecutorProgress:(progress,result)=>composition.desktop.bridge.onExecutorProgress(progress,result),
    onAudioFrame:frame=>composition.audioBridge()?.onAudioFrame(frame),onAudioClear:(id,epoch)=>composition.audioBridge()?.onAudioClear(id,epoch),onAudioAlert:(id,epoch)=>composition.audioBridge()?.onAudioAlert(id,epoch),onAudioTerminal:(id,epoch)=>composition.audioBridge()?.onAudioTerminal(id,epoch),
  }),frame=>composition.publishPersonal(frame))
  host.setConnectors(new ComposioConnector({...(process.platform==='darwin'&&environment.CODEX_RESOURCES_PATH?{local:new MacCalendarClient(environment.CODEX_RESOURCES_PATH),mail:new MacMailClient(environment.CODEX_RESOURCES_PATH)}:{}),memory:()=>{const memory=composition.realtime.personalMemory;return memory instanceof SubstrateMemoryResource?memory:undefined},client:environment.COMPOSIO_API_KEY?new ComposioClient(environment.COMPOSIO_API_KEY):null,github:environment.NOVA_GITHUB_TOKEN?new GitHubClient(environment.NOVA_GITHUB_TOKEN):null,onChange:()=>{void host.connectionChanged()}}))
  const syncNotificationOnEdge=notificationReadinessEdges(()=>{void syncNotificationBinding().catch(()=>undefined)})
  // docs/specs/space-source-sync.md Phase 2: the phone's Feishu login (credentials log) and its chat choice (settings
  // log `feishu.chats`) let the computer that owns background work pull Feishu itself. Only with the credentials key.
  const credentialBridge=desktopCredentials()
  const syncedFeishu=credentialBridge?new FeishuSyncedCredential(host.path+'.feishu',credentialBridge.key):undefined
  // The phone's chat choice, the Space's Feishu switch and the estimate; the switch is read without a Space too.
  const syncedChats=new FeishuSpaceSettings(host.path+'.feishu')
  if(syncedFeishu)installCredentialSlot(FEISHU_CREDENTIAL_ID,syncedFeishu)
  host.setExtraSettings(syncedChats)
  // Organizing runs on the support lane (profile, sources); the estimate prices that model.
  const supportRoute=resolveModelRoute(settings,'support')
  const estimateFeishu=feishuOrganizeEstimator(supportRoute?.baseUrl??resolveSelectedModelConnection(settings)?.baseUrl,supportRoute?.model??settings.support_model)
  const feishu = new FeishuConnector({
    ...(syncedFeishu?{synced:()=>syncedFeishu.stored()!==null,pullsHere:()=>host.options.backgroundAllowed?.('all')!==false,
      // 17 §4: a Feishu refresh token works once, so the Space decides which device refreshes it.
      directRun:createFeishuDirectRunner({credential:syncedFeishu,refresh:()=>composition.realtime.claimCredentialRefresh(FEISHU_CREDENTIAL_ID)})}:{}),
    executable: environment.FEISHU_CLI_PATH ?? 'lark-cli',
    credentialRoot: join(host.path + '.feishu', 'credentials'),
    statePath: join(host.path + '.feishu', 'state.json'),
    policy:()=>syncedChats.policy(),
    estimate:estimateFeishu,
    onChange:snapshot=>{host.connectionChanged();
      // The device that reads tells the others what organizing would cost; settled or switched off, nothing.
      if(snapshot.estimate||!snapshot.sync?.enabled||snapshot.sync.organize)void syncedChats.write({[FEISHU_ESTIMATE_KEY]:snapshot.estimate??FEISHU_ESTIMATE_SETTLED}).catch(()=>undefined);syncNotificationOnEdge(snapshot.notification_ready===true);composition.realtime.setFeishuPulling(feishu.pullingSynced)},
    processingGrant:(...args)=>composition.realtime.personalMemory?.processingGrant?.(...args),
    get processingConsentTransition():FeishuOptions['processingConsentTransition']{
      const memory=composition.realtime.personalMemory;
      return memory?.feishuProcessingConsent?memory.feishuProcessingConsent.bind(memory):undefined;
    },
    ingestBatch: async (messages, signal) => {
      const memory = composition.realtime.personalMemory
      if (!(memory instanceof SubstrateMemoryResource)) throw Error('请先启用本地记忆')
      signal.throwIfAborted()
      const changed=await memory.ingestEvidenceBatch(messages.map(message => ({sourceId:message.source_id,locator:message.locator,text:message.raw_text,observedAt:message.observed_at,kind:'im',...(message.sender_id?{im:{sender_type:message.sender_type,sender_id:message.sender_id,account_id:message.account_id,provider:'feishu',message_id:message.message_id,chat_id:message.chat_id,recipient_id:message.recipient_id,sender_name:message.sender_name,...(message.chat_type?{chat_type:message.chat_type}:{}),...(message.recipient_name?{recipient_name:message.recipient_name}:{}),mention_ids:message.mention_ids,thread_id:message.thread_id,parent_id:message.parent_id,root_id:message.root_id,upper_message_id:message.upper_message_id,source_url:message.source_url,mention:message.mention,auto_capture:message.auto_capture}}:{}),...(message.processing_consent?{processingConsent:message.processing_consent}:{}),retentionUntil:message.retention_until,senderId:message.sender_id,accountId:message.account_id})))
      signal.throwIfAborted()
      if(changed)await host.sourceChanged()
    },
    deleteMessage: async (sourceId,locator) => {
      const memory=composition.realtime.personalMemory
      if(!(memory instanceof SubstrateMemoryResource))throw Error('memory_unavailable')
      await memory.invalidateMessage(sourceId,locator)
      await host.sourceChanged()
    },
    deleteSource: async ref => {
      const memory = composition.realtime.personalMemory
      if (!memory?.forgetSource) throw Error('memory_unavailable')
      await memory.forgetSource(ref)
      await host.revalidate()
      await host.refreshMemory()
    },
    onAction: async action => {
      // Card feedback is never an execution capability. 'open' only marks the item seen.
      const result = await host.command({type:'personal.command',request_id:'feishu:'+action.event_id,
        method:'feed.action',params:{id:action.proposal_id,action:action.action==='ignore'?'dismiss':action.action,
          ...(action.notification?{notification:action.notification}:{}),...(action.action==='snooze'?{snooze_until:new Date(Date.now()+60*60000).toISOString()}:{})}})
      if (!(result as {ok?:boolean}).ok) throw Error('feishu_action_rejected')
    },
  })
  host.notifications.register(feishuNotificationAdapter(feishu))
  // The login arrived, changed or went; or the phone chose other chats. Never awaited: Feishu never holds up startup.
  const adoptSyncedFeishu=()=>{
    if(!syncedFeishu)return
    const chats=syncedChats.value()
    // 12-13: a login without a chat choice means every chat, as on the phone: this computer finds them itself and
    // keeps finding new ones, so it never waits on the phone's first scan.
    const selection:FeishuSyncedSelection|null=syncedFeishu.stored()===null?null:chats??{chats:[],all_accessible:true,excluded:[]}
    void feishu.adoptSynced(selection).catch(()=>{ /* Pending; the connector's tick tries again. */ })
  }
  if(syncedFeishu)ownership.own(syncedFeishu.subscribe(adoptSyncedFeishu))
  // Any of the Space's Feishu settings changed: the chat choice is adopted again, the switch applied.
  ownership.own(syncedChats.subscribe(keys=>{
    if(keys.has(FEISHU_CHATS_KEY))adoptSyncedFeishu()
    if(keys.has(FEISHU_SYNC_KEY)){adoptSyncedFeishu();void feishu.policyChanged().catch(()=>undefined)}
  }))
  const syncNotificationBinding=async()=>{
    const binding=feishu.notificationBinding(host.options.userScope)
    if(binding)await host.notifications.bind(binding)
  }
  host.setFeishu({
    workReader:feishu.workReader,
    fetchWindow:(window,budgetMs,options)=>feishu.fetchWindow(window,budgetMs,options),
    chatNames:()=>feishu.chatNames(),
    snapshot:()=>feishu.snapshot(),
    restore:()=>feishu.restore(),
    command:async(method,params)=>{
      // Board feishu-scope-1213: the switch is the Space's, kept beside the connector; the change reaches the
      // connector (and the other devices) through the setting.
      if(method==='feishu.sync.configure'){
        const change=z.object({enabled:z.boolean().optional(),history_days:z.union([z.literal(0),z.literal(14),z.literal(30)]).optional(),organize:z.boolean().optional()}).strict().parse(params)
        await syncedChats.write({[FEISHU_SYNC_KEY]:{...syncedChats.policy(),...change}})
        await feishu.policyChanged().catch(()=>undefined)
        return feishu.snapshot()
      }
      const result=await feishu.command(method,z.record(z.string(),z.unknown()).parse(params));
      // Deleted history (the cancelled round has ended): nothing waits to be organized, and the other devices hear it.
      if(method==='feishu.delete')await syncedChats.write({[FEISHU_ESTIMATE_KEY]:FEISHU_ESTIMATE_SETTLED}).catch(()=>undefined)
      await syncNotificationBinding();return result},
    open:async()=>{await feishu.open();adoptSyncedFeishu();await syncNotificationBinding();await host.notifications.migrate()},
    close:async()=>{await feishu.close()},
  })
  ownership.own(() => composition.desktop.server.close())
  publishExecutorApproval = view => { if(view.work&&host.workConversation(view.work.work_id))return;composition.desktop.bridge.onExecutorApproval(view) }
  let phone: ReturnType<typeof composition.createPhone> | undefined
  let phoneQueue: Promise<unknown> = Promise.resolve()
  const closePhone = async () => { const endpoint=phone;phone=undefined;await endpoint?.server.close() }
  ownership.own(closePhone)
  stop.signal.addEventListener('abort',()=>{void phoneQueue.then(closePhone).catch(()=>{ /* shutdown close is best effort */ })},{once:true})
  const phoneControl = (method:string, params:unknown):Promise<unknown> => {
    const operation=phoneQueue.then(async()=>{
      if(process.platform!=='darwin'||remote||headless)throw Error('unsupported')
      if(method==='phone.start'){
        const input=z.object({port:z.number().int().min(1).max(65535),tokenFile:z.string().min(1)}).strict().parse(params)
        if(stop.signal.aborted)throw Error('stopped')
        if(!phone){
          const config=loadServerConfig({SERVER_PORT:String(input.port),SERVER_TOKEN_FILE:input.tokenFile})
          const media=remoteClientMedia(settings)
          const endpoint=composition.createPhone({token:config.token,createServer:serverOptions=>new ClientServer({...serverOptions,sharedWorkbench:true,prepareLegacyVoice:()=>composition.prepareLegacyPhoneVoice(),media,pairing:new ClientPairing(config.token,input.tokenFile+'.devices.json'),port:config.port})})
          try{await endpoint.server.start();phone=endpoint}catch(error){await endpoint.server.close();throw error}
        }
      }else{
        z.object({}).strict().parse(params)
        if(method==='phone.stop')await closePhone()
        else if(method!=='phone.status')throw Error('unavailable')
      }
      return {running:phone!==undefined}
    })
    phoneQueue=operation.catch(()=>{ /* the caller observes the failure through the returned operation */ })
    return operation
  }
  // A Space member's other devices see this desktop's monthly usage; a failure only leaves it out of their merged view.
  composition.realtime.usageSummary = () => usage.deviceUsage()
  return {
    ...composition,
    phoneControl,
    usage,
    memoryStatus: memoryStatus(loadedSettings),
    closeAuxiliary: async () => {
      try { await phoneQueue; await closePhone(); await Promise.all(guiExecutors.map(phone => phone.close())) } finally { closeSharedApproval(); telemetry.close(); await usage.close() }
    },
  }
}

/**
 * The credentials the selected text (desktop) or voice (remote) provider is missing. The same resolvers the assembly
 * uses run here first, so malformed configuration still fails startup; a missing key is only reported, and the
 * assembly answers with `voice_unavailable code=realtime_credential_missing` until it is configured.
 */
export function missingStartupCredentials(settings: Settings, remote: boolean): readonly string[] {
  const {missing} = resolveToleratingMissingCredentials(() => {
    if (!remote) requireSelectedCascadedLlmConfig(settings)
    else if (settings.pipeline_mode === 'integrated') requireIntegratedRealtime(settings)
    else requireSelectedCascadedRealtimeConfig(settings)
  })
  const blocking = remote ? describeMissingBlockingCredentials(settings).missing : []
  return [...new Set([...missing, ...blocking])]
}

/** GUI executors read one shared model connection; left unset, it is unconfigured rather than malformed. */
const GUI_MODEL_VARIABLES = ['EXECUTOR_BASE_URL', 'EXECUTOR_MODEL', 'EXECUTOR_MODEL_FAMILY', 'EXECUTOR_API_KEY'] as const

/** Stand-ins for the unset model-connection variables, so a left-out GUI executor's other settings are still validated. */
const GUI_MODEL_PLACEHOLDERS: Readonly<Record<typeof GUI_MODEL_VARIABLES[number], string>> = {
  EXECUTOR_BASE_URL: 'https://unconfigured.invalid/v1', EXECUTOR_MODEL: 'unconfigured', EXECUTOR_MODEL_FAMILY: 'qwen3-vl', EXECUTOR_API_KEY: 'unconfigured',
}

/** A GUI executor left out for a missing model connection still fails startup on any malformed value it was given. */
async function validateUnconfiguredGuiExecutors(unconfigured: ReturnType<typeof unconfiguredGuiExecutors>, environment: NodeJS.ProcessEnv): Promise<void> {
  if (unconfigured.executors.length === 0) return
  // Only values the user set are checked: a target that is not configured yet (no URL, no device) is as unconfigured as the key.
  const filled = {...environment, ...Object.fromEntries(unconfigured.missing.map(name => [name, GUI_MODEL_PLACEHOLDERS[name as typeof GUI_MODEL_VARIABLES[number]]])),
    ...(environment.BROWSER_URL?.trim() ? {} : {BROWSER_URL: 'https://example.com'}),
    ...(environment.MOBILE_DEVICE_ID?.trim() ? {} : {MOBILE_DEVICE_ID: 'unconfigured'})}
  for (const name of unconfigured.executors) {
    if (name === 'mobile') (await import('../executors/mobile.js')).loadMobileConfig(filled)
    else if (name === 'computer') (await import('../executors/computer.js')).loadComputerConfig(filled)
    else if (name === 'browser') (await import('../executors/browser.js')).loadBrowserConfig(filled)
  }
}

/** Selected GUI executors to leave out because their model connection is not configured, and the variables missing. */
export function unconfiguredGuiExecutors(settings: Settings, environment: NodeJS.ProcessEnv): {readonly executors: readonly string[]; readonly missing: readonly string[]} {
  const selected = settings.executors.filter(name => name === 'mobile' || name === 'computer' || name === 'browser')
  const missing = GUI_MODEL_VARIABLES.filter(name => !environment[name]?.trim())
  return selected.length === 0 || missing.length === 0 ? {executors: [], missing: []} : {executors: selected, missing}
}
