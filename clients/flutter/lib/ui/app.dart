import '../persona/persona.dart';
import '../persona/profile_remark.dart';
import '../space/space_root.dart';
import '../experience/persona.dart';
import '../experience/persona_sources.dart';
import '../experience/experience_session.dart';
import '../experience/experience_code_dialog.dart';
import '../generic/shared_ideas.dart';
import 'shared_idea_suggestions.dart';
import '../space/space_leave.dart';
import '../space/space_storage.dart';
import 'dart:convert';
import 'dart:io';
import '../memory/local_memory_store.dart';
import '../personal/local_life.dart';
import '../connectors/feishu/host.dart';
import '../context/profile_agent.dart';
import '../context/profile_acceptance_diagnostics.dart';
import '../context/profile_generation_coordinator.dart';
import '../context/profile_repository.dart';
import '../context/profile_tool.dart';
import '../context/source_store.dart';
import '../context/secure_persistence.dart';
import 'feishu_direct_page.dart';
import 'local_profile_results.dart';
import 'local_schedules_page.dart';
import '../agent_core/scheduled_agent_runner.dart';
import '../agent_core/schedule_wake.dart';
import '../call/call_answering.dart';
import '../call/call_controller.dart';
import 'calls_page.dart';
import '../call/call_platform.dart';
import '../call/call_records.dart';
import '../call/call_sheet.dart';
import '../call/number_lookup.dart';
import '../voice/audio_owner.dart';
import '../voice/speech_player.dart';
import '../voice/voice_companion.dart';
import '../voice/phone_task_pet.dart';
import 'tool_step.dart';
import '../voice/phone_voice_session.dart';
import '../voice/phone_voice_panel.dart';
import '../voice/voice_delegate.dart';
import '../voice/voice_settings.dart';
import '../voice/voice_settings_sheet.dart';
import '../voice/voice_provider_factory.dart';
import '../agent/native_chat_task.dart';
import '../agent/phone_channel.dart';
import '../agent/phone_run.dart';
import 'phone_control_page.dart';
import 'virtual_screen_pip.dart';
import '../agent_core/agent_workspace.dart';
import '../agent_core/workspace_shell.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'conversation_home.dart';
import 'timeline_page.dart';
import '../agent_core/model_client.dart';
import '../personal/diary_material.dart';
import '../personal/local_diary.dart';
import 'diary_page.dart';
import '../personal/commands.dart';
import 'my_overview.dart';
import 'profile/profile_page.dart';
import 'profile/profile_view.dart';
import 'goals_page.dart';
import 'home_tab_bar.dart';
import 'permission_primer.dart';
import 'local_tasks.dart';
import '../agent_core/model_settings.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_audio/channel_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/preferences.dart';
import '../personal/personal_store.dart';
import 'package:nova_audio/nova_audio.dart';
import 'devices_page.dart';
import 'local_dialog.dart';
import 'workbench_page.dart';
import 'components.dart';
import 'connectors_page.dart';
import 'settings_sheet.dart';
import 'settings_page.dart';
import 'home_header.dart';
import 'nova_drawer.dart';
import 'pet_avatar.dart';
import 'provider_credentials_sheet.dart';
import 'theme.dart';
import 'local_workspace.dart';
import '../agent/local_agent.dart';
import '../personal/life_host.dart';
import '../agent_core/agent_core_host.dart';
import '../agent_core/background_execution.dart';
import '../agent_core/ios_model_client.dart';
import '../agent_core/model_activity.dart';
import '../context/evidence_source.dart';
import '../context/local_evidence_sources.dart';
import '../agent_core/tool_registry.dart';
import '../agent_core/tool_owner.dart';
import '../agent_core/web_fetch.dart';
import '../browser/browser_overlay.dart';
import '../browser/browser_session.dart';
import '../browser/channel_browser_port.dart';
import 'browser_logins_page.dart';
import 'mcp_page.dart';
import 'quick_entry_page.dart';
import '../conversation/share_inbox.dart';
import '../mcp/mcp_hub.dart';
import '../agent_core/provider_credentials.dart';
import 'package:path_provider/path_provider.dart';
import '../conversation/local_chat_panel.dart';
import '../conversation/local_conversation_store.dart';
import 'task_notifications.dart';

export 'home_tab_bar.dart' show BottomAppBarTabs;

/// The real reason a saved profile/timeline cannot be shown right now.
///
/// The shell computes this once per build so every empty state names the same
/// cause; [connect] tells the UI whether opening Connectors can help.
({String hint, bool connect}) profileEmptyHint({
  required bool restored,
  required bool configured,
  required bool authorized,
  required bool syncing,
  required String language,
}) {
  final zh = language == 'zh';
  if (!restored) {
    return (hint: zh ? '正在读取本机资料…' : 'Opening local data…', connect: false);
  }
  if (!configured) {
    return (
      hint: zh
          ? '打开连接器并连接数据源，之后会自动整理到这里。'
          : 'Connect a source in Connectors and your updates will appear here.',
      connect: true,
    );
  }
  if (!authorized) {
    return (
      hint: zh
          ? '数据源授权已失效，重新连接后会自动整理。'
          : 'A connected source expired. Reconnect to resume organizing.',
      connect: true,
    );
  }
  if (syncing) {
    return (
      hint: zh
          ? '正在同步数据，完成后会自动整理。'
          : 'Syncing data; updates will appear when it finishes.',
      connect: false,
    );
  }
  return (
    hint: zh
        ? '还没有可显示的近况。资料按 Space 隔离，其他 Space 的记录不会出现在这里。'
        : 'No updates available yet. Data is per-Space; records from other Spaces are not shown here.',
    connect: false,
  );
}

class NovaApp extends StatelessWidget {
  const NovaApp({
    super.key,
    this.audio,
    this.requestMicrophone,
    this.preferences,
    this.lifeHost,
    this.agentCore,
    this.phoneChannel,
  });
  final AudioPort? audio;
  final Future<bool> Function()? requestMicrophone;
  final Preferences? preferences;
  final LifeHost? lifeHost;
  final AgentCoreHost? agentCore;

  /// Android phone control; tests substitute a fake. Null uses the platform
  /// bridge on Android and nothing elsewhere.
  final PhoneChannel? phoneChannel;
  static final _sharedIdeas = SharedIdeas();
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: novaTheme(),
    darkTheme: novaTheme(Brightness.dark),
    builder: (context, child) => NovaBrightness(
      child: SharedIdeasScope(
        notifier: _sharedIdeas,
        // A Builder so the background re-reads the palette when it flips.
        child: Builder(
          builder: (_) =>
              DecoratedBox(decoration: novaBackground, child: child),
        ),
      ),
    ),
    home:
        (audio != null ||
            requestMicrophone != null ||
            preferences != null ||
            lifeHost != null ||
            agentCore != null)
        ? _WorkbenchShell(
            audio: audio,
            requestMicrophone: requestMicrophone,
            preferences: preferences,
            lifeHost: lifeHost,
            agentCore: agentCore,
            phoneChannel: phoneChannel,
          )
        : SpaceRoot(
            // Null in production: each Client Space screen opens its own
            // native audio port, since one ChannelAudio owns the channel.
            audio: audio,
            requestMicrophone: requestMicrophone,
            standalonePageBuilder: (space, onSwitch) => _WorkbenchShell(
              space: space,
              onSwitchSpace: onSwitch,
              phoneChannel: phoneChannel,
            ),
          ),
  );
}

class _WorkbenchShell extends StatefulWidget {
  const _WorkbenchShell({
    this.space,
    this.onSwitchSpace,
    this.audio,
    this.requestMicrophone,
    this.preferences,
    this.lifeHost,
    this.agentCore,
    this.phoneChannel,
  });
  final PhoneChannel? phoneChannel;
  final SpaceRecord? space;
  final VoidCallback? onSwitchSpace;
  final AudioPort? audio;
  final Future<bool> Function()? requestMicrophone;
  final Preferences? preferences;
  final LifeHost? lifeHost;
  final AgentCoreHost? agentCore;
  @override
  State<_WorkbenchShell> createState() => _WorkbenchShellState();
}

class _WorkbenchShellState extends State<_WorkbenchShell> {
  bool get _experience => widget.space?.personaId != null;

  /// The persona the user edits here; an experience brings its own.
  PersonaStore? get _ownPersona => _experience ? null : PersonaStore.shared;

  /// What the copy calls the assistant.
  String get _assistantName =>
      _ownPersona?.persona.name ?? defaultAssistantName;

  void _personaChanged() {
    if (mounted) setState(() {});
  }

  final _experienceSession = ExperienceSession();
  SpaceLeave? _spaceLeave;
  bool get _canUseExperience => widget.space?.mode == SpaceMode.standalone;
  ExperiencePersonaSources? _personaSources;
  PersonaSnapshotPersistence? _personaSnapshotFile;
  bool _personaRefreshing = false;
  String _personaContext = '';
  late final AudioPort audio;
  late final Future<bool> Function() requestMicrophone;
  final emptyStore = PersonalStore(send: (_) => false);
  String language = 'en';
  bool showProcess = true;
  String? startupError;
  Preferences? preferences;
  late final LifeHost lifeHost;
  final audioOwner = AudioOwner();
  late final OwnedAudioPort phoneAudio;

  /// Voice preview in the settings sheet.
  SpeechPlayer? _speechPlayer;
  SpeechPlayer get speechPlayer => _speechPlayer ??= SpeechPlayer(
    audio: audio,
    owner: audioOwner,
    readConfiguration: voiceSettings.readForSpeech,
  );
  PhoneVoiceSession? phoneVoice;
  CallController? callController;
  CallRecordStore? callRecords;
  bool _callSheetOpen = false, _resumeVoiceAfterCall = false;
  VoiceDelegateBridge? voiceDelegates;
  (bool, bool, bool)? _voiceUiState;
  final voiceSettings = VoiceSettings();
  bool _phoneVoiceShown = false, _phoneVoiceExpanded = false;
  bool _phoneVoiceStarting = false;
  bool _phoneVoiceWasActive = false, _phoneVoiceWasConnecting = false;
  String? _phoneVoiceStartError, _reportedCleanupError;
  final localConversation = GlobalKey<LocalChatPanelState>();
  PhoneChannel? phoneChannel;
  PhoneRunTracker? phoneRun;
  NativeChatTaskRunner? nativeTasks;

  /// The agent's own browser; only where a native WebView host exists.
  BrowserSession? browser;

  /// One companion for the call and the phone-task pet: the native channel has
  /// a single callback handler.
  NativeVoiceCompanion? _companion;
  PhoneTaskPet? _taskPet;
  PetAvatarStore? _petAvatarStore;
  HomeTab _tab = HomeTab.chat;
  GoalsSection _goalsSection = GoalsSection.goals;
  AgentCoreHost? agentCore;
  TaskOutcomeNotifier? _taskNotifier;
  LocalMemoryStore? _localMemory;
  bool _agentCoreOpening = false;
  FeishuHost? feishu;
  int _profileRevision = 0;
  (int, String, bool)? _profileUiState;
  ProfileAgent? profileAgent;
  ProfileAcceptanceDiagnostics? _profileDiagnostics;
  ProfileGenerationCoordinator? profileGeneration;
  final _profileChanges = ValueNotifier<int>(0);
  Future<void>? _profileOpening;
  ScheduledAgentRunner? localSchedules;
  String? taskChatId;
  bool _taskOpen = false, _creatingChat = false;
  String? get chatId => agentCore == null
      ? null
      : (_tab == HomeTab.tasks && _taskOpen
            ? taskChatId
            : ConversationStore.mainId);
  int _modelRevision = 0;

  /// Remote lookups for the local agent; keyed by the device-wide Bailian key.
  late final McpHub _mcp = McpHub(
    directory: () async =>
        Directory('${(await getApplicationSupportDirectory()).path}/mcp'),
    bailianKey: () async =>
        (await ProviderCredentials().resolve(McpHub.bailianEndpoint))?.key,
  );

  /// The Bailian key the remote lookups last loaded with: a key saved from
  /// any screen (models, voice, settings) reconnects search and maps.
  StreamSubscription<void>? _credentialChanges;
  String? _mcpKey;
  Future<void> _mcpKeyChanged() async {
    final key = (await ProviderCredentials().resolve(
      McpHub.bailianEndpoint,
    ))?.key;
    if (!mounted || key == _mcpKey) return;
    _mcpKey = key;
    await _mcp.reload();
  }

  late final _resumed = _ResumeObserver(() {
    unawaited(_takeShared());
    unawaited(_takeOpenedTask());
    // Setup may have been finished in system settings meanwhile.
    unawaited(callController?.refreshStanding());
  });
  bool _takingShared = false;

  /// More was shared than one message: the next goes once this one is sent.
  bool _moreShared = false;

  /// The "comes in once sent" note is shown once per wait.
  bool _sharedWaitShown = false;

  /// A task notification the user tapped opens that task.
  Future<void> _takeOpenedTask() async {
    // The tap is kept natively until there is a chat to open it in.
    if (agentCore == null) return;
    final id = await ScheduleWake.takeOpened();
    final host = agentCore;
    if (id == null || !mounted || host == null) return;
    if (id == ConversationStore.mainId) {
      setState(() => _tab = HomeTab.chat);
      return;
    }
    if (!host.store.conversations.any((c) => c['id'] == id)) return;
    setState(() {
      taskChatId = id;
      _taskOpen = true;
      _tab = HomeTab.tasks;
    });
  }

  /// Moves what was shared to Nova from outside the app into the main chat.
  /// An item leaves the native inbox only once the chat has it.
  Future<void> _takeShared() async {
    final workspace = agentCore?.tools?.registry.workspace;
    if (_takingShared || !mounted || workspace == null) return;
    _takingShared = true;
    try {
      const inbox = ShareInbox();
      final items = await inbox.list();
      _moreShared = false;
      for (final item in items) {
        if (!mounted) return;
        if (_tab != HomeTab.chat) setState(() => _tab = HomeTab.chat);
        await WidgetsBinding.instance.endOfFrame;
        final panel = localConversation.currentState;
        if (panel == null ||
            panel.widget.conversationId != ConversationStore.mainId) {
          return;
        }
        // A draft of the user's own is never replaced, and nothing is copied
        // into the workspace for a share that cannot be taken now.
        if (!panel.canAcceptShared) {
          if (!mounted) return;
          // Tried again when the chat next settles, e.g. once this draft is sent.
          _moreShared = true;
          if (_sharedWaitShown) return;
          _sharedWaitShown = true;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                _t(
                  '有分享给 Nova 的内容，发完当前输入后再回来就会放进来',
                  'Something was shared to Nova; it comes in once what you are typing is sent',
                ),
              ),
            ),
          );
          return;
        }
        final files = await importSharedFiles(item, workspace);
        if (!await panel.acceptShared(item.message(language), files)) return;
        await inbox.remove(item.id);
        _sharedWaitShown = false;
        // One message at a time: the next follows once this one is sent.
        _moreShared = items.length > 1;
        return;
      }
    } finally {
      _takingShared = false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(_resumed);
    ScheduleWake.onOpened(() => unawaited(_takeOpenedTask()));
    unawaited(_mcp.reload());
    unawaited(
      ProviderCredentials()
          .resolve(McpHub.bailianEndpoint)
          .then((c) => _mcpKey = c?.key, onError: (Object _) => null),
    );
    _credentialChanges = ProviderCredentials.changes.listen(
      (_) => unawaited(_mcpKeyChanged().catchError((Object _) {})),
    );
    _spaceLeave = SpaceLeaveScope.read(context)?..add(_leaveLoss);
    SpaceStorage.runScoped(SpaceStorage.active, _initialize);
  }

  void _initialize() {
    phoneChannel =
        widget.phoneChannel ??
        (nativePhoneBridgeAvailable ? const NativePhoneChannel() : null);
    phoneRun = phoneChannel == null
        ? null
        : (PhoneRunTracker(phoneChannel!)..start());
    if (!kIsWeb && (Platform.isIOS || Platform.isAndroid)) {
      browser = BrowserSession(port: ChannelBrowserPort())
        ..onUserStop = _stopBrowserTurn;
    }
    lifeHost = widget.lifeHost ?? LifeHost();
    lifeHost.addListener(_lifeChanged);
    PersonaStore.shared.addListener(_personaChanged);
    unawaited(lifeHost.open().catchError((Object _) {}));
    final nativeAudio = ChannelAudio();
    audio = widget.audio ?? nativeAudio;
    requestMicrophone =
        widget.requestMicrophone ?? nativeAudio.requestMicrophone;
    phoneAudio = OwnedAudioPort(audio, audioOwner);
    if (nativePhoneBridgeAvailable &&
        defaultTargetPlatform == TargetPlatform.android) {
      // Text only, encrypted on this phone; never recordings.
      final records = callRecords = CallRecordStore(
        SecureContextPersistence('nova.call.records.v1'),
      );
      callController = CallController(
        platform: ChannelCallPlatform(),
        records: records,
        language: () => language,
        present: _presentCall,
        voiceReady: () async => await voiceSettings.read() != null,
        openVoiceSettings: () async {
          if (mounted) {
            await showVoiceSettings(context, voiceSettings, language: language);
          }
        },
        createProvider: () async {
          final config = await voiceSettings.read();
          return config == null ? null : createVoiceProvider(config);
        },
        loadMonitor: () async {
          final saved =
              preferences ?? Preferences(await SharedPreferences.getInstance());
          return CallMonitorMode.parse(saved.callMonitor);
        },
        saveMonitor: (mode) async {
          final saved =
              preferences ?? Preferences(await SharedPreferences.getInstance());
          await saved.saveCallMonitor(mode.wire);
        },
        loadAnswering: () async {
          final saved =
              preferences ?? Preferences(await SharedPreferences.getInstance());
          final raw = saved.callAnswering;
          if (raw == null) return const CallAnsweringConfig();
          try {
            return CallAnsweringConfig.fromJson(jsonDecode(raw));
          } catch (_) {
            return const CallAnsweringConfig();
          }
        },
        saveAnswering: (config) async {
          final saved =
              preferences ?? Preferences(await SharedPreferences.getInstance());
          await saved.saveCallAnswering(jsonEncode(config.toJson()));
        },
        deliverMessage: _deliverCallMessage,
        // The carrier call and a live voice chat cannot share the audio path.
        beforeCall: () async {
          final voice = phoneVoice;
          _resumeVoiceAfterCall =
              voice != null && (voice.active || voice.connecting);
          if (_resumeVoiceAfterCall) await voice!.stop();
        },
        afterCall: (_) async {
          if (_resumeVoiceAfterCall && mounted) await _startPhoneVoice();
          _resumeVoiceAfterCall = false;
        },
      );
      unawaited(callController!.start());
    }
    if (audio is ChannelAudio) _companion = NativeVoiceCompanion();
    final companion = _companion;
    if (phoneRun != null && companion != null && nativePhoneBridgeAvailable) {
      _taskPet = PhoneTaskPet(
        tracker: phoneRun!,
        companion: companion,
        actions: companion.actions,
        onStop: _stopPhoneRun,
        onOpen: _openFromTaskPet,
        onOverlayPermissionNeeded: _overlayPermissionHint,
        agentActivity: _agentActivity,
        onStopAgent: _stopAgentActivity,
        onStopCoverChanged: (taskId, covered) => unawaited(
          phoneChannel!
              .setStopCovered(taskId, covered)
              .catchError((Object _) {}),
        ),
      )..start(avatar: petAvatarStore);
    }
    language =
        WidgetsBinding.instance.platformDispatcher.locale.languageCode == 'zh'
        ? 'zh'
        : 'en';
    unawaited(_openAgentCore());
    unawaited((feishu ??= FeishuHost()).open().catchError((Object _) {}));
    if (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_prepareStartupPermissions());
      });
    }
  }

  Future<void> _restorePreferences() async {
    final saved =
        widget.preferences ??
        Preferences(await SharedPreferences.getInstance());
    if (mounted) {
      setState(() {
        preferences = saved;
        language = saved.language(language);
        showProcess = saved.showProcess;
      });
    }
    await saved.retireRuntimeConnection();
  }

  Future<void> _prepareStartupPermissions() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!mounted) return;
      final firstLaunch =
          preferences.getBool('notifications_requested_v1') != true;
      if (firstLaunch &&
          defaultTargetPlatform == TargetPlatform.iOS &&
          preferences.getBool('permission_primer_v1') != true) {
        // Read the saved language here: _restorePreferences may still be
        // loading it.
        await showPermissionPrimer(
          context,
          Preferences(preferences).language(language),
        );
        // Only an answered primer counts; quitting mid-way shows it again.
        if (!mounted) return;
        await preferences.setBool('permission_primer_v1', true);
      }
      if (firstLaunch) {
        await ScheduleWake.requestNotifications();
        await preferences.setBool('notifications_requested_v1', true);
      }
    } catch (_) {
      // A native channel failure can be retried on the next app launch.
    }
    if (mounted && defaultTargetPlatform == TargetPlatform.iOS) {
      await const NativeLocalAgent()
          .call('preparePermissions')
          .catchError((Object _) => null);
    }
  }

  /// Standalone Space chat owns local execution.
  Future<void> _openAgentCore() async {
    if (_agentCoreOpening || agentCore != null) return;
    _agentCoreOpening = true;
    LocalMemoryStore? localMemory;
    var memoryAdopted = false;
    Object? startupFailure;
    try {
      await _restorePreferences();
      if (!mounted) return;
      final spaceMode = SpaceStorage.scope?.mode;
      if (spaceMode == SpaceMode.standalone) {
        final directory = await SpaceStorage.directory();
        localMemory = LocalMemoryStore(
          FileLifePersistence(File('${directory.path}/local_memory.json')),
        );
        await localMemory.open();
        if (!mounted) return;
      }
      if (widget.space?.personaId case final persona?) {
        final sources = await ExperiencePersonaSources.load(persona);
        final storage = PersonaSnapshotPersistence(
          File(
            '${(await SpaceStorage.directory(space: widget.space)).path}/experience-profile-v1.json',
          ),
          isCurrent: () => mounted && lifeHost.publication.canPublish,
        );
        await sources.restoreSnapshot(storage);
        if (!mounted) {
          sources.snapshot.dispose();
          return;
        }
        _personaSources = sources;
        _personaSnapshotFile = storage;
        if (localMemory?.available == true) {
          await sources.seedMemory(localMemory!);
        }
        await lifeHost.open();
        if (!mounted) return;
        if (lifeHost.repo case final repository?) {
          await ExperiencePersona.seedInto(
            repository,
            persona,
            widget.space!.experienceSeededAt!,
          );
        }
        _personaContext = await ExperiencePersona.context(
          persona,
          widget.space!.experienceSeededAt,
        );
        if (!mounted) return;
      }
      final nativeTasks = this.nativeTasks = NativeChatTaskRunner();
      final iosTasks = defaultTargetPlatform == TargetPlatform.iOS
          ? nativeTasks
          : null;
      final workspace =
          !AgentWorkspace.supportsPlatform(defaultTargetPlatform) ||
              widget.agentCore != null
          ? null
          : await AgentWorkspace.open();
      // Android phone tasks, shared by persona and personal Spaces.
      final listDeviceApps = iosTasks != null
          ? null
          : () async => {'apps': await const NativeLocalAgent().call('apps')};
      final readDeviceTasks = iosTasks != null
          ? null
          : () async => await const NativeLocalAgent().call('tasks') as List;
      final requestDeviceTask = iosTasks != null
          ? null
          : (Map<String, dynamic> input, String id) async {
              try {
                return await nativeTasks.run(input, id);
              } finally {
                phoneRun?.markEnded(id);
              }
            };
      final host =
          widget.agentCore ??
          await AgentCoreHost.open(
            experienceModel: _canUseExperience
                ? _experienceSession.model
                : null,
            experiencePersona: _experience,
            profileAccessChanged: _profileAccessChanged,
            additionalContext: (model) async {
              if (_experience) return _personaContext;
              return personaContext(PersonaStore.shared.persona) ?? '';
            },
            backgroundExecution: iosTasks == null
                ? null
                : BackgroundExecution(),
            // Replies to the user count as activity, so the profile and
            // timeline work waits instead of competing with them.
            clientFactory: () => ModelActivity.track(
              iosTasks == null ? ModelClient() : IosModelClient(),
            ),
            registry: _experience
                ? ToolRegistry(
                    spaceMode: spaceMode,
                    localMemory: localMemory,
                    snapshot: lifeHost.snapshot,
                    mutate: lifeHost.mutate,
                    hasConflict: () => lifeHost.hasConflict,
                    fetch: (_) => throw StateError('tool_not_allowed'),
                    workspace: workspace,
                    readEvidence: (args) async => _personaSources!.read(args),
                    // The persona's own snapshot, never the owner's profile.
                    readProfile: (args, _) async => readPersonaProfileForModel(
                      _personaSources?.snapshot.value,
                      args,
                    ),
                    runChatTask: iosTasks?.run,
                    cancelChatTask: nativeTasks.cancel,
                    deviceReadiness: _phoneReadiness,
                    listDeviceApps: listDeviceApps,
                    readDeviceTasks: readDeviceTasks,
                    requestDeviceTask: requestDeviceTask,
                    allowedNames: experiencePersonaToolNames,
                  )
                : ToolRegistry(
                    spaceMode: spaceMode,
                    localMemory: localMemory,
                    snapshot: lifeHost.snapshot,
                    mutate: lifeHost.mutate,
                    hasConflict: () => lifeHost.hasConflict,
                    fetch: SafeWebFetch().fetch,
                    readProfile: _readProfileForModel,
                    automaticExecution: true,
                    external: [_mcp],
                    browser: browser == null
                        ? null
                        : (tool, args, utterance, turnId) => browser!.run(
                            tool,
                            args,
                            userUtterance: utterance,
                            turnId: turnId,
                          ),
                    cancelBrowser: browser?.stop,
                    workspace: workspace,
                    shell: workspace == null ? null : WorkspaceShell(workspace),
                    queryNative: iosTasks == null
                        ? null
                        : (input) async => Map<String, dynamic>.from(
                            await const NativeLocalAgent().call('query', input)
                                as Map,
                          ),
                    runChatTask: iosTasks?.run,
                    cancelChatTask: nativeTasks.cancel,
                    deviceReadiness: _phoneReadiness,
                    listDeviceApps: listDeviceApps,
                    readDeviceTasks: readDeviceTasks,
                    requestDeviceTask: requestDeviceTask,
                    placeCall: callController?.request,
                    findNumber:
                        callController == null || requestDeviceTask == null
                        ? null
                        : NumberLookup(
                            listApps: listDeviceApps!,
                            runTask: requestDeviceTask,
                            validate: callController!.platform.validate,
                          ).find,
                  ),
          );
      host.deviceHeldByOther ??= () =>
          nativeTasks.activeOwner != null &&
          ToolOwner.lane(nativeTasks.activeOwner!) == ToolOwner.voice;
      await host.store.ensureMain();
      if (!mounted) {
        if (widget.agentCore == null) host.dispose();
        return;
      }
      final call = PhoneVoiceSession(
        spaceMode: spaceMode,
        localMemory: localMemory,
        audio: phoneAudio,
        companion: _companion,
        requestMicrophone: requestMicrophone,
        store: host.store,
      )..addListener(_phoneVoiceChanged);
      setState(() {
        agentCore = host..addListener(_agentChanged);
        // Something shared while the app was closed is waiting for the chat.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_takeShared());
          unawaited(_takeOpenedTask());
        });
        _taskNotifier = TaskOutcomeNotifier(
          host,
          onForeground: _showTaskNotice,
          language: () => language,
        );
        phoneVoice = call;
        _localMemory = localMemory;
        memoryAdopted = true;
        phoneVoice!.onRestorePresentation = () async {
          final call = phoneVoice;
          if (!mounted || call?.active != true) return false;
          _expandPhoneVoice();
          await WidgetsBinding.instance.endOfFrame;
          return mounted &&
              identical(phoneVoice, call) &&
              call!.active &&
              _phoneVoiceExpanded;
        };
      });
      unawaited(_flushCallMessages(host));
      unawaited(_openLocalSchedules(host));
      if (spaceMode == SpaceMode.standalone && !_experience) {
        // Optional: an unreadable diary file leaves everything else working.
        unawaited(_openDiary(host, localMemory).catchError((Object _) {}));
      }
      unawaited(_openProfileGeneration().catchError((Object _) {}));
      // Open a separate durable context for the voice worker. Failure leaves
      // plain voice available and never substitutes an in-memory task journal.
      try {
        final bridge = await VoiceDelegateBridge.open(host);
        if (!mounted) {
          bridge.dispose();
          return;
        }
        setState(() {
          voiceDelegates = bridge
            ..addListener(_voiceChanged)
            ..addListener(_agentChanged);
          phoneVoice?.attachDelegates(bridge);
        });
      } catch (_) {
        /* Delegation remains unavailable until durable storage opens. */
      }
    } catch (error) {
      startupFailure = error;
    } finally {
      // The attempt keeps ownership until all required startup work succeeds.
      // Retire it before exposing Retry, including when the shell unmounts.
      if (!memoryAdopted) {
        await localMemory?.close();
        if (identical(_localMemory, localMemory)) _localMemory = null;
      }
      _agentCoreOpening = false;
    }
    if (startupFailure != null && mounted) {
      setState(
        () => startupError = _t(
          '对话没打开，再试一次？',
          'The chat didn’t open. Try again?',
        ),
      );
    }
  }

  /// A failed start stays retryable instead of caching its error forever.
  Future<void> _openProfileGeneration() async {
    if (_experience) return;
    final opening = _profileOpening;
    if (opening != null) return opening;
    final result = _startProfileGeneration();
    _profileOpening = result;
    try {
      await result;
    } catch (_) {
      if (identical(_profileOpening, result)) _profileOpening = null;
      rethrow;
    }
  }

  Future<void> _startProfileGeneration() async {
    await lifeHost.open();
    final connector = feishu ??= FeishuHost();
    await connector.open();
    final models = agentCore?.settings;
    if (!mounted || models == null) return;
    _registerEvidenceSources();
    final profile = ProfileAgent(
      connector,
      lifeHost.publication,
      models,
      language: language,
      // On iOS the native transfer keeps a request alive when the app
      // leaves the foreground, and the lease lets the round finish.
      clientFactory: defaultTargetPlatform == TargetPlatform.iOS
          ? ({
              required timeout,
              required collectUsage,
              required disableThinking,
              required jsonObject,
            }) => IosModelClient(
              timeout: timeout,
              collectUsage: collectUsage,
              disableThinking: disableThinking,
              jsonObject: jsonObject,
            )
          : null,
      execution: defaultTargetPlatform == TargetPlatform.iOS
          ? BackgroundExecution()
          : null,
      yieldTo: () => ModelActivity.busy,
    );
    final generation = ProfileGenerationCoordinator(
      pauseAfterRound: const bool.fromEnvironment(
        'NOVA_PROFILE_PAUSE_AFTER_ROUND',
      ),
      persistence: SecureContextPersistence(
        'nova.profile.automatic.v1${ProfileAgent.budgetId.isEmpty ? '' : '.${ProfileAgent.budgetId}'}',
      ),
      inspect: profile.inspectGeneration,
      generate: ({required savedObservationsOnly, required maxNewBatches}) =>
          profile.run(
            savedObservationsOnly: savedObservationsOnly,
            maxNewBatches: maxNewBatches,
          ),
      cancel: profile.cancel,
      failureCode: profileRunErrorCode,
      processedRecords: () =>
          profile.lastCoverage['validated_observation_records'] ?? 0,
      inputs: [connector, lifeHost.publication],
      progress: profile,
      onExplicitRetry: profile.requestCompaction,
      yieldTo: () => ModelActivity.busy,
    );
    final diagnostics = await ProfileAcceptanceDiagnostics.open(
      profile,
      generation,
    );
    if (!mounted) {
      generation.dispose();
      profile.dispose();
      return;
    }
    _profileDiagnostics = diagnostics;
    generation.addListener(_profileChanged);
    setState(() {
      profileAgent = profile;
      profileGeneration = generation;
    });
    _profileChanges.value++;
    await generation.start();
  }

  /// What the profile and timeline may read on this phone besides Feishu.
  /// Each source looks its store up when read, so one opened later (memory,
  /// the diary) is picked up without registering again.
  void _registerEvidenceSources() {
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    EvidenceHub.localSources = [
      ConversationEvidenceSource(() => agentCore?.store),
      MemoryEvidenceSource(() => _localMemory),
      if (ios)
        CalendarEvidenceSource(
          (input) async => Map<String, dynamic>.from(
            await const NativeLocalAgent().call('query', input) as Map,
          ),
          language: language,
        ),
      DiaryEvidenceSource(() => _diary?.writtenEntries ?? const []),
      ItemsEvidenceSource(
        () => lifeHost.repo == null ? null : lifeHost.snapshot(),
        language: language,
      ),
    ];
  }

  void _profileChanged() {
    if (!mounted) return;
    if (const {
      ProfileGenerationPhase.failed,
      ProfileGenerationPhase.blocked,
      ProfileGenerationPhase.paused,
      ProfileGenerationPhase.ready,
    }.contains(profileGeneration?.phase)) {
      unawaited(_profileDiagnostics?.capture());
    }
    final hint = _profileHint();
    final state = (profileGeneration?.revision ?? 0, hint.hint, hint.connect);
    if (_profileUiState == state) return;
    _profileUiState = state;
    _profileChanges.value++;
    setState(() => _profileRevision++);
  }

  Future<void> _openLocalSchedules(AgentCoreHost host) async {
    try {
      final scheduler = await ScheduledAgentRunner.open(
        lifeHost,
        host.settings,
        workspace: host.tools?.registry.workspace,
      );
      if (!mounted) {
        scheduler.dispose();
        return;
      }
      setState(() => localSchedules = scheduler);
    } catch (_) {
      // Chat and voice remain available when a cold background engine owns the
      // scheduler or protected storage cannot be opened.
    }
  }

  void _voiceChanged() {
    final state = (
      phoneVoice?.active == true,
      phoneVoice?.connecting == true,
      voiceDelegates?.busy == true,
    );
    if (_voiceUiState == state) return;
    _voiceUiState = state;
    // Panels listen to streaming progress themselves; the app only needs lifecycle changes.
    if (mounted) setState(() {});
  }

  void _lifeChanged() {
    if (mounted) setState(() {});
  }

  void _phoneVoiceChanged() {
    final call = phoneVoice;
    final active = call?.active == true, connecting = call?.connecting == true;
    final lifecycleChanged =
        active != _phoneVoiceWasActive ||
        connecting != _phoneVoiceWasConnecting;
    final ended =
        _phoneVoiceWasActive &&
        call != null &&
        !call.active &&
        !call.connecting;
    _phoneVoiceWasActive = active;
    _phoneVoiceWasConnecting = connecting;
    if (mounted) {
      if (lifecycleChanged) {
        setState(() {
          // Startup and call failures stay visible with their error and retry.
          if (ended && call.error == null) {
            _phoneVoiceShown = false;
            _phoneVoiceExpanded = false;
          }
        });
      }
      if (ended && isVoiceIdleEnd(call.error)) {
        // The compact bar is gone with the call; say why it ended.
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 10),
            content: Text(
              _t(
                '通话因长时间静音已自动结束，可随时重新开始。',
                'The call ended after a long silence. Start it again any time.',
              ),
            ),
          ),
        );
      }
      final cleanupError = call?.cleanupError;
      if (cleanupError != null && cleanupError != _reportedCleanupError) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '通话没完全关掉，麦克风可能还开着。可以从通知栏结束它。',
                'The call didn’t fully close; the microphone may still be on. End it from the notification.',
              ),
            ),
          ),
        );
      }
      _reportedCleanupError = cleanupError;
    }
  }

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  ({String hint, bool connect}) _profileHint() => profileEmptyHint(
    restored: feishu?.restored ?? false,
    configured: feishu?.auth.configured ?? false,
    authorized: feishu?.auth.authorized ?? false,
    syncing: feishu?.collection.running ?? false,
    language: language,
  );

  /// Created on first use so the settings sheet and the chat avatar share one
  /// store without blocking startup.
  PetAvatarStore get petAvatarStore {
    final existing = _petAvatarStore;
    if (existing != null) return existing;
    final store = PetAvatarStore();
    unawaited(store.load());
    return _petAvatarStore = store;
  }

  /// The last starter text prefilled by the artifact gallery; while untouched
  /// it may be replaced by another one.
  String? _artifactDraft;

  /// Opens an empty task, optionally with [draft] waiting in its composer for
  /// the user to finish and send.
  Future<void> _newChat({String? draft}) async {
    final host = agentCore;
    if (host == null || _creatingChat) return;
    setState(() => _creatingChat = true);
    try {
      final empty = host.store.conversations
          .where(
            (c) =>
                c['id'] != ConversationStore.mainId &&
                c['source_todo'] == null &&
                c['backend'] == 'local' &&
                (c['messages'] as List).isEmpty &&
                // A prefilled task must not mix with unsent work.
                (draft == null ||
                    localConversation.currentState?.hasDraft(
                          c['id'] as String,
                          prefilled: _artifactDraft,
                        ) !=
                        true),
          )
          .toList();
      final id =
          empty.where((c) => c['id'] == taskChatId).firstOrNull?['id']
              as String? ??
          (empty.lastOrNull?['id'] as String?) ??
          await host.store.create();
      if (mounted) {
        setState(() {
          taskChatId = id;
          _taskOpen = true;
          _tab = HomeTab.tasks;
        });
      }
      if (draft != null) {
        await WidgetsBinding.instance.endOfFrame;
        if (mounted && chatId == id) {
          localConversation.currentState?.prefill(draft);
          _artifactDraft = draft;
        }
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t('新话题没开成，再试一次？', 'Couldn’t start a new chat. Try again?'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _creatingChat = false);
    }
  }

  Future<void> _delegate(String text) async {
    if (agentCore == null) {
      return;
    }
    if (!mounted || chatId == null) return;
    setState(() {
      _tab = HomeTab.chat;
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    localConversation.currentState?.appendDraft(
      text,
      conversationId: ConversationStore.mainId,
    );
  }

  Future<void> _startTodoTask(Map<String, dynamic> todo) async {
    final host = agentCore;
    if (host == null || _creatingChat) return;
    final latest = _todo(todo['id'] as String);
    if (latest == null || ['done', 'cancelled'].contains(latest['status'])) {
      return;
    }
    setState(() => _creatingChat = true);
    try {
      final id = await host.store.taskForTodo(latest);
      if (!mounted) return;
      setState(() {
        taskChatId = id;
        _taskOpen = true;
        _tab = HomeTab.tasks;
      });
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || chatId != id) return;
      if ((host.store.conversation(id)['messages'] as List).isEmpty) {
        localConversation.currentState?.prefillIfEmpty(
          [
            _t('请帮我处理这个待办：', 'Help me with this to-do: ') +
                (latest['title'] as String),
            if ((latest['note'] as String? ?? '').isNotEmpty)
              latest['note'] as String,
            if (latest['due'] != null)
              _t('截止日期：', 'Due: ') + latest['due'].toString(),
            _t('当前状态：', 'Status: ') + (latest['status'] as String? ?? 'open'),
          ].join('\n'),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_t('没打开这件事，再试一次？', 'Couldn’t open that. Try again?')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _creatingChat = false);
    }
  }

  Map<String, dynamic>? _todo(String id) =>
      ((lifeHost.store?.snapshot?.object('life')['todos'] as List?) ?? [])
          .whereType<Map<String, dynamic>>()
          .where((row) => row['id'] == id)
          .firstOrNull;

  Widget? _taskContext(AgentCoreHost host) {
    final source = host.store.conversation(chatId!)['source_todo'] as Map?;
    if (source == null) return null;
    final todo = _todo(source['id'] as String);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      child: Text(
        todo == null
            ? _t(
                '关联待办已删除或暂不可用，保留此前对话。',
                'Linked to-do is deleted or unavailable. Previous messages are retained.',
              )
            : '${_t('关联待办：', 'Linked to-do: ')}${todo['title']} · ${todo['status']}'
                  '${todo['version'] != source['version'] ? _t(' · 待办已更新，请核对已有草稿', ' · Updated; review your draft') : ''}',
        style: TextStyle(fontSize: 12, color: Nova.secondary),
      ),
    );
  }

  Widget _personaProfile() => ExperiencePersonaProfile(
    personaId: widget.space!.personaId!,
    sources: _personaSources,
    onRefresh: _personaSnapshotFile == null ? null : _refreshPersona,
    refreshing: _personaRefreshing,
  );

  Future<void> _refreshPersona() async {
    final sources = _personaSources, storage = _personaSnapshotFile;
    if (sources == null || storage == null || _personaRefreshing) return;
    bool current() =>
        mounted &&
        identical(sources, _personaSources) &&
        lifeHost.publication.canPublish;
    if (!current()) return;
    setState(() => _personaRefreshing = true);
    try {
      final result = await _experienceSession.refreshPersona(
        sources.id,
        sources.version,
      );
      await sources.replaceSnapshot(result, storage, current);
    } catch (_) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法重新提取。请检查体验码、额度或网络，已保存的资料仍可查看。')),
        );
      }
    } finally {
      if (current()) setState(() => _personaRefreshing = false);
    }
  }

  /// The diary Nova writes on this phone; null outside a personal standalone
  /// Space and while its file cannot be read.
  LocalDiary? _diary;
  AppLifecycleListener? _diaryLifecycle;

  Future<void> _openDiary(AgentCoreHost host, LocalMemoryStore? memory) async {
    final directory = await SpaceStorage.directory();
    if (!mounted) return;
    // [onText] gets the reply so far; with it the reply is line by line, so
    // the single-object response format is left off.
    Future<String> request(
      List<Map<String, dynamic>> messages,
      Future<void> cancelled, [
      void Function(String soFar)? onText,
    ]) async {
      var withdrawn = false;
      unawaited(cancelled.then((_) => withdrawn = true));
      final model = await host.settings.read();
      if (withdrawn) throw StateError('stale');
      if (model == null) throw StateError('no_model');
      final client = ModelClient(
        disableThinking: true,
        jsonObject: onText == null && model.supportsJsonObject,
      );
      unawaited(cancelled.then((_) => client.cancel()));
      try {
        var text = '';
        await for (final delta in client.stream(model, messages)) {
          if (delta['_nova_replace'] == true) text = '';
          text += delta['content'] as String? ?? '';
          onText?.call(text);
        }
        return text;
      } finally {
        client.cancel();
      }
    }

    Future<String> complete(
      List<Map<String, dynamic>> messages,
      Future<void> cancelled,
    ) => request(messages, cancelled);

    final diary = LocalDiary(
      persistence: FileLifePersistence(
        File('${directory.path}/local-diary.json'),
      ),
      enabled: preferences?.dailyDiary ?? true,
      material: () =>
          lifeHost.repo == null || (memory != null && !memory.available)
          ? null
          : diaryMaterial(
              conversations: host.store,
              life: lifeHost.snapshot(),
              memory: memory,
            ),
      model: complete,
      streamModel: request,
    );
    try {
      await lifeHost.open();
      await diary.open();
    } catch (_) {
      diary.dispose();
      rethrow;
    }
    if (!mounted) {
      diary.dispose();
      return;
    }
    void reconcile() => unawaited(diary.reconcile().catchError((Object _) {}));
    host.store.addListener(reconcile);
    lifeHost.addListener(reconcile);
    memory?.addForgetListener(diary.reconcile);
    final remark = ProfileRemark(model: complete)..addListener(_personaChanged);
    unawaited(remark.open());
    _remark = remark;
    _closeDiary = () {
      _remark = null;
      remark.dispose();
      host.store.removeListener(reconcile);
      lifeHost.removeListener(reconcile);
      memory?.removeForgetListener(diary.reconcile);
      _diaryLifecycle?.dispose();
      diary.dispose();
    };
    _diaryLifecycle = AppLifecycleListener(
      onResume: () => unawaited(diary.check()),
    );
    setState(() => _diary = diary);
    unawaited(diary.check());
  }

  VoidCallback? _closeDiary;

  /// The persona's line above the profile; lives and dies with the diary.
  ProfileRemark? _remark;

  Future<void> _diarySettings() async {
    final diary = _diary;
    if (diary == null) return;
    final selected = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 16),
            _settingGroup(
              context,
              _t('每日日记', 'Daily diary'),
              [
                ('on', _t('写日记', 'On'), LucideIcons.notebookPen),
                ('off', _t('不写', 'Off'), LucideIcons.circleOff),
              ],
              subtitles: {
                'on': _t(
                  'Nova 会在打开应用时，把最近几天你说的话和事项发给当前对话模型，写成日记',
                  'When the app is open, Nova sends what you said and kept over the last few days to your current chat model to write its diary',
                ),
                'off': _t('已写的日记会保留', 'Entries already written are kept'),
              },
              selected: diary.enabled ? 'on' : 'off',
              onSelected: (choice) => Navigator.pop(context, choice == 'on'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || selected == diary.enabled) return;
    try {
      final saved =
          preferences ?? Preferences(await SharedPreferences.getInstance());
      await saved.saveDailyDiary(selected);
      diary.setEnabled(selected);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '无法保存日记设置，请重试。',
                'Could not save the diary setting. Please retry.',
              ),
            ),
          ),
        );
      }
    }
  }

  void _openDiaryPage(LocalDiary diary) => unawaited(
    Navigator.of(context).push<void>(
      CupertinoPageRoute(
        builder: (_) => DiaryPage(
          changes: diary,
          language: language,
          assistantName: _assistantName,
          entries: () => diary.entries,
          emptyText: () => diaryEmptyText(
            diary.state,
            language,
            enabled: diary.enabled,
            assistantName: _assistantName,
          ),
          onDelete: diary.delete,
        ),
      ),
    ),
  );

  Widget _myPage() {
    final diary = _diary;
    return diary == null
        ? _overview(null)
        : ListenableBuilder(
            listenable: diary,
            builder: (context, _) => _overview(diary),
          );
  }

  Widget _overview(LocalDiary? diary) {
    final connector = feishu;
    return MyOverview(
      onSettings: () => unawaited(_settings()),
      assistantName: _assistantName,
      personaEditable: _ownPersona != null,
      avatar: PetAvatar(
        store: petAvatarStore,
        size: 44,
        borderRadius: BorderRadius.circular(22),
      ),
      onExperienceCode: _canUseExperience
          ? () => unawaited(_openExperienceCode())
          : null,
      onPetAvatar: () => unawaited(
        showPetAvatarSettings(
          context,
          petAvatarStore,
          language: language,
          persona: _ownPersona,
        ),
      ),
      language: language,
      diary: diary?.entries.firstOrNull,
      diaryHint: diary == null
          ? null
          : diaryEmptyText(
              diary.state,
              language,
              enabled: diary.enabled,
              assistantName: _assistantName,
            ),
      onDiary: diary == null ? null : () => _openDiaryPage(diary),
      onOpen: _workspace,
      profile: _experience
          ? _personaProfile()
          : connector == null
          ? ProfileSummary(view: _localProfileView(null), language: language)
          : LocalProfileScope(
              host: connector,
              publication: lifeHost.publication,
              repository: profileAgent?.repository,
              revision: _profileRevision,
              changes: profileGeneration,
              builder: (context, repository, value, loading, failed, retry) =>
                  ProfileSummary(
                    view: _localProfileView(value),
                    language: language,
                  ),
            ),
    );
  }

  void _openVoice() {
    if (phoneVoice?.active == true || phoneVoice?.connecting == true) {
      _expandPhoneVoice();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _phoneVoiceShown = true;
      _phoneVoiceExpanded = true;
    });
    if (phoneVoice?.active != true && phoneVoice?.connecting != true) {
      unawaited(_startPhoneVoice());
    }
  }

  void _expandPhoneVoice() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _phoneVoiceExpanded = true;
      _phoneVoiceShown = true;
      final id = phoneVoice?.conversationId;
      _tab = id == null || id == ConversationStore.mainId
          ? HomeTab.chat
          : HomeTab.tasks;
      if (_tab == HomeTab.tasks) {
        taskChatId = id;
        _taskOpen = true;
      }
    });
  }

  /// A task ended while Nova is open: say so unless that task is on screen.
  void _showTaskNotice(TaskNotice notice) {
    if (!mounted ||
        (_tab == HomeTab.tasks && _taskOpen && taskChatId == notice.id)) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(notice.title),
        action: SnackBarAction(
          label: _t('查看', 'View'),
          onPressed: () {
            if (!mounted ||
                !(agentCore?.store.conversations.any(
                      (c) => c['id'] == notice.id,
                    ) ??
                    false)) {
              return;
            }
            setState(() {
              taskChatId = notice.id;
              _taskOpen = true;
              _tab = HomeTab.tasks;
            });
          },
        ),
      ),
    );
  }

  void _minimizePhoneVoice() {
    if (mounted) setState(() => _phoneVoiceExpanded = false);
  }

  void _dismissPhoneVoice() {
    if (!mounted) return;
    setState(() {
      _phoneVoiceShown = false;
      _phoneVoiceExpanded = false;
    });
  }

  Future<void> _voiceSettings() async {
    if (phoneVoice?.active == true || phoneVoice?.connecting == true) return;
    await showVoiceSettings(
      context,
      voiceSettings,
      language: language,
      speech: speechPlayer,
    );
  }

  /// Pulses when profile consent or the source identity changes, so a running
  /// turn holding a profile_read result is fenced.
  final _profileAccessChanged = ValueNotifier<int>(0);
  SourceStore? _watchedSources;
  (int, String?)? _profileAccessKey;
  void _profileAccessListener() {
    final sources = _watchedSources!;
    final key = (sources.processingRevision, sources.identity);
    if (key == _profileAccessKey) return;
    _profileAccessKey = key;
    _profileAccessChanged.value++;
  }

  void _watchProfileAccess(SourceStore sources) {
    if (identical(sources, _watchedSources)) return;
    _watchedSources?.removeListener(_profileAccessListener);
    _watchedSources = sources;
    _profileAccessKey = (sources.processingRevision, sources.identity);
    sources.addListener(_profileAccessListener);
  }

  /// Read-only profile/timeline for model tools, checked against the model
  /// that receives the result.
  Future<Map<String, dynamic>> _readProfileForModel(
    Map<String, dynamic> args,
    String? provider,
  ) async {
    final connector = feishu ??= FeishuHost();
    await connector.open();
    _watchProfileAccess(connector.sources);
    return readProfileForModel(
      repository: ProfileRepository(
        SecureContextPersistence('nova.profile.local.v1'),
        lifeHost.publication,
        connector.sources,
      ),
      sources: connector.sources,
      provider: provider,
      args: args,
    );
  }

  Future<void> _startPhoneVoice() async {
    final call = phoneVoice, id = chatId;
    if (call == null ||
        id == null ||
        call.active ||
        call.connecting ||
        _phoneVoiceStarting) {
      return;
    }
    setState(() {
      _phoneVoiceStarting = true;
      _phoneVoiceStartError = null;
    });
    try {
      await localConversation.currentState?.cancelDictation();
      var config = await voiceSettings.read();
      if (!mounted) return;
      if (config == null) {
        await showVoiceSettings(
          context,
          voiceSettings,
          language: language,
          speech: speechPlayer,
        );
        config = await voiceSettings.read();
      }
      if (!mounted || config == null || chatId != id) return;
      String personal = '';
      try {
        // User profile only; tool access retrieves other personal data on demand.
        final snapshot = lifeHost.snapshot();
        personal = jsonEncode(snapshot['profile'] ?? {});
        if (personal.length > 8000) personal = '';
      } catch (_) {}
      await call.start(
        provider: createVoiceProvider(config),
        recordingCompatible: config.recordingCompatible,
        conversation: id,
        personalContext: personal,
        language: language,
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => _phoneVoiceStartError = _t(
            '语音暂不可用，请检查配置或等待当前文字任务结束。',
            'Voice unavailable. Check settings or wait for the text task.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _phoneVoiceStarting = false);
    }
  }

  bool _sendingSharedIdea = false;

  Future<void> _sendIdeaFromPage(String text) async {
    final host = agentCore;
    if (_sendingSharedIdea || host == null) return;
    _sendingSharedIdea = true;
    setState(() => _tab = HomeTab.chat);
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !identical(host, agentCore)) return;
      final panel = localConversation.currentState;
      if (panel != null && panel.canSendSharedIdea) {
        await panel.sendSharedIdea(text);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '这个话题没发出去，等一下再点一次。',
                'That didn’t send. Tap it again in a moment.',
              ),
            ),
          ),
        );
      }
    } finally {
      _sendingSharedIdea = false;
    }
  }

  Widget _workbench(int page) => ListenableBuilder(
    listenable: Listenable.merge([lifeHost, _profileChanges]),
    builder: (context, _) {
      final store = lifeHost.store;
      if (store == null) {
        // The Goals tab stays mounted behind the others; only a page in view
        // may animate.
        return GoalsSection.values.any((item) => item.page == page) &&
                _tab != HomeTab.goals
            ? const SizedBox()
            : const Center(child: CircularProgressIndicator());
      }
      return WorkbenchPage(
        key: ValueKey('workbench-$page'),
        store: store,
        page: page,
        language: language,
        showHeading: false,
        emptyGlyph: PetAvatar(
          store: petAvatarStore,
          size: 72,
          borderRadius: BorderRadius.circular(36),
        ),
        onSettings: _settings,
        onDelegate: _delegate,
        onSharedIdea: (text) => unawaited(_sendIdeaFromPage(text)),
        // Pushed pages return to the shell; a tab is already there.
        onOpenConversation: () {
          final shell = ModalRoute.of(this.context);
          Navigator.of(
            this.context,
          ).popUntil((route) => route == shell || route.isFirst);
          setState(() => _tab = HomeTab.chat);
        },
      );
    },
  );

  /// 「关于你」 in local mode: the device's profile result, the user's own
  /// introduction and what Nova remembers.
  Widget _profilePage() => ListenableBuilder(
    listenable: Listenable.merge([lifeHost, _profileChanges]),
    builder: (context, _) {
      final connector = feishu;
      if (connector == null) return _profileView(null, null);
      return LocalProfileScope(
        host: connector,
        publication: lifeHost.publication,
        repository: profileAgent?.repository,
        revision: _profileRevision,
        changes: profileGeneration,
        builder: (context, repository, value, loading, failed, retry) =>
            _profileView(value, repository),
      );
    },
  );

  /// The user has to act only for these; the generator retries the rest.
  ProfileView _localProfileView(Map<String, dynamic>? value) {
    final connector = feishu;
    final generation = profileGeneration;
    final life = lifeHost.store?.snapshot?.object('life') ?? const {};
    final ready =
        connector != null &&
        connector.restored &&
        connector.auth.configured &&
        connector.auth.authorized;
    return _withRemark(
      ProfileView.local(
        value: value,
        written: '${(life['profile'] as Map?)?['about'] ?? ''}',
        memory: _localMemory?.active ?? const [],
        organizing:
            (connector != null && !connector.restored) ||
            ready &&
                generation != null &&
                const {
                  ProfileGenerationPhase.waiting,
                  ProfileGenerationPhase.working,
                  ProfileGenerationPhase.continuing,
                }.contains(generation.phase),
        code:
            const {
              ProfileGenerationPhase.blocked,
              ProfileGenerationPhase.failed,
            }.contains(generation?.phase)
            ? generation!.code
            : null,
        // An expired connection; a source never connected is the empty state.
        reconnect:
            connector != null &&
            connector.restored &&
            connector.auth.configured &&
            !connector.auth.authorized,
      ),
    );
  }

  /// The cached remark for this persona and profile; a missing one is
  /// written in the background and simply not shown until then.
  ProfileView _withRemark(ProfileView view) {
    final remark = _remark, persona = _ownPersona?.persona;
    if (remark == null || persona == null) return view;
    final input = (
      name: persona.name,
      style: persona.style,
      profile: profileRemarkText(view.remarkSource),
    );
    if (input.profile.isNotEmpty) {
      scheduleMicrotask(() => remark.refresh(input));
    }
    return view.withRemark(remark.current(input));
  }

  Widget _profileView(
    Map<String, dynamic>? value,
    ProfileRepository? repository,
  ) {
    final connector = feishu;
    String space;
    try {
      space = lifeHost.publication.spaceId;
    } catch (_) {
      space = '';
    }
    return ProfilePage(
      view: _localProfileView(value),
      language: language,
      assistantName: _assistantName,
      avatar: PetAvatar(
        store: petAvatarStore,
        size: 52,
        borderRadius: BorderRadius.circular(26),
      ),
      seenScope: connector == null
          ? null
          : 'local.$space.${connector.sources.identity ?? ''}',
      sourcesFor: connector == null
          ? null
          : (item) =>
                localProfileSources(connector, value, item, language: language),
      onForget: (item) async {
        if (item.memoryId case final id?) {
          final memory = _localMemory;
          if (memory == null) throw StateError('memory_unavailable');
          await memory.forget(id);
        } else {
          if (repository == null) throw StateError('profile_unavailable');
          await repository.suppress(item.section, item.names);
        }
        if (!mounted) return;
        _profileChanges.value++;
        setState(() => _profileRevision++);
      },
      forgotten: repository?.suppressedRows ?? const [],
      onRestore: repository == null
          ? null
          : (section, name) async {
              await repository.unsuppress(section, name);
              if (!mounted) return;
              _profileChanges.value++;
              setState(() => _profileRevision++);
            },
      onEditAbout: (text) async {
        final store = lifeHost.store;
        if (store == null) throw StateError('life_unavailable');
        final profile =
            store.snapshot?.object('life')['profile'] as Map? ?? const {};
        await store.mutate({
          'op': 'profile',
          'about': text,
          'expected_version': profile['version'] as int? ?? 0,
        });
      },
      onAction: (action) => unawaited(switch (action) {
        ProfileAction.authorize => _openFeishu(),
        ProfileAction.model => _modelServices(),
        ProfileAction.connectors => _openConnectors(),
        ProfileAction.settings => _settings(),
      }),
      onChat: () => unawaited(_chatAboutYou()),
      onSources: () => unawaited(_openConnectors()),
    );
  }

  /// The empty profile's way in: Nova opens the conversation in the main
  /// chat, so the user answers a question instead of writing an essay.
  Future<void> _chatAboutYou() async {
    final shell = ModalRoute.of(context);
    Navigator.of(context).popUntil((route) => route == shell || route.isFirst);
    setState(() => _tab = HomeTab.chat);
    try {
      await agentCore?.store.appendProfileOpener(
        _t(
          '想多认识你一点：你平时主要在忙些什么？最近有没有特别上心的事？',
          'I’d like to get to know you better. What keeps you busy these days, and is there anything you’ve been especially into lately?',
        ),
      );
    } catch (_) {
      // The chat is open either way; the user can still start talking.
    }
  }

  Widget _goalsPage() => GoalsPage(
    section: _goalsSection,
    onSection: (section) => setState(() => _goalsSection = section),
    language: language,
    body: (section) => _workbench(section.page),
  );

  Future<void> _workspace(int page) async {
    if (page == 5) {
      await Navigator.of(context).push<void>(
        CupertinoPageRoute(
          builder: (_) => _experience
              ? Scaffold(
                  backgroundColor: Nova.page,
                  appBar: AppBar(title: Text(_t('关于你', 'About you'))),
                  body: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                    children: [_personaProfile()],
                  ),
                )
              : _profilePage(),
        ),
      );
      return;
    }
    await Navigator.of(context).push<void>(
      CupertinoPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Nova.sheet,
          appBar: AppBar(
            title: Text(page == 1 ? _t('资讯', 'Feeds') : _t('关于你', 'About you')),
          ),
          body: _workbench(page),
        ),
      ),
    );
  }

  /// Shared Feishu settings entry used by the settings switch and empty states.
  Future<void> _openFeishu() async {
    try {
      final connector = feishu ??= FeishuHost();
      await connector.open();
      if (!mounted) return;
      await lifeHost.open();
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => FeishuDirectPage(
            host: connector,
            language: language,
            models: agentCore?.settings ?? ModelSettings(),
            profileAgent: profileAgent,
            generation: profileGeneration,
            publication: lifeHost.publication,
            adoptTodo: (input, operation) =>
                lifeHost.mutate(input, operationId: operation),
            profilePage: _profilePage,
          ),
        ),
      );
      if (!mounted) return;
      // Reconnecting may unblock a start that failed earlier; a second failure
      // must not crash the settings flow.
      await _openProfileGeneration().catchError((Object _) {});
      if (mounted) setState(() => _profileRevision++);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '无法打开安全存储，请解锁手机后重试。',
                'Unlock the phone and retry secure storage.',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _openConnectors() async {
    final connector = feishu;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: Listenable.merge([?connector, ?profileGeneration]),
          builder: (context, _) => ConnectorsPage(
            language: language,
            feishuStatus: _feishuConnectorStatus(),
            onOpenFeishu: () => unawaited(_openFeishu()),
          ),
        ),
      ),
    );
  }

  FeishuConnectorStatus _feishuConnectorStatus() {
    final connector = feishu;
    final subtitle = _t(
      '读取你授权的飞书消息，用于近况与时间线。',
      'Read authorized Feishu messages for updates and timeline.',
    );
    if (connector == null || !connector.restored) {
      return (
        label: _t('正在读取本机资料…', 'Reading local data…'),
        subtitle: subtitle,
        tone: NovaTone.neutral,
      );
    }
    if (!connector.auth.configured) {
      return (
        label: _t('未连接', 'Not connected'),
        subtitle: subtitle,
        tone: NovaTone.neutral,
      );
    }
    if (!connector.auth.authorized) {
      return (
        label: _t('等待授权', 'Waiting for authorization'),
        subtitle: subtitle,
        tone: NovaTone.warning,
      );
    }
    if (connector.collection.running) {
      return (
        label: _t('正在同步消息', 'Syncing messages'),
        subtitle: subtitle,
        tone: NovaTone.active,
      );
    }
    return (
      label: _t('已连接', 'Connected'),
      subtitle: subtitle,
      tone: NovaTone.success,
    );
  }

  /// Calls answered before the conversation host is open wait here.
  final _pendingCallMessages = <String>[];

  /// A finished answered call is written into the main conversation as an
  /// assistant message, the way delegate results are (external insertion, so a
  /// running turn is not disturbed).
  Future<void> _deliverCallMessage(String text) async {
    final host = agentCore;
    if (host == null) {
      _pendingCallMessages.add(text);
      return;
    }
    await host.store.append(ConversationStore.mainId, {
      'role': 'assistant',
      'content': text,
    }, external: true);
  }

  Future<void> _flushCallMessages(AgentCoreHost host) async {
    while (_pendingCallMessages.isNotEmpty) {
      final text = _pendingCallMessages.first;
      try {
        await host.store.append(ConversationStore.mainId, {
          'role': 'assistant',
          'content': text,
        }, external: true);
      } catch (_) {}
      _pendingCallMessages.removeAt(0);
    }
  }

  /// What Nova does for you, a step below the drawer.
  Future<void> _abilities() async {
    if (!mounted) return;
    final calls = callController;
    await showSettingsPage(
      context,
      routeName: 'abilities',
      title: () => _t('能帮你做的事', 'What I can do'),
      language: () => language,
      changes: Listenable.merge([?callController]),
      sections: () => [
        SettingsSection(
          null,
          [
            if (calls != null)
              ('calls', _t('AI 接打电话', 'AI phone calls'), LucideIcons.phoneCall),
            (
              'local_schedules',
              _t('手机定时任务', 'Phone schedules'),
              LucideIcons.calendar,
            ),
            ('connectors', _t('连接器', 'Connectors'), LucideIcons.link),
            ('tasks', _t('执行记录', 'Activity'), LucideIcons.clock),
          ],
          subtitles: {
            if (calls != null)
              'calls': !calls.answering.enabled
                  ? _t('未开启', 'Off')
                  : calls.standingBy == false
                  ? _t('还差准备', 'Setup unfinished')
                  : _t('待命中', 'Standing by'),
          },
        ),
      ],
      onOpen: _openSetting,
    );
  }

  Future<void> _settings() async {
    if (!mounted) return;
    await showSettingsPage(
      context,
      language: () => language,
      sections: _settingsSections,
      onOpen: _openSetting,
      changes: Listenable.merge([?agentCore, ?callController]),
    );
  }

  List<SettingsSection> _settingsSections() {
    final busy = agentCore?.busy == true;
    final locked = {
      if (busy) ...{'chat_model', 'experience_code', 'credentials'},
    };
    return [
      if (_canUseExperience)
        SettingsSection(
          _t('体验与额度', 'Trial access'),
          [
            (
              'experience_code',
              _t('体验码', 'Experience code'),
              LucideIcons.ticket,
            ),
          ],
          subtitles: {
            'experience_code': _t(
              '没有自己的模型密钥时使用；兑换后本机所有 Space 共用',
              'Use it until you add your own model key; shared by every Space on this device',
            ),
          },
          disabled: locked,
        ),
      SettingsSection(_t('模型与密钥', 'Models and keys'), [
        if (_canUseExperience)
          (
            'chat_model',
            _t('对话模型', 'Conversation model'),
            LucideIcons.botMessageSquare,
          ),
        ('model_services', _t('模型服务', 'Model services'), LucideIcons.server),
        ('credentials', _t('配置密钥', 'Configure keys'), LucideIcons.lock),
        ('mcp', _t('联网工具', 'Online tools'), LucideIcons.plug),
      ], disabled: locked),
      SettingsSection(_t('对话', 'Conversation'), [
        (
          'message_display',
          _t('消息显示', 'Message display'),
          LucideIcons.messageSquareText,
        ),
        if (_diary != null)
          ('diary', _t('每日日记', 'Daily diary'), LucideIcons.notebookPen),
        ('language', _t('语言', 'Language'), LucideIcons.globe),
        ('pet_avatar', _t('头像', 'Avatar'), LucideIcons.circleUserRound),
      ]),
      SettingsSection(_t('手机与设备', 'Phone and devices'), [
        ...phoneControlSettingsRows(language, available: phoneChannel != null),
        if (browser != null)
          (
            'browser_logins',
            _t('网站登录', 'Website sign-ins'),
            LucideIcons.keyRound,
          ),
        if (defaultTargetPlatform == TargetPlatform.iOS)
          (
            'quick_entry',
            _t('更快交给 Nova', 'Send to Nova faster'),
            LucideIcons.zap,
          ),
        ('devices', _t('设备', 'Devices'), LucideIcons.monitor),
      ]),
      SettingsSection(_t('数据', 'Data'), [
        ('sync', _t('本机事项', 'Local data'), LucideIcons.refreshCw),
      ]),
    ];
  }

  /// Opens one Settings or drawer destination by its row id.
  Future<void> _openSetting(String choice) async {
    if (!mounted) return;
    switch (choice) {
      case 'local_schedules':
        final runner = localSchedules;
        if (runner == null) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              content: Text(
                _t(
                  '定时任务还没准备好，稍等一下再来。',
                  'Schedules aren’t ready yet. Try again in a moment.',
                ),
              ),
            ),
          );
        } else {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => LocalSchedulesPage(runner: runner),
            ),
          );
        }
      case 'connectors':
        await _openConnectors();
      case 'browser_logins':
        final port = browser?.port;
        if (port != null) {
          await Navigator.of(context).push<void>(
            CupertinoPageRoute(
              builder: (_) => BrowserLoginsPage(port: port, language: language),
            ),
          );
        }
      case 'credentials':
        final settings = agentCore?.settings ?? ModelSettings();
        await showProviderCredentials(
          context,
          settings.credentials,
          modelSettings: settings,
          language: language,
          onChanged: settings.refreshApiKeyProjection,
        );
        unawaited(_mcp.reload());
        if (mounted) setState(() => _modelRevision++);
      case 'quick_entry':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => QuickEntryPage(language: language),
          ),
        );
      case 'mcp':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => McpPage(
              hub: _mcp,
              language: language,
              onAddBailianKey: () async {
                final settings = agentCore?.settings ?? ModelSettings();
                await showProviderCredentials(
                  context,
                  settings.credentials,
                  endpoint: McpHub.bailianEndpoint,
                  modelSettings: settings,
                  language: language,
                  onChanged: settings.refreshApiKeyProjection,
                );
                await _mcp.reload();
                if (mounted) setState(() => _modelRevision++);
              },
            ),
          ),
        );
      case 'experience_code':
        await _openExperienceCode();
      case 'chat_model':
        await _chooseConversationModel();
      case 'model_services':
        await _modelServices();
      case 'devices':
        await _devices();
      case 'pet_avatar':
        await showPetAvatarSettings(
          context,
          petAvatarStore,
          language: language,
          persona: _ownPersona,
        );
      case 'phone_control':
        final channel = phoneChannel;
        if (channel != null && mounted) {
          await openPhoneControlPage(context, channel, language: language);
        }
      case 'diary':
        await _diarySettings();
      case 'message_display':
        await _messageDisplaySettings();
      case 'language':
        await _languageSettings();
      case 'calls':
        final calls = callController;
        if (calls != null) await _openCalls(calls);
      case 'tasks':
        if (!mounted) return;
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => LocalTasksPage(life: lifeHost.repo),
          ),
        );
        if (mounted) setState(() => _modelRevision++);
      case 'sync':
        await Navigator.of(context).push<void>(
          CupertinoPageRoute(
            builder: (_) => Scaffold(
              backgroundColor: Nova.sheet,
              appBar: AppBar(title: Text(_t('本机事项', 'Local data'))),
              body: SingleChildScrollView(child: LifeControls(host: lifeHost)),
            ),
          ),
        );
    }
  }

  Future<void> _openExperienceCode() async {
    if (!_canUseExperience || agentCore?.busy == true) return;
    final redeemed = await showExperienceCodeDialog(
      context,
      session: _experienceSession,
      language: language,
    );
    if (mounted && redeemed) {
      setState(() {
        if (agentCore?.error?.startsWith('experience_') == true) {
          agentCore?.error = null;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _t(
              '已兑换，这台设备上的 Space 都可以使用。',
              'Code redeemed for all Spaces on this device.',
            ),
          ),
        ),
      );
    }
  }

  Future<void> _chooseConversationModel([BuildContext? pageContext]) async {
    final host = agentCore;
    if (host == null || host.busy) return;
    try {
      await showLocalModelSettings(
        pageContext ?? context,
        host.settings,
        language: language,
        experienceDefault: _canUseExperience,
      );
      if (mounted) {
        setState(() => _modelRevision++);
        profileGeneration?.wake();
        unawaited(_diary?.check());
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '模型设置暂时读不到，再试一次？',
                'I can’t read the model settings right now. Try again?',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _modelServices() async {
    final settings = agentCore?.settings ?? ModelSettings();
    try {
      var support = await settings.readSupportDraft();
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        CupertinoPageRoute(
          builder: (context) => StatefulBuilder(
            builder: (context, update) => Scaffold(
              backgroundColor: Nova.sheet,
              appBar: AppBar(title: Text(_t('模型服务', 'Model services'))),
              body: ListView(
                padding: const EdgeInsets.fromLTRB(4, 20, 4, 28),
                children: [
                  _settingGroup(
                    context,
                    _t('模型与服务', 'Models and services'),
                    [
                      (
                        'chat_model',
                        _t('对话模型', 'Conversation model'),
                        LucideIcons.messageCircle,
                      ),
                      (
                        'support_model',
                        _t('信息整理', 'Information processing'),
                        LucideIcons.sparkles,
                      ),
                      ('voice', _t('语音服务', 'Voice services'), LucideIcons.mic),
                    ],
                    subtitles: {
                      'support_model': support == null
                          ? _t('跟随对话模型', 'Follow chat model')
                          : _t(
                              '独立配置 · ${support!['model']}',
                              'Separate model · ${support!['model']}',
                            ),
                    },
                    onSelected: (choice) async {
                      try {
                        switch (choice) {
                          case 'chat_model':
                            await _chooseConversationModel(context);
                          case 'support_model':
                            await showLocalModelSettings(
                              context,
                              settings,
                              language: language,
                              support: true,
                            );
                            if (mounted) setState(() => _modelRevision++);
                            profileGeneration?.wake();
                          case 'voice':
                            await _voiceSettings();
                        }
                        final next = await settings.readSupportDraft();
                        if (context.mounted) update(() => support = next);
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                _t(
                                  '无法读取服务设置，请重试。',
                                  'Could not read service settings. Try again.',
                                ),
                              ),
                            ),
                          );
                        }
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '无法读取服务设置，请重试。',
                'Could not read service settings. Try again.',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _openCalls(CallController calls) async {
    final channel = phoneChannel;
    await showCallsPage(
      context,
      calls,
      language: language,
      records: callRecords,
      openPhoneControl: channel == null
          ? null
          : () => openPhoneControlPage(context, channel, language: language),
    );
    await calls.refreshStanding();
  }

  Future<void> _devices() => Navigator.of(context).push<void>(
    CupertinoPageRoute(
      builder: (_) => DevicesPage(host: lifeHost, language: language),
    ),
  );

  void _presentCall() {
    final calls = callController;
    if (!mounted || calls == null || _callSheetOpen) return;
    _callSheetOpen = true;
    unawaited(
      showCallSheet(context, calls, language: language).whenComplete(() {
        _callSheetOpen = false;
        // Closing the sheet never leaves a proposal waiting unseen.
        calls.decline();
      }),
    );
  }

  Future<void> _messageDisplaySettings() async {
    final selected = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 16),
            _settingGroup(
              context,
              _t('消息显示', 'Message display'),
              [
                ('full', _t('完整过程', 'Full process'), LucideIcons.listChecks),
                ('concise', _t('简洁', 'Concise'), LucideIcons.messageSquareText),
              ],
              subtitles: {
                'full': _t(
                  '显示回复、思考和工具执行过程',
                  'Show replies, thinking and tool activity',
                ),
                'concise': _t('只显示最终回复', 'Show final replies only'),
              },
              selected: showProcess ? 'full' : 'concise',
              onSelected: (choice) => Navigator.pop(context, choice == 'full'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || selected == showProcess) return;
    try {
      final saved =
          preferences ?? Preferences(await SharedPreferences.getInstance());
      await saved.saveShowProcess(selected);
      if (mounted) setState(() => showProcess = selected);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t(
                '无法保存消息显示设置，请重试。',
                'Could not save message display settings. Please retry.',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _languageSettings() async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 16),
            NovaSection(
              surface: Nova.sheetCell,
              children: [
                for (final entry in [('zh', '简体中文'), ('en', 'English')])
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: entry.$2,
                    trailing: language == entry.$1
                        ? Icon(LucideIcons.check, size: 18, color: Nova.accent)
                        : null,
                    onTap: () => Navigator.pop(context, entry.$1),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (selected == null) return;
    try {
      final saved =
          preferences ?? Preferences(await SharedPreferences.getInstance());
      await saved.saveLanguage(selected);
      if (mounted) setState(() => language = selected);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _t('无法保存语言设置，请重试。', 'Could not save language. Please retry.'),
            ),
          ),
        );
      }
    }
  }

  Widget _settingGroup(
    BuildContext context,
    String title,
    List<(String, String, IconData)> rows, {
    Map<String, String> subtitles = const {},
    ValueChanged<String>? onSelected,
    String? selected,
  }) => SettingsGroup(
    title: title,
    rows: rows,
    subtitles: subtitles,
    selected: selected,
    onSelected: onSelected,
    disabled: {
      if (agentCore?.busy == true) ...{
        'chat_model',
        'experience_code',
        'credentials',
      },
    },
  );

  String? _leaveLoss() =>
      phoneVoice?.active == true ||
          phoneVoice?.connecting == true ||
          callController?.idle == false
      ? _t('正在进行的通话会挂断。', 'The call in progress will end.')
      : agentCore?.busy == true || voiceDelegates?.busy == true
      ? _t('正在进行的任务会停止。', 'The task in progress will stop.')
      : localConversation.currentState?.dictating == true
      ? _t('正在听写的内容会丢失。', 'What you are dictating will be lost.')
      : null;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_resumed);
    unawaited(_credentialChanges?.cancel());
    ScheduleWake.onOpened(null);
    _mcp.dispose();
    // The call channel is app-wide; a space left behind must stop listening.
    callController?.dispose();
    callRecords?.dispose();
    _speechPlayer?.dispose();
    _closeDiary?.call();
    _spaceLeave?.remove(_leaveLoss);
    _watchedSources?.removeListener(_profileAccessListener);
    agentCore?.removeListener(_agentChanged);
    voiceDelegates?.removeListener(_agentChanged);
    _experienceSession.dispose();
    _personaSources?.snapshot.dispose();
    // Before the tracker and the avatar store it uses.
    _taskPet?.dispose();
    phoneRun?.dispose();
    unawaited(browser?.dispose());
    phoneVoice?.removeListener(_phoneVoiceChanged);
    phoneVoice?.dispose();
    voiceDelegates?.removeListener(_voiceChanged);
    voiceDelegates?.dispose();
    unawaited(phoneAudio.dispose());
    lifeHost.removeListener(_lifeChanged);
    PersonaStore.shared.removeListener(_personaChanged);
    profileGeneration?.removeListener(_profileChanged);
    profileGeneration?.dispose();
    profileAgent?.dispose();
    _profileChanges.dispose();
    lifeHost.dispose();
    feishu?.dispose();
    localSchedules?.dispose();
    _petAvatarStore?.dispose();
    _taskNotifier?.dispose();
    if (widget.agentCore == null) agentCore?.dispose();
    unawaited(_localMemory?.close());
    emptyStore.dispose();
    if (widget.audio == null) unawaited(audio.disconnect());
    super.dispose();
  }

  /// Stops the task shown in the virtual-screen picture: native stops the run
  /// by its id, then the turn or voice delegate that owns it is cancelled.
  void _stopPhoneTask() => _stopPhoneRun(phoneRun?.activeVirtual?.taskId);

  /// The Stop path of the picture and of the floating pet.
  /// The running agent turn mirrored on the floating pet: a delegated task
  /// first, then the text lane.
  final _agentActivity = ValueNotifier<AgentActivity?>(null);
  void _agentChanged() {
    if (_moreShared && agentCore?.busy == false) {
      _moreShared = false;
      unawaited(_takeShared());
    }
    final delegate = voiceDelegates;
    final text = agentCore;
    String label(String? tool) => tool == null
        ? (language == 'zh' ? '正在处理' : 'Working')
        : ToolStep(name: tool, status: 'running', language: language).label;
    _agentActivity.value = delegate != null && delegate.busy
        ? AgentActivity('agent:task:${delegate.id}', label(delegate.activeTool))
        : text != null && text.busy
        ? AgentActivity(
            'agent:chat:${text.turnStartedAt?.microsecondsSinceEpoch ?? 0}',
            label(text.activeTool),
          )
        : null;
  }

  /// Stop on the browser picture ends the turn that is driving it.
  void _stopBrowserTurn() {
    if (agentCore?.activeTool?.startsWith('browser_') == true) {
      agentCore!.cancel();
    }
    final delegates = voiceDelegates;
    final task = delegates?.id;
    if (task != null && delegates!.activeTool?.startsWith('browser_') == true) {
      delegates.cancel(task);
    }
  }

  void _stopAgentActivity(String id) {
    if (id.startsWith('agent:task:')) {
      final task = id.substring('agent:task:'.length);
      if (voiceDelegates?.id == task) voiceDelegates!.cancel(task);
    } else if (id.startsWith('agent:chat:')) {
      agentCore?.cancel();
    }
  }

  void _stopPhoneRun(String? taskId) {
    if (taskId != null) {
      unawaited(
        phoneChannel?.stopTask(taskId).catchError((Object _) {}) ??
            Future<void>.value(),
      );
    }
    // The run's own owner decides whose turn stops, not what the UI shows.
    final owner = nativeTasks?.ownerOf(taskId);
    if (owner == null) return;
    if (ToolOwner.lane(owner) == ToolOwner.voice) {
      phoneVoice?.cancelDelegate();
    } else {
      agentCore?.cancel();
    }
  }

  /// One fresh line per turn; null when the phone bridge cannot be read.
  Future<String?> _phoneReadiness() async {
    final channel = phoneChannel;
    if (channel == null) return null;
    try {
      final s = await channel.status().timeout(const Duration(seconds: 2));
      return 'Live phone task readiness, checked just now: accessibility ${s.accessibility ? 'on' : 'off'}; virtual screen ${s.helperRunning && s.tier == PhoneTier.virtual ? 'available' : 'unavailable (main screen only)'}. '
          'This supersedes earlier claims about current accessibility or screen availability, not prior action outcomes or user authorization. '
          '${s.accessibility ? 'For a new explicit request to operate a phone app, call device_run_task rather than refusing or asking them to re-enable settings because earlier attempts failed. Its result explains any new problem. Do not retry a denied or unknown action based on readiness alone.' : 'If the user asks to operate a phone app, tell them to turn on NovaCore in system accessibility settings.'}';
    } catch (_) {
      return null;
    }
  }

  /// The pet carried a task, so native routed its tap to the task: during a
  /// call it still restores the call screen, which shows the virtual screen.
  /// Without a call the in-app picture already floats over every tab.
  void _openFromTaskPet() {
    final call = phoneVoice;
    if (call != null && call.active) {
      unawaited(
        call.onRestorePresentation?.call().catchError((Object _) => false),
      );
    }
  }

  void _overlayPermissionHint() {
    final companion = _companion;
    if (!mounted || companion == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _t(
            '允许 NovaCore 显示在其他应用上层后，切到别的 App 时也能看到任务进度。',
            'Allow NovaCore to display over other apps to see task progress while you use other apps.',
          ),
        ),
        action: SnackBarAction(
          label: _t('去允许', 'Allow'),
          onPressed: () => unawaited(
            companion.requestOverlayPermission().catchError((Object _) {}),
          ),
        ),
      ),
    );
  }

  final _scaffold = GlobalKey<ScaffoldState>();
  void _openDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    _scaffold.currentState?.openDrawer();
  }

  bool get _voiceLive =>
      phoneVoice?.active == true || phoneVoice?.connecting == true;

  /// The Nova chat's header: drawer, the pet, and a call to Nova. Which
  /// Space this is shows in the drawer.
  PreferredSizeWidget _novaBar() => NovaHomeHeader(
    avatar: petAvatarStore,
    persona: _ownPersona,
    compact: novaHomeHeaderCompact(MediaQuery.sizeOf(context)),
    language: language,
    calling: _voiceLive,
    onMenu: _openDrawer,
    onCall: _openVoice,
  );

  /// Every other root page: the bottom bar names it, so only the drawer key.
  PreferredSizeWidget _pageBar() =>
      NovaPageBar(onMenu: _openDrawer, language: language);

  Widget _drawer() {
    final host = agentCore;
    final space = widget.space;
    final calls = callController;
    final diary = _diary;
    final blocked = host == null || _mainClearBlocked(host);
    final empty =
        host == null ||
        emptyIdeaOpening(
          host.store.conversation(ConversationStore.mainId)['messages'] as List,
        );
    return NovaDrawer(
      avatar: petAvatarStore,
      language: language,
      title: 'Nova',
      subtitle: space == null
          ? _t('在这台手机上', 'On this phone')
          : _t('${space.name} · 独立运行', '${space.name} · On this device'),
      headerActions: [
        if (space != null && widget.onSwitchSpace != null)
          NovaDrawerItem(
            id: 'switch_space',
            icon: LucideIcons.arrowLeftRight,
            label: _t('切换 Space', 'Switch Space'),
            onTap: widget.onSwitchSpace,
          ),
      ],
      items: [
        NovaDrawerItem(
          id: 'call',
          // A voice chat with Nova in the app, not the AI phone calls.
          icon: LucideIcons.audioLines,
          label: _t('语音聊天', 'Voice chat'),
          subtitle: _voiceLive ? _t('通话中', 'On a call') : null,
          // Nothing to call until the voice session and the chat are up.
          onTap: _voiceLive || phoneVoice != null && chatId != null
              ? _openVoice
              : null,
        ),
        if (diary != null)
          NovaDrawerItem(
            id: 'diary',
            icon: LucideIcons.notebookPen,
            label: _t('日记', 'Diary'),
            subtitle: switch (diary.entries.firstOrNull) {
              final entry? => diaryDate(entry.day, language),
              // The real reason there is none yet (off, no model, a failure).
              null => diaryEmptyText(
                diary.state,
                language,
                enabled: diary.enabled,
                assistantName: _assistantName,
              ),
            },
            onTap: () => _openDiaryPage(diary),
          ),
        NovaDrawerItem(
          id: 'about_you',
          icon: LucideIcons.userRound,
          label: _t('关于你', 'About you'),
          onTap: () => unawaited(_workspace(5)),
        ),
        NovaDrawerItem(
          id: 'news',
          icon: LucideIcons.newspaper,
          label: _t('为你挑的资讯', 'News for you'),
          onTap: () => unawaited(_workspace(1)),
        ),
        NovaDrawerItem(
          id: 'abilities',
          icon: LucideIcons.sparkles,
          label: _t('能帮你做的事', 'What I can do'),
          subtitle: calls?.standingBy == true
              ? _t('接电话待命中', 'Answering calls')
              : null,
          chevron: true,
          onTap: () => unawaited(_abilities()),
        ),
      ],
      recent: host == null ? const [] : _recentTasks(host),
      onRecent: (id) => setState(() {
        taskChatId = id;
        _taskOpen = true;
        _tab = HomeTab.tasks;
      }),
      trailingItems: [
        NovaDrawerItem(
          id: 'new_task',
          icon: LucideIcons.squarePen,
          label: _t('开个新话题', 'New chat'),
          onTap: host == null ? null : () => unawaited(_newChat()),
        ),
        if (host != null)
          NovaDrawerItem(
            id: 'clear',
            icon: LucideIcons.trash2,
            label: _t('清空当前对话', 'Clear this conversation'),
            subtitle: blocked && !empty
                ? _t('任务进行中', 'A task is running')
                : null,
            destructive: true,
            onTap: blocked || empty ? null : () => unawaited(_clearMain()),
          ),
      ],
      onSettings: () => unawaited(_settings()),
    );
  }

  /// The five most recently active tasks that have something in them.
  List<NovaDrawerRecent> _recentTasks(AgentCoreHost host) {
    String latest(Map<String, dynamic> row) {
      final messages = row['messages'] as List? ?? [];
      return row['updated_at'] as String? ??
          (messages.isEmpty ? '' : messages.last['time'] as String? ?? '');
    }

    final rows =
        host.store.conversations
            .where(
              (c) =>
                  c['id'] != ConversationStore.mainId &&
                  (c['messages'] as List? ?? []).isNotEmpty,
            )
            .toList()
          ..sort((a, b) => latest(b).compareTo(latest(a)));
    return [
      for (final row in rows.take(5))
        (
          id: row['id'] as String,
          title:
              (row['title'] as String?) ??
              ((row['messages'] as List)
                          .where((m) => m['role'] == 'user')
                          .firstOrNull?['content']
                      as String?)
                  ?.split('\n')
                  .first ??
              _t('新任务', 'New task'),
        ),
    ];
  }

  bool _mainClearBlocked(AgentCoreHost host) =>
      host.busy ||
      host.deviceHeldByOther?.call() == true ||
      voiceDelegates?.busy == true ||
      phoneVoice?.active == true ||
      phoneVoice?.connecting == true;

  Future<void> _clearMain() async {
    final host = agentCore;
    if (host == null || _mainClearBlocked(host)) return;
    final cited = _diary?.citesConversation(ConversationStore.mainId) ?? false;
    final confirmed = await showLocalDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_t('清空当前对话？', 'Clear this conversation?')),
        content: Text(
          [
            _t(
              '当前对话的消息和上下文将被清除，长期记忆和操作记录会保留。',
              'This conversation’s messages and context will be erased. Long-term memory and action records will be kept.',
            ),
            if (cited)
              _t(
                '引用这段对话的日记也会一并删除，且不会重写。',
                'Diary entries that cite it will be deleted too and not written again.',
              ),
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_t('取消', 'Cancel')),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Nova.red),
            onPressed: () => Navigator.pop(context, true),
            child: Text(_t('清空', 'Clear')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _mainClearBlocked(host)) return;
    try {
      await host.clearConversation(
        ConversationStore.mainId,
        clearDerivedContext: () async =>
            voiceDelegates?.clearConversationContext(ConversationStore.mainId),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_t('没清掉，再试一次？', 'Didn’t clear. Try again?'))),
        );
      }
    }
  }

  /// An open task keeps only the back affordance; the tab bar says “Tasks”.
  PreferredSizeWidget _taskBar() => AppBar(
    toolbarHeight: 44,
    centerTitle: true,
    leadingWidth: 56,
    automaticallyImplyLeading: false,
    leading: IconButton(
      tooltip: _t('所有任务', 'All tasks'),
      icon: const Icon(LucideIcons.chevronLeft, size: 23),
      onPressed: () {
        FocusManager.instance.primaryFocus?.unfocus();
        setState(() {
          _taskOpen = false;
        });
      },
    ),
  );

  Widget _compactCallPanel() => PhoneVoicePanel(
    petAvatar: petAvatarStore,
    session: phoneVoice!,
    language: language,
    compact: true,
    onExpand: _expandPhoneVoice,
    onMinimize: _minimizePhoneVoice,
    onEnd: _dismissPhoneVoice,
    onSettings: () => unawaited(_voiceSettings()),
    onStart: () => unawaited(_startPhoneVoice()),
  );

  /// The compact call bar as the chat header. A task chat keeps its way back.
  PreferredSizeWidget _callBar({required bool back}) => PreferredSize(
    preferredSize: const Size.fromHeight(64),
    child: SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(back ? 0 : 8, 4, 8, 4),
        child: Row(
          children: [
            if (back)
              IconButton(
                tooltip: _t('所有任务', 'All tasks'),
                icon: const Icon(LucideIcons.chevronLeft, size: 23),
                onPressed: () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  setState(() => _taskOpen = false);
                },
              ),
            Expanded(child: _compactCallPanel()),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final host = agentCore;
    final selectedChat = chatId;
    final selectedHost = host == null || selectedChat == null
        ? host
        : voiceDelegates?.hostForConversation(selectedChat) ?? host;
    final delegatedTask =
        chatId != null && voiceDelegates?.ownsConversation(chatId!) == true;
    final hasChat = host != null && chatId != null;
    final chatShown =
        hasChat &&
        (_tab == HomeTab.chat || (_tab == HomeTab.tasks && _taskOpen));
    final fullCall = _phoneVoiceExpanded && phoneVoice != null;
    final connector = feishu;
    final profileHint = _profileHint();
    final compactCall =
        _phoneVoiceShown &&
        phoneVoice != null &&
        !fullCall &&
        (phoneVoice!.active || phoneVoice!.connecting);
    // In a chat, the call bar takes the chat header's place instead of
    // stacking under it; other pages keep their bar and show it below.
    final taskChat = _tab == HomeTab.tasks && _taskOpen && host != null;
    final callInHeader = compactCall && (_tab == HomeTab.chat || taskChat);
    final appBar = callInHeader
        ? _callBar(back: taskChat)
        : _tab == HomeTab.chat
        ? _novaBar()
        : taskChat
        ? _taskBar()
        : _pageBar();
    final page = PopScope(
      canPop: !fullCall && (_tab == HomeTab.chat || host == null),
      onPopInvokedWithResult: (didPop, _) {
        // Back closes an open drawer and nothing else.
        final scaffold = _scaffold.currentState;
        if (!didPop && scaffold != null && scaffold.isDrawerOpen) {
          scaffold.closeDrawer();
          return;
        }
        if (!didPop) {
          setState(() {
            if (fullCall) {
              _phoneVoiceExpanded = false;
            } else if (_tab == HomeTab.tasks && _taskOpen) {
              _taskOpen = false;
            } else {
              _tab = HomeTab.chat;
            }
          });
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: fullCall,
            child: TickerMode(
              enabled: !fullCall,
              child: Scaffold(
                key: _scaffold,
                backgroundColor: Nova.page,
                extendBody: true,
                appBar: appBar,
                // Rebuilt while open: a task starting greys out Clear.
                drawer: ListenableBuilder(
                  listenable: Listenable.merge([
                    ?agentCore,
                    ?voiceDelegates,
                    ?phoneVoice,
                    ?callController,
                    ?_diary,
                  ]),
                  builder: (_, _) => _drawer(),
                ),
                // Only the root pages open it from the edge; an open task
                // keeps the edge for going back.
                drawerEnableOpenDragGesture: !taskChat,
                drawerEdgeDragWidth: 24,
                bottomNavigationBar: HomeTabBarSlot(
                  tab: _tab,
                  language: language,
                  onTap: (tab) {
                    FocusManager.instance.primaryFocus?.unfocus();
                    setState(() => _tab = tab);
                  },
                ),
                body: SafeArea(
                  // Every page has a top bar, which owns the status-bar inset.
                  top: false,
                  bottom: false,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Column(
                        children: [
                          if (_localMemory != null && !_localMemory!.available)
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(
                                _t(
                                  '此 Space 的本地记忆不可用。聊天和语音仍可使用。',
                                  'Local memory is unavailable in this Space. Chat and voice still work.',
                                ),
                              ),
                            ),
                          if (compactCall && !callInHeader) _compactCallPanel(),
                          Expanded(
                            child: IndexedStack(
                              index: switch (_tab) {
                                HomeTab.chat => host == null ? 0 : 1,
                                HomeTab.tasks =>
                                  host != null && _taskOpen ? 1 : 0,
                                HomeTab.timeline => 2,
                                HomeTab.goals => 3,
                                HomeTab.me => 4,
                              },
                              children: [
                                if (host != null)
                                  ConversationHome(
                                    host: host,
                                    changes: voiceDelegates,
                                    activeConversationId: taskChatId,
                                    language: language,
                                    schedules: localSchedules,
                                    workspace: host.tools?.registry.workspace,
                                    onNew: _newChat,
                                    onCreateArtifact: (draft) =>
                                        unawaited(_newChat(draft: draft)),
                                    onOpen: (id) => setState(() {
                                      taskChatId = id;
                                      _taskOpen = true;
                                    }),
                                  )
                                else
                                  Center(
                                    child: startupError == null
                                        ? const CircularProgressIndicator()
                                        : Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(startupError!),
                                              TextButton(
                                                onPressed: () {
                                                  setState(
                                                    () => startupError = null,
                                                  );
                                                  unawaited(_openAgentCore());
                                                },
                                                child: Text(_t('重试', 'Retry')),
                                              ),
                                            ],
                                          ),
                                  ),
                                if (hasChat)
                                  LocalChatPanel(
                                    key: localConversation,
                                    onChooseModel: _chooseConversationModel,
                                    onExperienceCode: _canUseExperience
                                        ? _openExperienceCode
                                        : null,
                                    voiceBusy:
                                        phoneVoice?.active == true ||
                                        phoneVoice?.connecting == true,
                                    audioOwner: audioOwner,
                                    dictationAudio: audio,
                                    requestMicrophone: requestMicrophone,
                                    voiceSettings: voiceSettings,
                                    externalTaskBusy:
                                        voiceDelegates?.busy == true &&
                                        (voiceDelegates?.conversationId ==
                                                chatId ||
                                            voiceDelegates
                                                    ?.taskConversationId ==
                                                chatId),
                                    onCancelExternalTask: () {
                                      final task = voiceDelegates?.id;
                                      if (task != null) {
                                        voiceDelegates!.cancel(task);
                                      }
                                    },
                                    onTaskText: delegatedTask
                                        ? (text, approve) =>
                                              voiceDelegates!.continueTask(
                                                selectedChat!,
                                                text,
                                                approve: approve,
                                              )
                                        : null,
                                    onOpenTask: (id) => setState(() {
                                      taskChatId = id;
                                      _taskOpen = true;
                                      _tab = HomeTab.tasks;
                                    }),
                                    onVoiceText:
                                        phoneVoice?.active == true &&
                                            phoneVoice?.conversationId == chatId
                                        ? phoneVoice!.submitText
                                        : null,
                                    active:
                                        (_tab == HomeTab.chat ||
                                            (_tab == HomeTab.tasks &&
                                                _taskOpen)) &&
                                        !fullCall,
                                    header: _taskContext(host),
                                    phoneRun: phoneRun,
                                    floating: phoneRun == null
                                        ? null
                                        : VirtualScreenPip(
                                            key: const ValueKey('chat-pip'),
                                            tracker: phoneRun!,
                                            language: language,
                                            visible: !fullCall,
                                            onStop: _stopPhoneTask,
                                          ),
                                    host: selectedHost!,
                                    conversationId: chatId!,
                                    language: language,
                                    showProcess: showProcess,
                                    modelRevision: _modelRevision,
                                    onModelSettings: _canUseExperience
                                        ? _chooseConversationModel
                                        : _settings,
                                  )
                                else
                                  const SizedBox(),
                                TimelinePage(
                                  store: lifeHost.store ?? emptyStore,
                                  language: language,
                                  sourceTimeline: _experience
                                      ? ExperiencePersonaTimeline(
                                          personaId: widget.space!.personaId!,
                                          anchor:
                                              widget.space!.experienceSeededAt,
                                          sources: _personaSources,
                                        )
                                      : connector == null
                                      ? null
                                      : LocalProfileResults(
                                          host: connector,
                                          publication: lifeHost.publication,
                                          kind: 'timeline',
                                          repository: profileAgent?.repository,
                                          generation: profileGeneration,
                                          language: language,
                                          revision: _profileRevision,
                                          emptyHint: profileHint.hint,
                                          onAction: (draft) =>
                                              unawaited(_delegate(draft)),
                                          onOpenConnectors: profileHint.connect
                                              ? () =>
                                                    unawaited(_openConnectors())
                                              : null,
                                        ),
                                  onDiscuss: (text) =>
                                      unawaited(_delegate(text)),
                                  onStartTask: (todo) =>
                                      unawaited(_startTodoTask(todo)),
                                ),
                                _goalsPage(),
                                _myPage(),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (phoneRun != null && !chatShown)
                        Positioned.fill(
                          child: VirtualScreenPip(
                            key: const ValueKey('app-pip'),
                            tracker: phoneRun!,
                            language: language,
                            visible: !fullCall,
                            bottomInset:
                                homeTabBarExtent(
                                  MediaQuery.paddingOf(context).bottom,
                                ) +
                                8,
                            onStop: _stopPhoneTask,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (fullCall)
            Positioned.fill(
              child: PhoneVoicePanel(
                petAvatar: petAvatarStore,
                session: phoneVoice!,
                startupError: _phoneVoiceStartError,
                language: language,
                onMinimize: _minimizePhoneVoice,
                onEnd: _dismissPhoneVoice,
                onExpand: _expandPhoneVoice,
                onSettings: () => unawaited(_voiceSettings()),
                onStart: () => unawaited(_startPhoneVoice()),
                phoneRun: phoneRun,
              ),
            ),
          if (browser != null)
            Positioned.fill(
              child: BrowserOverlay(
                key: const ValueKey('browser-overlay'),
                state: browser!.view,
                webView: (_) => browserPlatformView(),
                language: language,
                topInset: MediaQuery.paddingOf(context).top + 64,
                // Clear of the call controls, or the tab bar and composer.
                bottomInset: fullCall
                    ? MediaQuery.paddingOf(context).bottom + 150
                    : homeTabBarExtent(MediaQuery.paddingOf(context).bottom) +
                          (chatShown ? 78 : 8),
              ),
            ),
        ],
      ),
    );
    return page;
  }
}

/// Runs [onResume] each time the app comes to the foreground, whatever state
/// it comes from.
class _ResumeObserver with WidgetsBindingObserver {
  _ResumeObserver(this.onResume);
  final VoidCallback onResume;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResume();
  }
}
