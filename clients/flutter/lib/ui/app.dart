import '../context/owner_gate.dart';
import 'owner_gate_notice.dart';
import 'trial_status_card.dart';
import 'keyboard_dismiss.dart';
import '../persona/persona.dart';
import '../voice/voice_remote_tasks.dart';
import '../voice/voice_self_test.dart';
import '../persona/user_name.dart';
import '../persona/user_name_editor.dart';
import '../persona/persona_page.dart';
import '../persona/profile_remark.dart';
import '../space/space_root.dart';
import '../experience/experience_reveal.dart';
import '../experience/persona.dart';
import '../experience/persona_sources.dart';
import '../experience/experience_session.dart';
import '../experience/experience_voice.dart';
import '../experience/experience_code_dialog.dart';
import '../generic/shared_ideas.dart';
import 'shared_idea_suggestions.dart';
import '../space/space_leave.dart';
import '../space/space_samples.dart';
import '../conversation/chat_voice.dart';
import '../conversation/proactive_inbox.dart';
import '../space/space_storage.dart';
import '../space/notice_prefs.dart';
import 'notification_settings_page.dart';
import '../sync/device_calls.dart' show DeviceCallError;
import '../sync/space_schedules.dart';
import '../sync/reminder_actions.dart';
import '../sync/reminder_misses.dart';
import '../sync/schedule_reminders.dart';
import '../sync/schedule_view.dart' show ScheduleSpaceView;
import '../sync/work_log.dart' show WorkModel, scheduleKey;
import 'dart:convert';
import 'dart:io';
import '../memory/local_memory_observer.dart';
import '../memory/local_memory_store.dart';
import '../personal/news_ranker.dart';
import '../personal/local_life.dart';
import '../connectors/feishu/host.dart';
import '../connectors/account_connector.dart';
import '../connectors/github/github_connector.dart';
import '../connectors/notion/notion_connector.dart';
import 'account_connect.dart';
import 'app_link_card.dart' show runMapsOpen;
import '../context/profile_agent.dart';
import '../context/profile_acceptance_diagnostics.dart';
import '../context/profile_generation_coordinator.dart';
import '../context/profile_repository.dart';
import '../context/profile_tool.dart';
import '../context/messages_read.dart';
import '../context/source_store.dart';
import '../context/secure_persistence.dart';
import 'feishu_direct_page.dart';
import 'local_profile_results.dart';
import 'nova_progress_line.dart';
import '../agent_core/schedule_tools.dart' show runScheduleTool;
import '../sync/schedule_intent.dart';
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
import '../voice/call_clips.dart';
import '../voice/speech_player.dart';
import '../voice/voice_companion.dart';
import '../voice/phone_task_pet.dart';
import 'tool_step.dart';
import '../voice/phone_voice_session.dart';
import '../voice/phone_voice_panel.dart';
import '../voice/voice_delegate.dart';
import '../voice/voice_settings.dart';
import '../voice/voice_settings_sheet.dart';
import '../voice/auto_read.dart';
import '../voice/voice_provider_factory.dart';
import '../voice/avatar/avatar_availability.dart';
import '../voice/avatar/avatar_call_page.dart';
import '../voice/avatar/avatar_contract.dart' show AvatarLook;
import '../voice/avatar/avatar_look_sheet.dart';
import '../voice/avatar/avatar_service.dart';
import '../voice/avatar/rtc/rtc_avatar_call.dart';
import '../voice/avatar/rtc/rtc_call_api.dart';
import '../voice/avatar/rtc/rtc_call_context.dart';
import '../voice/avatar/rtc/rtc_config.dart';
import '../voice/avatar/rtc/rtc_engine.dart';
import '../agent/native_chat_task.dart';
import '../agent/phone_channel.dart';
import '../agent/phone_run.dart';
import 'phone_control_page.dart';
import 'virtual_screen_pip.dart';
import '../agent_core/agent_workspace.dart';
import '../agent_core/shell_jobs.dart';
import '../agent_core/model_presets.dart' show ModelPreset;
import '../settings/model_settings_backend.dart'
    show LocalModelSettingsBackend, SavedProvider;
import '../agent_core/workspace_shell.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'conversation_home.dart';
import 'model_settings_editor.dart' show showChoiceSheet;
import 'timeline_page.dart';
import '../agent_core/model_client.dart';
import '../personal/diary_material.dart';
import '../personal/local_diary.dart';
import 'diary_page.dart';
import '../personal/commands.dart';
import 'my_overview.dart';
import 'profile/profile_page.dart';
import 'profile/profile_view.dart';
import 'glass.dart';
import 'home_tab_bar.dart';
import 'home_widgets.dart';
import '../permissions/system_permissions.dart';
import '../apple/alarm_book.dart';
import '../apple/apple_connector.dart';
import '../weather/weather_brief.dart';
import '../weather/weather_connector.dart';
import '../location/location_connector.dart';
import '../photos/photo_evidence_source.dart';
import '../photos/photo_index.dart';
import '../photos/photo_insight.dart';
import '../photos/photo_summary.dart';
import 'device_picker_sheet.dart' show deviceIcon, devicePresence;
import 'device_menu.dart';
import 'task_device_filter.dart';
import 'task_mode_key.dart';
import '../agent_core/model_settings.dart';
import '../agent_core/chatgpt_accounts.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringSimulation, Tolerance;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'dart:math' as math;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import '../telemetry/telemetry.dart';
import 'privacy_data_page.dart';
import 'motion.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_audio/channel_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/app_update_check.dart';
import '../services/app_version.dart';
import '../services/preferences.dart';
import '../personal/personal_store.dart';
import 'package:nova_audio/nova_audio.dart';
import 'devices_page.dart';
import 'workbench_page.dart';
import 'components.dart';
import 'alarm_views.dart';
import 'connectors_page.dart';
import 'photo_settings_page.dart';
import 'progress_phrases.dart';
import 'appearance.dart';
import 'settings_sheet.dart';
import 'settings_page.dart';
import 'home_header.dart';
import 'ideas_sheet.dart';
import 'assistant_home_page.dart';
import 'profile/knowledge_card.dart';
import 'artifacts_page.dart';
import 'pet_avatar.dart';
import 'provider_credentials_sheet.dart';
import 'theme.dart';
import '../agent/local_agent.dart';
import 'native_abilities.dart';
import '../personal/life_host.dart';
import '../agent_core/agent_core_host.dart';
import '../agent_core/background_execution.dart';
import '../agent_core/ios_model_client.dart';
import '../agent_core/model_activity.dart';
import '../context/evidence_source.dart';
import '../context/local_evidence_sources.dart';
import '../local_models/tool_intent.dart';
import '../local_models/local_model_catalog.dart';
import '../local_models/local_model_client.dart';
import 'usage_page.dart';
import '../local_models/local_runtime.dart';
import '../local_models/local_model_selections.dart';
import '../local_models/local_model_manager.dart';
import '../local_models/offline_voice_auto_enable.dart';
import 'local_chat_models_page.dart';
import 'local_model_row.dart';
import '../agent_core/tool_registry.dart';
import '../agent_core/skill_store.dart';
import 'skills_settings_page.dart';
import '../agent_core/tool_owner.dart';
import '../agent_core/web_fetch.dart';
import '../agent_core/web_search.dart';
import '../browser/browser_overlay.dart';
import '../browser/browser_policy.dart';
import '../browser/browser_session.dart';
import '../browser/channel_browser_port.dart';
import 'browser_logins_page.dart';
import 'quick_entry_page.dart';
import 'dev_test_cases.dart';
import '../experience/get_started.dart';
import '../conversation/task_titles.dart';
import '../conversation/message_tags.dart';
import '../dev/demo_seed.dart' show DemoSeed, DemoSeedScope;
import '../conversation/share_inbox.dart';
import '../mcp/mcp_hub.dart';
import 'mcp_page.dart' show McpServerRows;
import '../agent_core/provider_credentials.dart';
import '../agent_core/dev_key_seed.dart';
import 'package:path_provider/path_provider.dart';
import '../conversation/local_chat_panel.dart';
import '../conversation/local_conversation_store.dart';
import 'task_notifications.dart';
import 'nova_notice.dart';
import 'pending_delete.dart';
import '../sync/settings_sync.dart';
import '../sync/phone_credentials.dart';
import '../sync/space_logs.dart';
import '../sync/derived_log.dart' show DerivedResults;
import '../sync/space_sync.dart' show SpaceSync;
import '../sync/hub_client.dart' show HubFailure;
import '../ledger/ledger.dart' show LedgerFailure;
import '../sync/peer_tools.dart';
import '../sync/space_approvals.dart';
import 'app_layer.dart';
import 'app_update_ui.dart';
import 'space_task_cards.dart';
import '../sync/space_task_runner.dart';
import '../sync/space_tasks.dart';
import 'space_approval_cards.dart';
import '../sync/background_owner.dart';
import '../dev/dev_proactive.dart' show DevProactiveOwner;
import '../sync/device_mention.dart' show mentionReply;
import '../sync/device_targets.dart';
import '../sync/owner_prefs.dart';
import '../sync/task_mode.dart';

export 'home_tab_bar.dart' show BottomAppBarTabs;

part 'app_connectors.dart';
part 'app_models.dart';
part 'app_settings.dart';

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
  // Chats, events, memory and items on this phone are sources already;
  // Feishu is one optional source among those in Connectors.
  if (!configured) {
    return (
      hint: zh
          ? '和我聊聊，或记下日程和事项，我会自动整理到这里。也可以在连接器里接入更多数据源。'
          : 'Chat with me or add events and items, and I’ll organize them here. You can connect more sources in Connectors.',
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
        ? '还没有可显示的近况。资料按空间隔离，其他空间的记录不会出现在这里。'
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

  /// The palette chosen in Settings, laid over [child] (the navigator).
  Widget _appearance(Widget? child) => ListenableBuilder(
    listenable: Listenable.merge([NovaAppearance.theme, NovaAppearance.accent]),
    builder: (context, _) {
      final forced = NovaAppearance.brightnessFor(NovaAppearance.theme.value);
      final tint = NovaAppearance.accent.value;
      final app = NovaBrightness(
        brightness: forced,
        tint: tint,
        child: SharedIdeasScope(
          notifier: _sharedIdeas,
          // A Builder so the background re-reads the palette when it flips.
          child: Builder(
            builder: (_) =>
                DecoratedBox(decoration: novaBackground, child: child),
          ),
        ),
      );
      // Always wrapped, so switching modes never remounts the navigator.
      return Theme(
        data: forced == null && tint == NovaTint.nova
            ? Theme.of(context)
            : novaTheme(
                forced ?? MediaQuery.platformBrightnessOf(context),
                tint,
              ),
        child: app,
      );
    },
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: novaTheme(),
    darkTheme: novaTheme(Brightness.dark),
    // The app follows the system; a palette and the app language chosen in
    // Settings are laid over every route here, so MaterialApp itself never has
    // to be rebuilt.
    // iOS's Reduce Motion reaches the motion language through here.
    builder: (context, child) => NovaReduceMotion(
      child: ValueListenableBuilder<Locale?>(
        valueListenable: NovaAppearance.locale,
        builder: (context, locale, _) => Localizations.override(
          context: context,
          locale: locale,
          // A tap on empty space puts the keyboard away, on every route
          // and over a call too.
          child: NovaKeyboardDismiss(
            child: _appearance(NovaAppLayerHost(child: child)),
          ),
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
  String get _assistantName => assistantNameIn(
    _ownPersona?.persona.name ?? defaultAssistantName,
    language,
  );

  /// `profile.set_user_name`: what the assistant calls the user from now on.
  Future<Map<String, dynamic>> _saveUserName(String name) async {
    final value = name.trim();
    if (!userNameValid(value)) {
      return {'status': 'failed', 'reason': 'invalid_name', 'effects': 'none'};
    }
    // Said in, or by the model answering, the chat on screen.
    await UserNameStore.shared.setFromChat(value, conversationId: chatId);
    return {'status': 'completed', 'name': value};
  }

  /// The tab, 「关于小雨」 and the prompts follow the name as soon as it is
  /// saved.
  void _userNameChanged() {
    activeUserName = UserNameStore.shared.name;
    if (mounted) setState(() {});
  }

  void _personaChanged() {
    announceAssistantName(_assistantName);
    if (mounted) setState(() {});
  }

  final _experienceSession = ExperienceSession();

  /// The avatar look is offered only to a redeemed experience code whose
  /// gateway lists characters; nobody else sees any of it.
  late final _avatarService = AvatarService(
    token: () async => _experienceSession.token(
      await _experienceSession.enrolledTester(),
      'avatar',
    ),
    origin: ExperienceSession.origin,
    cacheDirectory: getApplicationCacheDirectory,
  );

  /// Avatar video enlarged rather than whole; restored with the preferences.
  final _avatarZoom = ValueNotifier<bool>(false);
  late final _avatarAvailability = AvatarAvailability(
    enrolled: () async =>
        _canUseExperience && await _experienceSession.active(),
    fetch: () async =>
        _rtcOrigin == null ? const [] : await _avatarService.characters(),
  )..addListener(_avatarChanged);
  // A code redeemed anywhere (settings, the sample chooser, the chat) may
  // open calls and dictation, and changes what Me says about the trial.
  // Pausing or resuming the trial changes the same things.
  late final StreamSubscription<void> _redeemed = ExperienceSession.changed
      .listen((_) {
        unawaited(_avatarAvailability.refresh());
        _readExperienceEnrolled();
        // Composers re-check whether they can dictate.
        VoiceSettings.saved.value++;
      });
  AvatarHint? _avatarHint;

  /// Where avatar calls go over TRTC; with none this build offers no avatar.
  static final _rtcOrigin = rtcOriginFromEnvironment();
  RtcAvatarCall? _rtcCall;

  /// The look [_rtcCall] shows.
  String? _rtcCharacter;
  bool _lookDot = false, _switchingLook = false;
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

  /// Thinking and steps, per kind of chat: see [Preferences.showProcess].
  bool showProcessMain = false, showProcessTask = true;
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
    createTts: (config) => createVoiceTts(
      config,
      language: language,
      feature: UsageFeature.readAloud,
    ),
  );
  PhoneVoiceSession? phoneVoice;
  CallController? callController;
  CallRecordStore? callRecords;
  bool _callSheetOpen = false, _resumeVoiceAfterCall = false;
  VoiceDelegateBridge? voiceDelegates;
  (bool, bool, bool)? _voiceUiState;
  late final voiceSettings = VoiceSettings(
    experience: _canUseExperience
        ? (slot) => experienceVoice(_experienceSession, slot)
        : null,
    experienceHeld: _canUseExperience ? _experienceSession.active : null,
  );
  bool _phoneVoiceShown = false, _phoneVoiceExpanded = false;
  bool _phoneVoiceStarting = false;

  /// Completes when the call start under way ([_phoneVoiceStarting]) ends.
  Completer<void>? _phoneVoiceStarted;

  /// The look sheet is open or its switch is under way.
  bool _choosingLook = false;

  /// The running call hears and speaks on the phone (the mint dot).
  bool _callOnDevice = false;

  /// The running call goes through the experience gateway.
  bool _callExperience = false;

  Future<CallClips?> _callClips() => callClipsFor(
    presetId: _ownPersona?.persona.preset,
    avatar: petAvatarStore,
  );
  bool _phoneVoiceWasActive = false, _phoneVoiceWasConnecting = false;
  String? _phoneVoiceStartError, _reportedCleanupError;
  final localConversation = GlobalKey<LocalChatPanelState>();
  PhoneChannel? phoneChannel;
  PhoneRunTracker? phoneRun;
  NativeChatTaskRunner? nativeTasks;

  /// The agent's own browser; only where a native WebView host exists.
  BrowserSession? browser;

  /// Keeps the chat's last lines above the browser's question strip.
  final _chatReserve = ValueNotifier<double>(0);

  /// One companion for the call and the phone-task pet: the native channel has
  /// a single callback handler.
  NativeVoiceCompanion? _companion;
  PhoneTaskPet? _taskPet;
  void Function()? _unbindPipAvatar;
  PetAvatarStore? _petAvatarStore;
  HomeTab _tab = HomeTab.chat;

  /// The Tasks tab's section; it sits under the pet in the header.
  HomeSegment _taskSegment = HomeSegment.all;

  void _selectTaskSegment(HomeSegment segment) =>
      setState(() => _taskSegment = segment);

  AgentCoreHost? agentCore;
  TaskOutcomeNotifier? _taskNotifier;
  TaskTitler? _taskTitler;
  MessageTagger? _messageTagger;
  AgentCoreHost? _hintHost;
  LocalMemoryStore? _localMemory;

  /// The photo library as tagged on this phone (iOS, personal standalone
  /// Space only); null elsewhere and until its file is open.
  PhotoIndexer? _photos;
  Future<void>? _photosOpening;

  /// The Weather connector (iOS, personal standalone Space only).
  WeatherConnector? _weather;
  WeatherBrief? _weatherBrief;
  LocationConnector? _location;

  /// Apple Maps, Apple Music and Alarms (iOS, personal standalone Space only).
  final Map<AppleConnectorKind, AppleConnector> _apple = {};
  bool _agentCoreOpening = false;
  FeishuHost? feishu;
  int _profileRevision = 0;
  (int, String, bool)? _profileUiState;
  ProfileAgent? profileAgent;
  ProfileAcceptanceDiagnostics? _profileDiagnostics;
  LocalMemoryObserver? _memoryObserver;
  Timer? _memoryObserverTimer;

  ConversationStore? _memoryObserverStore;

  /// How long the chat must stay quiet before a round of on-device memory:
  /// short enough to come before a phone's auto-lock, since the engine never
  /// runs in the background, and long enough not to interrupt a conversation.
  static const _memoryObserverIdle = Duration(seconds: 45);

  /// A round of on-device memory once the chat has been idle for
  /// [_memoryObserverIdle] (every streaming change, new message or selection
  /// restarts the wait), or right away when the user leaves or switches the
  /// conversation on screen. Never while a reply is streaming.
  void _scheduleMemoryObserver() {
    _memoryObserverTimer?.cancel();
    if (_memoryObserver == null) return;
    _memoryObserverTimer = Timer(_memoryObserverIdle, () {
      if (!mounted) return;
      if (ModelActivity.busy) return _scheduleMemoryObserver();
      if (!BackgroundGate.allows(BackgroundWork.extraction)) return;
      unawaited(_memoryObserver?.run());
    });
  }

  void _memoryObserverNow() {
    _memoryObserverTimer?.cancel();
    if (mounted &&
        !ModelActivity.busy &&
        BackgroundGate.allows(BackgroundWork.extraction)) {
      unawaited(_memoryObserver?.run());
    }
  }

  /// The conversation on screen at the last build, null when none was.
  String? _chatOnScreen;

  /// Leaving a conversation (another tab, closing it, or opening another)
  /// is a natural pause: remember from it now instead of waiting.
  void _noteChatOnScreen(String? id) {
    final left = _chatOnScreen != null && _chatOnScreen != id;
    _chatOnScreen = id;
    if (left) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _memoryObserverNow());
    }
  }

  ProfileGenerationCoordinator? profileGeneration;

  /// D14: whether this device updates the Timeline and profile while another
  /// device of the Space owns that work.
  OwnerGate? ownerGate;
  String? _demoRemark;

  /// What the run under way last said, for NearSide's progress line.
  ProfileProgress? profileProgress;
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

  /// Services reached with the user's own account; each offers tools only
  /// while connected.
  late final GitHubConnector _github = GitHubConnector();
  late final NotionConnector _notion = NotionConnector();
  late final List<AccountConnector> _accounts = [_github, _notion];

  /// Calendar, reminders and notifications, asked for only when needed: a tap
  /// on Connect, or the first task that would use them.
  late final PermissionCoordinator _permissions = PermissionCoordinator()
    ..observeLifecycle();
  Set<PermissionPart>? _evidenceGrants;

  /// A new Calendar or Reminders grant gives the profile fresh evidence; the
  /// first reading is only the baseline, so a cold start never wakes it.
  void _onPermissionsChanged() {
    final granted = {
      for (final part in const [
        PermissionPart.calendar,
        PermissionPart.reminders,
      ])
        if (_permissions.part(part) == PermissionStatus.granted) part,
    };
    final previous = _evidenceGrants;
    _evidenceGrants = granted;
    // The empty Timeline offers Connectors only while no calendar is allowed.
    if (previous != null &&
        (previous.length != granted.length || !previous.containsAll(granted)) &&
        mounted) {
      setState(() {});
    }
    if (previous != null && !previous.containsAll(granted)) {
      profileGeneration?.wake();
    }
  }

  /// The Bailian key the remote lookups last loaded with: a key saved from
  /// any screen (models, voice, settings) reconnects search and maps.
  StreamSubscription<void>? _credentialChanges;

  /// Conversation selection changes from anywhere (an Undo after the sheet
  /// closed, a model deleted), folded into one rebuild per frame.
  StreamSubscription<void>? _selectionChanges, _accountChanges;
  bool _selectionQueued = false;

  void _selectionChanged() {
    if (_selectionQueued) return;
    _selectionQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _selectionQueued = false;
      if (!mounted) return;
      _update(() => _modelRevision++);
      unawaited(_readOnDevice());
      profileGeneration?.wake();
      _scheduleMemoryObserver();
      unawaited(_diary?.check());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The user's own search key first, then the hosted sources that need none.
  late final WebSearch _webSearch = WebSearch([
    _mcp.searchSource,
    ...WebSearch.keyless(),
  ]);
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
    // Settings opens on these rows as last read: keep them current.
    if (_settingsRowsRead) unawaited(_readSettingsRows());
    unawaited(_takeShared());
    unawaited(_takeOpenedTask());
    unawaited(_takeReminderActions());
    unawaited(_takeReminderMisses());
    _reminders?.refresh(force: true);
    // At or after 9:00 today's weather comes in; tomorrow's is booked.
    unawaited(_weatherBrief?.refresh());
    unawaited(_takeWidgetRoute());
    // Setup may have been finished in system settings meanwhile.
    unawaited(callController?.refreshStanding());
    // New photos since the last visit, or access changed in Settings.
    // Until that run has checked the index, readers get nothing: the
    // selection may have shrunk while NearSide was away.
    if (_photos case final photos?) photos.recheck();
    // 15 §P4: tasks handed to the phone run only in the foreground.
    _tasks.poke();
    unawaited(_reportSetup());
    // A sideloaded build looks for a newer release at most once a day.
    unawaited(AppUpdateChecker.shared.autoCheck());
  });

  /// Today's setup snapshot for usage statistics: which kind of model and
  /// voice path is in use, never an address, key or model name. Read from
  /// what is saved on the device only: no token refresh, no trial lease.
  Future<void> _reportSetup() async {
    final telemetry = Telemetry.instance;
    await telemetry.ready;
    if (!telemetry.usage || !mounted) return;
    try {
      telemetry.setup('text_provider', await _savedTextProvider());
      final voice = await voiceSettings.readDraft();
      telemetry.setup(
        'voice_mode',
        voice == null
            ? 'none'
            : (voice.pipeline == VoicePipeline.integrated
                      ? 'integrated_${voice.integratedProfile.name}'
                      : 'cascaded_${voice.asrProvider.name}')
                  .toLowerCase(),
      );
      telemetry.setup('space_mode', widget.space?.mode.name ?? 'standalone');
    } catch (_) {}
  }

  Future<String> _savedTextProvider() async {
    final settings = agentCore?.settings ?? ModelSettings();
    if (await settings.chatGpt.active() != null) return 'chatgpt';
    final record = await settings.readConversationDraft();
    if (record == null) return 'none';
    final protocol = ModelProtocol.values.asNameMap()[record['protocol']];
    final model = record['model'];
    if (protocol == ModelProtocol.local) return 'local';
    final endpoint = record['endpoint'];
    if (model is! String || endpoint is! String) return 'custom';
    try {
      // Only classified: the placeholder key never leaves this method.
      return telemetryProviderOf(
        ModelConfiguration(
          endpoint: endpoint,
          model: model,
          key: 'saved',
          protocol: protocol ?? ModelProtocol.chatCompletions,
        ),
      );
    } catch (_) {
      return 'custom';
    }
  }

  /// Once, a moment after the shell first shows: the usage statistics
  /// question (board ①). Waits for the counter to load its preferences.
  Future<void> _askTelemetry() async {
    final telemetry = Telemetry.instance;
    for (var i = 0; i < 20 && !telemetry.opened; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted || !telemetry.shouldAsk) return;
    if (_shellRoute?.isCurrent == false) return;
    await askTelemetryOnce(context, language: language);
    unawaited(_reportSetup());
  }

  bool _takingShared = false;

  /// More was shared than one message: the next goes once this one is sent.
  bool _moreShared = false;

  /// The "comes in once sent" note is shown once per wait.
  bool _sharedWaitShown = false;

  /// A leaf of the shell's tree that asks for the shell's route. Asked
  /// through the shell's own context, every push and pop over the shell
  /// would rebuild all of it (the dependency never goes away); asked through
  /// this leaf, only the leaf rebuilds.
  final _routeProbe = GlobalKey(debugLabel: 'shell-route');

  /// The route the shell stands on; null before its first build.
  ModalRoute<Object?>? get _shellRoute {
    final probe = _routeProbe.currentContext;
    return probe == null ? null : ModalRoute.of(probe);
  }

  /// The home-screen widgets: what they show and where their taps lead.
  final _homeWidgets = HomeWidgets();
  bool _homeWidgetAvatarWatched = false;
  ChangeNotifier? _homeWidgetSchedules;
  ChangeNotifier? _homeWidgetNews;

  /// Hands the widgets today's todos, the brief and the portrait. Cheap to
  /// call on every build: the snapshot is made at most once a second.
  void _publishHomeWidgets() {
    // A trial Space is someone else's sample: the widgets keep the user's own.
    if (_experience) return;
    // A scheduled task's next time changes without a rebuild of this.
    final schedules = localSchedules?.repository;
    if (!identical(schedules, _homeWidgetSchedules)) {
      _homeWidgetSchedules?.removeListener(_publishHomeWidgets);
      schedules?.addListener(_publishHomeWidgets);
      _homeWidgetSchedules = schedules;
    }
    // Nor does a news refresh, which only the News page listens to.
    final news = lifeHost.store?.news;
    if (!identical(news, _homeWidgetNews)) {
      _homeWidgetNews?.removeListener(_publishHomeWidgets);
      news?.addListener(_publishHomeWidgets);
      _homeWidgetNews = news;
    }
    _homeWidgets.publish(() {
      final life = lifeHost.store?.snapshot?.object('life');
      return homeWidgetSnapshot(
        todos: life?['todos'] as List? ?? const [],
        goals: life?['goals'] as List? ?? const [],
        schedules: schedules?.items ?? const [],
        news: news?.snapshot()['items'] as List? ?? const [],
        timeline: profileAgent?.repository.value,
        assistantName: _assistantName,
        language: language,
        space: widget.space?.id,
      );
    });
    final pets = petAvatarStore;
    if (!_homeWidgetAvatarWatched) {
      _homeWidgetAvatarWatched = true;
      pets.addListener(_publishHomeWidgets);
      // A new brief or opening line rebuilds only the timeline, not this.
      _profileChanges.addListener(_publishHomeWidgets);
      // The persona finishing its load decides the default portrait.
      PersonaStore.shared.addListener(_publishHomeWidgets);
    }
    // Waits for the persona too: its preset decides the default portrait, so a
    // cold start never pushes NearSide first.
    if (pets.loaded && !pets.busy && (_ownPersona?.loaded ?? true)) {
      // A video portrait reaches the native widget as its poster.
      final file = pets.stillPath;
      unawaited(
        _homeWidgets.setAvatar(
          space: widget.space?.id,
          // Both parts: a broken custom file falls back to the preset, and a
          // preset change then still reaches the widget.
          key: '${file ?? ''}|${pets.defaultAsset}',
          file: file,
          asset: pets.defaultAsset,
        ),
      );
    }
  }

  /// A widget tap: the timeline, the chat ready to type, or a voice call.
  Future<void> _takeWidgetRoute() async {
    // The tap is kept natively until there is a chat to open.
    if (agentCore == null) return;
    final taken = await _homeWidgets.takeRoute(space: widget.space?.id);
    if (taken == null || !mounted) return;
    // The widget showed another Space: that one opens and its shell
    // follows the tap. One that is gone leaves the tap here.
    final tap = await HomeWidgets.follow(
      taken,
      current: widget.space?.id,
      open: HomeWidgetSpaces.of(context),
    );
    if (tap == null || !mounted) return;
    final route = tap.route;
    final shell = _shellRoute;
    Navigator.of(context).popUntil((r) => r == shell || r.isFirst);
    switch (route) {
      case HomeWidgetRoute.timeline:
        setState(() => _tab = HomeTab.timeline);
      case HomeWidgetRoute.chat:
        setState(() => _tab = HomeTab.chat);
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => localConversation.currentState?.focusInput(),
        );
      case HomeWidgetRoute.voice:
        setState(() => _tab = HomeTab.chat);
        _openVoice();
      case HomeWidgetRoute.news:
        unawaited(_workspace(1));
    }
  }

  /// A notification the user tapped opens its message, or else its task.
  Future<void> _takeOpenedTask() async {
    // The tap is kept natively until there is a chat to open it in.
    if (agentCore == null) return;
    final opened = await ScheduleWake.takeOpened();
    final host = agentCore;
    if (!mounted || host == null) return;
    final message = opened == null
        ? null
        : (
            task: opened.task,
            conversation: opened.conversation,
            message: opened.message,
          );
    if (openedMessage(message) case final target?) {
      await _openMessage(target.conversation, target.message);
    } else if (opened?.task case final id?) {
      _openTask(id);
    } else if (opened?.todo != null) {
      // A todo's reminder: 朝暮 shows it on its day, with its reminder.
      setState(() => _tab = HomeTab.timeline);
    }
  }

  /// Imports settled scheduled runs into the main conversation now.
  void Function()? _syncScheduledResults;

  /// Opens [conversation] at message [messageId]. A message not on this
  /// phone yet (the conversation sync or a scheduled result is bringing it)
  /// is waited for a while; without it the conversation opens at its end.
  Future<void> _openMessage(String conversation, String messageId) async {
    final host = agentCore;
    if (host == null) return;
    var shown = _openTask(conversation);
    _syncScheduledResults?.call();
    final found = await waitForMessage(host.store, conversation, messageId);
    if (!mounted || !found) return;
    // A conversation that only just arrived opens now.
    shown = shown || _openTask(conversation);
    if (!shown) return;
    await WidgetsBinding.instance.endOfFrame;
    final panel = localConversation.currentState;
    if (!mounted ||
        panel == null ||
        !panel.widget.active ||
        panel.widget.conversationId != conversation) {
      return;
    }
    await panel.revealMessage(messageId);
  }

  /// Conversations already told the on-device model has no tools.
  final _toolHinted = <String>{};

  /// The on-device model has no tools: when a message plainly needs them,
  /// say so once per conversation, with the way to a cloud model.
  void _hintToolsOnDevice() {
    final host = agentCore;
    final id = host?.activeConversationId;
    if (host == null || !host.busy || id == null || !_chatOnDevice.value) {
      return;
    }
    if (_toolHinted.contains(id)) return;
    final row = host.store.conversations
        .where((c) => c['id'] == id)
        .firstOrNull;
    final last = (row?['messages'] as List? ?? [])
        .whereType<Map>()
        .where((m) => m['role'] == 'user')
        .lastOrNull;
    final text = last?['content'];
    if (text is! String || !needsTools(text)) return;
    _toolHinted.add(id);
    NovaFloatingNotice.show(
      context,
      title: _t('本地模型用不了工具', 'The on-device model has no tools'),
      detail: _t(
        '待办、日程、搜索这类事要换成云端模型',
        'To-dos, calendar and search need a cloud model',
      ),
      tone: NovaNoticeTone.warning,
      actionLabel: _t('换云端', 'Switch'),
      onAction: () => unawaited(_openSetting('chat_model')),
      onTap: () => unawaited(_openSetting('chat_model')),
    );
  }

  /// Opens a task from anywhere: a notice, a notification or a link. Pages
  /// pushed over the home screen (settings, the drawer's pages) are closed
  /// first, or the switch would happen out of sight underneath them.
  bool _openTask(String id) {
    final host = agentCore;
    if (!mounted || host == null) return false;
    final main = id == ConversationStore.mainId;
    if (!main && !host.store.conversations.any((c) => c['id'] == id)) {
      return false;
    }
    Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
    setState(() {
      if (main) {
        _tab = HomeTab.chat;
      } else {
        taskChatId = id;
        _taskOpen = true;
        _tab = HomeTab.tasks;
      }
    });
    return true;
  }

  /// Moves what was shared to NearSide from outside the app into the main chat.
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
          NovaFloatingNotice.show(
            context,
            title: _t('有分享给 NearSide 的内容', 'Something was shared to NearSide'),
            detail: _t(
              '发完当前输入后再回来就会放进来',
              'It comes in once what you are typing is sent',
            ),
            tone: NovaNoticeTone.info,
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
    NovaAppLayer.instance.show(_approvalLayer);
    _redeemed;
    ExperienceReveal.revealed.addListener(_revealChanged);
    unawaited(ExperienceReveal.load());
    OnDeviceDot.openModels = () => unawaited(_openSetting('chat_model'));
    WidgetsBinding.instance.addObserver(_resumed);
    unawaited(AppUpdateChecker.shared.autoCheck());
    unawaited(AutoRead.load());
    ScheduleWake.onOpened(() => unawaited(_takeOpenedTask()));
    _homeWidgets.onRoute(() => unawaited(_takeWidgetRoute()));
    unawaited(_mcp.reload());
    for (final account in _accounts) {
      unawaited(account.open().catchError((Object _) {}));
    }
    if (devKeysEnabled) unawaited(seedDevKeys());
    unawaited(
      ProviderCredentials()
          .resolve(McpHub.bailianEndpoint)
          .then((c) => _mcpKey = c?.key, onError: (Object _) => null),
    );
    _credentialChanges = ProviderCredentials.changes.listen((_) {
      unawaited(_mcpKeyChanged().catchError((Object _) {}));
    });
    _permissions.addListener(_onPermissionsChanged);
    unawaited(_permissions.refresh());
    _spaceLeave = SpaceLeaveScope.read(context)?..add(_leaveLoss);
    SpaceStorage.runScoped(SpaceStorage.active, _initialize);
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(_askTelemetry());
    }
    unawaited(_reportSetup());
  }

  void _initialize() {
    phoneChannel =
        widget.phoneChannel ??
        (nativePhoneBridgeAvailable ? const NativePhoneChannel() : null);
    phoneRun = phoneChannel == null
        ? null
        : (PhoneRunTracker(phoneChannel!)..start());
    if (!kIsWeb && (Platform.isIOS || Platform.isAndroid)) {
      browser = BrowserSession(
        port: ChannelBrowserPort(
          // Android has no guard yet that keeps websites off this device.
          allowLoopback: Platform.isIOS,
          workspaceRoot: () => agentCore?.tools?.registry.workspace?.root.path,
        ),
        // Android's host opens neither workspace files nor local servers.
        policy: BrowserPolicy(ownPages: Platform.isIOS),
      )..onUserStop = _stopBrowserTurn;
    }
    // Native tells the chat when the command NearSide keeps running changes.
    if (!kIsWeb && Platform.isIOS) ShellJobs.instance.attach();
    lifeHost = widget.lifeHost ?? LifeHost();
    lifeHost.addListener(_lifeChanged);
    // At once, so the Space this one replaces never lends it its sources.
    _registerEvidenceSources();
    PersonaStore.shared.addListener(_personaChanged);
    _personaChanged();
    UserNameStore.shared.addListener(_userNameChanged);
    // Each Space keeps its own name; this screen is rebuilt per Space.
    if (widget.space case final space?) {
      unawaited(UserNameStore.shared.load(space: space));
    }
    _userNameChanged();
    unawaited(lifeHost.open().catchError((Object _) {}));
    unawaited(maybeRunVoiceSelfTest(voiceSettings.read));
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
        // Never the experience voice here: the other party's audio would go
        // through our gateway.
        voiceReady: () async =>
            await voiceSettings.read(allowExperience: false) != null,
        openVoiceSettings: () async {
          if (mounted) {
            await showVoiceSettings(context, voiceSettings, language: language);
          }
        },
        createProvider: () async {
          final config = await voiceSettings.read(allowExperience: false);
          return config == null
              ? null
              : createVoiceProvider(config, language: language);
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
    } else if (companion != null && !kIsWeb && Platform.isIOS) {
      // The call's picture-in-picture shows the selected persona's portrait.
      unawaited(
        bindTaskAvatar(
          companion,
          petAvatarStore,
          onError: (Object _, StackTrace _) {},
        ).then((unbind) {
          if (mounted) {
            _unbindPipAvatar = unbind;
          } else {
            unbind();
          }
        }, onError: (Object _) {}),
      );
    }
    language =
        WidgetsBinding.instance.platformDispatcher.locale.languageCode == 'zh'
        ? 'zh'
        : 'en';
    unawaited(_openAgentCore());
    unawaited((feishu ??= FeishuHost()).open().catchError((Object _) {}));
    unawaited(_watchOfflineVoice());
    // Nothing is asked at launch: calendar, reminders and notifications are
    // requested from Connectors or by the first task or reminder needing them.
    _bindReminders();
    ScheduleWake.onReminderAction(() => unawaited(_takeReminderActions()));
    unawaited(_takeReminderActions());
    unawaited(_takeReminderMisses());
  }

  /// Reminders that could not show here, marked on their todos; the marks
  /// go once the todo moves on or notifications are back.
  Future<void> _takeReminderMisses() async {
    final misses = ReminderMisses.shared;
    await misses.load();
    misses.add(await ScheduleWake.takeUndelivered());
    final readiness = await ScheduleWake.reminderReadiness();
    if (!mounted || lifeHost.store?.snapshot == null) return;
    misses.prune(
      _todoRows(),
      notificationsOn: readiness?.notifications == 'granted',
    );
  }

  OfflineVoiceAutoEnable? _offlineVoice;

  /// A finished offline voice download is put to use at once; see
  /// [OfflineVoiceAutoEnable]. Null off iOS and Android, where there is no
  /// voice pack.
  Future<void> _watchOfflineVoice() async {
    final manager = await LocalRuntime.instance.manager();
    if (manager == null || !mounted || _offlineVoice != null) return;
    _offlineVoice = OfflineVoiceAutoEnable(
      manager: manager,
      settings: voiceSettings,
      onAdopted: _offlineVoiceAdopted,
    );
    // A pack installed before this existed gets the same treatment at launch.
    unawaited(_offlineVoice!.adoptInstalled());
  }

  void _offlineVoiceAdopted(LocalVoiceAdoption adoption) {
    if (!mounted) return;
    NovaFloatingNotice.show(
      context,
      title: adoption.adopted?.localFastLlm == true
          ? _t('通话已改为全程离线', 'Calls now run fully offline')
          : _t('已改用离线语音', 'Now using offline voice'),
      tone: NovaNoticeTone.success,
      actionLabel: _t('撤销', 'Undo'),
      onAction: () => unawaited(_undoOfflineVoice(adoption)),
      actionButtonKey: const ValueKey('offlineVoice.undo'),
      duration: const Duration(seconds: 8),
    );
  }

  Future<void> _undoOfflineVoice(LocalVoiceAdoption adoption) async {
    // Undoing is the user's answer: no later launch or download overrides it.
    await OfflineVoiceAutoEnable.markDeclined();
    final restored = await voiceSettings.undoLocalVoice(adoption);
    if (!mounted) return;
    NovaFloatingNotice.show(
      context,
      title: restored
          ? _t('已改回原来的语音设置', 'Voice settings restored')
          : _t(
              '语音设置之后又改过，没有撤销',
              'Voice settings changed since, so nothing was undone',
            ),
      tone: restored ? NovaNoticeTone.success : NovaNoticeTone.warning,
    );
  }

  Future<void> _restorePreferences() async {
    final saved =
        widget.preferences ??
        Preferences(await SharedPreferences.getInstance());
    if (mounted) {
      setState(() {
        preferences = saved;
        language = saved.language(language);
        showProcessMain = saved.showProcess(mainChat: true);
        showProcessTask = saved.showProcess(mainChat: false);
        _avatarHint = AvatarHint(
          seen: saved.avatarHintSeen,
          save: saved.saveAvatarHintSeen,
        );
      });
      _avatarZoom.value = saved.avatarZoom;
      unawaited(_avatarAvailability.refresh());
      NovaAppearance.setLanguage(language);
      Telemetry.instance.language = language;
      announceAssistantName(_assistantName);
    }
    await saved.retireRuntimeConnection();
  }

  /// Standalone Space chat owns local execution.
  Future<void> _openAgentCore({bool again = false}) async {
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
        // The Space ledger, unless a test injected the life repository.
        final shared = await lifeHost.openLedger();
        if (!mounted) return;
        final directory = await SpaceStorage.directory();
        localMemory = shared != null
            ? LocalMemoryStore.onLedger(shared)
            : LocalMemoryStore(
                FileLifePersistence(
                  File('${directory.path}/local_memory.json'),
                ),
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
      // Android runs the system Calendar and Weather like iOS; Photos and
      // the native chat task stay iOS only.
      final android = defaultTargetPlatform == TargetPlatform.android;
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
            profileAccessChanged: _profileAccessChanged,
            additionalContext: (model) async {
              if (_experience) return _personaContext;
              // The main chat uses the chat scope; every other conversation
              // is a task.
              final active = agentCore?.activeConversationId;
              return personaContext(
                    PersonaStore.shared.persona,
                    language: language,
                    userName: UserNameStore.shared.name,
                    scope: active == null || active == ConversationStore.mainId
                        ? PersonaScope.chat
                        : PersonaScope.tasks,
                  ) ??
                  '';
            },
            backgroundExecution: iosTasks == null
                ? null
                : BackgroundExecution(),
            // Replies to the user count as activity, so the profile and
            // timeline work waits instead of competing with them. Tracking
            // sits inside the on-device wrapper so `withoutLocal` can still
            // unwrap it for task and background clients.
            clientFactory: LocalModelClient.wrap(
              () => ModelActivity.track(
                iosTasks == null
                    ? ModelClient(usageFeature: UsageFeature.chat)
                    : IosModelClient(usageFeature: UsageFeature.chat),
              ),
              // The on-device model replaces the host's system messages, so
              // the persona is handed to it here (it only ever chats).
              persona: () => _experience
                  ? null
                  : personaLocalContext(
                      PersonaStore.shared.persona,
                      language: language,
                      userName: UserNameStore.shared.name,
                    ),
              uiLanguage: () => language,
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
                    skills: SkillStore.shared.catalog,
                    snapshot: lifeHost.snapshot,
                    mutate: lifeHost.mutate,
                    hasConflict: () => lifeHost.hasConflict,
                    fetch: SafeWebFetch().fetch,
                    guardedFetch: SafeWebFetch().fetch,
                    search: (query, count) =>
                        _webSearch.search(query, count: count),
                    readProfile: _readProfileForModel,
                    readMessages: _readMessages,
                    readPhotos: iosTasks == null
                        ? null
                        : (args) async => photoSummary(
                            _readablePhotos(),
                            args,
                            now: DateTime.now(),
                            language: language,
                          ),
                    readWeather: iosTasks == null && !android
                        ? null
                        : () async =>
                              await _weather?.now() ??
                              {
                                'available': false,
                                'reason': 'weather_not_connected',
                              },
                    readLocation: iosTasks == null && !android
                        ? null
                        : () async =>
                              await _location?.now() ??
                              {
                                'available': false,
                                'reason': 'location_not_connected',
                              },
                    appleMaps: _appleTool(AppleConnectorKind.maps),
                    appleMusic: _appleTool(AppleConnectorKind.music),
                    appleAlarms: _appleTool(AppleConnectorKind.alarms),
                    connectors: _connectorStates,
                    // Opened after the chat; until then the tools say so.
                    schedules: (tool, args) => runScheduleTool(
                      localSchedules,
                      tool,
                      args,
                      conversation: switch (agentCore?.activeConversationId) {
                        final String id when id != ConversationStore.mainId =>
                          id,
                        _ => null,
                      },
                    ),
                    // An experience Space is a demo: it never learns or
                    // changes the owner's name.
                    setUserName: _experience ? null : _saveUserName,
                    automaticExecution: true,
                    external: [_mcp, ..._accounts, _delegateTool],
                    browser: browser == null
                        ? null
                        : (tool, args, utterance, turnId) => browser!.run(
                            tool,
                            args,
                            userUtterance: utterance,
                            turnId: turnId,
                          ),
                    browserOwnPages: browser?.policy.ownPages ?? true,
                    cancelBrowser: browser?.stop,
                    workspace: workspace,
                    shell: workspace == null
                        ? null
                        : WorkspaceShell(
                            workspace,
                            keepRunning: !kIsWeb && Platform.isIOS,
                          ),
                    queryNative: iosTasks == null && !android
                        ? null
                        : (input) async => Map<String, dynamic>.from(
                            await const NativeLocalAgent().call('query', input)
                                as Map,
                          ),
                    // Android and iOS both write the system Calendar directly
                    // (iOS through EventKit), after the user confirmed.
                    writeNative: android || iosTasks != null
                        ? (input) => saveNativeCalendar(
                            const NativeLocalAgent(),
                            input,
                          )
                        : null,
                    // No native chat task here: the iPhone writes Calendar
                    // and Reminders through calendar_save / reminders_save,
                    // and NearSide items through the life tools.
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
        remote: SpaceVoiceRemoteTasks(
          source: _delegateTool,
          tasks: _tasks,
          spaceDevices: _spaceDevices,
          taskDevice: _taskDeviceName,
        ),
      )..addListener(_phoneVoiceChanged);
      setState(() {
        agentCore = host..addListener(_agentChanged);
        _attachSpaceLogs();
        _selectionChanges?.cancel();
        _selectionChanges = host.settings.changes.listen(
          (_) => _selectionChanged(),
        );
        unawaited(_readOnDevice());
        // Settings then opens on rows already read; after startup's own
        // work, so the keychain read does not compete with it.
        _settingsWarm?.cancel();
        _settingsWarm = Timer(const Duration(seconds: 3), () {
          if (mounted && !_settingsRowsRead) unawaited(_readSettingsRows());
        });
        _accountChanges ??= ChatGptAccounts.changes.stream.listen(
          (_) => _selectionChanged(),
        );
        // Something shared while the app was closed is waiting for the chat.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_takeShared());
          unawaited(_takeOpenedTask());
          unawaited(_takeWidgetRoute());
        });
        // Get started asked to go on to the model settings.
        if (GetStartedHandoff.take() != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_openSetting('model_services'));
          });
        }
        _hintHost?.removeListener(_hintToolsOnDevice);
        _hintHost = host..addListener(_hintToolsOnDevice);
        _taskTitler?.dispose();
        _messageTagger?.dispose();
        _taskTitler = TaskTitler(
          host,
          model: settingsDiaryModel(host.settings),
          language: () => language,
        );
        _messageTagger?.dispose();
        _messageTagger = MessageTagger(
          host,
          model: settingsDiaryModel(host.settings),
        );
        // The news page scores articles with the same background model; the
        // Space's switch (set on any device) can turn that off.
        lifeHost.newsRanker = settingsNewsRanker(
          host.settings,
          allowed: () =>
              _spaceLogs?.settings?.values['news_rank_fallback'] != false,
        );
        _taskNotifier = TaskOutcomeNotifier(
          host,
          onForeground: _showTaskNotice,
          onTaskStarted: () =>
              unawaited(_permissions.request(SystemPermission.notifications)),
          language: () => language,
        );
        phoneVoice = call;
        _localMemory = localMemory;
        memoryAdopted = true;
        if (spaceMode == SpaceMode.standalone &&
            !_experience &&
            nativeWeatherSupported(defaultTargetPlatform)) {
          _openWeather();
          _openLocation();
        }
        if (spaceMode == SpaceMode.standalone &&
            !_experience &&
            defaultTargetPlatform == TargetPlatform.iOS) {
          _openApple();
          // A failed open leaves Photos on Connect, which opens it again.
          unawaited(
            _openPhotos().catchError((Object error) {
              debugPrint('photos: could not open the index: $error');
            }),
          );
        }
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
    if (startupFailure == null || !mounted) return;
    final reason = _startupReason(startupFailure);
    debugPrint('chat_start_failed reason=$reason again=$again');
    // Right after a join the first start can trip over the Space still being
    // set up, and a manual Retry then works: try once more on our own before
    // asking the person.
    if (!again) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (mounted) return _openAgentCore(again: true);
      return;
    }
    setState(
      () => startupError = _t(
        '对话没打开（$reason），再试一次？',
        'The chat didn’t open ($reason). Try again?',
      ),
    );
  }

  /// A short code for a start that failed, shown beside Retry so a report
  /// says which step it was.
  static String _startupReason(Object error) => switch (error) {
    LedgerFailure(:final code) => code,
    HubFailure(:final code) => code,
    StateError(:final message) when RegExp(r'^[a-z_]+$').hasMatch(message) =>
      message,
    _ => error.runtimeType.toString(),
  };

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
    // Again in the current language, unless another Space took over.
    if (identical(EvidenceHub.localSources, _evidenceSources)) {
      _registerEvidenceSources();
    }
    // Warms what byIds answers from (the calendar keeps its last read), so
    // cards citing it check out before the first run. Never prompts.
    unawaited(
      EvidenceHub(connector.sources).readLocal().then((_) {
        if (mounted) _profileChanges.value++;
      }, onError: (Object _) {}),
    );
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
              usageFeature: UsageFeature.profile,
              disableThinking: disableThinking,
              jsonObject: jsonObject,
            )
          : null,
      execution: defaultTargetPlatform == TargetPlatform.iOS
          ? BackgroundExecution()
          : null,
      yieldTo: () => ModelActivity.busy,
    );
    var autoSchedule = true;
    if (devToolsEnabled) {
      try {
        final dir = await SpaceStorage.directory(space: widget.space);
        if (await File('${dir.path}/${DemoSeed.seededProfileFlag}').exists()) {
          autoSchedule = false;
        }
        final remarkFile = File('${dir.path}/${DemoSeed.seededRemarkFile}');
        if (await remarkFile.exists()) {
          final text = (await remarkFile.readAsString()).trim();
          if (text.isNotEmpty) _demoRemark = text;
        }
      } catch (_) {}
    }
    final gate = OwnerGate(
      persistence: SecureContextPersistence('nova.profile.run_here.v1'),
      ownerName: () {
        final sync = lifeHost.sync;
        final owner = sync?.ownerOf(BackgroundWork.all);
        return owner == null ? null : sync!.deviceNames[owner];
      },
      ownerDevice: () => lifeHost.sync?.ownerOf(BackgroundWork.all),
    );
    await gate.load();
    final generation = ProfileGenerationCoordinator(
      autoSchedule: autoSchedule,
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
      inputs: [connector, lifeHost.publication, gate],
      progress: profile,
      onExplicitRetry: profile.requestCompaction,
      yieldTo: () => ModelActivity.busy,
      refreshHostCards: profile.refreshHostCards,
      allowsRun: () => gate.allowsRun,
    );
    final diagnostics = await ProfileAcceptanceDiagnostics.open(
      profile,
      generation,
    );
    if (!mounted) {
      generation.dispose();
      gate.dispose();
      profile.dispose();
      return;
    }
    _profileDiagnostics = diagnostics;
    if (_memoryObserver == null) {
      _memoryObserver = LocalMemoryObserver(
        // Memory extraction follows the conversation model unless a support
        // model is set, which is always a cloud one.
        localModel: () async {
          if (await models.readSupportDraft() != null) return null;
          final conversation = await models.read();
          // Only on the model whose memory extraction was evaluated.
          return conversation?.isLocal == true &&
                  conversation!.model == iosLocalLlmId
              ? conversation.model
              : null;
        },
        // This Space's own conversations only: never the global evidence
        // hub, which also reaches other sources (calendar, photos).
        readMessages: () async => [
          for (final record
              in await ConversationEvidenceSource(() => agentCore?.store).read(
                DateTime.fromMillisecondsSinceEpoch(0),
                DateTime.now().add(const Duration(minutes: 1)),
              ))
            if (record['source'] == 'chat') record,
        ],
        store: () => _localMemory,
        persistence: SecureContextPersistence('nova.memory.observer.v1'),
        // Only on a model that is already in memory: noticing what to
        // remember never loads 1.7 GB of weights by itself.
        generate: (model, turns, maxTokens) async {
          final runtime = LocalRuntime.instance;
          final epoch = runtime.epoch;
          final directory = (await runtime.installedModel(
            model,
            'llm',
          )).directory;
          // Never ensureLlm: that may unload the user's model for this one.
          // The loaded check, the busy re-check and the claim on the engine
          // happen together, synchronously, inside generateBackground.
          return runtime.generateBackground(
            epoch,
            turns,
            maxTokens: maxTokens,
            requireDirectory: directory,
            stillWanted: () => !ModelActivity.busy,
          );
        },
        publishedEvidence: () => {
          for (final entry
              in profile.repository.value?['entries'] as List? ?? const [])
            if (entry is Map)
              ...(entry['evidence_ids'] as List?)?.whereType<String>() ??
                  const <String>[],
        },
        busy: () => ModelActivity.busy,
        cancel: LocalRuntime.instance.cancelBackground,
        onChanged: () {
          if (mounted) _profileChanges.value++;
        },
      );
      ModelActivity.streaming.addListener(_scheduleMemoryObserver);
      _memoryObserverStore = agentCore?.store
        ?..addListener(_scheduleMemoryObserver);
      _scheduleMemoryObserver();
    }
    generation.addListener(_profileChanged);
    setState(() {
      profileAgent = profile;
      profileGeneration = generation;
      ownerGate = gate;
      profileProgress = ProfileProgress(profile.events, generation);
    });
    _watchOwner();
    _profileChanges.value++;
    await generation.start();
  }

  /// What the profile and timeline may read on this phone besides Feishu.
  /// Each source looks its store up when read, so one opened later (memory,
  /// the diary) is picked up without registering again.
  List<EvidenceSource> _evidenceSources = const [];

  void _registerEvidenceSources() {
    if (_experience) {
      // An experience reads nothing of this phone.
      EvidenceHub.register(_evidenceSources = const []);
      return;
    }
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    EvidenceHub.register(
      _evidenceSources = [
        ConversationEvidenceSource(() => agentCore?.store),
        MemoryEvidenceSource(() => _localMemory),
        if (nativeCalendarSupported(defaultTargetPlatform))
          CalendarEvidenceSource(
            (input) async => Map<String, dynamic>.from(
              await const NativeLocalAgent().call('query', input) as Map,
            ),
            getLanguage: () => language,
          ),
        if (ios) PhotoEvidenceSource(_readablePhotos, language: language),
        DiaryEvidenceSource(() => _diary?.writtenEntries ?? const []),
        ItemsEvidenceSource(
          () => lifeHost.repo == null ? null : lifeHost.snapshot(),
          getLanguage: () => language,
        ),
      ],
    );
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
    _scheduleMemoryObserver();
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
        experienceModel: _canUseExperience
            ? _experienceSession.modelIfEnrolled
            : null,
      );
      scheduler.search = (query, count) =>
          _webSearch.search(query, count: count);
      // Nobody asked just now: a scheduled read never widens a chat scope.
      scheduler.readMessages = (args, provider) =>
          _readMessages(args, provider, interactive: false);
      scheduler.messagesAccessChanged = _profileAccessChanged;
      if (!mounted) {
        scheduler.dispose();
        return;
      }
      scheduler.repository.onCreated = () =>
          unawaited(_permissions.request(SystemPermission.notifications));
      setState(() => localSchedules = scheduler);
      _bindSpaceSchedules();
      unawaited(_openScheduledResults(host, scheduler));
    } catch (_) {
      // Chat and voice remain available when a cold background engine owns the
      // scheduler or protected storage cannot be opened.
    }
  }

  /// Settled scheduled runs become messages of the main conversation. Only
  /// this engine writes them: the background one never opens the store.
  Future<void> _openScheduledResults(
    AgentCoreHost host,
    ScheduledAgentRunner scheduler,
  ) async {
    try {
      final directory = await SpaceStorage.directory();
      final settings = host.settings;
      // A trial code rewrites on the gateway's Gemini 4 Hydrogen while the
      // person has no model of their own, the phone has no Gemini
      // key of its own and the choice is automatic; any failure there goes on
      // to the phone's own voice model. Once the user picks their own model,
      // nothing goes to the gateway.
      Future<bool> viaGateway() async =>
          await _experienceSession.active() &&
          await settings.read() == null &&
          await settings.readVoiceChoice() == VoiceChoice.auto &&
          !await settings.chatsOnDevice() &&
          !await settings.hasGeminiKey();
      final writer = fallbackChatVoiceWriter((input, _) async {
        if (!await viaGateway()) throw StateError('not_gateway');
        return _experienceSession.chatVoice(
          report: input.report,
          source: input.source,
          persona: input.persona,
          intent: input.intent,
          recent: input.recent,
        );
      }, settingsChatVoiceWriter(settings));
      // A report built from connected messages (Feishu) is voiced only by a
      // model their grants name: the one the run read them with, or one this
      // phone's sources allow. Never the gateway; else it posts as it is.
      final messagesWriter = settingsChatVoiceWriter(
        settings,
        allowed: (model) async {
          final run = await scheduler.resolveModel();
          if (run != null && sameModel(run, model)) return true;
          final sources = feishu?.sources;
          if (sources == null) return false;
          try {
            sources.validateProcessing(
              '${model.endpoint}|${model.model}',
              'profile',
              sources.processingRevision,
            );
            return true;
          } catch (_) {
            return false;
          }
        },
      );
      final inbox = ScheduledResultsInbox(
        File('${directory.path}/proactive-delivered-v1.json'),
        // The bubble in the persona's voice; the run keeps its full answer.
        voice: (title, answer, goal, recent, readsMessages) async => chatVoice(
          ChatVoiceInput(
            source: 'schedule',
            title: title,
            report: answer,
            intent: goal,
            persona: personaContext(
              PersonaStore.shared.persona,
              language: language,
              userName: UserNameStore.shared.name,
            ),
            recent: recent,
            language: language == 'zh' ? 'zh' : 'en',
          ),
          readsMessages ? messagesWriter : writer,
          budget: !readsMessages && await viaGateway()
              ? ExperienceSession.chatVoiceTimeout + chatVoiceBudget
              : chatVoiceBudget,
        ),
      );
      void sync() => unawaited(
        inbox
            .sync(host.store, scheduler.repository.runs, scheduler.storedResult)
            .catchError((Object _) {}),
      );
      scheduler.addListener(sync);
      _syncScheduledResults = sync;
      sync();
    } catch (_) {
      // Results stay on the schedules page.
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
    if (_reminderActionsWaiting) unawaited(_takeReminderActions());
    if (lifeHost.store?.snapshot != null) {
      ReminderMisses.shared.prune(_todoRows());
    }
    _attachSpaceLogs();
    _watchOwner();
    _showRemovedNotice();
    if (mounted) setState(() {});
  }

  /// D14: each sync round decides the background owner again; the
  /// Timeline and profile notice follows that decision.
  SpaceSync? _ownerSync;
  void _watchOwner() {
    final sync = lifeHost.sync;
    if (!identical(sync, _ownerSync)) {
      _ownerSync?.removeListener(_ownerChanged);
      _ownerSync = sync?..addListener(_ownerChanged);
    }
    _ownerChanged();
  }

  void _ownerChanged() {
    ownerGate?.refresh();
    // space-source-sync §2.2: a Feishu scan left to the computer goes on
    // here once this phone pulls again.
    feishu?.collection.ownerChanged();
  }

  /// Board space-removed-1205 A: one line on the home screen, once, after
  /// another device removed this phone from the Space.
  void _showRemovedNotice() {
    final notice = lifeHost.removedNotice;
    if (!mounted ||
        notice == null ||
        notice.seenHome ||
        notice.seenDevices ||
        _shellRoute?.isCurrent == false) {
      return;
    }
    lifeHost.markRemovedSeen(home: true);
    NovaFloatingNotice.show(
      context,
      title: _t(
        '这台手机已被移出“${notice.space}”',
        'This phone was removed from “${notice.space}”',
      ),
      detail: _t('内容都还在本机', 'Everything is still on this phone'),
      tone: NovaNoticeTone.warning,
      actionLabel: _t('查看', 'View'),
      onAction: () => unawaited(_devices()),
      onTap: () => unawaited(_devices()),
    );
  }

  /// 14: the conversation and settings logs ride on the Space's hub link
  /// once both the link and the conversation store are here.
  SpaceLogs? _spaceLogs;

  /// space-source-sync §3.3: the owner computer's Timeline and profile, kept
  /// across re-attaches so the pages hold one listenable.
  final _derived = DerivedResults();

  /// 15 §P5: approval cards from the Space's work log, on every device.
  late final _approvals = SpaceApprovals(
    members: () => _spaceLogs?.sync.chain.members.keys.toSet(),
  );

  /// Board 12-09: the approval cards live in the app's own layer, above
  /// every page and every route pushed later.
  String? _layerLanguage;
  Widget _approvalLayer(BuildContext context) => SpaceApprovalCards(
    approvals: _approvals,
    names: () => _spaceLogs?.sync.deviceNames ?? {},
    language: language,
  );

  /// 15 §P4: tasks handed between the Space's devices. A task handed to the
  /// phone runs in the foreground with the chat's agent; results of the
  /// phone's own tasks go back into their conversation.
  late final _taskExecutor = PhoneTaskExecutor(
    host: () => agentCore,
    foreground: () =>
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    language: savedAppLanguage,
  );
  final _taskDelivered = FileDeliveredTasks();
  final _taskParked = FileParkedTasks();
  late final _tasks = SpaceTasks(
    executor: _taskExecutor,
    approvals: _approvals,
    canRun: () => _taskExecutor.canRun,
    deliver: (message) {
      final store = agentCore?.store;
      // Not open yet: tried again on a later pass.
      if (store == null) throw StateError('conversations_unavailable');
      return deliverTaskResult(store, message);
    },
    delivered: _taskDelivered,
    parked: _taskParked,
    name: (device) => _spaceLogs?.sync.deviceNames[device] ?? device,
    mode: () => switch (_spaceLogs?.sync.directory) {
      final directory? => TaskModeStore.of(directory).value,
      null => TaskMode.auto,
    },
  );
  late final _delegateTool = SpaceDelegateSource(
    tasks: _tasks,
    targets: _delegateTargets,
    // The conversation of the lane making the call: the voice task lane's
    // when it hands work on, so the result comes back to that task and not
    // to the chat. The lane travels with the call ([ToolOwner]).
    conversation: () {
      final worker = voiceDelegates?.worker;
      final host = worker != null && ToolOwner.current == worker.owner
          ? worker
          : agentCore;
      return host?.activeConversationId ?? ConversationStore.mainId;
    },
  );
  bool? _agentBusy;

  /// The Space's devices, this one first (board cross-device-1206); empty
  /// without a synced Space. Phones publish their kind with their tools
  /// (15 §P3).
  List<SpaceDevice> _spaceDevices() {
    final logs = _spaceLogs, settings = logs?.settings;
    if (logs == null || settings == null) return const [];
    return devicesOf(
      logs.sync,
      kinds: {
        for (final e in settings.deviceTools.entries) e.key: e.value.kind,
      },
      models: {
        for (final e in settings.deviceNames.entries) e.key: e.value.model,
      },
    );
  }

  /// Other member devices that can take a task.
  List<DelegateTarget> _delegateTargets() => delegateTargets(_spaceDevices());

  /// Whether [device] of the Space is online now; true when not known.
  bool _deviceOnlineNow(String device) {
    final d = _spaceDevices().where((d) => d.device == device).firstOrNull;
    return d == null || deviceOnline(d);
  }

  /// "@" in the chat (board cross-device-1206 ③): the other devices, and on
  /// a phone 「本机」 too, meaning "operate this phone"; nothing while this
  /// device is alone. 「@本机 …」 names no other device, so it goes to NearSide
  /// here like any message.
  List<DelegateTarget> _mentionTargets() {
    final others = _delegateTool.mentionTargets();
    if (others.isEmpty) return const [];
    final self = _spaceLogs?.sync.device;
    return [
      if (self != null && thisDeviceKind == 'phone')
        (device: self, name: _t('本机', 'This phone'), kind: 'phone'),
      ...others,
    ];
  }

  String _mentionDetail(DelegateTarget target) {
    final d = _spaceDevices()
        .where((d) => d.device == target.device)
        .firstOrNull;
    if (d == null) return '';
    if (d.here) {
      return Platform.isAndroid
          ? _t('操控这台手机上的 App', 'Use the apps on this phone')
          : _t('在这台手机上做', 'Done on this phone');
    }
    final presence = devicePresence(d, language);
    return deviceOnline(d)
        ? presence
        : '$presence · ${_t('上线后开始', 'starts once online')}';
  }

  /// The Tasks tab's device filter: null for all, `''` for this device.
  String? _taskDevice;

  /// The other device the task of [conversation] went to, if any: the latest
  /// one this device handed over from it.
  String? _conversationDevice(String conversation) {
    final self = _spaceLogs?.sync.device;
    String? device;
    // Any device's hand-over counts (a computer's task given to another
    // computer is not this phone's); the latest one wins.
    for (final card in _tasks.cards()) {
      if (card.conversation == conversation) {
        device = card.executor == self ? null : card.executor;
      }
    }
    return device;
  }

  /// The filter as it applies now: a device removed since it was picked
  /// means all again.
  String? _taskFilter(List<SpaceDevice> devices) {
    final v = _taskDevice;
    if (!hasOtherDevices(devices)) return null;
    if (v == null || v.isEmpty) return v;
    return devices.any((d) => d.device == v && !d.here) ? v : null;
  }

  /// 「新建任务」: straight into an empty task chat; with another device in
  /// the Space, the task bar says where it will run (board task-entry-1207 B).
  Future<void> _newTask() async {
    final id = await _newChat();
    if (id == null) return;
    // Ready to type, as a new message would be.
    await WidgetsBinding.instance.endOfFrame;
    // Still looking at that task: not another one opened meanwhile, not
    // after a switch of tab, nor under a call that took the whole screen.
    final fullCall = _phoneVoiceExpanded && phoneVoice != null;
    if (mounted &&
        _tab == HomeTab.tasks &&
        _taskOpen &&
        chatId == id &&
        !fullCall) {
      localConversation.currentState?.focusInput();
    }
  }

  /// Where each new, still empty task goes once its first message is sent:
  /// `auto`, `''` for this device, or a device id.
  final _taskTargets = <String, String>{};

  /// Tasks being handed over right now, so a second tap cannot run them here.
  final _handingOff = <String>{};

  String get _taskSpace => SpaceStorage.active?.id ?? '';

  /// The device choice for the new task [conversation]: the one picked for
  /// it, else the last one picked in this Space, else automatic. Null when
  /// it can only run here, or it is no longer new.
  String? _taskTarget(String conversation) {
    final devices = _tasks.model == null
        ? const <SpaceDevice>[]
        : _spaceDevices();
    // Only a task: the main conversation always runs here.
    if (!hasOtherDevices(devices) || conversation == ConversationStore.mainId) {
      return null;
    }
    final row = agentCore?.store.conversations
        .where((c) => c['id'] == conversation)
        .firstOrNull;
    if (row == null ||
        row['source_todo'] != null ||
        (row['messages'] as List? ?? []).isNotEmpty) {
      return null;
    }
    bool ok(String v) =>
        v == 'auto' ||
        v.isEmpty ||
        devices.any((d) => d.device == v && !d.here);
    final picked = _taskTargets[conversation];
    // A device picked for this task and gone since is not swapped for
    // another behind the user's back: [_holdSend] asks for a new pick.
    if (picked != null) return picked;
    final last = preferences?.taskDevice(_taskSpace);
    if (last != null && ok(last)) return last;
    return 'auto';
  }

  /// Why the first message of [conversation] cannot go yet, or null: the
  /// device picked for it has left the Space, or attachments would go to
  /// another device.
  String? _holdSend(String conversation, bool files) {
    final choice = _taskTarget(conversation);
    if (choice == null) return null;
    final devices = _spaceDevices();
    if (choice != 'auto' &&
        choice.isNotEmpty &&
        !devices.any((d) => d.device == choice && !d.here)) {
      return _t(
        '选的设备已不在空间里，换一台再发',
        'That device has left the Space. Pick another, then send.',
      );
    }
    if (files && _resolveTarget(choice) != null) {
      return _t(
        '交给别的设备时先只发文字，附件稍后再发',
        'Another device takes words only. Send the attachments afterwards.',
      );
    }
    return null;
  }

  /// The device [choice] means now; null for this device.
  SpaceDevice? _resolveTarget(String choice) {
    final devices = _spaceDevices();
    final target = choice == 'auto'
        ? autoTarget(devices)
        : devices.where((d) => d.device == choice).firstOrNull;
    return target == null || target.here ? null : target;
  }

  /// The first message of a new task bound for another device: handed over
  /// instead of answered here. False when it stays on this device.
  Future<bool> _handOffFirst(String conversation, String text) async {
    if (_handingOff.contains(conversation)) return true;
    final choice = _taskTarget(conversation);
    final target = choice == null ? null : _resolveTarget(choice);
    if (target == null) return false;
    _handingOff.add(conversation);
    try {
      // A schedule is set up here, as in the main chat, and runs on the
      // device the schedule itself picks, wherever the task bar points: the
      // other device's assistant cannot make one. Unsure stays here too.
      if (await _asksForSchedule(text) != false) return false;
      // Gone while it was asked: nothing is handed over or answered here.
      if (!mounted) return true;
      await _handToDevice(text.trim(), target, conversation: conversation);
    } finally {
      _handingOff.remove(conversation);
    }
    return true;
  }

  /// Whether [text] asks for a schedule, by one short call to the support
  /// model (the experience model without one of the user's own); null when
  /// it cannot tell. Each try gives up after 5 seconds. With no cloud model
  /// here at all, nothing could answer the task here either: it goes on.
  Future<bool?> _asksForSchedule(String text) async {
    final settings = agentCore?.settings;
    if (settings == null || localSchedules == null) return false;
    ModelConfiguration? model;
    try {
      model =
          await settings.readForPurpose(ModelPurpose.support) ??
          await agentCore?.experienceModel?.call();
    } catch (_) {}
    if (model == null || model.isLocal) return false;
    final support = model;
    return isScheduleRequest(text, (messages) async {
      final model = support;
      final client = ModelClient(
        usageFeature: UsageFeature.chat,
        disableThinking: true,
        jsonObject: model.supportsJsonObject,
        maxOutputTokens: 200,
      );
      final timer = Timer(const Duration(seconds: 5), client.cancel);
      try {
        var reply = '';
        await for (final delta in client.stream(model, messages)) {
          if (delta['_nova_replace'] == true) reply = '';
          reply += delta['content'] as String? ?? '';
        }
        return reply;
      } finally {
        timer.cancel();
        client.cancel();
      }
    });
  }

  /// Picks where the new task [conversation] runs, from the task bar.
  Future<void> _pickTaskDevice(BuildContext anchor, String conversation) async {
    final current = _taskTarget(conversation);
    if (current == null) return;
    final devices = _spaceDevices();
    final auto = autoTarget(devices);
    final here = devices.where((d) => d.here).firstOrNull;
    final picked = await showDeviceMenu(
      anchor,
      keyPrefix: 'task.device',
      current: current,
      items: [
        DeviceMenuItem(
          value: 'auto',
          icon: LucideIcons.sparkles,
          title: _t('自动', 'Automatic'),
          detail: auto == null
              ? null
              : _t('将由 ${auto.name} 执行', 'Runs on ${auto.name}'),
          divider: true,
        ),
        DeviceMenuItem(
          value: '',
          icon: deviceIcon(here?.kind ?? thisDeviceKind),
          title: _t('本机', 'This device'),
        ),
        for (final d in devices)
          if (!d.here) deviceMenuItem(d, language),
      ],
    );
    if (picked == null || !mounted) return;
    setState(() => _taskTargets[conversation] = picked);
    unawaited(preferences?.saveTaskDevice(_taskSpace, picked));
  }

  /// The line under a task's title: where it runs. A new task's is a pull-
  /// down; once the first message is sent it only says where, since a task
  /// does not move. Null when the Space has no other device.
  Widget? _taskDeviceLine(String conversation) {
    final devices = _tasks.model == null
        ? const <SpaceDevice>[]
        : _spaceDevices();
    if (!hasOtherDevices(devices)) return null;
    final choice = _taskTarget(conversation);
    final row = agentCore?.store.conversations
        .where((c) => c['id'] == conversation)
        .firstOrNull;
    if (choice == null && row?['source_todo'] != null) return null;
    final SpaceDevice? device;
    final String name;
    if (choice != null) {
      device = _resolveTarget(choice);
    } else {
      final id = _conversationDevice(conversation);
      device = devices.where((d) => d.device == id).firstOrNull;
    }
    // A pick whose device has since left the Space asks for another.
    final gone =
        choice != null &&
        choice != 'auto' &&
        choice.isNotEmpty &&
        device == null;
    name = gone
        ? _t('选个设备', 'Pick a device')
        : device?.name ?? _t('本机', 'This device');
    final icon = deviceIcon(device?.kind ?? thisDeviceKind);
    final text = TextStyle(
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
      color: Nova.secondary,
    );
    if (choice != null) {
      return Builder(
        builder: (anchor) => Semantics(
          button: true,
          label: _t('在 $name 做，点按更换', 'Runs on $name; tap to change'),
          excludeSemantics: true,
          onTap: () => unawaited(_pickTaskDevice(anchor, conversation)),
          child: GestureDetector(
            key: const ValueKey('task.device'),
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(_pickTaskDevice(anchor, conversation)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: NovaGlass(
                fallback: BoxDecoration(
                  color: Nova.cell,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_t('在 ', 'On '), style: text),
                      Icon(icon, size: 13, color: Nova.secondary),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.copyWith(color: Nova.text),
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        LucideIcons.chevronDown,
                        size: 13,
                        color: Nova.secondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    final online = device == null || deviceOnline(device);
    return GestureDetector(
      key: const ValueKey('task.device.fixed'),
      behavior: HitTestBehavior.opaque,
      onTap: () => NovaFloatingNotice.show(
        context,
        title: device == null
            ? _t(
                '在本机执行；如需更换设备，请新建任务',
                'Runs here. Start a new task to use another device.',
              )
            : _t(
                '已分配给 ${device.name}；如需更换设备，请新建任务',
                'Assigned to ${device.name}. Start a new task to use another device.',
              ),
        tone: NovaNoticeTone.info,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: Nova.secondary),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text,
              ),
            ),
            if (device != null) ...[
              Text(' · ', style: text),
              PresenceDot(online: online),
              const SizedBox(width: 4),
              Text(
                online ? _t('在线', 'Online') : _t('上线后开始', 'Starts once online'),
                style: text,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// A task whose work runs on [target]: the request and the hand-over reply
  /// are written at once into [conversation] (a new one when null), its card
  /// shows the progress and the result comes back to it.
  Future<void> _handToDevice(
    String goal,
    SpaceDevice target, {
    String? conversation,
  }) async {
    final store = agentCore?.store;
    if (store == null) return;
    final id = conversation ?? await store.create();
    final title = goal.length > 40 ? goal.substring(0, 40) : goal;
    await store.setAutoTitle(id, title);
    await store.append(id, {'role': 'user', 'content': goal});
    String? error, task;
    try {
      task = _tasks.create(
        goal: goal,
        acceptance: const [],
        title: title,
        conversation: id,
        executor: target.device,
      );
    } on StateError catch (e) {
      error = e.message;
    }
    await store.append(id, {
      'role': 'assistant',
      'content': mentionReply(goal, target.name, error),
      // Its steps' timeline sits under this reply (feedback 12-10).
      'space_task': ?task,
    });
    _taskTargets.remove(id);
    // A task handed over from its own chat stays where the user is now.
    if (!mounted || conversation != null) return;
    setState(() {
      taskChatId = id;
      _taskOpen = true;
    });
  }

  void _attachSpaceLogs() {
    final sync = lifeHost.sync, store = agentCore?.store;
    final current = _spaceLogs;
    if (current != null &&
        identical(current.sync, sync) &&
        identical(current.store, store)) {
      return;
    }
    current?.detach();
    _spaceLogs = null;
    _approvals.bind(null);
    _tasks.bind(null);
    _taskDelivered.open(null);
    _taskParked.open(null);
    if (sync == null || store == null) {
      _bindSpaceSchedules();
      return;
    }
    final feishuHost = feishu ??= FeishuHost();
    _spaceLogs = SpaceLogs.attach(
      sync,
      store: store,
      directory: sync.directory,
      settings: PhoneSettingsBinding(
        UserNameStore.shared,
        PersonaStore.shared,
        NoticePrefsStore.shared,
        OwnerPrefsStore.of(sync.directory),
        TaskModeStore.of(sync.directory),
        feishuHost.collection,
        feishuHost.syncStore,
      ),
      settingsChanges: Listenable.merge([
        UserNameStore.shared,
        PersonaStore.shared,
        NoticePrefsStore.shared,
        OwnerPrefsStore.of(sync.directory),
        TaskModeStore.of(sync.directory),
        // `feishu.chats`, and a sign-in that lets a waiting choice apply.
        feishuHost.sources,
        feishuHost.syncStore,
        feishuHost.auth,
      ]),
      self: SpaceLogs.thisDevice(),
      owners: OwnerPrefsStore.of(sync.directory),
      tools: phonePeerTools(calendar: Platform.isIOS || Platform.isAndroid),
      feishu: feishuHost.auth,
      derived: _derived,
    );
    // 15 §P3: the other devices' calls run through the chat registry, under
    // its approval rules.
    sync.toolHandler = (from, tool, args) => runPhonePeerTool(
      agentCore?.tools?.registry,
      tool,
      args,
      'peer-$from-${DateTime.now().microsecondsSinceEpoch}',
    );
    // "查看进展" (board space-task-progress-1207): asked of the executor while
    // a card is open; this phone answers for the tasks it runs.
    sync.progressHandler = (task) =>
        _tasks.progressOf(task)?.map((s) => s.toJson()).toList();
    _tasks.askProgress = (executor, task) async => readTaskSteps(
      await sync.callDevice(executor, 'task.progress', {
        'task': task,
      }, timeout: const Duration(seconds: 5)),
    );
    _approvals.bind(_spaceLogs?.work);
    // 17: model keys, ChatGPT accounts, the GitHub and Feishu sign-ins,
    // synced (space-source-sync §2: the computer pulls Feishu with them).
    unawaited(
      _spaceLogs!.attachCredentials(
        PhoneCredentialBinding(github: _github, feishu: feishuHost.auth),
        changes: phoneCredentialChanges(_github, feishuHost.auth),
      ),
    );
    _taskDelivered.open(
      File('${sync.directory.path}/space-tasks-delivered.json'),
    );
    _taskParked.open(File('${sync.directory.path}/space-tasks-parked.json'));
    _tasks.bind(_spaceLogs?.work);
    _bindSpaceSchedules();
  }

  /// 15 §3 (P6): scheduled tasks shared through the Space's work log, once
  /// both the logs and the scheduler are here.
  void Function()? _spaceSchedules;
  (SpaceLogs, ScheduledAgentRunner)? _spaceSchedulesFor;
  void _bindSpaceSchedules() {
    _bindReminders();
    final logs = _spaceLogs, runner = localSchedules;
    final current = _spaceSchedulesFor;
    if (current != null &&
        identical(current.$1, logs) &&
        identical(current.$2, runner)) {
      return;
    }
    _spaceSchedules?.call();
    _spaceSchedules = null;
    _spaceSchedulesFor = null;
    if (logs == null || runner == null) return;
    _spaceSchedules = PhoneSpaceSchedules.attach(
      runner,
      logs,
      readsMessages: _canReadMessages,
    );
    _spaceSchedulesFor = (logs, runner);
  }

  /// 15 §3.5: "time's up" reminders for the scheduler's tasks, booked again
  /// on each open and whenever the tasks, the Space or its results change.
  ScheduleReminders? _reminders;
  (WorkModel, void Function())? _remindersWork;
  bool _remindersPrefs = false;
  // Content and quiet hours are applied natively when booking (board B ⑤).
  void _noticePrefsChanged() => _reminders?.refresh(force: true);
  void _bindReminders() {
    if (!_remindersPrefs) {
      _remindersPrefs = true;
      NoticePrefsStore.shared.pushed.addListener(_noticePrefsChanged);
    }
    final repository = localSchedules?.repository;
    // A trial Space is someone else's sample: its todos never ring here.
    final todos = !_experience;
    if (_reminders == null ||
        !identical(_reminders?.repository, repository) ||
        (_reminders?.todos != null) != todos ||
        !identical(_reminders?.extra, _weatherBrief)) {
      final had = _reminders != null;
      final off = repository == null && !todos && _weatherBrief == null;
      _reminders?.dispose();
      // Only turning reminders off clears what was booked. A replacement
      // books its own set on creation (overdue and snoozed ones kept), and
      // another Space's set is cleared by SpaceRoot before this shell opens.
      if (had && off) unawaited(ScheduleWake.remind(const [], clear: true));
      _reminders = off
          ? null
          : ScheduleReminders(
              repository: repository,
              space: _reminderSpace,
              todos: todos ? _todoRowsReady : null,
              todoChanges: todos ? lifeHost : null,
              extra: _weatherBrief,
            );
    }
    final work = repository == null ? null : _spaceLogs?.work;
    if (!identical(_remindersWork?.$1, work)) {
      _remindersWork?.$2();
      _remindersWork = work == null
          ? null
          : (
              work,
              work.subscribe(() {
                _reminders?.refresh();
                _scheduleSpaceTick.value++;
              }),
            );
    }
    _reminders?.refresh();
    _scheduleSpaceTick.value++;
  }

  /// Buttons pressed on todo reminders, applied once life is open; kept
  /// saved until written (see [ReminderActionInbox]).
  bool _reminderActionsBusy = false, _reminderActionsWaiting = true;
  final _reminderInbox = ReminderActionInbox();
  Future<void> _takeReminderActions() async {
    _reminderActionsWaiting = true;
    if (_reminderActionsBusy || lifeHost.store?.snapshot == null) return;
    _reminderActionsBusy = true;
    try {
      while (_reminderActionsWaiting) {
        _reminderActionsWaiting = false;
        final done = await _reminderInbox.drain(
          row: (todo) => _todoRows()
              .whereType<Map>()
              .where((r) => r['id'] == todo)
              .firstOrNull,
          write: (update, opId) => lifeHost.mutate(update, operationId: opId),
        );
        // A stale press may have moved a native alarm: book the plan again.
        _reminders?.refresh(force: true);
        if (!done) {
          // Life not ready for writes: the next life change tries again.
          _reminderActionsWaiting = true;
          break;
        }
      }
    } finally {
      _reminderActionsBusy = false;
    }
  }

  /// Null until life is open: the planner then books nothing yet.
  List<Object?>? _todoRowsReady() => lifeHost.store?.snapshot == null
      ? null
      : lifeHost.store!.snapshot!.object('life')['todos'] as List? ?? const [];

  List<Object?> _todoRows() =>
      lifeHost.store?.snapshot?.object('life')['todos'] as List? ?? const [];

  /// Board B ④: who else is in the Space, for the schedule pages.
  final _scheduleSpaceTick = ValueNotifier<int>(0);

  /// A schedule a tap in the main conversation asked to open (12-12 ⑤).
  final _scheduleOpen = ValueNotifier<String?>(null);

  /// Members, names and the owner come from the Space link, results from the
  /// work log.
  Listenable get _scheduleSpaceChanges =>
      Listenable.merge([_scheduleSpaceTick, lifeHost, ?lifeHost.sync]);
  ScheduleSpaceView _scheduleSpace() {
    final logs = _spaceLogs, sync = logs?.sync;
    if (logs == null || sync == null) return ScheduleSpaceView.alone;
    return ScheduleSpaceView(
      self: sync.device,
      members: sync.chain.members.keys.toSet(),
      names: sync.deviceNames,
      owner: sync.schedulePresence?.owner,
      work: logs.work,
      kinds: {for (final e in sync.seenDevices.entries) e.key: e.value.kind},
    );
  }

  /// "立即执行" of a schedule pinned to another device: that device runs it
  /// and its result syncs here through the work log.
  Future<void> _runScheduleElsewhere(String device, String scheduleId) async {
    final logs = _spaceLogs;
    if (logs == null) throw const DeviceCallError('offline');
    final item = localSchedules?.repository.items
        .where((i) => i['id'] == scheduleId)
        .firstOrNull;
    if (item == null) throw const DeviceCallError('unknown_schedule');
    try {
      await logs.sync.callDevice(device, 'schedule.run_now', {
        'schedule': scheduleId,
        // That device runs only the version shown here.
        'def_hash': sharedDefinitionHash(item),
      }, timeout: peerToolTimeout);
    } on DeviceCallError catch (e) {
      // Changed elsewhere since this phone read it: fetch the new version.
      if (e.code == 'schedule_version_changed') logs.sync.roundNow();
      rethrow;
    }
  }

  ReminderSpace _reminderSpace() {
    final logs = _spaceLogs, sync = logs?.sync, work = logs?.work;
    final device = sync?.device ?? localSchedules?.repository.deviceId ?? '';
    return (
      shared: sync?.chain.members.keys.any((m) => m != device) ?? false,
      device: device,
      finished: work == null
          ? null
          : (schedule, slot) =>
                work.item(scheduleKey(schedule, slot))?['state'] == 'finished',
    );
  }

  void _avatarChanged() {
    if (!mounted) return;
    setState(() {});
    _maybeShowAvatarHint();
  }

  void _releaseRtcCall() {
    final rtc = _rtcCall;
    if (rtc == null) return;
    _rtcCall = null;
    rtc.dispose();
    unawaited(audioOwner.release(rtc, () async {}));
  }

  /// An avatar call over TRTC: the server bot listens to the microphone and
  /// answers with this phone's persona and memory; the phone keeps the turns.
  /// [done] once the call is up or no longer wanted; otherwise the call goes
  /// ahead as plain voice and [fallback] says why, when the user should know.
  Future<({bool done, String? fallback})> _startRtcCall(
    AvatarCharacter character,
    PhoneVoiceSession call,
    String conversation,
    String personal,
  ) async {
    final origin = _rtcOrigin;
    if (origin == null) return (done: false, fallback: null);
    final memory = call.spaceMode == SpaceMode.standalone
        ? call.localMemory?.summary() ?? ''
        : '';
    final recent = <RtcContextTurn>[
      for (final m in call.store.conversation(conversation)['messages'] as List)
        if (m is Map &&
            (m['role'] == 'user' || m['role'] == 'assistant') &&
            m['tool_calls'] == null &&
            m['nova_welcome'] != true &&
            m['content'] is String)
          RtcContextTurn(m['role'] as String, m['content'] as String),
    ];
    final portrait = await _avatarService
        .portrait(character)
        .timeout(const Duration(seconds: 2), onTimeout: () => null);
    if (!mounted || chatId != conversation) return (done: true, fallback: null);
    late final RtcAvatarCall rtc;
    rtc = RtcAvatarCall(
      api: RtcCallApi(
        origin: origin,
        token: () async => _experienceSession.token(
          await _experienceSession.enrolledTester(),
          'avatar',
        ),
        echo: rtcPilotEcho,
      ),
      engine: TrtcEngine.create,
      look: AvatarLook(name: character.name(language), portrait: portrait),
      requestMicrophone: requestMicrophone,
      context: buildRtcCallContext(
        locale: language == 'zh' ? 'zh-CN' : 'en',
        character: character.id,
        assistantName: _assistantName,
        persona: personaContext(
          PersonaStore.shared.persona,
          language: language,
          userName: UserNameStore.shared.name,
        ),
        memorySummary: memory,
        profile: personal,
        recentTurns: recent,
      ),
      onTurn: (turn) {
        final id = 'rtc:${rtc.callId}:${turn.turn}';
        unawaited(
          call.store
              .upsertVoiceMessage(
                conversation,
                itemId: '$id:${turn.role}',
                role: turn.role,
                text: turn.text,
                turnId: id,
              )
              .catchError((Object _) {}),
        );
      },
      onEnded: (failure) {
        if (!mounted || !identical(_rtcCall, rtc)) return;
        setState(_releaseRtcCall);
        _dismissPhoneVoice();
        // A code that expired mid-call hides the look, as a refused dial does.
        if (avatarAuthCodes.contains(failure)) _avatarAvailability.clear();
        if (failure != null && failure != 'call_paused_by_system') {
          NovaFloatingNotice.show(
            context,
            title: _t('数字人通话已结束', 'Avatar call ended'),
            detail: avatarEndedReason(failure, language),
            tone: NovaNoticeTone.warning,
          );
        }
      },
    );
    // The call holds the phone's audio: read-aloud stops, and neither it nor
    // dictation can take the session or the microphone while it lasts.
    await SpeechPlayer.yieldAudio();
    try {
      await audioOwner.acquire(rtc, () async {});
    } on StateError {
      rtc.dispose();
      return (done: false, fallback: null);
    }
    if (!mounted || chatId != conversation) {
      unawaited(audioOwner.release(rtc, () async {}));
      rtc.dispose();
      return (done: true, fallback: null);
    }
    setState(() {
      _rtcCall = rtc;
      _rtcCharacter = character.id;
    });
    try {
      await rtc.start();
      return (done: true, fallback: null);
    } catch (error) {
      if (mounted && identical(_rtcCall, rtc)) setState(_releaseRtcCall);
      if (error case StateError(message: 'microphone_denied')) rethrow;
      if (error case RtcCallFailure(:final code, :final status)) {
        if (code == 'cancelled') return (done: true, fallback: null);
        final reason = rtcFailureReason(code, status);
        if (avatarAuthCodes.contains(reason) && mounted) {
          _avatarAvailability.clear();
        }
        // Busy (429 avatar_capacity), already in a call, warming up: the
        // call goes on as voice and the reason is told once it is up.
        return (done: false, fallback: reason);
      }
      return (done: false, fallback: 'avatar_unavailable');
    }
  }

  /// Once, the first time a call runs with the avatar on offer.
  void _maybeShowAvatarHint() {
    final call = phoneVoice, hint = _avatarHint;
    if (!mounted ||
        hint == null ||
        call == null ||
        !(call.active || call.connecting) ||
        !_phoneVoiceExpanded ||
        _rtcCall != null ||
        !hint.pending(_avatarAvailability.available)) {
      return;
    }
    unawaited(hint.markSeen());
    setState(() => _lookDot = true);
    NovaFloatingNotice.show(
      context,
      title: _t('可以换成数字人视频通话', 'Try an avatar video call'),
      detail: _t('点右上角形象按钮随时切换', 'Switch any time with the look button'),
      actionLabel: _t('试试', 'Try'),
      onAction: () => unawaited(_chooseLook()),
      onTap: () => unawaited(_chooseLook()),
    );
  }

  Future<void> _chooseLook() async {
    final saved = preferences;
    if (saved == null || !_avatarAvailability.available || _choosingLook) {
      return;
    }
    _choosingLook = true;
    try {
      await _chooseLookOnce(saved);
    } finally {
      _choosingLook = false;
    }
  }

  Future<void> _chooseLookOnce(Preferences saved) async {
    setState(() => _lookDot = false);
    unawaited(_avatarHint?.markSeen());
    final call = phoneVoice;
    // A start still preparing (reading the look, dialling) counts as a call:
    // it has already picked the saved look, which choosing must still change.
    final starting = _phoneVoiceStarting;
    final running =
        _rtcCall != null ||
        call != null && (call.active || call.connecting || starting);
    final current = _rtcCall != null
        ? _rtcCharacter
        : running
        ? (starting ? saved.avatarCharacter : null)
        : saved.avatarCharacter;
    final choice = await showAvatarLookSheet(
      context,
      characters: _avatarAvailability.characters,
      selected: current,
      petAvatar: petAvatarStore,
      language: language,
      portrait: _avatarService.portrait,
      zoom: _avatarZoom,
      onZoom: (zoom) {
        _avatarZoom.value = zoom;
        unawaited(saved.saveAvatarZoom(zoom).catchError((_) {}));
      },
    );
    if (choice == null || !mounted) return;
    try {
      await saved.saveAvatarCharacter(choice.id);
    } catch (_) {}
    // Not compared with the look shown when the sheet opened: a start may
    // since have fallen back to voice, so the call's real look decides below.
    if (!running || !mounted) return;
    // A call still dialling finishes first: a restart would be refused while
    // it does, and ending it then would leave no call at all.
    while (_phoneVoiceStarting && mounted) {
      await _phoneVoiceStarted?.future;
    }
    if (!mounted) return;
    // A TRTC call: ended quietly (not as the call ending) and started again
    // with the new look, or as a voice call when none was chosen; muted if
    // it was.
    if (_rtcCall case final rtc?) {
      if (_rtcCharacter == choice.id ||
          (choice.id != null && _avatarAvailability.byId(choice.id) == null)) {
        return;
      }
      final muted = rtc.micMuted.value;
      // Detached first, so its end is not taken for the call ending; the
      // room and the audio are let go only once it has really left (the
      // TRTC SDK holds one room at a time).
      setState(() {
        _rtcCall = null;
        _swappingRtcLook = true;
      });
      try {
        await rtc.hangUp().catchError((Object _) {});
        rtc.dispose();
        await audioOwner.release(rtc, () async {});
        // Hung up or closed while it left: nothing to dial again.
        if (!mounted || !_phoneVoiceShown) return;
        await _startPhoneVoice();
        // A start the user made from the panel meanwhile finishes first: the
        // gap lasts until the call it brings is up.
        while (_phoneVoiceStarting && mounted) {
          await _phoneVoiceStarted?.future;
        }
        // A TRTC call is shown whole: it has no compact bar to fall back to.
        if (mounted && _rtcCall != null && !_phoneVoiceExpanded) {
          setState(() => _phoneVoiceExpanded = true);
        }
      } finally {
        _swappingRtcLook = false;
      }
      if (!muted || !mounted) return;
      if (_rtcCall case final next?) {
        next.setMicMuted(true);
      } else if (phoneVoice case final voice?
          when voice.active && !voice.muted) {
        try {
          await voice.toggleMute();
        } catch (_) {}
      }
      return;
    }
    if (call == null) return;
    // A call still starting is let finish first: stopping it now would leave
    // the restart below refused while that start winds down, and the call
    // would simply end.
    while (_phoneVoiceStarting && mounted) {
      await _phoneVoiceStarted?.future;
    }
    // A voice call with a look chosen dials the avatar again (it may have
    // been busy). Never when the call ended while the sheet was open, for
    // plain voice again, or for a look withdrawn meanwhile.
    if (!(call.active || call.connecting) ||
        choice.id == null ||
        _avatarAvailability.byId(choice.id) == null ||
        !mounted) {
      return;
    }
    // The same conversation goes on with the new look, muted if it was.
    final muted = call.muted;
    _switchingLook = true;
    try {
      await call.stop();
    } finally {
      _switchingLook = false;
    }
    if (!mounted) return;
    await _startPhoneVoice();
    if (muted && call.active && !call.muted) {
      try {
        await call.toggleMute();
      } catch (_) {}
    }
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
          if (ended && call.error == null && !_switchingLook) {
            _phoneVoiceShown = false;
            _phoneVoiceExpanded = false;
          }
        });
      }
      if (ended && isVoiceIdleEnd(call.error)) {
        // The compact bar is gone with the call; say why it ended.
        NovaFloatingNotice.show(
          context,
          title: _t(
            '通话因长时间静音已自动结束，可随时重新开始。',
            'The call ended after a long silence. Start it again any time.',
          ),
          tone: NovaNoticeTone.info,
          duration: const Duration(seconds: 10),
        );
      }
      final cleanupError = call?.cleanupError;
      if (cleanupError != null && cleanupError != _reportedCleanupError) {
        NovaFloatingNotice.show(
          context,
          title: _t(
            '通话没完全关掉，麦克风可能还开着',
            'The call didn’t fully close; the microphone may still be on',
          ),
          detail: _t('可以从通知栏结束它', 'End it from the notification'),
          tone: NovaNoticeTone.error,
        );
      }
      _reportedCleanupError = cleanupError;
    }
  }

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  /// `setState` for the route extensions in this library's part files.
  void _update(VoidCallback change) => setState(change);

  ({String hint, bool connect}) _profileHint() => profileEmptyHint(
    restored: feishu?.restored ?? false,
    configured: feishu?.auth.configured ?? false,
    authorized: feishu?.auth.authorized ?? false,
    syncing: feishu?.collection.running ?? false,
    language: language,
  );

  /// Whether the empty Timeline should send the user to Connectors: Feishu
  /// needs reconnecting, or nothing feeds it yet (no Feishu, no calendar and
  /// no Photos connected on this phone).
  bool _timelineNeedsSource(({String hint, bool connect}) hint) {
    if (!hint.connect) return false;
    if (feishu?.auth.configured ?? false) return true;
    final calendar =
        _permissions.part(PermissionPart.calendar) == PermissionStatus.granted;
    final photos =
        (_photos?.index.enabled ?? false) &&
        _permissions.status(SystemPermission.photos) ==
            PermissionStatus.granted;
    return !calendar && !photos;
  }

  /// The pet portrait beside NearSide's progress lines.
  Widget get _progressAvatar => PetAvatar(
    store: petAvatarStore,
    size: 24,
    borderRadius: BorderRadius.circular(12),
  );

  /// Created on first use so the settings sheet and the chat avatar share one
  /// store without blocking startup.
  PetAvatarStore get petAvatarStore {
    final existing = _petAvatarStore;
    if (existing != null) return existing;
    final store = PetAvatarStore(space: widget.space, persona: _ownPersona);
    unawaited(store.load());
    return _petAvatarStore = store;
  }

  /// The last starter text prefilled by the artifact gallery; while untouched
  /// it may be replaced by another one.
  String? _artifactDraft;

  /// Opens an empty task, optionally with [draft] waiting in its composer for
  /// the user to finish and send. [send] instead goes out at once, always in
  /// a chat of its own (the developer test cases).
  /// The chat it opened; null when none was (the user moved on meanwhile).
  Future<String?> _newChat({String? draft, String? send}) async {
    final host = agentCore;
    if (host == null || _creatingChat) return null;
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
      // Where the user was when asking: moved elsewhere while the new chat
      // was written, they are not pulled back to it.
      final from = (_tab, _taskOpen);
      final id = send != null
          ? await host.store.create()
          : empty.where((c) => c['id'] == taskChatId).firstOrNull?['id']
                    as String? ??
                (empty.lastOrNull?['id'] as String?) ??
                await host.store.create();
      if (!mounted) return null;
      // A plain new task only; one carrying a draft or a message to send is
      // still shown, so nothing goes out unseen.
      // The empty task it made is the one reused next time.
      if ((_tab, _taskOpen) != from && send == null && draft == null) {
        return null;
      }
      setState(() {
        taskChatId = id;
        _taskOpen = true;
        _tab = HomeTab.tasks;
      });
      if (draft != null) {
        await WidgetsBinding.instance.endOfFrame;
        if (mounted && chatId == id) {
          localConversation.currentState?.prefill(draft);
          _artifactDraft = draft;
        }
      }
      // The turn may run for minutes and reports its own failures; the
      // chat is open either way, so it is not awaited here.
      if (send != null) unawaited(_sendWhenShown(id, send));
      return id;
    } catch (_) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: _t('新话题没开成，再试一次？', 'Couldn’t start a new chat. Try again?'),
          tone: NovaNoticeTone.error,
        );
      }
      return null;
    } finally {
      if (mounted) setState(() => _creatingChat = false);
    }
  }

  Future<void> _sendWhenShown(String id, String text) async {
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && chatId == id) {
      await localConversation.currentState?.sendPreset(text);
    }
  }

  Future<void> _delegate(String text) async {
    if (!mounted) return;
    if (startupError != null) {
      // The chat did not open; its retry is on the NearSide tab.
      setState(() => _tab = HomeTab.chat);
      return;
    }
    if (agentCore == null || chatId == null) {
      // Nothing to hold the text yet; say so instead of dropping the tap.
      NovaFloatingNotice.show(
        context,
        title: named(
          _t(
            'NearSide 还在准备，稍等再点一次。',
            'NearSide is still getting ready. Tap again in a moment.',
          ),
        ),
        tone: NovaNoticeTone.warning,
      );
      return;
    }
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
        NovaFloatingNotice.show(
          context,
          title: _t('没打开这件事，再试一次？', 'Couldn’t open that. Try again?'),
          tone: NovaNoticeTone.error,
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
    language: language,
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
        NovaFloatingNotice.show(
          context,
          title: _t('无法重新提取', 'Couldn’t re-extract'),
          detail: _t(
            '请检查体验码、额度或网络，已保存的资料仍可查看',
            'Check the experience code, quota or network; saved data is still available',
          ),
          tone: NovaNoticeTone.error,
        );
      }
    } finally {
      if (current()) setState(() => _personaRefreshing = false);
    }
  }

  /// Opens the photo index of this Space and starts tagging if Photos is
  /// allowed and connected. Never prompts. Concurrent calls share one open;
  /// a failed one can be tried again.
  Future<void> _openPhotos() => _photosOpening ??= _openPhotosOnce()
      .whenComplete(() => _photosOpening = null);

  Future<void> _openPhotosOnce() async {
    if (_photos != null) return;
    final directory = await SpaceStorage.directory();
    final index = PhotoIndex(
      FileLifePersistence(File('${directory.path}/photo-index-v1.json')),
    );
    await index.open();
    if (!mounted || _photos != null) return;
    final photos = PhotoIndexer(index: index, language: language)
      ..addListener(_photosChanged);
    setState(() => _photos = photos);
    _permissions.addListener(_photoAccessChanged);
    // The coordinator may have been made while NearSide was already on screen,
    // so it has not read the statuses yet; the readers' gate needs them.
    unawaited(_permissions.refresh());
    unawaited(photos.run());
  }

  /// The index while Photos is connected here and still allowed in iOS:
  /// access revoked in Settings hides it from the model at once.
  PhotoIndex? _readablePhotos() {
    final photos = _photos;
    if (photos == null || !photos.index.enabled) return null;
    final allowed =
        _permissions.status(SystemPermission.photos) ==
        PermissionStatus.granted;
    return allowed && photos.readable && photos.reconciled
        ? photos.index
        : null;
  }

  /// Access granted (Connectors, or Settings) starts a run at once.
  void _photoAccessChanged() {
    final photos = _photos;
    if (photos == null) return;
    // A run reads access again first: it tags once allowed and hides the
    // index once revoked.
    if (_permissions.status(SystemPermission.photos) !=
        PermissionStatus.unavailable) {
      photos.recheck();
    }
    _photosChanged();
  }

  /// Bumped on every photo or photo access change, so pages pushed on their
  /// own route (the profile opened from a connector) rebuild too.
  final _photoChanges = ValueNotifier<int>(0);

  void _photosChanged() {
    _photoChanges.value++;
    EvidenceHub.changes.changed();
    if (mounted) setState(() {});
  }

  /// What the profile page shows of the photos.
  ProfilePhotos? _profilePhotos() {
    final photos = _photos;
    // The same gate as the model: revoked access or an unchecked selection
    // change hides what the index still holds.
    if (photos == null || _readablePhotos() == null) return null;
    final now = DateTime.now();
    final from = now.subtract(Duration(days: photos.days));
    final records = photos.index.within(from, now);
    return ProfilePhotos(
      labels: photos.index.labelCounts(from, now, language: language),
      places: photos.index.placeCounts(from, now),
      people: records.where((r) => r.faces > 0).length,
      pets: records.where((r) => r.pets > 0).length,
      seen: photos.seen,
      total: photos.total,
      indexing: photos.running,
      limited: photos.access == PhotoAccess.limited,
    );
  }

  /// The diary NearSide writes on this phone; null outside a personal standalone
  /// Space and while its file cannot be read.
  LocalDiary? _diary;
  AppLifecycleListener? _diaryLifecycle;

  Future<void> _openDiary(AgentCoreHost host, LocalMemoryStore? memory) async {
    final directory = await SpaceStorage.directory();
    if (!mounted) return;
    // Diary and remarks run in the background: the cloud support route, never
    // on-device. The streaming form shows each paragraph as it is written.
    final complete = settingsDiaryModel(host.settings);
    final request = settingsDiaryStreamModel(host.settings);

    DiaryMaterial? material() =>
        lifeHost.repo == null || (memory != null && !memory.available)
        ? null
        : diaryMaterial(
            conversations: host.store,
            life: lifeHost.snapshot(),
            memory: memory,
          );
    final shared = await lifeHost.openLedger();
    if (!mounted) return;
    final diary = shared != null
        ? LocalDiary.onLedger(
            shared,
            enabled: preferences?.dailyDiary ?? true,
            material: material,
            model: complete,
            streamModel: request,
          )
        : LocalDiary(
            persistence: FileLifePersistence(
              File('${directory.path}/local-diary.json'),
            ),
            enabled: preferences?.dailyDiary ?? true,
            material: material,
            model: complete,
            streamModel: request,
          );
    try {
      await lifeHost.open();
      await diary.open();
    } catch (_) {
      diary.dispose();
      // An unavailable ledger: open again once it opens (a retry or a reset).
      if (shared != null && !shared.available) {
        void retry() {
          if (!shared.available) return;
          shared.removeListener(retry);
          if (mounted && _diary == null) {
            unawaited(_openDiary(host, memory).catchError((Object _) {}));
          }
        }

        shared.addListener(retry);
      }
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
    final selected = await showNovaSheet<bool>(
      context,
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
                  '用最近几天的对话和事项，交给云端模型来写',
                  'Written by a cloud model from the last few days’ chats and items',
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
        NovaFloatingNotice.show(
          context,
          title: _t(
            '无法保存日记设置，请重试。',
            'Could not save the diary setting. Please retry.',
          ),
          tone: NovaNoticeTone.error,
        );
      }
    }
  }

  /// The assistant's own page, from the pet in any tab's header: what it
  /// remembers and its diary; the pencil on its portrait edits the persona.
  Future<void> _openAssistantHome() async {
    final diary = _diary;
    await openAssistantHome(
      context,
      avatar: PetAvatar(
        store: petAvatarStore,
        size: assistantHomeAvatarSize,
        borderRadius: BorderRadius.circular(assistantHomeAvatarSize / 2),
      ),
      assistantName: _assistantName,
      language: language,
      memory: switch (_localMemory) {
        final memory? when memory.available && !_experience => memory,
        _ => null,
      },
      diary: diary == null
          ? null
          : DiaryList.local(
              diary,
              language: language,
              assistantName: _assistantName,
              avatar: _progressAvatar,
            ),
      diaryCount: diary == null ? null : () => diary.entries.length,
      diaryChanges: diary,
      // The same profile the bottom bar's tab shows, kept current there.
      profile: _experience
          ? null
          : (context, child) => ListenableBuilder(
              listenable: Listenable.merge([lifeHost, _profileChanges]),
              builder: (context, _) {
                final connector = feishu;
                if (connector == null) return child(_localProfileView(null));
                return LocalProfileScope(
                  host: connector,
                  publication: lifeHost.publication,
                  repository: profileAgent?.repository,
                  revision: _profileRevision,
                  changes: profileGeneration,
                  ownerGate: ownerGate,
                  derived: _derived,
                  builder: (context, _, value, _, _, _) =>
                      child(_localProfileView(value)),
                );
              },
            ),
      onEditUserName: _experience
          ? null
          : () => unawaited(
              editUserName(
                context,
                store: UserNameStore.shared,
                language: language,
              ),
            ),
      onEditPersona: () => unawaited(_openNova()),
    );
    if (!mounted) return;
    _profileChanges.value++;
    setState(() => _profileRevision++);
  }

  /// Whether this phone has redeemed an experience code; read once, then
  /// again after a redemption.
  bool? _experienceEnrolled;

  /// Whether the trial is paused on this phone; read with [_experienceEnrolled].
  bool _experiencePaused = false;

  /// How tall the notices and cards over the top of the pages are; the
  /// pages start that much lower so the cards never cover their first row.
  final _topCards = ValueNotifier<double>(0);

  /// What the conversation runs on, as Settings shows it under 模型服务;
  /// read before Settings opens and again when a model page closes.
  String? _conversationModelLabel;

  /// 设置 › 用量与费用's detail; null hides the row (nothing recorded yet).
  String? _usageDetail;

  /// Whether [_conversationModelLabel] and [_usageDetail] were read once.
  bool _settingsRowsRead = false;

  /// Reads them once startup has settled; cancelled with the shell.
  Timer? _settingsWarm;

  /// Numbers each read of [_usageDetail]; see `_readUsageDetail`.
  int _usageReads = 0;

  /// Tells pages pushed over the shell (Settings) that [_experienceEnrolled]
  /// or [_conversationModelLabel] changed.
  final _settingsChanges = _Changes();

  /// Settings and 我的 show the way to redeem once it is revealed.
  void _revealChanged() {
    if (!mounted) return;
    setState(() {});
    _settingsChanges.changed();
  }

  /// Whether this phone shows the way to redeem a code, or the row of one
  /// already redeemed.
  bool get _showExperience =>
      _canUseExperience &&
      (_experienceEnrolled == true || ExperienceReveal.revealed.value);

  void _readExperienceEnrolled() {
    if (!_canUseExperience) return;
    unawaited(() async {
      try {
        final enrolled = await _experienceSession.enrolled();
        final paused = await _experienceSession.paused();
        if (mounted &&
            (enrolled != _experienceEnrolled || paused != _experiencePaused)) {
          setState(() {
            _experienceEnrolled = enrolled;
            _experiencePaused = paused;
          });
          _settingsChanges.changed();
          unawaited(_readConversationLabel());
        }
      } catch (_) {}
    }());
  }

  Widget _myPage() => ListenableBuilder(
    listenable: Listenable.merge([
      ?_diary,
      lifeHost,
      ?lifeHost.sync,
      ?feishu,
      ?profileGeneration,
      _permissions,
      _photoChanges,
      ?_weather,
      ..._apple.values,
      ..._accounts,
      _mcp,
    ]),
    builder: (context, _) => _overview(),
  );

  Widget _overview() {
    final connector = feishu;
    if (_experienceEnrolled == null) _readExperienceEnrolled();
    KnowledgeCard card(ProfileView view) => KnowledgeCard.fromView(
      view,
      language: language,
      onOpen: () => unawaited(_workspace(5)),
      onEditName: _experience
          ? null
          : () => unawaited(
              editUserName(
                context,
                store: UserNameStore.shared,
                language: language,
              ),
            ),
    );
    return MyOverview(
      language: language,
      assistantName: _assistantName,
      onOpen: _workspace,
      device: myDeviceStatus(lifeHost.sync, language: language),
      onDevices: () => unawaited(_devices()),
      knowledge: _experience
          ? KnowledgeCard(
              language: language,
              onOpen: () => unawaited(_workspace(5)),
              child: _personaProfile(),
            )
          : connector == null
          ? card(_localProfileView(null))
          : LocalProfileScope(
              host: connector,
              publication: lifeHost.publication,
              repository: profileAgent?.repository,
              revision: _profileRevision,
              changes: profileGeneration,
              ownerGate: ownerGate,
              derived: _derived,
              builder: (context, repository, value, loading, failed, retry) =>
                  card(_localProfileView(value)),
            ),
      connectors: [
        ...systemConnectorItems(
          _permissions,
          language: language,
          onOpenSettings: () => unawaited(openAppSystemSettings()),
          photosSupported:
              _weather != null && nativePhotosSupported(defaultTargetPlatform),
          photos: _photos,
          onConnectPhotos: () => unawaited(_connectPhotos()),
          onOpenPhotos: _openPhotoSettings,
          weather: _weather,
          onConnectWeather: () => unawaited(_connectWeather()),
          location: _location,
          onConnectLocation: () => unawaited(_connectLocation()),
          apple: _apple,
          onConnectApple: (kind) {
            final apple = _apple[kind];
            if (apple != null) unawaited(_connectApple(apple));
          },
        ),
        feishuConnectorItem(
          _feishuConnectorStatus(),
          language: language,
          onOpen: () => unawaited(_openFeishu()),
        ),
        for (final account in _accounts)
          accountConnectorItem(
            account,
            language: language,
            onConnect: () => unawaited(_connectAccount(account)),
          ),
        for (final service in KeyedService.values)
          keyedConnectorItem(
            _mcp,
            service,
            language: language,
            onConnect: () => unawaited(_enterServiceKey(service)),
            onOpen: () => unawaited(_openConnectors()),
          ),
      ],
      onConnectors: () => unawaited(_openConnectors()),
      onExperienceCode: _showExperience
          ? () => unawaited(
              _openExperienceCode().whenComplete(_readExperienceEnrolled),
            )
          : null,
      experienceActive: _experienceEnrolled == true,
      experiencePaused: _experiencePaused,
    );
  }

  void _openVoice() {
    if (_rtcCall != null ||
        phoneVoice?.active == true ||
        phoneVoice?.connecting == true) {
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

  /// A task ended while NearSide is open: say so unless that task is on screen.
  void _showTaskNotice(TaskNotice notice) {
    if (!mounted ||
        (_tab == HomeTab.tasks && _taskOpen && taskChatId == notice.id)) {
      return;
    }
    NovaFloatingNotice.show(
      context,
      title: notice.title,
      detail: notice.body,
      tone: notice.failed ? NovaNoticeTone.error : NovaNoticeTone.success,
      actionLabel: _t('查看', 'View'),
      onAction: () => _openTask(notice.id),
      onTap: () => _openTask(notice.id),
    );
  }

  /// A TRTC call is being swapped for one with another look.
  bool _swappingRtcLook = false;

  void _minimizePhoneVoice() {
    // A TRTC call has no compact bar: it stays on screen until hung up,
    // the gap while its look is swapped included.
    if (_rtcCall != null || _swappingRtcLook) return;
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
    if (_rtcCall != null ||
        phoneVoice?.active == true ||
        phoneVoice?.connecting == true) {
      return;
    }
    await showVoiceSettings(
      context,
      voiceSettings,
      language: language,
      speech: speechPlayer,
    );
  }

  /// The reading voice and auto-read, apart from how calls connect.
  Future<void> _readAloudSettings() async {
    await showVoiceSettings(
      context,
      voiceSettings,
      speechOnly: true,
      language: language,
      speech: speechPlayer,
    );
  }

  /// The recognizer the composer's dictation uses, apart from calls.
  Future<void> _dictationSettings() async {
    await showVoiceSettings(
      context,
      voiceSettings,
      dictationOnly: true,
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

  /// `messages.read` (board connector-read-1211): this phone's own copy of
  /// the connected messages while it collects them, else the computer's.
  Future<Map<String, dynamic>> _readMessages(
    Map<String, dynamic> args,
    String? provider, {
    bool interactive = true,
  }) async {
    final target = _messagesComputer(), logs = _spaceLogs;
    return readConnectedMessages(
      args: args,
      provider: provider,
      local: _localMessages(),
      pull: _pullFeishuNow,
      interactive: interactive,
      // Names kept by the store survive a restart; the live list is newer.
      chatName: (id) =>
          (feishu?.collection.chats
                  .where((c) => c['chat_id'] == id)
                  .firstOrNull?['name']
              as String?) ??
          feishu?.sources.chatName(id),
      remote: target == null || logs == null
          ? null
          : (params) => logs.sync.callDevice(
              target,
              'tool.source_read',
              params,
              timeout: peerToolTimeout,
            ),
    );
  }

  /// A read pulls its window of Feishu first (12-12): only that window and
  /// the chosen chats, with no cooldown, up to [_pullBudget]; the pull goes
  /// on in the background after that. Background collection is untouched.
  static const _pullBudget = Duration(seconds: 40);
  Future<Map<String, dynamic>> _pullFeishuNow(
    DateTime since,
    DateTime before,
  ) async {
    final host = feishu;
    if (host == null || !host.auth.authorized) {
      return {
        'provider': 'feishu',
        'status': 'unavailable',
        'code': 'login_required',
      };
    }
    return host.collection
        .pullWindow(since, before)
        .timeout(
          _pullBudget,
          onTimeout: () => {'provider': 'feishu', 'status': 'partial'},
        );
  }

  /// This phone's store while it collects Feishu itself: signed in, and not
  /// left to a computer that owns background work.
  SourceStore? _localMessages() {
    final host = feishu;
    if (host == null || !host.auth.authorized) return null;
    if (_spaceLogs?.sync.feishuElsewhere == true) return null;
    return host.sources;
  }

  /// The member that serves `source_read`, the owner of background work
  /// first.
  String? _messagesComputer() {
    final logs = _spaceLogs;
    if (logs == null) return null;
    final self = logs.sync.device,
        owner = logs.sync.ownerOf(BackgroundWork.all);
    final serving = [
      for (final e in (logs.settings?.deviceTools ?? const {}).entries)
        if (e.key != self && e.value.tools.any((t) => t.name == 'source_read'))
          e.key,
    ];
    return serving.contains(owner) ? owner : serving.firstOrNull;
  }

  /// Planner input: a task that reads connected messages is taken over only
  /// where they can be read now.
  bool _canReadMessages() {
    if (_localMessages() != null) return true;
    final target = _messagesComputer(), logs = _spaceLogs;
    final seen = target == null ? null : logs?.sync.seenDevices[target]?.at;
    return seen != null && DateTime.now().difference(seen) <= onlineWithin;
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
        _rtcCall != null ||
        _phoneVoiceStarting) {
      return;
    }
    final started = _phoneVoiceStarted = Completer<void>();
    setState(() {
      _phoneVoiceStarting = true;
      _phoneVoiceStartError = null;
    });
    try {
      // A reply being read aloud gives the audio session to the call, as it
      // does to dictation and the avatar call.
      await SpeechPlayer.yieldAudio();
      await localConversation.currentState?.cancelDictation();
      // Settings that cannot start a call yet open the voice page, as unset
      // ones do: offline voice alone, for one, still needs a forebrain.
      Future<VoiceConfiguration?> ready() =>
          voiceSettings.read().catchError((Object _) => null);
      var config = await ready();
      if (!mounted) return;
      if (config == null) {
        await showVoiceSettings(
          context,
          voiceSettings,
          language: language,
          speech: speechPlayer,
        );
        config = await ready();
      }
      if (!mounted || config == null || chatId != id) return;
      final onDevice =
          callModeOf(config) != CallMode.realtime &&
          config.asrProvider == SpeechProvider.local &&
          config.ttsProvider == SpeechProvider.local;
      if (onDevice != _callOnDevice) setState(() => _callOnDevice = onDevice);
      final experience = isExperienceCall(config);
      if (experience != _callExperience) {
        setState(() => _callExperience = experience);
      }
      String personal = '';
      try {
        // User profile only; tool access retrieves other personal data on demand.
        final snapshot = lifeHost.snapshot();
        personal = jsonEncode(snapshot['profile'] ?? {});
        if (personal.length > 8000) personal = '';
      } catch (_) {}
      final voice = config;
      final wanted = preferences?.avatarCharacter;
      var character = _avatarAvailability.byId(wanted);
      if (wanted != null && character == null) {
        // Not read yet this launch: a short wait, else the call is voice.
        await _avatarAvailability.refresh().timeout(
          const Duration(seconds: 4),
          onTimeout: () {},
        );
        if (!mounted || chatId != id) return;
        character = _avatarAvailability.byId(wanted);
      } else {
        unawaited(_avatarAvailability.refresh());
      }
      String? fallback;
      if (character != null && _rtcCall == null) {
        final rtc = await _startRtcCall(character, call, id, personal);
        if (rtc.done) return;
        fallback = rtc.fallback;
      }
      if (!mounted || chatId != id) return;
      // The waits above (settings, avatar lookup) leave read-aloud time to
      // start again: take the audio back right before the call does.
      await SpeechPlayer.yieldAudio();
      if (!mounted || chatId != id) return;
      await call.start(
        provider: createVoiceProvider(voice, language: language),
        recordingCompatible: voice.recordingCompatible,
        conversation: id,
        personalContext: personal,
        language: language,
      );
      // Only once the call is admitted and the microphone allowed: a refused
      // call must not leave the model loading, nor say it went on as voice.
      if (call.active || call.connecting) {
        prewarmVoiceModel(voice, language: language);
        if (fallback case final code? when mounted) {
          final copy = avatarFallbackCopy(code, language);
          NovaFloatingNotice.show(
            context,
            title: copy.title,
            detail: copy.detail,
            tone: NovaNoticeTone.warning,
          );
        } else {
          _maybeShowAvatarHint();
        }
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _phoneVoiceStartError =
              error is StateError && error.message == 'microphone_denied'
              ? _t(
                  '麦克风没有权限。去系统设置里允许 NearSide 使用麦克风，再重新开始通话。',
                  'Microphone permission was denied. Allow NearSide to use the microphone in system settings.',
                )
              : _t(
                  '语音暂不可用，请检查配置或等待当前文字任务结束。',
                  'Voice unavailable. Check settings or wait for the text task.',
                ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _phoneVoiceStarting = false);
      } else {
        _phoneVoiceStarting = false;
      }
      started.complete();
    }
  }

  /// A goal the Goals tab should open, set from a goal card in the chat.
  final _focusGoal = ValueNotifier<String?>(null);

  /// From a goal card in the chat: back to the shell, onto the Goals tab,
  /// and that goal's detail open.
  void _openGoal(String id) {
    FocusManager.instance.primaryFocus?.unfocus();
    final shell = _shellRoute;
    Navigator.of(context).popUntil((route) => route == shell || route.isFirst);
    setState(() => _tab = HomeTab.goals);
    // Without a store the goals page is not built to take it; a request
    // left waiting would open later, on whatever tab is showing then.
    if (lifeHost.store != null) _focusGoal.value = id;
  }

  /// Tapped in the pushed news page's app bar; the page opens its sources menu.
  final _newsMenuRequests = ValueNotifier(0);

  Widget _workbench(int page) => ListenableBuilder(
    listenable: Listenable.merge([lifeHost, _profileChanges, _photoChanges]),
    builder: (context, _) {
      final store = lifeHost.store;
      if (store == null) {
        // The Goals tab stays mounted behind the others; only a page in view
        // may animate.
        return page == 4 && _tab != HomeTab.goals
            ? const SizedBox()
            : const Center(child: CircularProgressIndicator());
      }
      return WorkbenchPage(
        key: ValueKey('workbench-$page'),
        store: store,
        page: page,
        language: language,
        showHeading: false,
        newsMenuRequests: page == 1 ? _newsMenuRequests : null,
        // The header already shows the pet large; the goals page needs no
        // second one over its empty state.
        emptyGlyph: page == 4
            ? null
            : PetAvatar(
                store: petAvatarStore,
                size: 72,
                borderRadius: BorderRadius.circular(36),
              ),
        focusGoal: page == 4 ? _focusGoal : null,
        onSettings: _settings,
        onDelegate: _delegate,
        // Topics are left in the composer too, never sent for the user.
        onSharedIdea: _delegate,
        // Pushed pages return to the shell; a tab is already there.
        onOpenConversation: () {
          final shell = _shellRoute;
          Navigator.of(
            this.context,
          ).popUntil((route) => route == shell || route.isFirst);
          setState(() => _tab = HomeTab.chat);
        },
      );
    },
  );

  /// 「关于你」 in local mode: the device's profile result, the user's own
  /// introduction and what NearSide remembers.
  Widget _profilePage() => ListenableBuilder(
    listenable: Listenable.merge([lifeHost, _profileChanges, _photoChanges]),
    builder: (context, _) {
      final connector = feishu;
      if (connector == null) return _profileView(null, null);
      return LocalProfileScope(
        host: connector,
        publication: lifeHost.publication,
        repository: profileAgent?.repository,
        revision: _profileRevision,
        changes: profileGeneration,
        ownerGate: ownerGate,
        derived: _derived,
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
    // The owner computer's results (space-source-sync §3.3): shown as they
    // are; this device's round state does not apply to them.
    if (value?['read_only'] == true) {
      return _withRemark(
        ProfileView.local(
          value: value,
          written: '${(life['profile'] as Map?)?['about'] ?? ''}',
          memory: _localMemory?.active ?? const [],
          readOnly: true,
        ),
      );
    }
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
        // A round under way fills the profile from any source on this
        // phone; only waiting depends on the Feishu connection.
        organizing:
            (connector != null && !connector.restored) ||
            generation != null &&
                (const {
                      ProfileGenerationPhase.working,
                      ProfileGenerationPhase.continuing,
                    }.contains(generation.phase) ||
                    ready &&
                        generation.phase == ProfileGenerationPhase.waiting),
        // A round is writing now, whatever is already shown.
        running: generation?.phase == ProfileGenerationPhase.working,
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
    if (devToolsEnabled && _demoRemark != null) {
      return view.withRemark(_demoRemark);
    }
    final remark = _remark, persona = _ownPersona?.persona;
    if (remark == null || persona == null) return view;
    final input = profileRemarkInputFor(
      persona,
      profileRemarkText(view.remarkSource),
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
    final generation = profileGeneration, progress = profileProgress;
    final photos = _photos;
    final photoPhrase = photos == null || !photos.running || photos.last == null
        ? null
        : progressPhrase(photos.last!, language);
    return ProfilePage(
      view: _localProfileView(value).withPhotos(_profilePhotos()),
      photoProgress: photoPhrase == null
          ? null
          : Padding(
              key: const ValueKey('photo-progress-line'),
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: NovaSaying(photoPhrase, avatar: _progressAvatar),
            ),
      onOpenPhotos: photos == null
          ? null
          : () => unawaited(photos.native.openPhotos()),
      // The owner computer's results are shown read-only: this phone's own
      // round says nothing about them.
      progress:
          generation == null || progress == null || value?['read_only'] == true
          ? null
          : NovaProgressLine(
              generation: generation,
              progress: progress,
              language: language,
              avatar: _progressAvatar,
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
            ),
      ownerInfo: ownerGate == null
          ? null
          : OwnerGateInfo(
              gate: ownerGate!,
              derived: _derived,
              language: language,
            ),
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
        // The owner's results are not this device's to forget; what it
        // remembers itself still is.
        if (item.memoryId == null && value?['read_only'] == true) {
          throw StateError('profile_read_only');
        }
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

  /// The empty profile's way in: NearSide opens the conversation in the main
  /// chat, so the user answers a question instead of writing an essay.
  Future<void> _chatAboutYou() async {
    final shell = _shellRoute;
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

  Widget _goalsPage() => _workbench(4);

  Future<void> _workspace(int page) async {
    if (page == 5) {
      await Navigator.of(context).push<void>(
        novaRoute(
          (_) => _experience
              ? Scaffold(
                  backgroundColor: Nova.page,
                  appBar: AppBar(title: Text(aboutUserTitle(language))),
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
      novaRoute(
        (_) => Scaffold(
          backgroundColor: Nova.sheet,
          appBar: AppBar(
            title: Text(
              page == 1 ? _t('资讯', 'News') : aboutUserTitle(language),
            ),
            actions: [
              if (page == 1)
                IconButton(
                  key: const ValueKey('news.menu'),
                  tooltip: _t('资讯来源', 'News sources'),
                  icon: const Icon(LucideIcons.ellipsis),
                  onPressed: () => _newsMenuRequests.value++,
                ),
            ],
          ),
          body: _workbench(page),
        ),
      ),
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
    await _storeCallMessage(host, text);
  }

  Future<void> _storeCallMessage(AgentCoreHost host, String text) =>
      deliverProactive(
        host.store,
        id: 'call:${DateTime.now().microsecondsSinceEpoch}',
        text: text,
        envelope: {
          'v': 1,
          'kind': 'task_result',
          'source': {'type': 'call', 'id': 'answered'},
          'admission': 'exempt',
          'urgency': 'normal',
        },
      );

  Future<void> _flushCallMessages(AgentCoreHost host) async {
    while (_pendingCallMessages.isNotEmpty) {
      final text = _pendingCallMessages.first;
      try {
        await _storeCallMessage(host, text);
      } catch (_) {}
      _pendingCallMessages.removeAt(0);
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

  String? _leaveLoss() =>
      _rtcCall != null ||
          phoneVoice?.active == true ||
          phoneVoice?.connecting == true ||
          callController?.idle == false
      ? _t('正在进行的通话会挂断。', 'The call in progress will end.')
      : agentCore?.busy == true || voiceDelegates?.busy == true
      ? _t('正在进行的任务会停止。', 'The task in progress will stop.')
      : localConversation.currentState?.dictating == true
      ? _t('正在听写的内容会丢失。', 'What you are dictating will be lost.')
      : !kIsWeb && Platform.isIOS
      ? ShellJobs.instance.leaveLoss(language)
      : null;

  @override
  void dispose() {
    _settingsWarm?.cancel();
    NovaAppLayer.instance.hide(_approvalLayer);
    _conversationClears.dispose();
    _tasks.interrupt();
    _tasks.dispose();
    _reminders?.dispose();
    _remindersWork?.$2();
    _scheduleSpaceTick.dispose();
    _scheduleOpen.dispose();
    _focusGoal.dispose();
    _topCards.dispose();
    _settingsChanges.dispose();
    if (_remindersPrefs) {
      NoticePrefsStore.shared.pushed.removeListener(_noticePrefsChanged);
    }
    _spaceSchedules?.call();
    _spaceSchedules = null;
    _spaceLogs?.detach();
    _spaceLogs = null;
    _ownerSync?.removeListener(_ownerChanged);
    _ownerSync = null;
    _approvals.dispose();
    _homeWidgets.dispose();
    if (_homeWidgetAvatarWatched) {
      _petAvatarStore?.removeListener(_publishHomeWidgets);
      _profileChanges.removeListener(_publishHomeWidgets);
      _homeWidgetSchedules?.removeListener(_publishHomeWidgets);
      _homeWidgetNews?.removeListener(_publishHomeWidgets);
      PersonaStore.shared.removeListener(_publishHomeWidgets);
    }
    WidgetsBinding.instance.removeObserver(_resumed);
    _chatHeaderCollapsed.dispose();
    _chatOnDevice.dispose();
    OnDeviceDot.openModels = null;
    unawaited(_credentialChanges?.cancel());
    unawaited(_selectionChanges?.cancel());
    unawaited(_accountChanges?.cancel());
    ScheduleWake.onOpened(null);
    ScheduleWake.onReminderAction(null);
    _mcp.dispose();
    for (final account in _accounts) {
      account.dispose();
    }
    _permissions.removeListener(_onPermissionsChanged);
    _permissions.dispose();
    // The call channel is app-wide; a space left behind must stop listening.
    callController?.dispose();
    callRecords?.dispose();
    _speechPlayer?.dispose();
    _offlineVoice?.dispose();
    _closeDiary?.call();
    _permissions.removeListener(_photoAccessChanged);
    _photos?.removeListener(_photosChanged);
    _photos?.dispose();
    _weatherBrief?.dispose();
    _weather?.removeListener(_weatherChanged);
    _weather?.dispose();
    _location?.removeListener(_weatherChanged);
    _location?.dispose();
    if (_apple.isNotEmpty) AlarmBook.shared.attach(null);
    for (final connector in _apple.values) {
      connector.removeListener(_weatherChanged);
      connector.dispose();
    }
    _spaceLeave?.remove(_leaveLoss);
    _watchedSources?.removeListener(_profileAccessListener);
    agentCore?.removeListener(_agentChanged);
    voiceDelegates?.removeListener(_agentChanged);
    _releaseRtcCall();
    unawaited(_redeemed.cancel());
    ExperienceReveal.revealed.removeListener(_revealChanged);
    _avatarAvailability.removeListener(_avatarChanged);
    _avatarAvailability.dispose();
    _avatarZoom.dispose();
    _experienceSession.dispose();
    _personaSources?.snapshot.dispose();
    // Before the tracker and the avatar store it uses.
    _taskPet?.dispose();
    _unbindPipAvatar?.call();
    phoneRun?.dispose();
    _chatReserve.dispose();
    unawaited(browser?.dispose());
    phoneVoice?.removeListener(_phoneVoiceChanged);
    phoneVoice?.dispose();
    voiceDelegates?.removeListener(_voiceChanged);
    voiceDelegates?.dispose();
    unawaited(phoneAudio.dispose());
    lifeHost.removeListener(_lifeChanged);
    PersonaStore.shared.removeListener(_personaChanged);
    UserNameStore.shared.removeListener(_userNameChanged);
    profileGeneration?.removeListener(_profileChanged);
    ModelActivity.streaming.removeListener(_scheduleMemoryObserver);
    _memoryObserverTimer?.cancel();
    _memoryObserverStore?.removeListener(_scheduleMemoryObserver);
    _memoryObserver?.dispose();
    profileProgress?.dispose();
    profileGeneration?.dispose();
    ownerGate?.dispose();
    profileAgent?.dispose();
    _profileChanges.dispose();
    _photoChanges.dispose();
    EvidenceHub.release(_evidenceSources);
    lifeHost.dispose();
    feishu?.dispose();
    localSchedules?.dispose();
    _petAvatarStore?.dispose();
    _taskNotifier?.dispose();
    _taskTitler?.dispose();
    _messageTagger?.dispose();
    _hintHost?.removeListener(_hintToolsOnDevice);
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
    // 15 §P4: a task handed to the phone waits while the chat is busy.
    if (agentCore?.busy != _agentBusy) {
      _agentBusy = agentCore?.busy;
      _tasks.poke();
      // A finished turn may have been the month's first paid call: the rows
      // Settings opens on follow it.
      if (_agentBusy == false && _settingsRowsRead) {
        unawaited(_readSettingsRows());
      }
    }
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
          '${s.accessibility ? 'For a new explicit request to operate a phone app, call device_run_task (if it is not offered, call skill_read with name device first) rather than refusing or asking them to re-enable settings because earlier attempts failed. Its result explains any new problem. Do not retry a denied or unknown action based on readiness alone.' : 'If the user asks to operate a phone app, tell them to turn on NearSide in system accessibility settings.'}';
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
    NovaFloatingNotice.show(
      context,
      title: _t(
        '允许 NearSide 显示在其他应用上层后，切到别的 App 时也能看到任务进度。',
        'Allow NearSide to display over other apps to see task progress while you use other apps.',
      ),
      tone: NovaNoticeTone.warning,
      actionLabel: _t('去允许', 'Allow'),
      onAction: () => unawaited(
        companion.requestOverlayPermission().catchError((Object _) {}),
      ),
    );
  }

  final _scaffold = GlobalKey<ScaffoldState>();

  /// The NearSide chat's header floats over its messages; true once they have
  /// scrolled up under it (the pet then folds into a pill).
  final _chatHeaderCollapsed = ValueNotifier<bool>(false);

  /// Whether the chat runs on this phone's own model (the header's dot).
  final _chatOnDevice = ValueNotifier<bool>(false);

  Future<void> _readOnDevice() async {
    try {
      final model = await agentCore?.settings.read();
      if (mounted) _chatOnDevice.value = model?.isLocal == true;
    } catch (_) {
      if (mounted) _chatOnDevice.value = false;
    }
  }

  bool get _voiceLive =>
      phoneVoice?.active == true || phoneVoice?.connecting == true;

  /// The header every root tab shares: the assistant in the middle, large;
  /// settings top left on the chat and 我的; one page action top right.
  PreferredSizeWidget _homeBar({
    bool floating = false,
    bool settings = false,
    bool call = false,
    Widget? leading,
    Widget? trailing,
    Widget? speaker,
    Widget? bottom,
  }) => NovaHomeHeader(
    avatar: petAvatarStore,
    collapsed: floating ? _chatHeaderCollapsed : null,
    onDevice: _chatOnDevice,
    persona: _ownPersona,
    onAvatar: () => unawaited(_openAssistantHome()),
    compact: novaHomeHeaderCompact(MediaQuery.sizeOf(context)),
    language: language,
    calling: _voiceLive,
    leading: settings
        ? SettingsKey(
            language: language,
            onPressed: () => unawaited(_settings()),
          )
        : leading,
    onCall: call ? _openVoice : null,
    trailing: trailing,
    speaker: speaker,
    bottom: bottom,
  );

  /// The NearSide chat: settings, the pet that folds as it scrolls, and a call.
  PreferredSizeWidget _novaBar() =>
      _homeBar(floating: true, settings: true, call: true);

  /// Every other root tab: the pet held still and that page's action. The
  /// read-aloud mute stays on the chat, where replies are read.
  PreferredSizeWidget _pageBar() {
    final host = agentCore;
    return switch (_tab) {
      HomeTab.me => _homeBar(settings: true),
      HomeTab.tasks when host != null => _homeBar(
        // Board task-permission-1209: the task-mode shield where the speaker
        // is on other tabs; this tab reads nothing aloud. Only in a Space,
        // whose setting it is.
        speaker: ListenableBuilder(
          listenable: _scheduleSpaceChanges,
          builder: (context, _) => switch (_spaceLogs?.sync.directory) {
            final directory? => TaskModeKey(
              store: TaskModeStore.of(directory),
              language: language,
            ),
            null => const SizedBox.shrink(),
          },
        ),
        // Follows the Space: a device that joins, leaves or is renamed shows
        // here without leaving the tab.
        leading: ListenableBuilder(
          listenable: _scheduleSpaceChanges,
          builder: (context, _) => switch (_spaceDevices()) {
            // Both segments: a schedule counts for the device that runs it.
            final devices when hasOtherDevices(devices) => TaskDeviceFilter(
              devices: devices,
              value: _taskFilter(devices),
              language: language,
              onChanged: (v) => setState(() => _taskDevice = v),
            ),
            _ => const SizedBox.shrink(),
          },
        ),
        trailing: WorksKey(
          language: language,
          onPressed: host.tools?.registry.workspace == null
              ? null
              : () => unawaited(_openWorks()),
        ),
        bottom: homeSegments(
          segment: _taskSegment,
          onSegment: _selectTaskSegment,
          language: language,
        ),
      ),
      HomeTab.goals => _homeBar(
        // Always there, so ideas have a place to look even before the first.
        trailing: ListenableBuilder(
          listenable: lifeHost,
          builder: (context, _) {
            final store = lifeHost.store;
            return IdeasPill(
              key: const ValueKey('ideas'),
              count: store == null ? 0 : openIdeas(store).length,
              language: language,
              onPressed: store == null
                  ? null
                  : () => showIdeasSheet(
                      context,
                      store: store,
                      language: language,
                    ),
            );
          },
        ),
      ),
      _ => _homeBar(),
    };
  }

  /// What the Tasks tab's tasks made, on a page of its own with search.
  Future<void> _openWorks() async {
    final host = agentCore, workspace = host?.tools?.registry.workspace;
    if (host == null || workspace == null) return;
    final search = ValueNotifier(false);
    // novaRoute is a page route: its exit animation can be waited for.
    final route = novaRoute<void>(
      (context) => Scaffold(
        backgroundColor: Nova.page,
        appBar: novaGlassAvailable
            ? NovaNavBar(
                title: _t('作品', 'Works'),
                language: language,
                trailing: ValueListenableBuilder(
                  valueListenable: search,
                  builder: (context, open, _) => HeaderKey(
                    key: const ValueKey('artifact-search-open'),
                    icon: open ? LucideIcons.x : LucideIcons.search,
                    tooltip: open
                        ? _t('收起搜索', 'Close search')
                        : _t('搜索作品', 'Search works'),
                    onPressed: () => search.value = !open,
                  ),
                ),
              )
            : AppBar(
                title: Text(_t('作品', 'Works')),
                actions: [
                  ValueListenableBuilder(
                    valueListenable: search,
                    builder: (context, open, _) => IconButton(
                      key: const ValueKey('artifact-search-open'),
                      tooltip: open
                          ? _t('收起搜索', 'Close search')
                          : _t('搜索作品', 'Search works'),
                      icon: NovaSwitcher.icon(
                        child: Icon(
                          open ? LucideIcons.x : LucideIcons.search,
                          key: ValueKey(open),
                        ),
                      ),
                      onPressed: () => search.value = !open,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
        body: NovaTopFade(
          height: novaGlassAvailable ? 14 : 0,
          child: ArtifactsPage(
            workspace: workspace,
            host: host,
            language: language,
            search: search,
            onOpenTask: (id) {
              Navigator.of(context).pop();
              setState(() {
                taskChatId = id;
                _taskOpen = true;
                _tab = HomeTab.tasks;
              });
            },
            onCreate: (draft) {
              Navigator.of(context).pop();
              unawaited(_newChat(draft: draft));
            },
          ),
        ),
      ),
    );
    await Navigator.of(context).push(route);
    // The page still listens until its exit animation has finished.
    await (route as TransitionRoute<void>).completed;
    search.dispose();
  }

  /// Where NearSide runs, as Settings' identity card says it.
  String get _whereNovaRuns =>
      widget.space?.name ?? _t('在这台手机上', 'On this phone');

  bool _mainClearBlocked(AgentCoreHost host) =>
      host.busy ||
      host.deviceHeldByOther?.call() == true ||
      voiceDelegates?.busy == true ||
      phoneVoice?.active == true ||
      phoneVoice?.connecting == true;

  /// Conversations cleared and still inside their undo window; the chat
  /// shows them empty meanwhile.
  final _conversationClears = PendingDelete();

  /// The messages each pending clear takes, by [messageClearKey].
  final _clearedThrough = <String, Set<String>>{};

  Future<void> _clearMain() async {
    final host = agentCore;
    if (host == null || _mainClearBlocked(host)) return;
    final cited = _diary?.citesConversation(ConversationStore.mainId) ?? false;
    // Only what is there now goes; a reply or a scheduled result arriving
    // during the undo window stays.
    final messages =
        host.store.conversation(ConversationStore.mainId)['messages'] as List;
    final taken = {
      for (final m in messages)
        if (m is Map) ?messageClearKey(m),
    };
    if (taken.isEmpty) return;
    _clearedThrough[ConversationStore.mainId] = taken;
    _conversationClears.deleteWithUndo(
      context,
      key: conversationClearKey(ConversationStore.mainId),
      reveal: true,
      commit: () async {
        // A call or a run started inside the window: keep everything.
        if (_mainClearBlocked(host)) throw StateError('main_busy');
        final cleared = await host.clearConversation(
          ConversationStore.mainId,
          only: taken,
          clearDerivedContext: () async => voiceDelegates
              ?.clearConversationContext(ConversationStore.mainId),
        );
        // Refused (busy, closed): the messages stay, and the user is told.
        if (!cleared) throw StateError('main_busy');
      },
      title: _t('已清空主对话', 'Main conversation cleared'),
      detail: cited
          ? _t('引用它的日记也会一并删掉', 'Diary entries citing it go too')
          : null,
      language: language,
    );
  }

  /// An open task keeps only the back affordance; the tab bar says “Tasks”.
  bool get _taskBarTall =>
      _tasks.model != null && hasOtherDevices(_spaceDevices());

  PreferredSizeWidget _taskBar() {
    // A second line under the title says where the task runs; it grows with
    // the text size so neither line is cut off.
    // Decided in the same frame as the device line it makes room for, so
    // the bar never shows a line it has no height for.
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    double height(bool tall) => tall ? 36 + 38 * scale : 44;
    return PreferredSize(
      preferredSize: Size.fromHeight(height(true)),
      child: ListenableBuilder(
        listenable: Listenable.merge([_tasks, _scheduleSpaceChanges]),
        builder: (context, _) {
          final tall = _taskBarTall;
          // An AppBar fills the room it is given: hold it to its own height.
          return SizedBox(
            height: height(tall) + MediaQuery.paddingOf(context).top,
            child: _taskAppBar(height(tall)),
          );
        },
      ),
    );
  }

  /// The handed-over tasks of [conversation] whose steps it shows as a
  /// timeline (feedback 12-10): those not ended yet (each timeline follows
  /// its task from waiting to running by itself), and ended ones whose
  /// steps were seen here.
  List<String> _timelineTasks(String? conversation) => [
    for (final c in _tasks.cards())
      if (c.conversation == conversation &&
          ({
                TaskCardState.waiting,
                TaskCardState.confirm,
                TaskCardState.running,
                TaskCardState.unknown,
                TaskCardState.expired,
              }.contains(c.state) ||
              _tasks.seenSteps(c.task) != null))
        c.task,
  ];

  PreferredSizeWidget _taskAppBar(double height) => AppBar(
    toolbarHeight: height,
    centerTitle: true,
    leadingWidth: 56,
    automaticallyImplyLeading: false,
    // The task's name: written after its first turn, the first message
    // until then.
    title: ListenableBuilder(
      // The device line follows the Space's tasks and devices too.
      listenable: Listenable.merge([
        ?agentCore?.store,
        _chatOnDevice,
        _tasks,
        _scheduleSpaceChanges,
      ]),
      builder: (context, _) {
        final row = agentCore?.store.conversations
            .where((c) => c['id'] == taskChatId)
            .firstOrNull;
        if (row == null) return const SizedBox.shrink();
        final hasMessage = (row['messages'] as List? ?? []).isNotEmpty;
        final title = NovaSwitcher(
          style: NovaSwitch.fade,
          child: !hasMessage && row['title'] is! String
              ? Text(
                  _t('新任务', 'New task'),
                  key: const ValueKey('new'),
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                )
              : Text(
                  taskTitle(row, language),
                  key: ValueKey(row['title'] ?? 'first'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
        );
        final line = _taskDeviceLine(row['id'] as String);
        if (line == null) return title;
        return Column(mainAxisSize: MainAxisSize.min, children: [title, line]);
      },
    ),
    actions: [
      // The call key, as on the chat (board task-call-entry-1209). Its own builder: the key follows the call.
      ListenableBuilder(
        listenable: Listenable.merge([
          ?phoneVoice,
          ?agentCore?.store,
          _tasks,
          _scheduleSpaceChanges,
        ]),
        builder: (context, _) {
          final call = _taskCallKey();
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?call,
              // Task replies are not read aloud (feedback 12-10): no
              // speaker key here.
              ValueListenableBuilder<bool>(
                valueListenable: _chatOnDevice,
                builder: (context, onDevice, _) => onDevice
                    ? Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: OnDeviceDot(language: language),
                      )
                    // Balances the back key; beside a key, only the edge.
                    : SizedBox(width: call != null ? 12 : 56),
              ),
            ],
          );
        },
      ),
    ],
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

  /// The other device the task in [conversation] runs on, by the name the
  /// call and `space.delegate` use; null when it runs here. A call in such a
  /// task hands what the user adds to that device (board task-call-entry-1209,
  /// option B).
  String? _taskDeviceName(String conversation) {
    if (conversation == ConversationStore.mainId) return null;
    // A new task's pick counts even when no other device is left to offer.
    final row = agentCore?.store.conversations
        .where((c) => c['id'] == conversation)
        .firstOrNull;
    final fresh = (row?['messages'] as List?)?.isEmpty ?? false;
    final picked = _taskTargets[conversation];
    final choice =
        _taskTarget(conversation) ??
        (fresh && picked != null && picked.isNotEmpty && picked != 'auto'
            ? picked
            : null);
    final id = choice == null
        ? _conversationDevice(conversation)
        : _resolveTarget(choice)?.device ??
              // A device picked for it that has left the Space since: still
              // not this phone, so the call asks instead of running it here.
              (choice == 'auto' || choice.isEmpty ? null : choice);
    if (id == null) return null;
    // By id when the device is no longer in the Space.
    return _delegateTargets().where((t) => t.device == id).firstOrNull?.name ??
        id;
  }

  /// The task bar's call key: the chat's key, for this task. Null without a
  /// call service.
  Widget? _taskCallKey() {
    final id = taskChatId;
    if (phoneVoice == null || id == null) return null;
    final live = _voiceLive;
    return HeaderKey(
      key: const ValueKey('task.call'),
      icon: live ? LucideIcons.audioLines : LucideIcons.phone,
      tooltip: live
          ? _t('回到通话', 'Back to the call')
          : _t(
              named('给 NearSide 打电话聊这个任务', _assistantName),
              'Call $_assistantName about this task',
            ),
      color: Nova.voice,
      // The handset faces the other way; audio lines stay.
      mirror: !live,
      filled: live,
      onPressed: _openVoice,
    );
  }

  /// The task the call is about, for its panel and bar; null for a call in
  /// the main chat. Between calls the session still holds the last call's
  /// conversation: the panel then speaks for the one on screen, where the
  /// next call starts.
  String? get _callTopic {
    final id = _voiceLive ? phoneVoice?.conversationId : chatId;
    if (id == null || id == ConversationStore.mainId) return null;
    final row = agentCore?.store.conversations
        .where((c) => c['id'] == id)
        .firstOrNull;
    return row == null ? null : taskTitle(row, language);
  }

  Widget _compactCallPanel() => _RectReport(
    onRect: (rect) => _callBarRect = rect,
    child: _compactCallPanelBody(),
  );

  Widget _compactCallPanelBody() => PhoneVoicePanel(
    petAvatar: petAvatarStore,
    topic: () => _callTopic,
    topicChanges: agentCore?.store,
    onDevice: _callOnDevice,
    experience: _callExperience,
    session: phoneVoice!,
    language: language,
    compact: true,
    onExpand: _expandPhoneVoice,
    onMinimize: _minimizePhoneVoice,
    onEnd: _dismissPhoneVoice,
    onSettings: () => unawaited(_voiceSettings()),
    onStart: () => unawaited(_startPhoneVoice()),
  );

  /// The tallest header shown so far: the Scaffold's room for the header
  /// slot, so a taller bar can shrink into a shorter one.
  double _barRoom = 0;

  /// Where the compact call bar was last painted, for the full call to open
  /// out of and fold back into.
  Rect? _callBarRect;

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
    _publishHomeWidgets();
    // The approval layer builds outside this tree: tell it when the app
    // language it shows changed.
    if (_layerLanguage != language) {
      _layerLanguage = language;
      NovaAppLayer.instance.refresh();
    }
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
    _noteChatOnScreen(chatShown ? chatId : null);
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
    // Only the NearSide chat floats its header over the messages.
    final floatingHeader = !callInHeader && _tab == HomeTab.chat;
    final bar = callInHeader
        ? _callBar(back: taskChat)
        : _tab == HomeTab.chat
        ? _novaBar()
        : taskChat
        ? _taskBar()
        : _pageBar();
    _barRoom = math.max(_barRoom, bar.preferredSize.height);
    // Bars of a kind (the pet header on every root tab) update in place;
    // a change of kind crossfades, and the height glides either way.
    final appBar = _HeaderSlot(
      id: callInHeader
          ? 'call'
          : taskChat
          ? 'task'
          : 'home',
      bar: bar,
      room: _barRoom,
    );
    final page = PopScope(
      canPop: !fullCall && (_tab == HomeTab.chat || host == null),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          // A TRTC call has no compact bar: back keeps it on screen.
          if (fullCall) return _minimizePhoneVoice();
          setState(() {
            if (_tab == HomeTab.tasks && _taskOpen) {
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
          Positioned(left: 0, top: 0, child: SizedBox.shrink(key: _routeProbe)),
          CallReveal(
            under: Scaffold(
              key: _scaffold,
              // Clear, so the home tabs stand on the app's ground.
              backgroundColor: Colors.transparent,
              extendBody: true,
              // Pages scroll on under the header; only a chat with its
              // own bar (a task, or a call in the header) starts below it.
              extendBodyBehindAppBar: !callInHeader && !taskChat,
              appBar: appBar,
              bottomNavigationBar: HomeTabBarSlot(
                tab: _tab,
                language: language,
                avatar: petAvatarStore,
                onTap: (tab) {
                  FocusManager.instance.primaryFocus?.unfocus();
                  Telemetry.instance.count('usage', {
                    'group': 'tab',
                    'key': tab.name,
                  });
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
                        Expanded(
                          // Pages scroll on under the still header and
                          // fade out behind the pet; the chat's floating
                          // header fades its own messages.
                          child: _UnderHeaderFade(
                            enabled: !floatingHeader && !taskChat,
                            child: ValueListenableBuilder<double>(
                              valueListenable: _topCards,
                              builder: (context, cards, pages) {
                                final media = MediaQuery.of(context);
                                return MediaQuery(
                                  data: media.copyWith(
                                    padding: media.padding.copyWith(
                                      top: media.padding.top + cards,
                                    ),
                                  ),
                                  child: pages!,
                                );
                              },
                              child: NovaFadeIndexedStack(
                                trigger: _tab,
                                index: switch (_tab) {
                                  HomeTab.chat || HomeTab.tasks => 0,
                                  HomeTab.timeline => 1,
                                  HomeTab.goals => 2,
                                  HomeTab.me => 3,
                                },
                                children: [
                                  TaskPushStack(
                                    // The NearSide chat is the same page, always on top; on the Tasks tab an
                                    // open task slides over the list (board ios-motion-1211, moment 09).
                                    open:
                                        host != null &&
                                        (_tab == HomeTab.chat || _taskOpen),
                                    animated: _tab == HomeTab.tasks,
                                    onBack: _tab == HomeTab.tasks
                                        ? () =>
                                              setState(() => _taskOpen = false)
                                        : null,
                                    under: host != null
                                        ? ConversationHome(
                                            host: host,
                                            changes: voiceDelegates,
                                            activeConversationId: taskChatId,
                                            language: language,
                                            schedules: localSchedules,
                                            scheduleSpace: _scheduleSpace,
                                            scheduleSpaceChanges:
                                                _scheduleSpaceChanges,
                                            scheduleRunElsewhere:
                                                _spaceLogs == null
                                                ? null
                                                : _runScheduleElsewhere,
                                            scheduleOpenRequest: _scheduleOpen,
                                            permissions: _permissions,
                                            workspace:
                                                host.tools?.registry.workspace,
                                            onNew: () => unawaited(_newTask()),
                                            segment: _taskSegment,
                                            deviceOf: _conversationDevice,
                                            deviceName: (d) =>
                                                _spaceDevices()
                                                    .where((x) => x.device == d)
                                                    .firstOrNull
                                                    ?.name ??
                                                _spaceLogs
                                                    ?.sync
                                                    .deviceNames[d] ??
                                                d,
                                            deviceIcon: (d) => deviceIcon(
                                              _spaceDevices()
                                                      .where(
                                                        (x) => x.device == d,
                                                      )
                                                      .firstOrNull
                                                      ?.kind ??
                                                  'desktop',
                                            ),
                                            deviceFilter: () =>
                                                _taskFilter(_spaceDevices()),
                                            // Names and members change with the
                                            // Space as well as with the cards.
                                            deviceChanges: Listenable.merge([
                                              _tasks,
                                              _scheduleSpaceChanges,
                                            ]),
                                            onOpen: (id) => setState(() {
                                              taskChatId = id;
                                              _taskOpen = true;
                                            }),
                                          )
                                        : Center(
                                            child: startupError == null
                                                ? const CircularProgressIndicator()
                                                : Column(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Text(startupError!),
                                                      TextButton(
                                                        onPressed: () {
                                                          setState(
                                                            () => startupError =
                                                                null,
                                                          );
                                                          unawaited(
                                                            _openAgentCore(),
                                                          );
                                                        },
                                                        child: Text(
                                                          _t('重试', 'Retry'),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                          ),
                                    over: hasChat
                                        ? LocalChatPanel(
                                            key: localConversation,
                                            mentionTargets: _mentionTargets,
                                            handOffTargets:
                                                _delegateTool.mentionTargets,
                                            mentionDetail: _mentionDetail,
                                            onMention: (id, text) async {
                                              final store = agentCore?.store;
                                              if (store == null) return false;
                                              // "@设备" first; else a new task
                                              // bound for another device.
                                              return await _delegateTool
                                                      .handOffMention(
                                                        store,
                                                        id,
                                                        text,
                                                      ) ||
                                                  await _handOffFirst(id, text);
                                            },
                                            holdSend: _holdSend,
                                            clears: _conversationClears,
                                            clearedThrough: (id) =>
                                                _clearedThrough[id],
                                            speech: speechPlayer,
                                            bottomReserve: _chatReserve,
                                            headerCollapsed: floatingHeader
                                                ? _chatHeaderCollapsed
                                                : null,
                                            topCards: _topCards,
                                            onChooseModel:
                                                _chooseConversationModel,
                                            onTuneThinking: () => unawaited(
                                              _chooseConversationModel(
                                                null,
                                                true,
                                              ),
                                            ),
                                            shellJobs: !kIsWeb && Platform.isIOS
                                                ? ShellJobs.instance
                                                : null,
                                            onOpenLocalUrl: (url) => unawaited(
                                              browser?.openForUser(url),
                                            ),
                                            onLocalModels:
                                                !kIsWeb &&
                                                    (Platform.isIOS ||
                                                        Platform.isAndroid)
                                                ? () => unawaited(
                                                    _openLocalChatModels(),
                                                  )
                                                : null,
                                            // Like 我的: only once revealed or
                                            // redeemed; otherwise the error
                                            // points at setting up a model.
                                            onExperienceCode: _showExperience
                                                ? _openExperienceCode
                                                : null,
                                            onResumeExperience:
                                                _canUseExperience
                                                ? () =>
                                                      unawaited(_resumeTrial())
                                                : null,
                                            voiceBusy:
                                                _phoneVoiceStarting ||
                                                _rtcCall != null ||
                                                phoneVoice?.active == true ||
                                                phoneVoice?.connecting == true,
                                            audioOwner: audioOwner,
                                            dictationAudio: audio,
                                            requestMicrophone:
                                                requestMicrophone,
                                            voiceSettings: voiceSettings,
                                            notionPageTitle: _notion.pageTitle,
                                            scheduleRule: (id) => localSchedules
                                                ?.repository
                                                .items
                                                .where((e) => e['id'] == id)
                                                .firstOrNull,
                                            scheduleIds: () => {
                                              for (final e
                                                  in localSchedules
                                                          ?.repository
                                                          .items ??
                                                      const <Map>[])
                                                if (e['id'] is String)
                                                  e['id'] as String,
                                            },
                                            // Its own page, over the
                                            // schedules list (12-12 ⑤).
                                            onOpenSchedule: (id) {
                                              setState(() {
                                                _tab = HomeTab.tasks;
                                                _taskOpen = false;
                                                _taskSegment =
                                                    HomeSegment.schedules;
                                              });
                                              _scheduleOpen.value = id;
                                            },
                                            onOpenGoal: _openGoal,
                                            onConnectWeather:
                                                _weather == null ||
                                                    _weather!.connected
                                                ? null
                                                : _connectWeather,
                                            onConnectSkill: _connectForSkill,
                                            canConnectSkill:
                                                _canConnectForSkill,
                                            externalTaskBusy:
                                                voiceDelegates?.busy == true &&
                                                (voiceDelegates
                                                            ?.conversationId ==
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
                                                      voiceDelegates!
                                                          .continueTask(
                                                            selectedChat!,
                                                            text,
                                                            approve: approve,
                                                            language: language,
                                                          )
                                                : null,
                                            onOpenTask: (id) => setState(() {
                                              taskChatId = id;
                                              _taskOpen = true;
                                              _tab = HomeTab.tasks;
                                            }),
                                            onUserName: _experience
                                                ? null
                                                : (name) => _saveUserName(name),
                                            onVoiceText:
                                                phoneVoice?.active == true &&
                                                    phoneVoice
                                                            ?.conversationId ==
                                                        chatId
                                                ? phoneVoice!.submitText
                                                : null,
                                            active:
                                                (_tab == HomeTab.chat ||
                                                    (_tab == HomeTab.tasks &&
                                                        _taskOpen)) &&
                                                !fullCall,
                                            header: _taskContext(host),
                                            phoneRun: phoneRun,
                                            calls: callController,
                                            onOpenCall: _presentCall,
                                            onCallSettings: () => unawaited(
                                              _openSetting('calls'),
                                            ),
                                            floating: phoneRun == null
                                                ? null
                                                : VirtualScreenPip(
                                                    key: const ValueKey(
                                                      'chat-pip',
                                                    ),
                                                    tracker: phoneRun!,
                                                    language: language,
                                                    visible: !fullCall,
                                                    // Clear of the floating
                                                    // header, folded at least.
                                                    topInset: floatingHeader
                                                        ? MediaQuery.paddingOf(
                                                                context,
                                                              ).top +
                                                              novaHomeHeaderCollapsedHeight +
                                                              8
                                                        : 8,
                                                    onStop: _stopPhoneTask,
                                                  ),
                                            host: selectedHost!,
                                            conversationId: chatId!,
                                            // A task conversation is not read
                                            // aloud and its result is a plain
                                            // reply; its steps are a timeline
                                            // (feedback 12-10).
                                            autoRead:
                                                chatId ==
                                                ConversationStore.mainId,
                                            proactiveSource:
                                                chatId ==
                                                ConversationStore.mainId,
                                            timelineTasks: () =>
                                                _timelineTasks(chatId),
                                            timelineChanges: _tasks,
                                            taskTimeline: (task) =>
                                                TaskTimeline(
                                                  tasks: _tasks,
                                                  task: task,
                                                  names: () =>
                                                      _spaceLogs
                                                          ?.sync
                                                          .deviceNames ??
                                                      {},
                                                  language: language,
                                                  targets: _delegateTargets,
                                                  online: _deviceOnlineNow,
                                                ),
                                            language: language,
                                            showProcess:
                                                chatId ==
                                                    ConversationStore.mainId
                                                ? showProcessMain
                                                : showProcessTask,
                                            modelRevision: _modelRevision,
                                            onModelSettings: _canUseExperience
                                                ? _chooseConversationModel
                                                : _settings,
                                          )
                                        : const SizedBox(),
                                  ),
                                  TimelinePage(
                                    store: lifeHost.store ?? emptyStore,
                                    language: language,
                                    sourceTimeline: _experience
                                        ? ExperiencePersonaTimeline(
                                            personaId: widget.space!.personaId!,
                                            anchor: widget
                                                .space!
                                                .experienceSeededAt,
                                            sources: _personaSources,
                                            language: language,
                                            onAction: (draft) =>
                                                unawaited(_delegate(draft)),
                                          )
                                        : connector == null
                                        ? null
                                        : LocalProfileResults(
                                            host: connector,
                                            publication: lifeHost.publication,
                                            kind: 'timeline',
                                            repository:
                                                profileAgent?.repository,
                                            generation: profileGeneration,
                                            progress: profileProgress,
                                            ownerGate: ownerGate,
                                            derived: _derived,
                                            avatar: _progressAvatar,
                                            language: language,
                                            revision: _profileRevision,
                                            emptyHint: profileHint.hint,
                                            onAction: (draft) =>
                                                unawaited(_delegate(draft)),
                                            connectHint:
                                                (feishu?.auth.configured ??
                                                    false)
                                                ? profileHint.hint
                                                : null,
                                            onOpenConnectors:
                                                _timelineNeedsSource(
                                                  profileHint,
                                                )
                                                ? () => unawaited(
                                                    _openConnectors(),
                                                  )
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
                          ),
                        ),
                      ],
                    ),
                    // Notices and cards sit just under the header; the pages
                    // move down by their height (see [_topCards]).
                    Builder(
                      // Under the Scaffold, where the top inset includes
                      // the header.
                      builder: (context) => Positioned(
                        top: MediaQuery.paddingOf(context).top,
                        left: 0,
                        right: 0,
                        child: _SizeReport(
                          onHeight: (h) => _topCards.value = h,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_localMemory != null &&
                                  !_localMemory!.available)
                                NovaNotice(
                                  tone: NovaTone.warning,
                                  _t(
                                    '此空间的本地记忆不可用。聊天和语音仍可使用。',
                                    'Local memory is unavailable in this Space. Chat and voice still work.',
                                  ),
                                ),
                              if (compactCall && !callInHeader)
                                _compactCallPanel(),
                              // A newer Android release, on the chat only
                              // and never while a reply is being written.
                              if (_tab == HomeTab.chat &&
                                  agentCore?.busy != true)
                                ListenableBuilder(
                                  listenable: AppUpdateChecker.shared,
                                  builder: (_, _) {
                                    final updates = AppUpdateChecker.shared;
                                    final update = updates.update;
                                    if (update == null || !updates.showsStrip) {
                                      return const SizedBox.shrink();
                                    }
                                    return AppUpdateStrip(
                                      update: update,
                                      language: language,
                                      onLater: () => unawaited(updates.later()),
                                      onSkip: () => unawaited(updates.skip()),
                                    );
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // iOS 26: pages scroll on under the glass tab bar, so
                    // they soften into the ground where they meet it. The
                    // chat (and an open task chat) end at their composer.
                    if (novaGlassAvailable &&
                        _tab != HomeTab.chat &&
                        !(_tab == HomeTab.tasks && _taskOpen))
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height:
                            homeTabBarExtent(
                              MediaQuery.paddingOf(context).bottom,
                            ) +
                            28,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            key: const ValueKey('home.edge'),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Nova.groundWarm.withValues(alpha: 0),
                                  Nova.groundWarm.withValues(alpha: .7),
                                ],
                              ),
                            ),
                          ),
                        ),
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
            // The call opens out of its bar and folds back into it (board
            // ios-motion-1211, moment 11); the app beneath goes offstage only once
            // covered.
            origin: () => _callBarRect,
            ground: _rtcCall != null
                ? const BoxDecoration(color: Color(0xFF0E171A))
                : BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        CallPalette.of(context).top,
                        CallPalette.of(context).mid,
                        CallPalette.of(context).bottom,
                      ],
                    ),
                  ),
            call: !fullCall
                ? null
                : _rtcCall != null
                ? AvatarCallPage(
                    key: ObjectKey(_rtcCall),
                    state: _rtcCall!,
                    language: language,
                    onBack: _minimizePhoneVoice,
                    minimizable: false,
                    onHangUp: _dismissPhoneVoice,
                    zoom: _avatarZoom,
                    onLook: _avatarAvailability.available
                        ? () => unawaited(_chooseLook())
                        : null,
                  )
                : PhoneVoicePanel(
                    topic: () => _callTopic,
                    topicChanges: agentCore?.store,
                    petAvatar: petAvatarStore,
                    callClips: _callClips,
                    onDevice: _callOnDevice,
                    experience: _callExperience,
                    session: phoneVoice!,
                    startupError: _phoneVoiceStartError,
                    language: language,
                    onMinimize: _minimizePhoneVoice,
                    onEnd: _dismissPhoneVoice,
                    onExpand: _expandPhoneVoice,
                    onSettings: () => unawaited(_voiceSettings()),
                    onStart: () => unawaited(_startPhoneVoice()),
                    phoneRun: phoneRun,
                    onLook: _avatarAvailability.available
                        ? () => unawaited(_chooseLook())
                        : null,
                    lookDot: _lookDot,
                  ),
          ),
          if (browser != null)
            Positioned.fill(
              child: ValueListenableBuilder<double>(
                valueListenable: ShellJobs.instance.pillExtent,
                builder: (context, pill, _) {
                  // The keyboard covers the tab bar and lifts the composer:
                  // whichever reaches higher.
                  final keyboard = MediaQuery.viewInsetsOf(context).bottom;
                  final bottom = MediaQuery.paddingOf(context).bottom;
                  return BrowserOverlay(
                    key: const ValueKey('browser-overlay'),
                    state: browser!.view,
                    reserve: _chatReserve,
                    webView: (_) => browserPlatformView(),
                    language: language,
                    topInset: MediaQuery.paddingOf(context).top + 64,
                    // Clear of the call controls, or the tab bar, the
                    // composer and the strip of a kept server above it (its
                    // × and Restart sit where the picture would).
                    bottomInset: fullCall
                        ? math.max(bottom, keyboard) + 150
                        : math.max(homeTabBarExtent(bottom), keyboard) +
                              (chatShown ? 78 + pill : 8),
                  );
                },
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
/// The message a tapped notification points at, in its conversation (the
/// main one when it names none); null when it names no message. A message
/// wins over a task.
@visibleForTesting
({String conversation, String message})? openedMessage(
  ({String? task, String? conversation, String? message})? opened,
) {
  final message = opened?.message;
  if (message == null || message.isEmpty) return null;
  final conversation = opened?.conversation;
  return (
    conversation: conversation == null || conversation.isEmpty
        ? ConversationStore.mainId
        : conversation,
    message: message,
  );
}

/// Whether message [id] of [conversation] is in [store], waiting up to
/// [timeout] for it to arrive.
@visibleForTesting
Future<bool> waitForMessage(
  ConversationStore store,
  String conversation,
  String id, {
  Duration timeout = const Duration(seconds: 15),
}) {
  bool has() =>
      (store.conversations
                  .where((c) => c['id'] == conversation)
                  .firstOrNull?['messages']
              as List?)
          ?.any((m) => m is Map && m['id'] == id) ==
      true;
  if (has()) return Future.value(true);
  final arrived = Completer<bool>();
  void check() {
    if (!arrived.isCompleted && has()) arrived.complete(true);
  }

  store.addListener(check);
  final timer = Timer(timeout, () {
    if (!arrived.isCompleted) arrived.complete(false);
  });
  return arrived.future.whenComplete(() {
    timer.cancel();
    store.removeListener(check);
  });
}

class _ResumeObserver with WidgetsBindingObserver {
  _ResumeObserver(this.onResume);
  final VoidCallback onResume;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResume();
  }
}

/// NearSide's scroll edge under a still header: the page runs on beneath it,
/// clear behind the top half of the pet and coming in over
/// [novaScrollEdgeLength] points down to just above the header's bottom
/// edge. At rest the page's top padding sits there, so nothing shows; only
/// what scrolls up fades. Nothing moves.
///
/// The fade is the app's ground painted over that strip, opaque at the top
/// and clear at its foot, in the ground's own colour at each height. A mask
/// over the whole page would cost an offscreen layer the size of the screen
/// on every scrolled frame; this strip is drawn once and cached.
class _UnderHeaderFade extends StatelessWidget {
  const _UnderHeaderFade({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  // Always the same Stack, so turning the fade off never remounts the pages
  // (and every tab's scroll and state with them); off, the strip paints
  // nothing.
  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).top;
    final height = math.max(0.0, bottom - 8);
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned(
          left: 0,
          top: 0,
          right: 0,
          height: height,
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _GroundFadePainter(
                  enabled: enabled,
                  screen: MediaQuery.sizeOf(context).height,
                  cool: Nova.groundCool,
                  page: Nova.page,
                  warm: Nova.groundWarm,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The ground of [novaBackground] (in every mode, high contrast too) over a
/// strip at the top of the screen, fading from opaque to clear over its last
/// [novaScrollEdgeLength] points with the curve [novaScrollEdgeStops] gives
/// a mask, so the page looks as it did under that mask.
class _GroundFadePainter extends CustomPainter {
  _GroundFadePainter({
    required this.enabled,
    required this.screen,
    required this.cool,
    required this.page,
    required this.warm,
  });
  final bool enabled;
  final double screen;
  final Color cool, page, warm;

  /// The ground's colour [y] points from the top of the screen.
  Color _groundAt(double y) {
    final t = screen <= 0 ? 0.0 : (y / screen).clamp(0.0, 1.0);
    return t <= .46
        ? Color.lerp(cool, page, t / .46)!
        : Color.lerp(page, warm, (t - .46) / .54)!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (!enabled || size.height <= 0) return;
    final h = size.height;
    // The mask's alpha, inverted: what the mask hid, the ground now covers.
    final (masks, maskStops) = novaScrollEdgeStops(h, h - novaScrollEdgeLength);
    // The mask's alpha at [s] (0–1 down the strip), linear between its stops.
    double cover(double s) {
      for (var i = 1; i < maskStops.length; i++) {
        // `<`: at a repeated stop the last of its values wins.
        if (s < maskStops[i]) {
          final span = maskStops[i] - maskStops[i - 1];
          final t = span <= 0 ? 1.0 : (s - maskStops[i - 1]) / span;
          return 1 - (masks[i - 1].a + (masks[i].a - masks[i - 1].a) * t);
        }
      }
      return 1 - masks.last.a;
    }

    // The mask's stops plus the ground's own bend, when it falls in the
    // strip (a short window), so both curves are followed exactly.
    final bend = screen * .46 / h;
    final stops = <double>{
      0,
      ...maskStops.skip(1),
      if (bend > 0 && bend < 1) bend,
    }.toList()..sort();
    final colors = [
      for (final s in stops) _groundAt(s * h).withValues(alpha: cover(s)),
    ];
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
          stops: stops,
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_GroundFadePainter old) =>
      old.enabled != enabled ||
      old.screen != screen ||
      old.cool != cool ||
      old.page != page ||
      old.warm != warm;
}

/// A bare change signal.
class _Changes extends ChangeNotifier {
  void changed() => notifyListeners();
}

/// Reports its child's height after each layout that changes it.
class _SizeReport extends SingleChildRenderObjectWidget {
  const _SizeReport({required this.onHeight, super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSizeReport(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderSizeReport render) =>
      render.onHeight = onHeight;
}

class _RenderSizeReport extends RenderProxyBox {
  _RenderSizeReport(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _last) return;
    _last = height;
    // Not during layout: the pages listening rebuild in the next frame,
    // unless this left the tree (and the shell its notifier) meanwhile.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(height);
    });
  }
}

/// The task list and an open task, the way a navigation stack pushes a page
/// without being one: opening slides [over] in from the right on
/// [NovaMotion.page] / [NovaMotion.enter] while [under] backs off a third to
/// the left under a light dim; closing runs back in [NovaMotion.exit] on
/// [NovaMotion.leave]. A swipe from the left edge drags it back under the
/// finger and can catch it mid-flight; let go, it springs on
/// [NovaMotion.release] to whichever side it was thrown or is nearer, and
/// [onBack] runs when it lands closed. Under Reduce Motion the two only
/// crossfade.
///
/// Both pages keep their state: at rest the one out of view is offstage and
/// its tickers stop. Only a change of [open] while [animated] stays true
/// moves; anything else (a tab switch, which fades) jumps.
@visibleForTesting
class TaskPushStack extends StatefulWidget {
  const TaskPushStack({
    super.key,
    required this.open,
    required this.under,
    required this.over,
    this.animated = true,
    this.onBack,
  });
  final bool open;
  final Widget under, over;
  final bool animated;

  /// Closes it for good once a swipe back lands; null for no swipe.
  final VoidCallback? onBack;

  /// How dark [under] gets at most while covered.
  static const dim = .1;

  @override
  State<TaskPushStack> createState() => _TaskPushStackState();
}

class _TaskPushStackState extends State<TaskPushStack>
    with SingleTickerProviderStateMixin {
  // Made in initState, not lazily: one never touched must not be created
  // while being disposed.
  late final AnimationController _t;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    // Preserve: under Reduce Motion the crossfade is the cue.
    _t = AnimationController(
      vsync: this,
      value: widget.open ? 1 : 0,
      animationBehavior: AnimationBehavior.preserve,
    );
  }

  /// The page on top as it was while open: closing slides that one out, not
  /// what [TaskPushStack.over] became (the NearSide chat once the task closed).
  late Widget _over = widget.over;

  /// Bumped by every new spring or animation, so a spring that was caught
  /// mid-way never acts when it is cancelled.
  int _run = 0;

  @override
  void didUpdateWidget(covariant TaskPushStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open || _t.value <= 0) _over = widget.over;
    final target = widget.open ? 1.0 : 0.0;
    if (!widget.animated) {
      // A tab switch, or the NearSide chat: no slide, even one under way.
      if (_t.value != target || _t.isAnimating || _dragging) {
        _run++;
        _dragging = false;
        _t.value = target;
        _over = widget.over;
      }
      return;
    }
    if (oldWidget.open == widget.open) return;
    _run++;
    _dragging = false;
    if (!oldWidget.animated) {
      _t.value = target;
      return;
    }
    // From wherever it is: a reversal mid-way never jumps.
    if (widget.open) {
      _t.animateTo(1, duration: NovaMotion.page, curve: NovaMotion.enter);
    } else {
      _t.animateBack(
        0,
        duration: NovaMotion.exit(NovaMotion.page),
        curve: NovaMotion.leave,
      );
    }
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  double get _width => context.size?.width ?? 1;

  void _dragStart(DragStartDetails _) {
    _run++;
    _t.stop();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _dragging = true);
  }

  void _dragUpdate(DragUpdateDetails d) {
    if (!_dragging) return;
    _t.value = (_t.value - d.primaryDelta! / _width).clamp(0.0, 1.0);
  }

  void _dragEnd(DragEndDetails d) {
    if (!_dragging) return;
    setState(() => _dragging = false);
    // Points per second to page widths per second, toward closed positive.
    final v = (d.primaryVelocity ?? 0) / _width;
    final back = v > 1 || (v > -1 && _t.value < .5);
    final target = back ? 0.0 : 1.0;
    final run = ++_run;
    _t
        .animateWith(
          SpringSimulation(NovaMotion.release, _t.value, target, -v)
            ..tolerance = const Tolerance(distance: .001, velocity: .01),
        )
        .whenComplete(() {
          // Caught by another drag or a change of page: not this spring's
          // call any more.
          if (!mounted || run != _run) return;
          // The spring rests within tolerance of its end: settle exactly,
          // or the pages would stay "moving" and refuse taps.
          _t.value = target;
          if (back && widget.open && widget.animated) widget.onBack?.call();
        });
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragEnd(DragEndDetails(primaryVelocity: 0));
  }

  @override
  Widget build(BuildContext context) {
    final reduced = NovaMotion.of(context).reduced;
    final swipe = widget.open && widget.onBack != null && widget.animated;
    return AnimatedBuilder(
      animation: _t,
      builder: (context, _) {
        final t = _t.value.clamp(0.0, 1.0);
        final moving = _dragging || (t > 0 && t < 1);
        final slide = moving && !reduced;
        // One tree at rest and moving, so neither page ever remounts: at
        // rest an opacity of one, a zero offset and a clear dim add nothing.
        final under = Opacity(
          opacity: reduced ? 1 - t : 1,
          child: FractionalTranslation(
            translation: Offset(slide ? -t / 3 : 0, 0),
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                widget.under,
                Positioned.fill(
                  child: IgnorePointer(
                    child: ColoredBox(
                      key: const ValueKey('task-push.dim'),
                      color: Colors.black.withValues(
                        alpha: slide ? TaskPushStack.dim * t : 0,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        // The pages stand on the app's ground, which shows through; sliding,
        // the one on top carries the ground with it.
        final over = Opacity(
          opacity: reduced ? t : 1,
          child: FractionalTranslation(
            translation: Offset(slide ? 1 - t : 0, 0),
            child: _ScreenGround(paint: slide, child: _over),
          ),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            _Side(
              key: const ValueKey('task-push.under'),
              shown: t < 1 || moving,
              // Only the page arriving answers.
              inert: moving || widget.open,
              child: under,
            ),
            _Side(
              key: const ValueKey('task-push.over'),
              shown: t > 0 || moving,
              inert: moving || !widget.open,
              child: over,
            ),
            if (swipe)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 20,
                child: GestureDetector(
                  key: const ValueKey('task-push.edge'),
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: _dragStart,
                  onHorizontalDragUpdate: _dragUpdate,
                  onHorizontalDragEnd: _dragEnd,
                  onHorizontalDragCancel: _dragCancel,
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One page of a [TaskPushStack]: the same tree whether shown or not, so
/// nothing remounts; out of view it is offstage, its tickers stopped and
/// out of the focus order.
class _Side extends StatelessWidget {
  const _Side({
    super.key,
    required this.shown,
    required this.inert,
    required this.child,
  });
  final bool shown, inert;
  final Widget child;

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: !shown,
    child: TickerMode(
      enabled: shown,
      child: ExcludeFocus(
        excluding: !shown,
        child: IgnorePointer(
          ignoring: inert,
          child: ExcludeSemantics(
            excluding: inert,
            // Out of view it sits out the inset gliding under the header.
            child: NovaHeldMedia(held: !shown, child: child),
          ),
        ),
      ),
    ),
  );
}

/// [novaBackground] painted as if it lay under the whole screen, wherever
/// this box sits, so a page carrying it matches the ground around it. Only
/// while [paint]; otherwise it is a plain box.
class _ScreenGround extends SingleChildRenderObjectWidget {
  const _ScreenGround({required this.paint, super.child});
  final bool paint;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderScreenGround(
    _decoration(context),
    MediaQuery.sizeOf(context),
    paint,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderScreenGround render) =>
      render
        ..decoration = _decoration(context)
        ..screen = MediaQuery.sizeOf(context)
        ..painting = paint;

  BoxDecoration _decoration(BuildContext context) =>
      MediaQuery.highContrastOf(context)
      ? BoxDecoration(color: Nova.sheet)
      : novaBackground;
}

class _RenderScreenGround extends RenderProxyBox {
  _RenderScreenGround(this._decoration, this.screen, this._painting);
  BoxDecoration _decoration;
  Size screen;
  bool _painting;

  set decoration(BoxDecoration value) {
    if (value == _decoration) return;
    _decoration = value;
    markNeedsPaint();
  }

  set painting(bool value) {
    if (value == _painting) return;
    _painting = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_painting) {
      final top = localToGlobal(Offset.zero).dy;
      final full = Rect.fromLTWH(
        offset.dx,
        offset.dy - top,
        size.width,
        screen.height > 0 ? screen.height : size.height,
      );
      context.canvas.save();
      context.canvas.clipRect(offset & size);
      _decoration
          .createBoxPainter(() {})
          .paint(
            context.canvas,
            full.topLeft,
            ImageConfiguration(size: full.size),
          );
      context.canvas.restore();
    }
    super.paint(context, offset);
  }
}

/// The shell's header slot: whichever bar is up ([id] names its kind),
/// crossfading to the next over [NovaMotion.base] while its height moves
/// on [NovaMotion.enter], so what sits under the header glides instead of
/// jumping. Bars of one kind update in place. Under Reduce Motion the
/// height snaps and only the fade stays.
class _HeaderSlot extends StatefulWidget implements PreferredSizeWidget {
  const _HeaderSlot({required this.id, required this.bar, this.room = 0});
  final Object id;
  final PreferredSizeWidget bar;

  /// The tallest bar this slot was showing until now: the room the
  /// Scaffold gives it must hold a taller bar shrinking away.
  final double room;

  @override
  Size get preferredSize =>
      Size.fromHeight(math.max(bar.preferredSize.height, room));

  @override
  State<_HeaderSlot> createState() => _HeaderSlotState();
}

class _HeaderSlotState extends State<_HeaderSlot> {
  @override
  Widget build(BuildContext context) {
    final reduced = NovaMotion.of(context).reduced;
    final top = MediaQuery.paddingOf(context).top;
    Widget slot = AnimatedSwitcher(
      duration: NovaMotion.base,
      reverseDuration: NovaMotion.exit(NovaMotion.base),
      switchInCurve: NovaMotion.enter,
      switchOutCurve: NovaMotion.leave,
      // Only the bar arriving sizes the slot and answers.
      layoutBuilder: (current, previous) => Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.topCenter,
        children: [
          for (final p in previous)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(child: ExcludeSemantics(child: p)),
            ),
          ?current,
        ],
      ),
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      child: KeyedSubtree(
        key: ValueKey(widget.id),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: widget.bar.preferredSize.height + top,
          ),
          child: widget.bar,
        ),
      ),
    );
    // AnimatedSize asserts on a zero duration: under Reduce Motion it is
    // simply left out.
    if (!reduced) {
      slot = AnimatedSize(
        duration: NovaMotion.base,
        curve: NovaMotion.enter,
        alignment: Alignment.topCenter,
        child: slot,
      );
    }
    return slot;
  }
}

/// A full-screen call opening out of the call bar: a clip grows from
/// [origin] to the whole screen over [NovaMotion.page] on
/// [NovaMotion.enter], [ground] filling it at once and the call's own page
/// fading in a beat later; minimizing or ending runs it back into [origin]
/// in [NovaMotion.exit] on [NovaMotion.leave]. [under] is the app beneath,
/// which goes offstage only once the call covers it, and comes back before
/// the call starts to shrink. Under Reduce Motion the call only fades.
@visibleForTesting
class CallReveal extends StatefulWidget {
  const CallReveal({
    super.key,
    required this.under,
    required this.call,
    this.origin,
    this.ground = const BoxDecoration(color: Colors.black),
  });
  final Widget under;

  /// The full call; null when there is none on screen.
  final Widget? call;

  /// Where the call bar sits, in this widget's coordinates; a strip under
  /// the status bar when unknown.
  final Rect? Function()? origin;
  final Decoration ground;

  @override
  State<CallReveal> createState() => _CallRevealState();
}

class _CallRevealState extends State<CallReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _t;

  @override
  void initState() {
    super.initState();
    _t = AnimationController(
      vsync: this,
      value: widget.call == null ? 0 : 1,
      animationBehavior: AnimationBehavior.preserve,
    )..addStatusListener(_settled);
  }

  /// The call last shown, kept on screen while it shrinks away.
  late Widget? _call = widget.call;
  late Decoration _ground = widget.ground;
  Rect? _from;

  void _settled(AnimationStatus status) {
    // Covered or uncovered: the app beneath goes or comes back.
    if (!mounted) return;
    setState(() {
      if (status == AnimationStatus.dismissed) _call = null;
    });
  }

  @override
  void didUpdateWidget(covariant CallReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    final call = widget.call;
    if (call != null) {
      _call = call;
      _ground = widget.ground;
    }
    if ((call != null) == (oldWidget.call != null)) return;
    _from = widget.origin?.call();
    if (call != null) {
      _t.animateTo(1, duration: NovaMotion.page, curve: NovaMotion.enter);
    } else {
      // animateBack, so it ends dismissed and the call leaves the tree.
      _t.animateBack(
        0,
        duration: NovaMotion.exit(NovaMotion.page),
        curve: NovaMotion.leave,
      );
    }
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final covered = widget.call != null && _t.isCompleted;
    final reduced = NovaMotion.of(context).reduced;
    final call = _call;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: covered,
          child: TickerMode(enabled: !covered, child: widget.under),
        ),
        if (call != null)
          AnimatedBuilder(
            animation: _t,
            builder: (context, child) {
              final t = _t.value.clamp(0.0, 1.0);
              // One tree at every t, so the call's page never remounts
              // (a remount after hang-up would listen to a call already
              // gone). At rest: no clip, an opacity of one.
              final rest = t >= 1;
              final slide = !reduced && !rest;
              return LayoutBuilder(
                builder: (context, box) {
                  final full = Offset.zero & box.biggest;
                  final from =
                      _from ??
                      Rect.fromLTWH(
                        0,
                        MediaQuery.paddingOf(context).top,
                        box.maxWidth,
                        64,
                      );
                  final rect = slide ? Rect.lerp(from, full, t)! : full;
                  // The page arrives a beat after its frame starts to open,
                  // and leaves first on the way back; under Reduce Motion
                  // the fade is all there is.
                  final content = reduced
                      ? t
                      : const Interval(.35, 1).transform(t);
                  return ClipRRect(
                    key: const ValueKey('call-reveal.clip'),
                    clipBehavior: slide ? Clip.antiAlias : Clip.none,
                    clipper: _RectClipper(
                      rect,
                      slide ? NovaRadius.panel * (1 - t) : 0,
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // The frame's fill: only while it opens.
                        Opacity(
                          opacity: slide ? 1 : 0,
                          child: DecoratedBox(decoration: _ground),
                        ),
                        Opacity(
                          opacity: content,
                          child: IgnorePointer(
                            ignoring: widget.call == null,
                            child: child,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
            child: KeyedSubtree(
              key: const ValueKey('call-reveal'),
              child: call,
            ),
          ),
      ],
    );
  }
}

class _RectClipper extends CustomClipper<RRect> {
  _RectClipper(this.rect, this.radius);
  final Rect rect;
  final double radius;

  @override
  RRect getClip(Size size) =>
      RRect.fromRectAndRadius(rect, Radius.circular(radius));

  @override
  bool shouldReclip(_RectClipper old) =>
      old.rect != rect || old.radius != radius;
}

/// Tells [onRect] where its child was painted, in global coordinates.
class _RectReport extends SingleChildRenderObjectWidget {
  const _RectReport({required this.onRect, super.child});
  final ValueChanged<Rect> onRect;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRectReport(onRect);

  @override
  void updateRenderObject(BuildContext context, _RenderRectReport render) =>
      render.onRect = onRect;
}

class _RenderRectReport extends RenderProxyBox {
  _RenderRectReport(this.onRect);
  ValueChanged<Rect> onRect;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    onRect(localToGlobal(Offset.zero) & size);
  }
}
