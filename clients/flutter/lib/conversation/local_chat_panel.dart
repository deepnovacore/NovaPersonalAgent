import '../ui/alarm_views.dart';
import 'reminder_card.dart';
import '../ui/goal_card.dart';
import '../personal/life_reducer.dart' show lifeRow;
import '../ui/motion.dart';
import '../memory/memory_tool_history.dart' show receiptStatus;
import '../ui/connector_approval.dart';
import 'message_files.dart';
import '../persona/persona.dart'
    show activeAssistantName, assistantNameIn, named;
import '../persona/user_name.dart'
    show UserNameStore, askedForUserName, userNameFrom;
import '../persona/user_name_editor.dart';
import '../voice/audio_owner.dart';
import '../generic/nova_opening.dart';
import '../generic/shared_ideas.dart';
import '../ui/shared_idea_suggestions.dart';
import 'local_conversation_store.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import '../agent_core/image_attachments.dart';
import 'package:image_picker/image_picker.dart';
import '../agent_core/model_client.dart' show ModelConfiguration;
import '../agent_core/vision_support.dart';
import '../agent_core/failure_detail.dart' show isQuotaFailure;
import '../agent_core/native_item_titles.dart';
import 'message_images.dart';
import '../agent_core/skills.dart' show skillNeedsConnection;
import '../ui/components.dart';
import '../ui/home_header.dart'
    show
        novaHomeHeaderCollapsedHeight,
        novaScrollEdgeLength,
        novaScrollEdgeStops;
import '../ui/glass.dart';
import '../ui/theme.dart';
import '../ui/tight_bubble.dart' show TightUserText;
import '../ui/typing_bubble.dart';
import 'message_tags.dart';
import 'proactive_envelope.dart';
import 'proactive_message_view.dart';
import '../ui/chat_activity.dart';
import '../ui/thinking_block.dart';
import '../ui/phone_tool_steps.dart';
import '../ui/tool_step.dart';
import '../ui/reason_copy.dart';
import '../ui/browser_confirm_strip.dart';
import '../ui/tool_timeline.dart';
import '../agent/phone_run.dart';
import '../call/call_card.dart';
import '../call/call_controller.dart';
import 'composer_drafts.dart';
import 'dictation_composer.dart';
import 'shell_job_pill.dart';
import '../agent_core/shell_jobs.dart';
import 'phone_dictation.dart';
import 'package:nova_audio/nova_audio.dart';
import '../voice/voice_settings.dart';
import '../voice/voice_settings_sheet.dart';
import '../ui/app_link_card.dart';
import '../ui/map_apps.dart' show DefaultMap;
import '../ui/doc_link_card.dart';
import '../ui/assistant_text.dart';
import '../ui/reply_bubble.dart';
import '../ui/tight_bubble.dart' show replyWidthShare;
import '../ui/chat_time.dart';
import '../ui/open_artifact.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/cupertino.dart' show CupertinoButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:url_launcher/url_launcher.dart';
import '../agent_core/agent_core_host.dart';
import '../agent_core/schedule_wake.dart';
import '../ui/task_notifications.dart';
import '../agent_core/model_settings.dart';
import '../agent_core/chatgpt_accounts.dart';
import '../ui/account_connect.dart' show accountIcon, accountTitle;
import '../ui/account_login_panel.dart';
import '../agent_core/openrouter_account.dart';
import '../agent_core/subscription_accounts.dart';
import '../ui/provider_credentials_sheet.dart';
import '../ui/model_settings_editor.dart';
import '../settings/model_settings_backend.dart';
import '../local_models/local_runtime.dart';
import '../agent_core/tool_registry.dart';
import 'dart:convert';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/preferences.dart';
import '../voice/auto_read.dart';
import '../voice/speech_player.dart';
import '../voice/tts_failure_copy.dart';
import '../ui/nova_notice.dart';
import '../sync/device_mention.dart';
import '../sync/space_task_runner.dart' show DelegateTarget;
import '../ui/approval_card.dart';
import '../ui/failed_send.dart';
import '../ui/pending_delete.dart';

/// Also used by native task settings: one Dart source, projected to the host.
Future<void> showLocalModelSettings(
  BuildContext context,
  ModelSettings settings, {
  String language = 'en',
  bool support = false,
  bool focusThinking = false,
}) async {
  final openRouter = OpenRouterAccount(settings);
  // Made once: the panel rebuilds while busy, and a cancel must reach the
  // very instance whose sign-in is running.
  final plans = SubscriptionAccounts(settings, language: language);
  final services = orderedLoginServices([
    ChatGptLogin(settings),
    OpenRouterLogin(openRouter),
    PlanAccountLogin.kimi(plans),
    PlanAccountLogin.deepSeek(plans),
  ], language);
  AccountRoute? accountInUse;
  if (!support) {
    for (final service in services) {
      if ((await service.status()).phase == LoginPhase.inUse) {
        accountInUse = service.route;
        break;
      }
    }
  }
  // Null off iOS and Android; background work never runs on device, so only
  // the conversation lane offers it. Android's manager has no chat model, so
  // the editor offers none there.
  final localModels = support ? null : await LocalRuntime.instance.manager();
  if (!context.mounted) return;
  await showModelSettingsEditor(
    context,
    LocalModelSettingsBackend(settings, support: support),
    language: language,
    onManageCredentials: (context) async {
      await showProviderCredentials(
        context,
        settings.credentials,
        modelSettings: settings,
        language: language,
        onChanged: settings.refreshApiKeyProjection,
      );
    },
    accounts: support
        ? null
        : (context, onInUse) => AccountLoginPanel(
            services: services,
            language: language,
            onInUse: onInUse,
          ),
    accountInUse: accountInUse,
    localModels: localModels,
    focusThinking: focusThinking,
  );
}

/// Clears the conversation selection and returns what puts back exactly the
/// selection that was in use, in the Space it was cleared in: the stored API
/// record verbatim and which ChatGPT account was active (its current tokens
/// are kept, never an older copy), with the account restored
/// first so an Undo never moves a subscription user onto API billing, not even
/// briefly. A failed Undo leaves the trial model in place. Null when nothing
/// was selected. The snapshot is taken before the clear; if it cannot be read,
/// nothing is cleared.
/// 「改回体验模型」: puts the conversation back on the trial model at once
/// and offers Undo for six seconds. Undo restores the exact selection (the
/// provider, key and model) and never overwrites a model picked since.
/// [onChanged] runs after the switch and after an Undo. False when the
/// switch failed; the caller says so.
Future<bool> revertToTrialModel(
  BuildContext context,
  ModelSettings settings, {
  required String language,
  VoidCallback? onChanged,
}) async {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  // Taken now: the page may be gone before Undo is tapped.
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  final Future<void> Function()? restore;
  try {
    restore = await clearConversationSelectionWithUndo(settings);
  } catch (_) {
    return false;
  }
  onChanged?.call();
  if (overlay == null || !overlay.mounted) return true;
  var undone = false;
  NovaFloatingNotice.showIn(
    overlay,
    title: t('已改回体验模型', 'Back on the trial model'),
    tone: NovaNoticeTone.success,
    duration: const Duration(seconds: 6),
    actionLabel: restore == null ? null : t('撤销', 'Undo'),
    onAction: restore == null
        ? null
        : () async {
            if (undone) return;
            undone = true;
            try {
              await restore!();
              onChanged?.call();
            } catch (e) {
              final stale =
                  e is StateError &&
                  e.message == 'conversation_selection_changed';
              if (overlay.mounted) {
                NovaFloatingNotice.showIn(
                  overlay,
                  title: stale
                      ? t(
                          '你已选了其他模型，没有撤销。',
                          'You already picked another model, so nothing was undone.',
                        )
                      : t(
                          '没能恢复，请重新选择模型。',
                          'Could not restore it. Choose the model again.',
                        ),
                  tone: stale ? NovaNoticeTone.warning : NovaNoticeTone.error,
                );
              }
            }
          },
  );
  return true;
}

Future<Future<void> Function()?> clearConversationSelectionWithUndo(
  ModelSettings settings,
) async {
  final snapshot = await settings.snapshotConversationSelection();
  await settings.clearConversationSelection();
  if (snapshot == null) return null;
  // Undo never overwrites a model picked after the clear.
  return () =>
      settings.restoreConversationSelection(snapshot, onlyIfCleared: true);
}

class _TurnActions {
  const _TurnActions({required this.copy, required this.regenerate});
  final String copy;
  final bool regenerate;
}

class LocalChatPanel extends StatefulWidget {
  const LocalChatPanel({
    super.key,
    required this.host,
    required this.conversationId,
    this.clears,
    this.clearedThrough,
    this.language = 'zh',
    this.showProcess = true,
    this.voiceBusy = false,
    this.active = true,
    this.onModelSettings,
    this.onChooseModel,
    this.onTuneThinking,
    this.onLocalModels,
    this.onExperienceCode,
    this.onResumeExperience,
    this.modelRevision = 0,
    this.audioOwner,
    this.dictationAudio,
    this.requestMicrophone,
    this.voiceSettings,
    this.onVoiceText,
    this.onUserName,
    this.headerCollapsed,
    this.topCards,
    this.onTaskText,
    this.mentionTargets,
    this.handOffTargets,
    this.mentionDetail,
    this.onMention,
    this.holdSend,
    this.onOpenTask,
    this.externalTaskBusy = false,
    this.onCancelExternalTask,
    this.header,
    this.phoneRun,
    this.floating,
    this.bottomReserve,
    this.calls,
    this.onOpenCall,
    this.onCallSettings,
    this.speech,
    this.onConnectWeather,
    this.onConnectSkill,
    this.canConnectSkill,
    this.notionPageTitle,
    this.scheduleRule,
    this.scheduleIds,
    this.onOpenSchedule,
    this.onOpenGoal,
    this.shellJobs,
    this.onOpenLocalUrl,
    this.autoRead = true,
    this.proactiveSource = true,
    this.timelineTasks,
    this.taskTimeline,
    this.timelineChanges,
  });

  /// Whether finished replies are read aloud here when [AutoRead] is on. A
  /// task conversation is not read (feedback 12-10).
  final bool autoRead;

  /// Whether a proactive message shows its source line (「主动提醒」). A task
  /// conversation's result is its plain answer (feedback 12-10).
  final bool proactiveSource;

  /// The delegated tasks of this conversation whose step timeline it shows
  /// (feedback 12-10), each under the message that handed it over (its
  /// `space_task`), else under the last message.
  final List<String> Function()? timelineTasks;

  /// One task's timeline, for [timelineTasks].
  final Widget Function(String task)? taskTimeline;

  /// Notifies when [timelineTasks] may have changed (a task handed over again
  /// without a message of its own).
  final Listenable? timelineChanges;

  /// The command NearSide keeps running (iOS), shown above the composer.
  final ShellJobs? shellJobs;

  /// Opens a kept server's URL in NearSide's browser.
  final ValueChanged<String>? onOpenLocalUrl;

  /// Notion's own title for a page a write will go to, for the confirm card.
  final Future<String?> Function(String page)? notionPageTitle;

  /// The saved schedule an id names, for the confirm card of a delete or a
  /// resume; null when there is none.
  final Map<String, dynamic>? Function(String id)? scheduleRule;

  /// The ids of the schedules this phone runs; read once per build.
  final Set<String> Function()? scheduleIds;

  /// Opens the schedules page, from the source line of a message one of
  /// [scheduleIds] sent.
  final ValueChanged<String>? onOpenSchedule;

  /// Opens a goal's detail on the Goals tab, from the card under a reply
  /// that set the goal up.
  final ValueChanged<String>? onOpenGoal;

  /// The phone call being placed for this conversation, shown as a card.
  final CallController? calls;

  /// Brings the call sheet back while a call runs.
  final VoidCallback? onOpenCall;

  /// Opens the calls settings page for a call failure only the owner can fix.
  final VoidCallback? onCallSettings;

  /// Reads finished replies aloud while [AutoRead] is on.
  final SpeechPlayer? speech;

  /// Connects the Weather connector from under a reply that needed it;
  /// answers whether weather can be read now. Null while it is connected
  /// or where this phone has no Weather connector.
  final Future<bool> Function()? onConnectWeather;

  /// Connects the connector a skill needs (`maps`, `music`, `alarms`,
  /// `github`, `notion`) from under a reply whose `skill_read` answered
  /// `needs_connection`; answers whether it is connected now.
  /// [canConnectSkill] says which ids have a connect flow; others show no
  /// button.
  final Future<bool> Function(String connector)? onConnectSkill;
  final bool Function(String connector)? canConnectSkill;

  /// Extra room below the last message while something drawn over the list
  /// (the browser's question strip) would otherwise cover it.
  final ValueListenable<double>? bottomReserve;

  /// Steps of phone tasks (`nova/phone/events`). A task's steps replace its
  /// single `device_run_task` result and join the group it sits in.
  final PhoneRunTracker? phoneRun;

  /// Floats over the message list only, never over the header
  /// or the composer, whatever the text size.
  final Widget? floating;
  final Widget? header;
  final AgentCoreHost host;

  /// Conversations cleared inside their undo window: shown empty, and a
  /// message sent there writes the clear first.
  final PendingDelete? clears;

  /// The messages a pending clear of a conversation takes (by
  /// [messageClearKey]); others
  /// stay shown.
  final Set<String>? Function(String id)? clearedThrough;
  final VoidCallback? onExperienceCode;

  /// Resumes a trial paused in 模型服务; offered when a send fails for it.
  final VoidCallback? onResumeExperience;
  final AudioOwner? audioOwner;
  final AudioPort? dictationAudio;
  final Future<bool> Function()? requestMicrophone;
  final VoiceSettings? voiceSettings;
  final Future<void> Function(String)? onVoiceText;

  /// A name the user just gave in a message (我叫小雨), found by
  /// [userNameFrom] before the turn starts, so the reply already uses it,
  /// with the on-device model too, which has no tools.
  final Future<void> Function(String name)? onUserName;

  /// Set when the shell's header floats over this chat (the Scaffold extends
  /// the body behind it and says how tall it is in MediaQuery's top padding).
  /// The messages then start below the header, fade out under it as they
  /// scroll up, and this says whether they have, so the header can fold its
  /// pet into a small pill.
  final ValueNotifier<bool>? headerCollapsed;

  /// How tall the shell's notices and cards over the top are (already in
  /// MediaQuery's top padding). With a floating header, what floats under it
  /// moves below them while there are any.
  final ValueListenable<double>? topCards;
  final Future<void> Function(String, ToolApproval)? onTaskText;

  /// Space devices "@" can name (15 §P4); empty hides the dropdown.
  final List<DelegateTarget> Function()? mentionTargets;

  /// The devices an "@" actually hands a message to: [mentionTargets] less
  /// this device (「@本机 叫我小明」 still goes to NearSide here, so the name is
  /// still taken). Null means all of [mentionTargets].
  final List<DelegateTarget> Function()? handOffTargets;

  /// What each "@" row says about its device (在线 / 2 小时前在线 · 上线后
  /// 开始); null says phone or computer.
  final String Function(DelegateTarget device)? mentionDetail;

  /// Hands "@设备名 …" to that device; false when the text names none, and
  /// the message then goes to the model as usual.
  final Future<bool> Function(String conversationId, String text)? onMention;

  /// Why a message to [conversation] cannot go yet (with [files] when it
  /// carries attachments), or null; the draft stays in the composer.
  final String? Function(String conversation, bool files)? holdSend;
  final ValueChanged<String>? onOpenTask;
  final bool externalTaskBusy;
  final VoidCallback? onCancelExternalTask;
  final String conversationId;
  final String language;
  final VoidCallback? onModelSettings, onChooseModel;

  /// Opens the conversation model page at its thinking row; offered by the
  /// hint under a finished task while the model thinks at auto or off.
  final VoidCallback? onTuneThinking;

  /// Opens the on-device chat models, offered when no model is set up.
  final VoidCallback? onLocalModels;
  final int modelRevision;
  final bool voiceBusy, active, showProcess;
  @override
  State<LocalChatPanel> createState() => LocalChatPanelState();
}

class LocalChatPanelState extends State<LocalChatPanel>
    with WidgetsBindingObserver {
  /// Opens an outside page (Apple Weather's attribution); swapped in tests.
  @visibleForTesting
  static Future<bool> Function(Uri) openExternal = (url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  bool _connecting = false;
  final input = TextEditingController();
  final scroll = ScrollController();
  late final ComposerDrafts drafts;
  late final Map<String, String> _savedDrafts;
  Timer? _draftTimer;
  final attachmentDrafts = <String, List<Map<String, dynamic>>>{};
  bool pickingAttachment = false;
  List<Map<String, dynamic>> get attachments =>
      attachmentDrafts.putIfAbsent(widget.conversationId, () => []);
  List<Map<String, dynamic>> get _draftImages =>
      attachments.where((a) => a['kind'] == 'image').toList();
  List<Map<String, dynamic>> get _draftFiles =>
      attachments.where((a) => a['kind'] != 'image').toList();
  static const _maxImages = 4, _maxFiles = 4;
  final _picker = ImagePicker();
  final _unknownVisionShown = <String>{};
  bool? hasCustomModel;
  StreamSubscription<void>? _modelSub, _accountSub;
  int _readSeq = 0;
  bool get _experienceDefault =>
      widget.host.experienceModel != null && hasCustomModel == false;
  PhoneDictation? dictation;
  String _dictationBase = '';
  final _inputFocus = FocusNode();
  late final _mode = DictationMode(input)..addListener(_dictationChanged);
  late final VoiceSettings _voiceSettings =
      widget.voiceSettings ?? VoiceSettings();

  /// Unknown (null) until read; the text field stands in meanwhile so the pad
  /// never appears and is taken away again.
  bool? _preferVoice, _dictationReady;
  Preferences? _preferences;
  int _readyCheck = 0;
  AppLifecycleListener? _lifecycle;
  String? _spokenPending;
  bool atBottom = true;
  Map<String, _TurnActions> _actions = const {};
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  /// The on-device model is reading this turn's pictures before it answers.
  /// The kind of message the person sent, hung off their bubble's corner;
  /// it fades in, since it usually lands a moment after the message.
  Widget _tagBadge(String tag, String emoji) => Semantics(
    label: messageTagLabel(tag, widget.language),
    child: TweenAnimationBuilder<double>(
      key: ValueKey('message-tag:$tag'),
      tween: Tween(begin: 0, end: 1),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : NovaMotion.base,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: Container(
        width: 26,
        height: 26,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Nova.dark ? Nova.cell : Nova.page,
          shape: BoxShape.circle,
          border: Border.all(color: Nova.separator, width: .6),
        ),
        child: ExcludeSemantics(
          child: Text(emoji, style: const TextStyle(fontSize: 14, height: 1)),
        ),
      ),
    ),
  );

  /// What the reply is doing now, in the person's words.
  String _toolLabel(AgentCoreHost host) => switch (host.activeTool) {
    'file_write' || 'file_edit' => t('正在编写文件', 'Writing files'),
    'shell_execute' || 'shell_jobs' => t('正在执行命令', 'Running a command'),
    'file_read' => t('正在读取文件', 'Reading files'),
    'calendar_list' => t('正在读取系统日历', 'Reading Calendar'),
    'reminders_list' => t('正在读取提醒事项', 'Reading Reminders'),
    'weather_now' => t('正在看天气', 'Checking the weather'),
    'location_now' => t('正在看你在哪', 'Checking where you are'),
    'device_run_task' => t('正在执行手机任务', 'Working on your phone'),
    final String name when name.startsWith('browser_') => t(
      '正在浏览网页',
      'Browsing the web',
    ),
    final String name when name.startsWith('mcp_') => t(
      '正在查询外部服务',
      'Asking an online service',
    ),
    null =>
      host.draft.trim().isEmpty
          ? t('正在思考', 'Thinking')
          : t('正在回复', 'Writing the reply'),
    _ => t('正在处理', 'Working'),
  };

  String _readingImageLabel(({int index, int count, String model}) reading) =>
      reading.count > 1
      ? t(
          '正在看图 · 第 ${reading.index}/${reading.count} 张',
          'Reading picture ${reading.index} of ${reading.count}',
        )
      : t('正在看图', 'Reading the picture');
  SharedIdeas? _ideas;
  bool _openingChat = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ideas = SharedIdeasScope.of(context);
    if (identical(_ideas, ideas)) return;
    _ideas = ideas;
    _loadIdeas();
  }

  @override
  void initState() {
    super.initState();
    _deletes.addListener(_deletesChanged);
    _savedDrafts = {
      for (final row in widget.host.store.conversations)
        if (row['draft'] case final String text) row['id'] as String: text,
    };
    drafts = ComposerDrafts(
      input,
      widget.conversationId,
      kept: Map.of(_savedDrafts),
    );
    input.addListener(_draftChanged);
    input.addListener(_draftEmptied);
    _inputFocus.addListener(_settleComposer);
    _inputFocus.addListener(_focusChanged);
    _hadText = input.text.isNotEmpty;
    input.addListener(_typed);
    WidgetsBinding.instance.addObserver(this);
    widget.bottomReserve?.addListener(_reserveChanged);
    if (widget.dictationAudio != null &&
        widget.requestMicrophone != null &&
        widget.audioOwner != null) {
      dictation = PhoneDictation(
        audioOwner: widget.audioOwner!,
        audio: widget.dictationAudio!,
        requestMicrophone: widget.requestMicrophone!,
        readConfiguration: _voiceSettings.readForDictation,
        available: _voiceSettings.dictationReady,
        onText: (text) {
          _mode.transcribed();
          // Sent once capture has wound down, in the same frame, so the
          // words never flash up in the text field first.
          if (_sendsOnRelease(_dictationBase)) {
            _spokenPending = text;
            scheduleMicrotask(_sendSpoken);
          } else {
            input.text = _dictationBase.isEmpty
                ? text
                : '$_dictationBase\n$text';
          }
        },
      )..addListener(_dictationChanged);
      _lifecycle = AppLifecycleListener(onResume: _checkDictation);
      VoiceSettings.saved.addListener(_checkDictation);
      _checkDictation();
      unawaited(_readPreference());
    }
    widget.host.addListener(_changed);
    widget.host.store.addListener(_changed);
    widget.host.addListener(_autoRead);
    widget.timelineChanges?.addListener(_timelinesChanged);
    AutoRead.enabled.addListener(_autoReadSwitched);
    _syncRunning();
    unawaited(AutoRead.load());
    scroll.addListener(() {
      // On its way down, the list still counts as following the latest
      // message: a token or the keyboard arriving mid-way keeps it going.
      atBottom =
          _following || !scroll.hasClients || scroll.position.extentAfter < 100;
      widget.headerCollapsed?.value =
          scroll.hasClients && scroll.position.pixels > 8;
      _syncJump();
    });
    _watchModel();
    _readModel();
    _changed();
  }

  // Selection changes made outside the settings sheet (an Undo after it
  // closed) must reach the composer too.
  void _watchModel() {
    _modelSub?.cancel();
    _modelSub = widget.host.settings.changes.listen((_) => _readModel());
    _accountSub ??= ChatGptAccounts.changes.stream.listen((_) => _readModel());
  }

  /// The keyboard sliding up shrinks the list without scrolling it: a chat
  /// that was showing its latest message keeps showing it, every frame of
  /// the slide.
  @override
  void didChangeMetrics() {
    if (widget.active) _changed();
  }

  /// Tapping into the field brings the latest message along when the chat
  /// was already there.
  void _focusChanged() {
    if (_inputFocus.hasFocus && atBottom) _followInput();
  }

  bool _hadText = false;

  /// Starting to type answers the latest message, wherever the list was.
  void _typed() {
    final has = input.text.isNotEmpty;
    final started = has && !_hadText;
    _hadText = has;
    if (started && _inputFocus.hasFocus && !atBottom) {
      atBottom = true;
      _followInput();
    }
  }

  bool _following = false;

  /// The "back to the latest" key: hidden at the bottom; an arrow once the
  /// reader is a screen or more up; "new messages" when something arrived
  /// below while they were away.
  final _jump = ValueNotifier<_Jump>(_Jump.hidden);
  bool _unseen = false;

  /// What of this conversation was last seen arriving: its message count
  /// and the streaming draft's length (-1: not read yet).
  int _seenCount = -1, _seenDraft = 0;

  /// Something new arrived below while the reader was away (a message or
  /// more of the draft), not merely the list growing (a rail opened, the
  /// keyboard came).
  void _noteArrivals() {
    final host = widget.host;
    final count =
        (host.store.conversation(widget.conversationId)['messages'] as List?)
            ?.length ??
        0;
    final draft = host.activeConversationId == widget.conversationId
        ? host.draft.length
        : 0;
    if (_seenCount >= 0 &&
        !atBottom &&
        (count > _seenCount || count == _seenCount && draft > _seenDraft)) {
      _unseen = true;
    }
    _seenCount = count;
    _seenDraft = draft;
    _syncJump();
  }

  void _syncJump() {
    if (!scroll.hasClients) return;
    final position = scroll.position;
    if (atBottom) _unseen = false;
    _jump.value = atBottom
        ? _Jump.hidden
        : _unseen
        ? _Jump.fresh
        : position.extentAfter > position.viewportDimension
        ? _Jump.arrow
        : _Jump.hidden;
  }

  bool _metricsChanged(ScrollMetricsNotification note) {
    // Following, the list stays on its end as rows grow after the last
    // notice (a step opening over several frames); never under a finger.
    if (atBottom &&
        !_following &&
        scroll.hasClients &&
        !scroll.position.isScrollingNotifier.value &&
        scroll.position.extentAfter > 0.5) {
      _changed();
    }
    _syncJump();
    return false;
  }

  Widget _withJump(Widget list) {
    final double bottom =
        18 +
        (_floatingHeader && novaGlassAvailable ? _bottomMelt : 0) +
        (widget.bottomReserve?.value ?? 0);
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: _metricsChanged,
          child: list,
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: bottom,
          child: Center(
            child: ValueListenableBuilder<_Jump>(
              valueListenable: _jump,
              builder: (context, jump, _) => _JumpKey(
                jump: jump,
                language: widget.language,
                onTap: () {
                  _unseen = false;
                  _glideToEnd();
                  _jump.value = _Jump.hidden;
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Which follow is the latest: an older one finishing leaves it alone.
  int _followGen = 0;

  void _followInput() => _glideToEnd();

  /// Takes the list to its latest message the one way the chat scrolls on
  /// its own ([NovaMotion.base] on [NovaMotion.standard], a jump under
  /// Reduce Motion), still counting as following on the way, so a token or
  /// the keyboard arriving mid-way keeps it going.
  void _glideToEnd() {
    atBottom = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      if (NovaMotion.of(context).reduced) {
        // From far up a lazy list the end is an estimate: correct it as
        // the rows lay out.
        _jumpToEnd(3);
        return;
      }
      final gen = ++_followGen;
      final target = scroll.position.maxScrollExtent;
      _following = true;
      scroll
          .animateTo(
            target,
            duration: NovaMotion.base,
            curve: NovaMotion.standard,
          )
          .whenComplete(() {
            if (gen != _followGen) return;
            _following = false;
            if (!mounted || !scroll.hasClients) return;
            final position = scroll.position;
            // A finger took over, moving or just resting on the list (a
            // hold, which isn't scrolling): the run stopped short of where
            // it was going, and the list is theirs.
            if (position.isScrollingNotifier.value ||
                (position.pixels - target).abs() > 0.5) {
              atBottom = position.extentAfter < 100;
              return;
            }
            // The list grew on the way (a reply, the keyboard): end on it.
            if (position.extentAfter > 0) {
              position.jumpTo(position.maxScrollExtent);
            }
          });
    });
  }

  /// Voice comes back once the text is gone (cleared or sent).
  void _draftEmptied() {
    if (input.text.isEmpty) _settleComposer();
  }

  void _draftChanged() {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 800), _saveDrafts);
  }

  void _saveDrafts() {
    _draftTimer?.cancel();
    final now = drafts.all, store = widget.host.store;
    for (final id in {...now.keys, ..._savedDrafts.keys}) {
      final text = now[id] ?? '';
      if (text == (_savedDrafts[id] ?? '')) continue;
      unawaited(
        store.saveDraft(id, text).then((_) {
          // Only a stored text counts as saved; a failed one is tried again
          // with the next edit and when the panel closes.
          if (text.isEmpty) {
            _savedDrafts.remove(id);
          } else {
            _savedDrafts[id] = text;
          }
        }, onError: (Object _) {}),
      );
    }
  }

  void _dictationChanged() {
    // Dictation takes the audio: a reply being read aloud stops for good.
    if (dictating) _stopAutoRead();
    _sendSpoken();
    if (mounted) setState(() {});
  }

  void _sendSpoken() {
    final spoken = _spokenPending;
    if (spoken == null || dictation?.busy == true || !mounted) return;
    _spokenPending = null;
    input.text = spoken;
    // Unless something else took the lane while the words were recognized.
    if (_sendsOnRelease('')) unawaited(_send());
  }

  /// Releasing the pad sends straight away only when nothing else is in the
  /// composer and the words go to this chat's own lane. Otherwise they wait
  /// in the text field, as typed text.
  bool _sendsOnRelease(String base) =>
      mounted &&
      base.isEmpty &&
      attachments.isEmpty &&
      !pickingAttachment &&
      widget.onVoiceText == null &&
      widget.onTaskText == null &&
      widget.active &&
      !widget.voiceBusy &&
      !widget.externalTaskBusy &&
      !widget.host.busy;

  Future<void> _readPreference() async {
    try {
      final preferences = Preferences(await SharedPreferences.getInstance());
      if (!mounted) return;
      _preferences = preferences;
      if (_preferVoice case final chosen?) {
        // Chosen with the key before the stored choice could be read.
        _choose(chosen);
        return;
      }
      _preferVoice = preferences.composerVoice;
      _settleComposer();
    } catch (_) {
      // Unreadable: typing stays, which always works.
    }
  }

  void _choose(bool voice) {
    _preferVoice = voice;
    unawaited(_preferences?.saveComposerVoice(voice).catchError((Object _) {}));
  }

  /// Dictation is offered by default only once the speech service is known
  /// to be set up.
  void _checkDictation() {
    if (dictation == null) return;
    final check = ++_readyCheck;
    unawaited(
      _voiceSettings.dictationReady().then((ready) {
        if (!mounted || check != _readyCheck) return;
        final was = _dictationReady;
        _dictationReady = ready;
        if (ready && was != true) _settleComposer();
      }),
    );
  }

  /// Shows the pad when the user's choice is voice and nothing needs the
  /// text field: no draft or attachment to see, no call, no keyboard in use.
  /// Only ever opens it; leaving it is the user's or a draft's doing.
  void _settleComposer() {
    if (!mounted ||
        _mode.pad ||
        dictation == null ||
        widget.onVoiceText != null ||
        _preferVoice != true ||
        _dictationReady != true ||
        input.text.isNotEmpty ||
        attachments.isNotEmpty ||
        pickingAttachment ||
        _inputFocus.hasFocus) {
      return;
    }
    _mode.open();
  }

  void _beginDictation() {
    if (widget.voiceBusy || !widget.active || widget.host.busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _dictationBase = input.text;
    unawaited(dictation?.begin(widget.language));
  }

  Future<void> _dictationSettings() async {
    try {
      await showVoiceSettings(
        context,
        _voiceSettings,
        dictationOnly: true,
        language: widget.language,
      );
      _checkDictation();
    } catch (_) {
      if (!mounted) return;
      NovaFloatingNotice.show(
        context,
        title: t(
          '语音设置暂时读不到，过一会儿再试试。',
          'I can’t read the speech settings right now. Try again in a moment.',
        ),
        tone: NovaNoticeTone.error,
      );
    }
  }

  /// Leaves [text], offered by another page, after the unsent draft.
  void appendDraft(String text, {required String conversationId}) {
    final current = conversationId == widget.conversationId;
    if (current) unawaited(dictation?.cancel());
    drafts.append(conversationId, text, offered: true);
    _draftChanged();
    if (current && mounted) setState(() {});
  }

  /// Unsent text or attachments the user would lose sight of if this
  /// conversation were reused. [prefilled] text was never theirs.
  bool hasDraft(String conversationId, {String? prefilled}) {
    final text = drafts.text(conversationId);
    return (text.trim().isNotEmpty && text != prefilled) ||
        (attachmentDrafts[conversationId]?.isNotEmpty ?? false);
  }

  /// Puts the cursor in the text field, unless the user's voice pad is up.
  void focusInput() {
    if (!mounted || _mode.pad) return;
    _inputFocus.requestFocus();
  }

  void prefillIfEmpty(String text) {
    if (input.text.isEmpty) prefill(text);
  }

  void prefill(String text) {
    unawaited(dictation?.cancel());
    input.text = text;
    if (mounted) setState(() {});
  }

  /// Whether the conversation model is the on-device one; null until read or
  /// when unreadable. The local-model hint shows only while it is.
  bool? _onLocalModel;

  /// Whether the one-time local-model hint is on screen; sending past it
  /// records it as seen.
  bool _localHintShown = false;

  /// The cloud model in use (`endpoint|model`) while it thinks at auto or
  /// off, so the thinking hint may be offered; null otherwise.
  String? _lowThinkingModel;

  /// The on-device model of this conversation, kept loaded while the chat is on screen so the
  /// first message does not wait for the weights (see [LocalRuntime.keepWarm]).
  String? _localModelId, _warmModelId;
  void Function()? _releaseWarm;

  void _syncWarm() {
    final id = widget.active ? _localModelId : null;
    if (id == _warmModelId) return;
    _releaseWarm?.call();
    _releaseWarm = null;
    _warmModelId = id;
    if (id != null) _releaseWarm = LocalRuntime.instance.keepWarm(id);
  }

  Future<void> _readModel() async {
    final host = widget.host;
    final seq = ++_readSeq;
    bool? selected, onLocal;
    String? localModel, lowThinking;
    try {
      final value = await host.settings.read();
      selected = value != null;
      onLocal = value?.isLocal;
      if (value != null && value.isLocal) localModel = value.model;
      if (value != null && !value.isLocal && !value.thinking.on) {
        lowThinking = '${value.endpoint}|${value.model}';
      }
    } catch (_) {
      if (host.experienceModel != null) {
        try {
          selected = await host.settings.hasConversationSelection();
        } catch (_) {
          // An unreadable selection must not be shown as the default route.
        }
      }
    }
    if (mounted && identical(widget.host, host) && seq == _readSeq) {
      setState(() {
        hasCustomModel = selected;
        _onLocalModel = onLocal;
        _lowThinkingModel = lowThinking;
      });
      _localModelId = localModel;
      _syncWarm();
    }
  }

  void _watchReserve(LocalChatPanel old) {
    if (old.bottomReserve == widget.bottomReserve) return;
    old.bottomReserve?.removeListener(_reserveChanged);
    widget.bottomReserve?.addListener(_reserveChanged);
  }

  void _reserveChanged() {
    if (!mounted) return;
    setState(() {});
    _changed();
  }

  bool _followQueued = false;

  bool _runningHere = false;
  int _autoReadSeq = 0;

  /// What the conversation held when the running turn began, so only a reply
  /// that turn added is ever read.
  int _turnStartMessages = 0;
  Object? _turnStartLast;

  bool get _isRunningHere =>
      widget.host.busy &&
      widget.host.activeConversationId == widget.conversationId;

  List get _messages {
    try {
      return widget.host.store.conversation(widget.conversationId)['messages']
          as List;
    } catch (_) {
      return const [];
    }
  }

  /// Takes the turn state as it is now (the panel, its host or its
  /// conversation just changed): a turn already running counts as started now.
  void _syncRunning() {
    _runningHere = _isRunningHere;
    if (_runningHere) _markTurnStart();
  }

  /// A reply replacing another (regenerate) keeps the count, so the last
  /// message's identity counts too.
  void _markTurnStart() {
    final messages = _messages;
    _turnStartMessages = messages.length;
    _turnStartLast = messages.isEmpty ? null : _identity(messages.last);
  }

  static Object? _identity(Object? message) =>
      message is Map ? message['time'] ?? message : message;

  /// The set of task timelines may have changed: draw again.
  void _timelinesChanged() {
    if (mounted) setState(() {});
  }

  /// Turning the switch off silences an automatic reading at once; one
  /// asked for from a message's menu goes on.
  void _autoReadSwitched() {
    if (!AutoRead.enabled.value && !_readingManual) _stopAutoRead();
  }

  /// The message (by its time) being read aloud now, for its ring and its
  /// stop pill; [_readingManual] when asked for from its menu.
  String? _readingId;
  bool _readingManual = false;

  void _setReading(String? id, {bool manual = false}) {
    _readingManual = id != null && manual;
    if (_readingId == id) return;
    _readingId = id;
    if (mounted) setState(() {});
  }

  /// 「朗读」 from a message's menu. Stopping is its own call, so a 「停止朗读」
  /// tapped after the reading ended never starts it again.
  void _readMessage(String id, String text) {
    final speech = widget.speech;
    if (speech == null) return;
    final pieces = AutoRead.pieces(AutoRead.spoken(text));
    if (pieces.isEmpty) {
      NovaFloatingNotice.show(
        context,
        title: t('这条回复没有可朗读的文字', 'Nothing in this reply to read aloud'),
      );
      return;
    }
    _stopAutoRead();
    unawaited(_readAloud(speech, pieces, id, manual: true));
  }

  /// 「停止朗读」 or the pill: stops [id] if it is still the one being read.
  void _stopReading(String id) {
    if (_readingId == id) _stopAutoRead();
  }

  /// A reply starting stops the last one being read; a reply finishing
  /// cleanly is read aloud when [AutoRead] is on.
  void _autoRead() {
    final was = _runningHere, now = _runningHere = _isRunningHere;
    if (was == now) return;
    if (now) {
      _markTurnStart();
      _stopAutoRead();
      return;
    }
    final speech = widget.speech;
    if (speech == null ||
        !widget.autoRead ||
        !AutoRead.enabled.value ||
        !widget.active ||
        widget.voiceBusy ||
        dictating ||
        !widget.host.lastTurnCompleted) {
      return;
    }
    final messages = _messages;
    // A turn that failed before anything was stored added nothing: the last
    // reply is an old one, already read.
    if (messages.isEmpty ||
        (messages.length <= _turnStartMessages &&
            _identity(messages.last) == _turnStartLast)) {
      return;
    }
    final last = messages.last;
    if (last is! Map ||
        last['role'] != 'assistant' ||
        last['error'] != null ||
        last['nova_welcome'] == true ||
        (last['tool_calls'] as List? ?? const []).isNotEmpty) {
      return;
    }
    final pieces = AutoRead.pieces(
      AutoRead.spoken(last['content'] as String? ?? ''),
    );
    if (pieces.isEmpty) return;
    unawaited(_readAloud(speech, pieces, last['time']?.toString() ?? ''));
  }

  Future<void> _readAloud(
    SpeechPlayer speech,
    List<String> pieces,
    String id, {
    bool manual = false,
  }) async {
    final seq = ++_autoReadSeq;
    // A call or dictation that took the audio between pieces keeps it.
    bool wanted() =>
        mounted &&
        seq == _autoReadSeq &&
        (manual || AutoRead.enabled.value) &&
        !widget.voiceBusy &&
        !dictating;
    _setReading(id, manual: manual);
    try {
      await _readPieces(speech, pieces, id, wanted, manual: manual);
    } finally {
      if (seq == _autoReadSeq) _setReading(null);
    }
  }

  Future<void> _readPieces(
    SpeechPlayer speech,
    List<String> pieces,
    String id,
    bool Function() wanted, {
    required bool manual,
  }) async {
    for (final (i, piece) in pieces.indexed) {
      if (!wanted()) return;
      final result = await speech.speak(
        AutoRead.tag,
        piece,
        id: '$id#$i',
        // Switched off, muted, overtaken by a newer reply or by a call or
        // dictation while this clip waited behind another: it never starts.
        proceed: wanted,
      );
      if (result.outcome == SpeechOutcome.completed) continue;
      // Stopped by the user or busy with a call: the rest stays unread,
      // quietly. Anything else is a failure nobody should have to guess at.
      // A reading stopped or overtaken meanwhile is not reported.
      if (!wanted()) return;
      if (result.outcome == SpeechOutcome.unavailable ||
          result.outcome == SpeechOutcome.failed) {
        _autoReadFailed(result, asked: manual);
      }
      return;
    }
  }

  /// Told once per app run for automatic readings; every time for one the
  /// user [asked] for.
  void _autoReadFailed(SpeechResult result, {bool asked = false}) {
    debugPrint(
      '[NovaSpeech] auto-read ${result.outcome.name}'
      '${result.code == null ? '' : ' (${result.code})'}',
    );
    if (!mounted || (!asked && AutoRead.failureNoticed)) return;
    if (!asked) AutoRead.failureNoticed = true;
    NovaFloatingNotice.show(
      context,
      title:
          ttsFailureText(result.code, t) ??
          t(
            '这条回复没能朗读出来，请在语音设置里检查朗读声音。',
            'Couldn’t read that reply aloud. Check the read-aloud voice in voice settings.',
          ),
      tone: NovaNoticeTone.error,
    );
  }

  void _stopAutoRead() {
    _autoReadSeq++;
    _readingManual = false;
    if (_readingId != null) {
      _readingId = null;
      // Called from listeners, didUpdateWidget and dispose alike: the ring
      // and pill go on the next frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    final speech = widget.speech;
    if (speech != null && speech.tag == AutoRead.tag) {
      unawaited(speech.stop());
    }
  }

  /// The list lays out lazily, so its end is an estimate until the rows near
  /// it are built (rows differ in height: a time line is a fraction of a
  /// reply). Jump, and again on the next frames while the end still moves.
  void _jumpToEnd(int tries) {
    scroll.jumpTo(scroll.position.maxScrollExtent);
    if (tries <= 1) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          atBottom &&
          scroll.hasClients &&
          scroll.position.extentAfter > 0.5) {
        _jumpToEnd(tries - 1);
      }
    });
  }

  void _changed() {
    if (mounted) _noteArrivals();
    // Several notices can land in one frame; one jump follows them all.
    if (mounted && atBottom && !_followQueued) {
      _followQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _followQueued = false;
        // A finger may have taken the list since this was queued.
        if (mounted && atBottom && scroll.hasClients) {
          _jumpToEnd(3);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant LocalChatPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _watchReserve(oldWidget);
    // Leaving the chat for another tab or page cancels dictation but lets a
    // reply being read aloud finish: the speaker key or the switch stops it.
    if (!widget.active && oldWidget.active) unawaited(dictation?.cancel());
    if (widget.active && !oldWidget.active) _checkDictation();
    // A call takes the audio: a reply being read aloud stops for good.
    if (widget.voiceBusy && !oldWidget.voiceBusy) _stopAutoRead();
    if (!identical(widget.timelineChanges, oldWidget.timelineChanges)) {
      oldWidget.timelineChanges?.removeListener(_timelinesChanged);
      widget.timelineChanges?.addListener(_timelinesChanged);
    }
    if (widget.language != oldWidget.language ||
        widget.active && !oldWidget.active) {
      _loadIdeas();
    }
    if (oldWidget.host != widget.host) {
      unawaited(dictation?.cancel());
      oldWidget.host.removeListener(_changed);
      oldWidget.host.store.removeListener(_changed);
      oldWidget.host.removeListener(_autoRead);
      widget.host.addListener(_autoRead);
      // Opening a delegated task swaps the host; a reply being read aloud
      // keeps going, as it does across conversations.
      _syncRunning();
      widget.host.addListener(_changed);
      widget.host.store.addListener(_changed);
      _watchModel();
    }
    if (oldWidget.conversationId != widget.conversationId) {
      // Another conversation. A reply being read aloud keeps going: moving
      // between the main chat and a task should not cut it off.
      _enterFrom = null;
      _arrived.clear();
      _liveGroups.clear();
      _settled.clear();
      _unseen = false;
      _seenCount = -1;
      _syncRunning();
      unawaited(dictation?.cancel());
      _mode.reset();
      drafts.show(widget.conversationId);
      _settleComposer();
      atBottom = true;
      _changed();
    } else if (oldWidget.onVoiceText != null && widget.onVoiceText == null) {
      // The call that owned the composer has ended.
      _settleComposer();
      // Back from a call: open on what was just said, not where the list was left.
      atBottom = true;
      _changed();
    } else if (widget.active && !oldWidget.active) {
      // Back on the chat: show the latest message.
      atBottom = true;
      _changed();
    }
    if (widget.active != oldWidget.active) _syncWarm();
    if (oldWidget.host != widget.host ||
        oldWidget.modelRevision != widget.modelRevision) {
      // Another host's model is unknown until read: no hint meanwhile.
      if (oldWidget.host != widget.host) _onLocalModel = null;
      _readModel();
    }
  }

  @override
  void dispose() {
    _jump.dispose();
    _releaseWarm?.call();
    _saveDrafts();
    widget.bottomReserve?.removeListener(_reserveChanged);
    widget.host.removeListener(_changed);
    widget.host.store.removeListener(_changed);
    widget.host.removeListener(_autoRead);
    widget.timelineChanges?.removeListener(_timelinesChanged);
    AutoRead.enabled.removeListener(_autoReadSwitched);
    _stopAutoRead();
    _modelSub?.cancel();
    _accountSub?.cancel();
    _lifecycle?.dispose();
    VoiceSettings.saved.removeListener(_checkDictation);
    dictation?.removeListener(_dictationChanged);
    dictation?.dispose();
    _mode.dispose();
    _deletes
      ..removeListener(_deletesChanged)
      ..dispose();
    WidgetsBinding.instance.removeObserver(this);
    _inputFocus.removeListener(_settleComposer);
    _inputFocus.removeListener(_focusChanged);
    input.removeListener(_typed);
    input.removeListener(_draftEmptied);
    // Unsent messages go back where they were typed, after whatever draft
    // is there, so none is lost; then the drafts are written again.
    final unsentByChat = <String, List<String>>{};
    for (final unsent in _failed) {
      // A resend that already reached its conversation is not lost.
      if (unsent.sending && _reached(unsent)) continue;
      final names = [
        for (final file in unsent.files) file['path'] as String? ?? '',
      ].where((p) => p.isNotEmpty);
      final text = [
        if (unsent.draft.isNotEmpty) unsent.draft,
        if (names.isNotEmpty) '$localAttachmentHeader${names.join('\n')}',
      ].join('\n\n');
      if (text.isNotEmpty) {
        unsentByChat.putIfAbsent(unsent.conversationId, () => []).add(text);
      }
    }
    for (final MapEntry(key: id, value: texts) in unsentByChat.entries) {
      final kept = drafts.text(id).trim();
      drafts.put(id, [if (kept.isNotEmpty) kept, ...texts].join('\n\n'));
    }
    _saveDrafts();
    _inputFocus.dispose();
    input.dispose();
    scroll.dispose();
    // Nobody is left to answer it.
    if (_asking case final asking? when !asking.answer.isCompleted) {
      asking.answer.complete(false);
    }
    super.dispose();
  }

  /// The one approval path of this composer: typed, spoken and shared
  /// messages all reach tools through it, so a misheard utterance can change
  /// nothing on its own that a typed one could not.
  Future<bool> _approve(ApprovalOffer offer, {String? owner}) async {
    if (!mounted) return false;
    // The dialog waits in the app; outside it nobody would see the request.
    String? noticeId;
    if (!appInForeground()) {
      final notice = TaskOutcomeNotifier.approvalNotice(
        widget.host.activeConversationId ?? 'approval',
        offer.tool,
        widget.language,
      );
      unawaited(ScheduleWake.notify(notice.id, notice.title, notice.body));
      noticeId = notice.id;
    }
    final args = offer.arguments;
    final target = switch (offer.tool) {
      'notion.append' => args['page'],
      'notion.create_page' => args['parent'],
      _ => null,
    };
    final pageTitle = target is String && target.trim().isNotEmpty
        ? await widget.notionPageTitle?.call(target)
        : null;
    // The card names the map app the hand-off opens.
    if (offer.tool == 'maps.open') await DefaultMap.ensureLoaded();
    if (!mounted) return false;
    final described = connectorApproval(
      offer.tool,
      args,
      widget.language,
      pageTitle: pageTitle,
      // An update names its target the way the phone last listed it.
      nativeItem: args['op'] == 'update' && args['id'] is String
          ? switch (offer.tool) {
              'calendar.save' => NativeItemTitles.lookup(
                'calendar',
                args['id'] as String,
                args['expected_version'],
              ),
              'reminders.save' => NativeItemTitles.lookup(
                'reminders',
                args['id'] as String,
                args['expected_version'],
              ),
              _ => null,
            }
          : null,
      priorUnknown: offer.priorUnknown,
      schedule: args['id'] is String && offer.tool.startsWith('schedule.')
          ? widget.scheduleRule?.call(args['id'] as String)
          : null,
    );
    // A delete or resume the phone cannot show the rule for is not asked
    // about: the user could not tell what they would be allowing.
    if (described == null && offer.tool.startsWith('schedule.')) {
      if (noticeId != null) unawaited(ScheduleWake.cancelNotice(noticeId));
      return false;
    }
    final ask = approvalAskFor(
      offer.tool,
      args,
      widget.language,
      described: described,
    );
    // One request waits at a time; an older one still open is declined.
    if (_asking case final older? when !older.answer.isCompleted) {
      older.answer.complete(false);
    }
    // The card belongs to the chat whose run asked, not the one on screen:
    // only there can the user tell what they are allowing.
    final chat =
        owner ?? widget.host.activeConversationId ?? widget.conversationId;
    final request = _InlineApproval(conversationId: chat, ask: ask);
    setState(() => _asking = request);
    if (chat == widget.conversationId) {
      _toBottomSoon();
    } else {
      NovaFloatingNotice.show(
        context,
        title: t('另一段对话里有一步等你允许', 'A step in another chat needs your OK'),
        detail: ask.title,
        tone: NovaNoticeTone.warning,
      );
    }
    final left = offer.expires.difference(DateTime.now());
    final expiry = Timer(left.isNegative ? Duration.zero : left, () {
      if (!request.answer.isCompleted) {
        request.expired = true;
        request.answer.complete(false);
      }
    });
    try {
      final allowed = await request.answer.future;
      if (mounted) {
        setState(() {
          if (identical(_asking, request)) _asking = null;
          _approvalRecords.add((
            request: request,
            conversationId: request.conversationId,
            outcome: request.expired
                ? ApprovalOutcome.expired
                : allowed
                ? ApprovalOutcome.allowed
                : ApprovalOutcome.denied,
            text: request.expired
                ? t('已过期 · ${ask.title}', 'Expired · ${ask.title}')
                : allowed
                ? t('已允许 · ${ask.title}', 'Allowed · ${ask.title}')
                : t('没允许 · ${ask.title}', 'Denied · ${ask.title}'),
          ));
        });
      }
      return allowed;
    } finally {
      expiry.cancel();
      // Answered, expired or cancelled: the request no longer waits.
      if (noticeId != null) unawaited(ScheduleWake.cancelNotice(noticeId));
    }
  }

  /// The approval waiting in this chat, drawn at the foot of the flow.
  _InlineApproval? _asking;

  /// This turn's answered approvals, one line each; a new message clears
  /// them.
  final _approvalRecords =
      <
        ({
          Object request,
          String conversationId,
          ApprovalOutcome outcome,
          String text,
        })
      >[];

  void _toBottomSoon() => _glideToEnd();

  /// Each request keeps one slot, keyed by the request: the card while it
  /// waits, then, in the same place, the line saying how it was answered.
  /// The card crossfades into the line and the height closes with it, so
  /// the answer is seen landing where the question was.
  Widget _approvalSlot(Object request, Widget child) => KeyedSubtree(
    key: ObjectKey(request),
    child: NovaSwitcher(
      sized: true,
      style: NovaSwitch.fade,
      alignment: Alignment.topLeft,
      child: child,
    ),
  );

  List<Widget> _approvalRows() => [
    for (final record in _approvalRecords)
      if (record.conversationId == widget.conversationId)
        _approvalSlot(
          record.request,
          Padding(
            key: const ValueKey('approval.record'),
            padding: const EdgeInsets.only(bottom: 8),
            child: ApprovalRecord(outcome: record.outcome, text: record.text),
          ),
        ),
    if (_asking case final asking?
        when asking.conversationId == widget.conversationId)
      _approvalSlot(
        asking,
        Padding(
          key: const ValueKey('approval.card'),
          padding: const EdgeInsets.only(bottom: 16),
          child: NovaEnter(
            animate: true,
            child: ApprovalCard(
              key: ObjectKey(asking),
              ask: asking.ask,
              language: widget.language,
              onAllow: () {
                if (asking.answer.isCompleted) return;
                NovaHaptics.snap();
                asking.answer.complete(true);
              },
              onDeny: () {
                if (asking.answer.isCompleted) return;
                NovaHaptics.snap();
                asking.answer.complete(false);
              },
            ),
          ),
        ),
      ),
  ];

  /// How long a regenerate that repeats phone actions waits for an undo.
  static const _regenerateWindow = Duration(seconds: 3);

  /// The reply about to be regenerated, dimmed while it can be undone.
  String? _regenerating;

  bool get _clearing =>
      widget.clears?.isHidden(conversationClearKey(widget.conversationId)) ??
      false;

  bool get dictating => dictation?.busy == true;
  Future<void> cancelDictation() async => dictation?.cancel();

  /// Photos are offered only where the reply runs on this phone's model.
  bool get _imagesOffered => widget.onTaskText == null;

  Future<void> _openAttachMenu() async {
    final images = _imagesOffered;
    // A model that plainly cannot read images keeps Photos in sight, greyed
    // with the reason; an unknown one is let through as before.
    var unreadable = false;
    if (images) {
      ModelConfiguration? config;
      try {
        config = await widget.host.settings.read();
      } catch (_) {}
      // The experience service takes text only; files still go through the
      // workspace tools.
      unreadable =
          _experienceDefault ||
          await visionSupportFor(config) == VisionSupport.unsupported;
      if (!mounted) return;
    }
    final imageNote = unreadable
        ? Text(t('当前模型看不懂图片', "This model can't read images"))
        : null;
    final imageRoom = !unreadable && _draftImages.length < _maxImages;
    final fileRoom = _draftFiles.length < _maxFiles;
    final choice = await showNovaSheet<String>(
      context,
      useSafeArea: false,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (images) ...[
                ListTile(
                  key: const ValueKey('attach-camera'),
                  enabled: imageRoom,
                  leading: const Icon(LucideIcons.camera),
                  title: Text(t('拍照', 'Take photo')),
                  subtitle: imageNote,
                  onTap: () => Navigator.pop(context, 'camera'),
                ),
                ListTile(
                  key: const ValueKey('attach-photos'),
                  enabled: imageRoom,
                  leading: const Icon(LucideIcons.image),
                  title: Text(t('相册', 'Photos')),
                  subtitle:
                      imageNote ??
                      Text(
                        t(
                          '每条最多 $_maxImages 张',
                          'Up to $_maxImages per message',
                        ),
                      ),
                  onTap: () => Navigator.pop(context, 'photos'),
                ),
              ],
              ListTile(
                key: const ValueKey('attach-file'),
                enabled: fileRoom,
                leading: const Icon(LucideIcons.fileText),
                title: Text(t('文件', 'File')),
                subtitle: Text(
                  t(
                    'PDF、表格、文本，每个不超过 25 MiB',
                    'PDF, sheets or text, up to 25 MiB each',
                  ),
                ),
                onTap: () => Navigator.pop(context, 'file'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'camera':
        await _pickImages(ImageSource.camera);
      case 'photos':
        await _pickImages(ImageSource.gallery);
      case 'file':
        await _pickAttachment();
    }
  }

  /// Whether the chosen model can take photos. A clear no stops here with a
  /// way to change models; an unknown model is let through with one notice.
  Future<bool> _visionAllowed() async {
    ModelConfiguration? config;
    try {
      config = await widget.host.settings.read();
    } catch (_) {}
    final support = await visionSupportFor(config);
    if (!mounted) return false;
    if (support == VisionSupport.supported) return true;
    final model = config?.model;
    if (support == VisionSupport.unknown && model != null) {
      if (_unknownVisionShown.add(model)) {
        NovaFloatingNotice.show(
          context,
          title: t(
            '还不确定「$model」能不能看图',
            'I’m not sure “$model” can read images',
          ),
          detail: t(
            '如果回复和图片对不上，换一个支持看图的模型',
            'If the reply misses the picture, switch to a model with vision',
          ),
          tone: NovaNoticeTone.warning,
        );
      }
      return true;
    }
    final change =
        await showNovaActions(
          context,
          language: widget.language,
          title: model == null
              ? t(
                  '现在用的是体验服务，只支持文字。配置一个支持「看图」的模型后就能发图片了。',
                  'The trial service is text only. Set up a model with vision to send images.',
                )
              : t(
                  '「$model」不支持识别图片。换一个支持「看图」的模型就能发图片了。',
                  '“$model” can’t read images. Switch to a model with vision to send them.',
                ),
          actions: [
            if (widget.onChooseModel != null)
              (
                value: 'change',
                label: t('换模型', 'Change model'),
                destructive: false,
              ),
          ],
        ) ==
        'change';
    if (change && mounted) widget.onChooseModel?.call();
    return false;
  }

  Future<void> _pickImages(ImageSource source) async {
    final workspace = widget.host.tools?.registry.workspace;
    if (workspace == null || pickingAttachment) return;
    // The chat it was asked from, even if another opens during the check.
    final origin = widget.conversationId;
    if (!await _visionAllowed() ||
        !mounted ||
        widget.conversationId != origin) {
      return;
    }
    final room = _maxImages - _draftImages.length;
    if (room <= 0) return;
    setState(() => pickingAttachment = true);
    var failed = false;
    try {
      // The system picker resizes and re-encodes, which also turns HEIC into
      // JPEG; 1280 px keeps a few photos well within one request.
      const side = 1280.0, quality = 75;
      final picked = source == ImageSource.camera || room == 1
          ? [
              ?await _picker.pickImage(
                source: source,
                maxWidth: side,
                maxHeight: side,
                imageQuality: quality,
                requestFullMetadata: false,
              ),
            ]
          : await _picker.pickMultiImage(
              maxWidth: side,
              maxHeight: side,
              imageQuality: quality,
              limit: room,
              requestFullMetadata: false,
            );
      // Pictures of one message share one request: new ones get what the
      // pictures already attached leave, split evenly.
      var held = 0;
      for (final image in _draftImages) {
        try {
          held += (await workspace.documentSnapshot(
            image['path'] as String,
          )).length;
        } catch (_) {}
      }
      final adding = picked.take(room).length;
      final left = (requestImageBytes - held) ~/ (adding < 1 ? 1 : adding);
      final share = left < sendableImageBytesFor(adding)
          ? (left < 32 * 1024 ? 32 * 1024 : left)
          : sendableImageBytesFor(adding);
      for (final file in picked.take(room)) {
        try {
          final saved = await workspace.importImage(
            await sendableImage(await file.readAsBytes(), maxBytes: share),
          );
          attachmentDrafts.putIfAbsent(origin, () => []).add(saved);
        } catch (_) {
          failed = true;
        }
      }
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => pickingAttachment = false);
      _showAttachments();
    }
    if (failed && mounted) {
      NovaFloatingNotice.show(
        context,
        title: t('有图片没能读取', 'Some images couldn’t be read'),
        detail: t(
          '可以发 JPG、PNG、WebP、GIF，每张不超过 10 MiB',
          'Send JPG, PNG, WebP or GIF, up to 10 MiB each',
        ),
        tone: NovaNoticeTone.error,
      );
    }
  }

  /// Attachments are seen and sent from the text field, not the pad.
  void _showAttachments() {
    if (mounted && attachments.isNotEmpty) _mode.close();
  }

  Future<Uint8List> _loadImage(String path) {
    final workspace = widget.host.tools?.registry.workspace;
    return workspace == null
        ? Future.error(StateError('no workspace'))
        : workspace.documentSnapshot(path);
  }

  /// Puts something shared from outside the app into this conversation and
  /// sends it. While NearSide is busy it waits in the composer as a draft the
  /// user can see. Returns false, changing nothing, when the composer already
  /// holds a draft of its own.
  /// Whether [acceptShared] would take something now.
  bool get canAcceptShared =>
      mounted &&
      !pickingAttachment &&
      input.text.trim().isEmpty &&
      attachments.isEmpty;

  Future<bool> acceptShared(
    String text,
    List<Map<String, dynamic>> files,
  ) async {
    if (!canAcceptShared) return false;
    // What came from outside is shown, never hidden behind the pad.
    _mode.close();
    setState(() {
      input.text = text;
      attachments
        ..addAll(files.where((f) => f['kind'] == 'image').take(_maxImages))
        ..addAll(files.where((f) => f['kind'] != 'image').take(4));
    });
    if (!widget.host.busy &&
        !widget.voiceBusy &&
        !widget.externalTaskBusy &&
        widget.onVoiceText == null &&
        dictation?.busy != true) {
      unawaited(_send());
    }
    return true;
  }

  Future<void> _pickAttachment() async {
    final workspace = widget.host.tools?.registry.workspace;
    if (workspace == null || pickingAttachment) return;
    final origin = widget.conversationId;
    setState(() => pickingAttachment = true);
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'xlsx', 'csv', 'txt', 'md', 'json'],
      );
      if (file == null) return;
      if (file.path == null || (file.lengthSync() ?? 0) > 25 * 1024 * 1024) {
        throw const FileSystemException('Document must be at most 25 MiB');
      }
      final saved = await workspace.importDocument(File(file.path!), file.name);
      attachmentDrafts.putIfAbsent(origin, () => []).add(saved);
    } catch (_) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: t('这个文件我打不开', 'I can’t open that file'),
          detail: t(
            '可以发 PDF、XLSX、CSV、TXT、MD、JSON，每个不超过 25 MiB',
            'Send PDF, XLSX, CSV, TXT, MD or JSON, up to 25 MiB each',
          ),
          tone: NovaNoticeTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => pickingAttachment = false);
      _showAttachments();
    }
  }

  bool get canSendSharedIdea =>
      mounted &&
      widget.active &&
      widget.conversationId == ConversationStore.mainId &&
      !widget.host.busy &&
      !widget.voiceBusy &&
      !widget.externalTaskBusy &&
      widget.host.deviceHeldByOther?.call() != true &&
      widget.onVoiceText == null &&
      !pickingAttachment &&
      dictation?.busy != true;

  /// NearSide opens an empty main chat itself instead of waiting to be asked.
  void _openChat() {
    final ideas = _ideas;
    if (ideas == null || _openingChat || !canSendSharedIdea) return;
    final topics = ideas.topics(widget.language);
    if (topics.isEmpty) return;
    _openingChat = true;
    final store = widget.host.store;
    unawaited(
      store
          .writeOpening(
            NovaOpening.compose(
              topics,
              language: widget.language,
              now: DateTime.now(),
            ),
          )
          .then<void>(
            (_) {},
            onError: (Object _) {
              // The empty chat stays usable; a later visit tries again.
            },
          )
          .whenComplete(() => _openingChat = false),
    );
  }

  /// The opening can still be answered: nothing has followed it.
  bool get _openingOnly => emptyIdeaOpening(
    widget.host.store.conversation(widget.conversationId)['messages'] as List,
  );

  void _loadIdeas() {
    final ideas = _ideas;
    if (ideas != null && widget.active) unawaited(ideas.load(widget.language));
  }

  Future<void> sendSharedIdea(String text) async {
    if (!canSendSharedIdea) return;
    atBottom = true;
    await widget.host.send(
      ConversationStore.mainId,
      text,
      approve: (offer) => _approve(offer, owner: ConversationStore.mainId),
      language: widget.language,
    );
  }

  /// Sends [text] into this chat as the user, with the usual approvals; for
  /// the developer test cases.
  Future<void> sendPreset(String text) async {
    if (!mounted) return;
    void tell(String zh, String en) => NovaFloatingNotice.show(
      context,
      title: t(zh, en),
      tone: NovaNoticeTone.info,
    );
    if (widget.host.busy) {
      tell(
        '另一项任务正在处理，等它结束再试。',
        'Another task is running. Try again when it finishes.',
      );
      return;
    }
    atBottom = true;
    try {
      final chat = widget.conversationId;
      await widget.host.send(
        chat,
        text,
        approve: (offer) => _approve(offer, owner: chat),
        language: widget.language,
      );
    } catch (_) {
      if (mounted) {
        tell('这条没发出去，等一下再试试。', 'That didn’t send. Try again in a moment.');
      }
    }
  }

  String? _mentionDismissed;

  /// The "@" dropdown: the Space's other devices whose name starts with what
  /// follows "@"; a tap puts "@名字 " in the draft.
  Widget _mentionMenu(String draft) {
    final targets = widget.mentionTargets!();
    final candidates = _mentionDismissed == draft
        ? const <DelegateTarget>[]
        : mentionCandidates(draft, targets);
    return NovaPresence(
      visible: candidates.isNotEmpty,
      axisAlignment: 1,
      child: candidates.isEmpty
          ? const SizedBox.shrink()
          : _mentionList(draft, candidates),
    );
  }

  Widget _mentionList(String draft, List<DelegateTarget> candidates) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      key: const ValueKey('device-mention-menu'),
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
      child: Container(
        decoration: novaFloating(context, radius: 18),
        padding: const EdgeInsets.symmetric(vertical: 6),
        // Many devices or large text scroll inside, never past the composer.
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .4,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          t(
                            '交给这台设备去做，结果会回到这里',
                            'Hand it to this device; the result comes back here',
                          ),
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        iconSize: 16,
                        tooltip: t('关闭', 'Close'),
                        onPressed: () =>
                            setState(() => _mentionDismissed = draft),
                        icon: const Icon(LucideIcons.x),
                      ),
                    ],
                  ),
                ),
                for (final device in candidates)
                  ListTile(
                    key: ValueKey('device-mention:${device.device}'),
                    dense: true,
                    leading: Icon(
                      device.kind == 'phone'
                          ? LucideIcons.smartphone
                          : LucideIcons.laptop,
                      size: 18,
                    ),
                    title: Text(device.name),
                    subtitle: Text(
                      widget.mentionDetail?.call(device) ??
                          (device.kind == 'phone'
                              ? t('手机', 'Phone')
                              : t('电脑', 'Computer')),
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    onTap: () {
                      final next = '@${device.name} ';
                      input.value = TextEditingValue(
                        text: next,
                        selection: TextSelection.collapsed(offset: next.length),
                      );
                      _inputFocus.requestFocus();
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _send() async {
    final host = widget.host;
    if (host.busy && host.activeConversationId == widget.conversationId) {
      host.cancel();
      return;
    }
    if (pickingAttachment) return;
    final origin = widget.conversationId;
    if (dictation?.busy == true) return;
    // Only a message actually sent puts the one-time hint away.
    final hintShown = _localHintShown;
    if (widget.onVoiceText != null) {
      final text = input.text.trim();
      if (text.isNotEmpty) {
        try {
          await widget.onVoiceText!(text);
          if (hintShown) unawaited(host.store.markLocalHintSeen());
          if (mounted) {
            final kept = drafts.text(origin);
            if (kept.trim() == text) drafts.sent(origin, kept);
          }
        } catch (_) {
          if (mounted) {
            NovaFloatingNotice.show(
              context,
              title: t(
                '我还在说上一句，等我说完再发',
                'I’m still finishing my last sentence',
              ),
              tone: NovaNoticeTone.warning,
            );
          }
        }
      }
      return;
    }
    if (host.busy) {
      NovaFloatingNotice.show(
        context,
        title: t(
          '另一项任务在跑，等它结束再发',
          'Another task is running; send once it ends',
        ),
        tone: NovaNoticeTone.warning,
      );
      return;
    }
    final draft = input.text.trim();
    final files = List<Map<String, dynamic>>.of(attachments);
    if (draft.isEmpty && files.isEmpty) return;
    if (widget.holdSend?.call(origin, files.isNotEmpty) case final why?) {
      NovaFloatingNotice.show(
        context,
        title: why,
        tone: NovaNoticeTone.warning,
      );
      return;
    }
    // Cleared a moment ago: the clear goes through first. What was sent is
    // what the composer held at the tap; if the chat or the text changed
    // meanwhile (its words or its attachments), nothing goes and the composer
    // stays as it is.
    if (widget.clears?.isHidden(conversationClearKey(origin)) ?? false) {
      await widget.clears!.flush();
      if (!mounted ||
          widget.conversationId != origin ||
          input.text.trim() != draft ||
          attachments.length != files.length ||
          !attachments.every(files.contains)) {
        return;
      }
    }
    if (hintShown) unawaited(host.store.markLocalHintSeen());
    // A receipt belongs to the message that set the name.
    if (widget.onUserName != null) UserNameStore.shared.receipt.value = null;
    // "@设备 叫我小明" is a task for that device, not this phone's name.
    final mentioned =
        widget.onTaskText == null &&
        files.isEmpty &&
        widget.mentionTargets != null &&
        parseDeviceMention(
              draft,
              (widget.handOffTargets ?? widget.mentionTargets)!(),
            ) !=
            null;
    final given = widget.onUserName == null || draft.isEmpty || mentioned
        ? null
        : userNameFrom(draft, askedName: _askedName(origin));
    if (given != null) {
      try {
        await widget.onUserName!(given);
      } catch (_) {
        // Not saved; the model can still ask or save it itself.
      }
      if (!mounted) return;
    }
    await _deliver(origin, draft, files, fromComposer: true);
  }

  /// Sends [draft] with [files] to [origin]. A message that never reaches the
  /// conversation stays in the chat as a [FailedSend], never back in the
  /// composer, which may already hold the next one.
  ///
  /// False when it never left (the chat changed, or the model cannot take
  /// its photos); the caller keeps it.
  Future<bool> _deliver(
    String origin,
    String draft,
    List<Map<String, dynamic>> files, {
    bool fromComposer = false,
  }) async {
    final host = widget.host;
    // The lane of the chat it is sent from, taken before any wait.
    final sendTask = widget.onTaskText;
    final images = files.where((file) => file['kind'] == 'image').toList();
    // The model may have changed since the photos were picked.
    if (images.isNotEmpty && !await _visionAllowed()) return false;
    if (!mounted || widget.conversationId != origin) return false;
    final text = _composed(draft, files);
    atBottom = true;
    _approvalRecords.removeWhere((r) => r.conversationId == origin);
    // Cleared a moment ago: the clear goes through before this is added.
    if (widget.clears?.isHidden(conversationClearKey(origin)) ?? false) {
      await widget.clears!.flush();
      if (!mounted || widget.conversationId != origin) return false;
    }
    final before = (host.store.conversation(origin)['messages'] as List).length;
    if (fromComposer) {
      input.clear();
      _mode.sent();
      // Like the text, attachments leave the composer the moment they are
      // sent.
      attachmentDrafts[origin]?.removeWhere(files.contains);
      _settleComposer();
    }
    setState(() {});
    bool stored() => (host.store.conversation(origin)['messages'] as List)
        .skip(before)
        .any((m) => m is Map && m['role'] == 'user' && m['content'] == text);
    void failed() {
      if (!mounted) return;
      NovaHaptics.error();
      setState(
        () => _failed.add(
          _Unsent(
            conversationId: origin,
            draft: draft,
            files: files,
            at: DateTime.now(),
          )..arrive = true,
        ),
      );
    }

    try {
      final mention = widget.onMention;
      if (sendTask == null &&
          mention != null &&
          files.isEmpty &&
          await mention(origin, text)) {
        // Handed to another device; nothing for the model to answer. An
        // error left from this chat's last turn no longer stands (board
        // task-narration-1213 ③): host.send would have cleared it.
        if (host.error != null && host.errorConversationId == origin) {
          host.error = null;
          host.errorDetail = null;
          if (mounted) setState(() {});
        }
      } else if (sendTask == null) {
        await host.send(
          origin,
          text,
          approve: (offer) => _approve(offer, owner: origin),
          images: images,
          language: widget.language,
        );
      } else {
        await sendTask(text, (offer) => _approve(offer, owner: origin));
      }
    } catch (_) {
      // Stored but unanswered: the reply's own error row says so.
      if (!stored()) failed();
      return true;
    }
    if (!stored()) failed();
    return true;
  }

  /// The stored text of [draft] with its non-image [files] listed after it.
  static String _composed(String draft, List<Map<String, dynamic>> files) {
    final documents = files.where((file) => file['kind'] != 'image');
    return [
      if (draft.isNotEmpty) draft,
      if (documents.isNotEmpty)
        '$localAttachmentHeader${documents.map((file) => file['path']).join('\n')}',
    ].join('\n\n');
  }

  /// Messages that never reached their conversation, kept where they were
  /// sent until resent; leaving puts them back as drafts.
  final _failed = <_Unsent>[];

  /// Whether a resend of [unsent] is already in its conversation.
  bool _reached(_Unsent unsent) {
    final text = _composed(unsent.draft, unsent.files);
    final messages =
        widget.host.store.conversation(unsent.conversationId)['messages']
            as List;
    // Only what was added since the resend began: the same words may have
    // been sent long before.
    return messages
        .skip(unsent.from)
        .any((m) => m is Map && m['role'] == 'user' && m['content'] == text);
  }

  void _resend(_Unsent unsent) {
    if (widget.host.busy) {
      NovaFloatingNotice.show(
        context,
        title: t(
          '另一项任务在跑，等它结束再发',
          'Another task is running; send once it ends',
        ),
        tone: NovaNoticeTone.warning,
      );
      return;
    }
    if (unsent.sending) return;
    // Held as a first send would be (a task still being handed over, say).
    if (widget.holdSend?.call(unsent.conversationId, unsent.files.isNotEmpty)
        case final why?) {
      NovaFloatingNotice.show(
        context,
        title: why,
        tone: NovaNoticeTone.warning,
      );
      return;
    }
    // It stays listed while it goes, so closing the chat meanwhile still puts
    // it back as a draft; a new failure lists it afresh.
    setState(() {
      unsent.sending = true;
      unsent.from =
          (widget.host.store.conversation(unsent.conversationId)['messages']
                  as List)
              .length;
    });
    unawaited(
      _deliver(unsent.conversationId, unsent.draft, unsent.files).then((sent) {
        if (!mounted) return;
        setState(() {
          unsent.sending = false;
          if (sent) _failed.remove(unsent);
        });
      }),
    );
  }

  Future<void> _copyUnsent(_Unsent unsent) async {
    await Clipboard.setData(ClipboardData(text: unsent.draft));
    if (mounted) {
      NovaFloatingNotice.show(
        context,
        title: t('已复制', 'Copied'),
        icon: LucideIcons.copy,
      );
    }
  }

  /// This chat's unsent messages, newest first, as the message list is
  /// walked.
  List<_Unsent> _unsentHere() => [
    for (final unsent in _failed)
      if (unsent.conversationId == widget.conversationId) unsent,
  ]..sort((a, b) => b.at.compareTo(a.at));

  Widget _unsentRow(_Unsent unsent) => Padding(
    key: ObjectKey(('unsent', unsent)),
    padding: const EdgeInsets.only(bottom: 16),
    child: Align(
      alignment: Alignment.centerRight,
      child: FailedSend(
        key: ObjectKey(unsent),
        text: unsent.draft,
        attachments: [
          for (final file in unsent.files)
            (file['path'] as String? ?? '').split('/').last,
        ],
        language: widget.language,
        sending: unsent.sending,
        // Read once: a row scrolled away and back has long arrived.
        arrive: unsent.takeArrival,
        onResend: () => _resend(unsent),
        onCopy: () => unawaited(_copyUnsent(unsent)),
      ),
    ),
  );

  /// 「以后叫你小雨 · 改」 under the message that set the name: the change is
  /// done, and one tap changes or undoes it.
  Widget _nameReceipt(String name) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: Nova.cell,
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('chat.nameReceipt'),
          onTap: () => unawaited(
            editUserName(
              context,
              store: UserNameStore.shared,
              language: widget.language,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Text.rich(
              TextSpan(
                text: t('以后叫你$name · ', 'I’ll call you $name · '),
                children: [
                  TextSpan(
                    text: t('改', 'Change'),
                    style: TextStyle(
                      color: Nova.accentInk,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              style: TextStyle(color: Nova.secondary, fontSize: 12.5),
            ),
          ),
        ),
      ),
    ),
  );

  /// Whether the message just before this one is a reply asking what to
  /// call the user, so a bare 我是小雨 answers it. A question the user has
  /// already answered or talked past does not count.
  bool _askedName(String conversationId) {
    final messages =
        widget.host.store.conversation(conversationId)['messages'] as List;
    final last = messages.isEmpty ? null : messages.last;
    if (last is! Map || last['role'] != 'assistant') return false;
    return askedForUserName('${last['content'] ?? ''}');
  }

  bool _experienceCodeError(String code) => const {
    'experience_enrollment_required',
    'experience_enrollment_inactive',
    'experience_invalid_token',
  }.contains(code);

  bool _modelSetupError(String code) =>
      _experienceCodeError(code) ||
      const {
        'model_settings_required',
        'experience_paused',
        'provider_credential_missing',
        'invalid_model_settings',
        'model_http_401',
        'model_http_403',
        'experience_attachments_unsupported',
        'experience_quota_exceeded',
        'model_vision_unsupported',
        'local_model_missing',
        'local_model_unsupported',
      }.contains(code);

  /// The host's error is already the line under this chat's interrupted
  /// reply, so the bar above the input would only repeat it.
  bool _errorShownInChat(AgentCoreHost host) =>
      host.errorInTranscript &&
      host.errorConversationId == widget.conversationId;

  /// Nothing to chat with yet: no experience code and no model of one's own.
  bool _noModelError(String code) =>
      code == 'experience_enrollment_required' ||
      code == 'experience_paused' ||
      code == 'model_settings_required';

  /// [code] in words, with the real reason ([detail]: the provider's own
  /// code and message, an HTTP status or an exception's text) after it, so
  /// a failure is never only "didn't finish".
  String _error(String code, [String? detail]) {
    detail = detail?.trim();
    if (detail != null && (detail.isEmpty || detail == code)) detail = null;
    final copy = _errorCopy(code, detail);
    if (copy == null) {
      return t(
        '这次没做完：${detail ?? code}',
        'I didn’t finish this time: ${detail ?? code}',
      );
    }
    if (detail == null) return copy;
    // A tool's cause is a code: words when there are some, else nothing.
    if (RegExp(r'^[a-z][a-z0-9]*_[a-z0-9_]+$').hasMatch(detail)) {
      return hasReasonCopy(detail)
          ? '$copy ${reasonCopy(detail, language: widget.language)}'
          : copy;
    }
    return '$copy ${t('原因：', 'Reason: ')}$detail';
  }

  String? _errorCopy(String code, String? detail) => switch (code) {
    'experience_enrollment_required' => t(
      '还没有可用的模型，去设置里添加一个。',
      'No model to chat with yet. Add one in Settings.',
    ),
    'experience_paused' => t(
      '体验模型已停用，还没有可用的模型。',
      'The trial model is paused, and there is no other model yet.',
    ),
    'experience_enrollment_inactive' || 'experience_invalid_token' => t(
      '体验资格已失效，可以重新兑换或配置自己的模型。',
      'Experience access has expired. Redeem a code or set up your own model.',
    ),
    'experience_attachments_unsupported' => t(
      '体验模型看不了图片。请移除图片，或配置自己的模型。',
      'The experience model can’t read images. Remove them or set up your own model.',
    ),
    'model_vision_unsupported' => t(
      '这个模型看不了图片。换一个支持「看图」的模型再发。',
      'This model can’t read images. Switch to a model with vision and send again.',
    ),
    'images_too_large' => t(
      '这条的图片太大了，少选几张再发。',
      'These images are too large together. Send fewer at a time.',
    ),
    'experience_quota_exceeded' => t(
      '体验额度已用完。',
      'The experience quota has been exhausted.',
    ),
    'experience_request_too_large' => t(
      '文字太长，请缩短后重试。',
      'Shorten the message and try again.',
    ),
    'experience_text_busy' => t(
      '我还在回上一条，稍等一下再发。',
      'I’m still answering the last one. Send this in a moment.',
    ),
    'experience_text_upstream_unavailable' ||
    'experience_gateway_unavailable' ||
    'experience_unavailable' => t(
      '体验服务这会儿有点挤，稍等一下再发。',
      'The trial service is busy right now. Try again in a moment.',
    ),
    'experience_rate_limited' => t(
      '体验额度暂时用得差不多了，晚点再来，或者换成自己的模型服务。',
      'The trial allowance is nearly used up for now. Come back later, or switch to your own model service.',
    ),
    _ when !code.startsWith('experience_') && isQuotaFailure(code, detail) => t(
      '模型服务的账户欠费或额度用完了。去服务商那里充值，或在「设置 › 模型服务」换一个模型。',
      'The model service account is out of credit or quota. Top it up with the provider, or pick another model in Settings › Model services.',
    ),
    'provider_credential_missing' || 'invalid_model_settings' => t(
      '自配模型缺少有效密钥，请检查模型设置。',
      'Your model needs a valid key. Check the model settings.',
    ),
    'model_settings_required' => t(
      '还没有可用的模型，去设置里添加一个。',
      'No model to chat with yet. Add one in Settings.',
    ),
    'background_expired' => t(
      '系统已结束后台执行，已保存进度。回到这里可继续。',
      'iOS ended background execution. Progress was saved; continue here.',
    ),
    'process_interrupted' => t(
      '上次被系统打断了，进度已经找回来。做过的操作不会再做一遍。',
      'Last time I was interrupted. Progress is back, and nothing already done will be repeated.',
    ),
    'tool_execution_incomplete' => t(
      '这一步没有完成，展开下方步骤查看原因。',
      'This step didn’t finish. Open the steps below to see why.',
    ),
    'cancelled' => t('已停止生成', 'Response stopped'),
    'empty_response' => t(
      '模型这次没有写出文字回复。',
      'The model didn’t write a text reply this time.',
    ),
    'model_timeout' => t(
      '模型半天没回应，我先停下了。说「继续」我接着做。',
      'The model went quiet, so I stopped. Say “continue” and I’ll pick it up.',
    ),
    'model_settings_unavailable' => t(
      '暂时无法读取模型设置。',
      'Model settings are unavailable.',
    ),
    'model_response_too_large' => t(
      '生成内容超出接收上限，本次没有保存成作品。',
      'The generated content exceeded the receive limit and was not saved as an artifact.',
    ),
    'network_unavailable' || 'account_network_unavailable' => t(
      '网络暂时不可用，进度已保存。',
      'The network is unavailable. Progress was saved.',
    ),
    'kimi_code_sign_in_expired' || 'deepseek_account_expired' => t(
      '账号登录已过期。去「设置 › 模型服务 › 账号」重新登录。',
      'The account sign-in expired. Sign in again in Settings › Model services › Account.',
    ),
    'kimi_code_foreground_refresh_required' => t(
      'Kimi Code 的登录需要在打开 NearSide 时续期，打开 App 后再试。',
      'The Kimi Code sign-in renews only while NearSide is open. Open the app and try again.',
    ),
    'kimi_code_unavailable' || 'deepseek_account_unavailable' => t(
      '账号服务暂时不可用，过一会儿再试，或者换个模型。',
      'The account service isn’t available right now. Try again later, or switch models.',
    ),
    'kimi_code_plan_required' => t(
      '这个 Kimi 账号没有 Kimi Code 会员额度。开通会员后再试，或在「设置 › 模型服务」换一个模型。',
      'This Kimi account has no Kimi Code plan. Subscribe and try again, or pick another model in Settings › Model services.',
    ),
    'model_http_401' || 'model_http_403' => t(
      '模型服务不认这把钥匙。去「设置 › 模型服务」看看密钥对不对。',
      'The model service didn’t accept the key. Check it in Settings › Model services.',
    ),
    'model_http_429' => t(
      '模型服务那边有点忙，或者额度用完了。过一会儿再试，或者换个服务。',
      'The model service is busy or out of quota. Try again later, or switch services.',
    ),
    'invalid_model_response' => t(
      '模型服务回了一段我看不懂的内容，我没有照着做。',
      'The model service sent back something I couldn’t read, so I didn’t act on it.',
    ),
    'model_request_failed' => t(
      '刚才和模型服务断线了，这次没做完。说「继续」我接着来。',
      'I lost the connection to the model service before finishing. Say “continue” and I’ll pick it up.',
    ),
    'model_output_limit' => t(
      named('这次生成达到模型输出上限，请让 NearSide 分步完成。'),
      named(
        'This generation reached the model output limit. Ask NearSide to build it in steps.',
      ),
    ),
    'tool_denied' => t(
      '你拒绝了一步操作，这次就停在这里。要换种方式可以告诉我。',
      'You declined a step, so this stopped here. Tell me if you want to try another way.',
    ),
    'tool_outcome_unknown' when _lastTaskStopped => t(
      '任务停在了半路，已做的步骤都确认过；要重做请先在 App 里核对。',
      'The task stopped partway through. Dispatched steps are accounted for; check them in the app before running again.',
    ),
    'tool_outcome_unknown' => t(
      '这一步做没做成我拿不准，就没有重试。你可以看看下面的步骤。',
      'I’m not sure this step went through, so I didn’t retry it. Have a look at the steps below.',
    ),
    'tool_failed' => t(
      '这一步没有完成，展开下方步骤查看原因。',
      'This step didn’t finish. Open the steps below to see why.',
    ),
    'invalid_tool_arguments' => t(
      '任务参数不符合工具要求，这次调用没有执行。可以再说一次。',
      'The task arguments did not meet the tool requirements, so nothing was executed. You can ask again.',
    ),
    'tool_rejected' => t(
      '这一步没有执行，原因在下面的步骤里。',
      'This step was not executed. The reason is in the steps below.',
    ),
    'device_busy' => t(
      '手机正在执行另一个任务，等它结束后再试。',
      'The phone is running another task. Try again when it finishes.',
    ),
    'tool_round_limit' => t(
      '已达到本轮操作上限，可以继续对话。',
      'This turn reached its action limit. You can continue chatting.',
    ),
    'model_http_400' || 'invalid_request' => t(
      '模型服务拒绝了这次请求。',
      'The model service refused this request.',
    ),
    'model_http_404' => t(
      '模型服务找不到这个模型或地址。去「设置 › 模型服务」核对模型名和地址。',
      'The model service couldn’t find this model or address. Check them in Settings › Model services.',
    ),
    _ when RegExp(r'^model_http_5[0-9][0-9]$').hasMatch(code) => t(
      '模型服务那边出错了，过一会儿再试，或者换个模型。',
      'The model service had an error on its side. Try again later, or switch models.',
    ),
    'model_response_failed' => t(
      '模型服务中途报错，这次没做完。',
      'The model service reported an error partway through.',
    ),
    'model_stream_interrupted' => t(
      '回复传到一半断了，进度都留着。说「继续」我接着来。',
      'The reply was cut off partway. Progress is saved; say “continue” and I’ll pick it up.',
    ),
    'local_chat_failed' => t(
      '这次没做完，App 里出了意外。',
      'I didn’t finish: something unexpected went wrong in the app.',
    ),
    _ when code.startsWith('tool_') => t(
      '有一步操作没有完成（${code.substring(5)}），展开下方步骤查看原因。',
      'A step didn’t finish (${code.substring(5)}). Open the steps below to see why.',
    ),
    _ when code.startsWith('local_model_') && hasReasonCopy(code) => reasonCopy(
      code,
      language: widget.language,
    ),
    _ => null,
  };

  Future<void> _openArtifact(String pathOrId) => openArtifact(
    context,
    widget.host.tools?.registry.workspace,
    pathOrId,
    widget.language,
  );

  /// A tool result as a timeline step, plus the page or artifact it saved.
  ({ToolStep step, ReplyFile? file, String? taskId}) _toolResult(
    Map message, {
    ToolTarget? target,
  }) {
    String status = '';
    String? preview, title, previewKey, completedReadPath, taskId;
    Map? stepData;
    try {
      final result = jsonDecode(message['content'] as String) as Map;
      status = result['status'] as String? ?? receiptStatus(result['state']);
      final data = result['data'];
      // Blocked or refused calls carry their reason beside the status.
      stepData = data is Map ? data : result;
      if (message['tool_name'] == 'device_run_task') {
        final id = data is Map ? data['task_id'] : result['task_id'];
        if (id is String && id.isNotEmpty) taskId = id;
      }
      if (status == 'completed' &&
          message['tool_name'] == 'file_read' &&
          data is Map &&
          data['type'] != 'directory' &&
          data['path'] is String) {
        completedReadPath = data['path'] as String;
      }
      if (data is Map && message['tool_name'] != 'file_read') {
        if (data['artifact'] is Map) {
          final artifact = data['artifact'] as Map;
          preview = artifact['id'] as String?;
          previewKey = preview;
          title = artifact['title'] as String?;
        } else if (data['path'] is String &&
            RegExp(
              r'\.html?$',
              caseSensitive: false,
            ).hasMatch(data['path'] as String)) {
          preview = data['url'] as String? ?? data['path'] as String;
          previewKey = data['path'] as String;
          title = pathBaseName(data['path'] as String);
        }
      }
    } catch (_) {}
    final step = ToolStep(
      name: message['tool_name'] as String? ?? '',
      status: status,
      completedReadPath: completedReadPath,
      language: widget.language,
      target: target?.label,
      targetKey: target?.key,
      data: stepData,
    );
    final file =
        status != 'completed' ||
            preview == null ||
            widget.host.tools?.registry.workspace == null
        ? null
        : (
            key: previewKey!,
            target: preview,
            name: title ?? t('打开页面', 'Open page'),
          );
    return (step: step, file: file, taskId: taskId);
  }

  /// A stored `phone_call` result as a card; null for a refused or broken one,
  /// which stays a plain step.
  CallCardState? _callResult(Map message, List messages) {
    try {
      final result = jsonDecode(message['content'] as String) as Map;
      final data = result['data'];
      if (result['status'] != 'completed' || data is! Map) return null;
      return CallCardState.fromResult(
        data,
        t,
        callee: _calledParty(messages, message['tool_call_id']),
      );
    } catch (_) {
      return null;
    }
  }

  /// Who the model asked to call, for results stored without a callee.
  static String _calledParty(List messages, Object? callId) {
    for (final m in messages) {
      final calls = m is Map ? m['tool_calls'] : null;
      if (calls is! List) continue;
      for (final call in calls) {
        if (call is! Map || call['id'] != callId) continue;
        final raw = (call['function'] as Map?)?['arguments'];
        try {
          final args = raw is String ? jsonDecode(raw) : raw;
          if (args is! Map) return '';
          for (final key in ['callee', 'number']) {
            final value = args[key];
            if (value is String && value.trim().isNotEmpty) return value.trim();
          }
        } catch (_) {}
        return '';
      }
    }
    return '';
  }

  static String _calleeArgument(String arguments) {
    try {
      final callee = (jsonDecode(arguments) as Map)['callee'];
      return callee is String ? callee.trim() : '';
    } catch (_) {
      return '';
    }
  }

  bool get _lastTaskStopped {
    final messages =
        widget.host.store.conversation(widget.conversationId)['messages']
            as List;
    for (final message in messages.reversed) {
      if (message['role'] == 'user') break;
      if (message['tool_name'] != 'device_run_task') continue;
      try {
        final result = jsonDecode(message['content'] as String) as Map;
        return knownStepsStopped(
          result['data'] is Map ? result['data'] as Map : result,
        );
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  // Delegated tasks must continue through the bridge that owns their status.
  bool get _canRegenerate =>
      widget.onTaskText == null &&
      widget.host.store.conversation(widget.conversationId)['delegate_origin']
          is! String &&
      widget.active &&
      !widget.host.busy &&
      !widget.voiceBusy &&
      widget.onVoiceText == null &&
      !widget.externalTaskBusy &&
      widget.host.deviceHeldByOther?.call() != true;

  bool _latestReply(Map message) {
    final messages =
        widget.host.store.conversation(widget.conversationId)['messages']
            as List;
    final user = messages.lastIndexWhere((m) => m['role'] == 'user');
    // A message NearSide sent on its own is never the turn's reply.
    final reply = messages.lastIndexWhere(
      (m) =>
          m['role'] == 'assistant' &&
          (m['content'] as String).trim().isNotEmpty &&
          (m['tool_calls'] as List? ?? []).isEmpty &&
          !validProactiveEnvelope(m['proactive']),
    );
    return user >= 0 &&
        reply > user &&
        !validProactiveEnvelope(message['proactive']) &&
        messages[reply]['time'] == message['time'];
  }

  /// Why the latest turn could not read the weather, when connecting Weather
  /// would fix it: `weather_not_connected` or `location_off`.
  String? _weatherBlocked(List messages) {
    for (var i = messages.length - 1; i >= 0; i--) {
      final message = messages[i];
      if (message is! Map || message['role'] == 'user') return null;
      if (message['tool_name'] != 'weather_now') continue;
      try {
        final result = jsonDecode(message['content'] as String) as Map;
        final data = result['data'] is Map ? result['data'] as Map : result;
        final reason = data['reason'];
        if (data['available'] == false &&
            (reason == 'weather_not_connected' || reason == 'location_off')) {
          return reason as String;
        }
      } catch (_) {}
    }
    return null;
  }

  /// The final reply of each turn that read the weather, with where Apple
  /// Weather's legal attribution lives. WeatherKit data is shown with it.
  Map<int, Map> _weatherReplies(List messages) {
    final replies = <int, Map>{};
    Map? legal;
    int? reply;
    void close() {
      if (legal != null && reply != null) replies[reply!] = legal!;
      legal = null;
      reply = null;
    }

    for (var i = 0; i < messages.length; i++) {
      final m = messages[i];
      if (m is! Map) continue;
      if (m['role'] == 'user') {
        close();
      } else if (m['tool_name'] == 'weather_now') {
        try {
          final result = jsonDecode(m['content'] as String) as Map;
          final data = result['data'] is Map ? result['data'] as Map : result;
          if (data['available'] == true) legal = data;
        } catch (_) {}
      } else if (m['role'] == 'assistant' &&
          (m['content'] as String? ?? '').trim().isNotEmpty &&
          (m['tool_calls'] as List? ?? []).isEmpty) {
        reply = i;
      }
    }
    close();
    return replies;
  }

  Widget _weatherAttribution(Map data) {
    Uri? https(Object? value) => switch (value) {
      final String text when Uri.tryParse(text)?.scheme == 'https' => Uri.parse(
        text,
      ),
      _ => null,
    };
    final legal =
        https(data['legal_url']) ??
        Uri.parse('https://weatherkit.apple.com/legal-attribution.html');
    final mark = https(data[Nova.dark ? 'mark_dark_url' : 'mark_light_url']);
    final style = TextStyle(color: Nova.tertiary, fontSize: 12);
    // Android's forecast comes from Open-Meteo and carries no artwork.
    final fallback = data['source'] == 'Open-Meteo'
        ? 'Open-Meteo'
        : '\uF8FF Weather';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: GestureDetector(
          key: const ValueKey('chat.weather.attribution'),
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(openExternal(legal)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Apple's artwork of the mark; its name in text until it loads
              // or where it cannot.
              if (mark == null)
                Text(fallback, style: style)
              else
                Image.network(
                  mark.toString(),
                  height: 12,
                  semanticLabel: 'Apple Weather',
                  errorBuilder: (_, _, _) => Text(fallback, style: style),
                ),
              Text(' · ${t('数据来源', 'Data sources')}', style: style),
            ],
          ),
        ),
      ),
    );
  }

  /// Connects Weather, then answers the question that needed it again.
  Future<void> _connectWeather() {
    final connect = widget.onConnectWeather;
    if (connect == null) return Future.value();
    return _connectThenRetry(connect, (m) => _weatherBlocked(m) != null);
  }

  /// The connector the latest turn's `skill_read` could not load for lack
  /// of a connection, if any.
  String? _skillBlocked(List messages) {
    for (var i = messages.length - 1; i >= 0; i--) {
      final message = messages[i];
      if (message is! Map || message['role'] == 'user') return null;
      if (message['tool_name'] == 'location_now') {
        // Location is a connector of its own, with no skill in between.
        try {
          final result = jsonDecode(message['content'] as String) as Map;
          final data = result['data'] is Map ? result['data'] as Map : result;
          if (data['available'] == false &&
              (data['reason'] == 'location_not_connected' ||
                  data['reason'] == 'location_off')) {
            return 'location';
          }
        } catch (_) {}
        continue;
      }
      if (message['tool_name'] != 'skill_read') continue;
      try {
        final result = jsonDecode(message['content'] as String) as Map;
        final data = result['data'];
        if (data is Map &&
            data['reason'] == skillNeedsConnection &&
            data['connector'] is String) {
          return data['connector'] as String;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<void> _connectSkill(String connector) {
    final connect = widget.onConnectSkill;
    if (connect == null) return Future.value();
    return _connectThenRetry(
      () => connect(connector),
      (m) => _skillBlocked(m) == connector,
    );
  }

  /// Runs [connect], then answers the question that needed it again, but
  /// only if this is still the same conversation, the reply under the
  /// button is still its latest, and [stillBlocked] says it still needed
  /// the connection. The retry is a new turn, so it takes a fresh tool
  /// snapshot and sees the connector as connected.
  Future<void> _connectThenRetry(
    Future<bool> Function() connect,
    bool Function(List messages) stillBlocked,
  ) async {
    if (_connecting) return;
    // The reply under the button, fixed before the permission dialog: only
    // it is answered again, and only if it is still the latest here.
    final id = widget.conversationId;
    final messages = widget.host.store.conversation(id)['messages'] as List;
    final reply = messages.cast<Map>().lastWhere(
      (m) =>
          m['role'] == 'assistant' &&
          (m['content'] as String? ?? '').trim().isNotEmpty &&
          (m['tool_calls'] as List? ?? []).isEmpty &&
          !validProactiveEnvelope(m['proactive']),
      orElse: () => const {},
    );
    setState(() => _connecting = true);
    try {
      if (!await connect() || !mounted) return;
      if (reply.isNotEmpty &&
          id == widget.conversationId &&
          stillBlocked(
            widget.host.store.conversation(id)['messages'] as List,
          ) &&
          _latestReply(reply)) {
        await _regenerate(reply);
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Widget _skillConnect(String connector) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: CupertinoButton(
        key: ValueKey('chat.skill.connect.$connector'),
        padding: const EdgeInsetsDirectional.fromSTEB(8, 8, 14, 8),
        minimumSize: const Size(44, 44),
        color: Nova.cell,
        borderRadius: BorderRadius.circular(999),
        onPressed: _connecting
            ? null
            : () => unawaited(_connectSkill(connector)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            switch (connector) {
              'maps' => AppIconTile.maps(size: 24),
              'music' => AppIconTile.music(size: 24),
              'alarms' => AppIconTile.alarms(size: 24),
              'location' => AppIconTile.location(size: 24),
              _ => accountIcon(connector, size: 24),
            },
            const SizedBox(width: 8),
            Text(
              switch (connector) {
                'maps' => t('连接地图', 'Connect Maps'),
                'music' => t('连接音乐', 'Connect Music'),
                'alarms' => t('连接闹钟', 'Connect Alarms'),
                'location' => t('连接定位', 'Connect Location'),
                _ => t(
                  '连接 ${accountTitle(connector)}',
                  'Connect ${accountTitle(connector)}',
                ),
              },
              style: TextStyle(
                color: Nova.accent,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// Whether the newest turn did work with tools and ended in a reply: the
  /// kind of turn more thinking improves.
  static bool _taskTurnEnded(List messages) {
    if (messages.isEmpty) return false;
    final last = messages.last;
    if (last is! Map || last['role'] != 'assistant') return false;
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      if (m is! Map) continue;
      if (m['role'] == 'user') return false;
      if (m['role'] == 'tool') return true;
    }
    return false;
  }

  /// One quiet line under a finished task: where to trade speed and cost for
  /// a better result. Once per model; acting on it or closing it ends it.
  Widget _thinkingHint(String model) {
    final store = widget.host.store;
    return Padding(
      key: const ValueKey('chat.thinkingHint'),
      padding: const EdgeInsetsDirectional.fromSTEB(4, 0, 0, 12),
      child: Row(
        children: [
          Icon(LucideIcons.sparkles, size: 13, color: Nova.tertiary),
          const SizedBox(width: 6),
          // Text and Adjust share the rest of the line; the text gives way
          // (one line, ellipsis) before Adjust or the close button would.
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    t(
                      '想要更好的效果，可以把「思考」调高',
                      'For better results, turn thinking up',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Nova.secondary, fontSize: 12.5),
                  ),
                ),
                // Same size and centre line as the text, not LinkAction's
                // larger, lower-set label.
                CupertinoButton(
                  key: const ValueKey('chat.thinkingHint.adjust'),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(32, 32),
                  onPressed: () {
                    unawaited(store.markThinkingHintSeen(model));
                    widget.onTuneThinking?.call();
                  },
                  child: Text(
                    t('去调整', 'Adjust'),
                    style: TextStyle(
                      color: Nova.accent,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          CupertinoButton(
            key: const ValueKey('chat.thinkingHint.dismiss'),
            padding: const EdgeInsets.all(8),
            minimumSize: const Size(32, 32),
            onPressed: () => unawaited(store.markThinkingHintSeen(model)),
            child: Icon(LucideIcons.x, size: 14, color: Nova.tertiary),
          ),
        ],
      ),
    );
  }

  Widget _weatherConnect(String reason) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: CupertinoButton(
        key: const ValueKey('chat.weather.connect'),
        padding: const EdgeInsetsDirectional.fromSTEB(8, 8, 14, 8),
        minimumSize: const Size(44, 44),
        color: Nova.cell,
        borderRadius: BorderRadius.circular(999),
        onPressed: _connecting ? null : () => unawaited(_connectWeather()),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIconTile.weather(size: 24),
            const SizedBox(width: 8),
            Text(
              reason == 'location_off'
                  ? t('开启定位', 'Turn on location')
                  : t('连接天气', 'Connect Weather'),
              style: TextStyle(
                color: Nova.accent,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _regenerate(Map message) async {
    if (!_canRegenerate) return;
    final id = widget.conversationId;
    final messages = widget.host.store.conversation(id)['messages'] as List;
    final user = messages.lastIndexWhere((m) => m['role'] == 'user');
    final pendingDeviceCalls = <String>{};
    for (final m in messages.skip(user + 1)) {
      for (final call in m['tool_calls'] as List? ?? []) {
        if (call['function']?['name'] == 'device_run_task') {
          pendingDeviceCalls.add(call['id'] as String);
        }
      }
    }
    var device = false;
    for (final m in messages.skip(user + 1)) {
      if (m['tool_name'] != 'device_run_task') continue;
      pendingDeviceCalls.remove(m['tool_call_id']);
      device = true;
      try {
        final result = jsonDecode(m['content'] as String) as Map;
        final data = result['data'] is Map ? result['data'] as Map : result;
        if (result['status'] == 'failed' &&
            (data['effects'] == 'none' ||
                (data['dispatched_actions'] == 0 &&
                    data['unresolved_actions'] == 0 &&
                    data['action_in_flight'] == false))) {
          device = false;
          continue;
        }
      } catch (_) {}
      break;
    }
    // Phone actions cannot be taken back once done, so the undo comes
    // before they start: three seconds, the old reply dimmed meanwhile.
    if (device || pendingDeviceCalls.isNotEmpty) {
      // One waiting regenerate at a time: a second tap would slip past the
      // undo of the first.
      if (_regenerating != null) return;
      final time = message['time'] as String;
      final cancelled = Completer<bool>();
      setState(() => _regenerating = time);
      NovaFloatingNotice.show(
        context,
        title: t('马上重新生成', 'Regenerating in a moment'),
        detail: t('会再操作一次手机', 'It will use your phone again'),
        icon: LucideIcons.refreshCw,
        actionLabel: t('撤销', 'Undo'),
        onAction: () {
          if (!cancelled.isCompleted) cancelled.complete(true);
        },
        duration: _regenerateWindow,
      );
      final undone = await Future.any([
        cancelled.future,
        Future.delayed(_regenerateWindow, () => false),
      ]);
      if (mounted && _regenerating == time) {
        setState(() => _regenerating = null);
      }
      if (undone) return;
    }
    if (!mounted ||
        id != widget.conversationId ||
        _clearing ||
        !_canRegenerate ||
        !_latestReply(message)) {
      return;
    }
    await widget.host.regenerate(
      id,
      message['time'] as String,
      approve: (offer) => _approve(offer, owner: id),
      language: widget.language,
    );
  }

  // One action row per turn, keyed by the time of the turn's last finished
  // assistant text. A late delegate result joins the turn that dispatched it.
  Map<String, _TurnActions> _turnActions(List messages, bool runningHere) {
    final turns = <List<Map>>[[]];
    final delegateTurns = <Object, int>{};
    for (final m in messages.cast<Map>()) {
      if (m['role'] == 'user') {
        turns.add([]);
        continue;
      }
      var turn = turns.length - 1;
      final delegate = m['delegate_id'];
      if (delegate != null && widget.showProcess) {
        if (m['delegate_status'] == 'dispatched') {
          delegateTurns.putIfAbsent(delegate, () => turn);
        } else {
          turn = delegateTurns[delegate] ?? turn;
        }
      }
      // A message NearSide sent on its own is not part of a turn: holding it
      // copies its own text and offers no regenerate.
      if (m['role'] == 'assistant' &&
          m['time'] is String &&
          m['nova_welcome'] != true &&
          !validProactiveEnvelope(m['proactive']) &&
          (m['content'] as String? ?? '').trim().isNotEmpty &&
          (m['tool_calls'] as List? ?? []).isEmpty) {
        turns[turn].add(m);
      }
    }
    final latest = turns.length - 1;
    return {
      for (var i = 0; i < turns.length; i++)
        if (turns[i].isNotEmpty && !(i == latest && runningHere))
          turns[i].last['time'] as String: _TurnActions(
            copy: widget.showProcess
                ? turns[i].map((m) => m['content'] as String).join('\n\n')
                : turns[i].last['content'] as String,
            regenerate:
                widget.onTaskText == null &&
                i == latest &&
                turns[i].last['delegate_context'] == null &&
                _latestReply(turns[i].last),
          ),
    };
  }

  /// The composer's leading key: files and images. It is always there,
  /// where the thumb starts; while it cannot be used it is faint, and a tap
  /// says why and, where there is one, offers the way out.
  Widget _attachKey() {
    final host = widget.host;
    // Only where this platform keeps no workspace (desktop, web): there
    // is nothing to turn on, so the notice carries no button.
    final blocked = host.tools?.registry.workspace == null
        ? _AttachBlock.noWorkspace
        // Text typed during a call goes to the call, which carries no files.
        : widget.onVoiceText != null
        ? _AttachBlock.inCall
        : null;
    final full =
        _draftFiles.length >= _maxFiles &&
        (!_imagesOffered || _draftImages.length >= _maxImages);
    final motion = NovaMotion.of(context);
    // Picked while NearSide replies, they wait in the composer like shared files
    // do and go with the next message.
    final VoidCallback? onPressed = blocked != null
        ? () => _explainAttach(blocked)
        : pickingAttachment || full
        ? null
        : _openAttachMenu;
    return DictationCollapse(
      collapsed: _mode.holding,
      // The button's own semantics are replaced (no long-press tooltip), so
      // this node carries the same tap and enabled state.
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        onTap: onPressed,
        label: blocked == _AttachBlock.inCall
            ? t('通话中暂不支持附件', 'Attachments are unavailable during a call')
            : t('添加图片或文件', 'Add images or files'),
        excludeSemantics: true,
        child: AnimatedOpacity(
          opacity: blocked == null ? 1 : 0.38,
          duration: motion.reduced ? Duration.zero : NovaMotion.quick,
          curve: NovaMotion.standard,
          child: IconButton(
            key: ValueKey(switch (blocked) {
              _AttachBlock.noWorkspace => 'attach-no-workspace',
              _AttachBlock.inCall => 'attach-in-call',
              null => 'attach-menu',
            }),
            onPressed: onPressed,
            color: Nova.secondary,
            icon: const Icon(LucideIcons.plus, size: 22),
          ),
        ),
      ),
    );
  }

  void _explainAttach(_AttachBlock why) {
    switch (why) {
      case _AttachBlock.noWorkspace:
        NovaFloatingNotice.show(
          context,
          title: t('还没有地方存文件', 'Nowhere to keep files yet'),
          detail: t('打开后就能发图片和文件。', 'Turn it on to send images and files.'),
          tone: NovaNoticeTone.info,
        );
      case _AttachBlock.inCall:
        NovaFloatingNotice.show(
          context,
          title: t(
            '通话中暂不支持附件，挂断后可上传。',
            'Attachments are unavailable during a call. Hang up to attach files.',
          ),
          tone: NovaNoticeTone.warning,
        );
    }
  }

  /// Once, while the on-device model answers: it runs on this phone, keeps
  /// the chat here, and a cloud model does the rest. It floats over the
  /// composer and leaves on either key or the first message sent.
  Widget _localHint() {
    final store = widget.host.store;
    return Padding(
      key: const ValueKey('chat.localHint'),
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: DecoratedBox(
        decoration: novaFloating(context, radius: 20),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: Nova.wash,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  LucideIcons.smartphone,
                  size: 15,
                  color: Nova.accentInk,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t('对话就在这台手机上运行', 'This chat runs on this phone'),
                      style: TextStyle(
                        color: Nova.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      t(
                        '聊天内容不出设备。查资料、记日程这类事，换成云端模型就能做。',
                        'What you say stays on the device. To look things up or add to your calendar, switch to a cloud model.',
                      ),
                      style: TextStyle(
                        color: Nova.secondary,
                        fontSize: 13.5,
                        height: 1.45,
                      ),
                    ),
                    Row(
                      children: [
                        LinkAction(
                          t('换成云端', 'Use cloud'),
                          key: const ValueKey('chat.localHint.cloud'),
                          onPressed: () => unawaited(_switchToCloud()),
                        ),
                        LinkAction(
                          t('知道了', 'Got it'),
                          key: const ValueKey('chat.localHint.dismiss'),
                          muted: true,
                          onPressed: () => unawaited(store.markLocalHintSeen()),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Back to the cloud model used before the on-device one; with none to go
  /// back to, the conversation model page.
  Future<void> _switchToCloud() async {
    // Captured first: the panel may show another conversation or Space by the
    // time a write returns.
    final host = widget.host, id = widget.conversationId;
    bool same() =>
        mounted && identical(widget.host, host) && widget.conversationId == id;
    await host.store.markLocalHintSeen();
    if (!same()) return;
    final switched = await host.settings.useLastCloud();
    if (!switched && same()) widget.onChooseModel?.call();
  }

  /// [steps] is the run that led to this reply; it goes on top of the reply
  /// card.
  /// The reply that arrived in the turn now running or just finished: it
  /// rises in once instead of replacing the typing bubble in a cut.
  int? _enterFrom;
  bool _wasRunning = false;
  Map? _entering;
  int? _enteringAt;
  // Positions of replies that have risen in already. Store writes copy the
  // messages, so identity cannot tell; the position in this conversation
  // can. A row scrolled away and back asks again and is told no.
  final _arrived = <int>{};

  /// The reply the streamed draft just became (process view): a long one
  /// folds from its full height, once ([_settled], by message time).
  Map? _settling;
  final _settled = <String>{};

  /// Step groups drawn running in the last build, by key.
  final _liveGroups = <String>{};

  /// Each tool call's arguments by call id, from the assistant envelopes.
  static Map<String, Map> _toolCallArguments(List messages) {
    final out = <String, Map>{};
    for (final message in messages) {
      final calls = message is Map ? message['tool_calls'] : null;
      if (calls is! List) continue;
      for (final call in calls) {
        if (call is! Map || call['id'] is! String) continue;
        final raw = (call['function'] as Map?)?['arguments'];
        try {
          final args = raw is String ? jsonDecode(raw) : raw;
          if (args is Map) out[call['id'] as String] = args;
        } catch (_) {}
      }
    }
    return out;
  }

  /// The card under a reply for a reminder its turn set: `life_create`
  /// with `remind_at`, or on the iPhone `reminders_save` creating one in
  /// the Reminders app, that completed.
  Widget? _reminderCard(Map message, Map? arguments) {
    if (message['tool_name'] == 'reminders_save' && arguments != null) {
      return _systemReminderCard(message, arguments);
    }
    if (message['tool_name'] == 'alarms_create' && arguments != null) {
      return _alarmCard(message, arguments);
    }
    if (message['tool_name'] != 'life_create' || arguments == null) return null;
    final at = arguments['remind_at'], title = arguments['title'];
    // "" is how strict function calling leaves a field out (the call
    // created no reminder), and only a todo carries one.
    if (at is! String || at.isEmpty || title is! String) return null;
    if ((arguments['kind'] ?? 'todo') != 'todo') return null;
    final registry = widget.host.tools?.registry;
    if (registry == null) return null;
    try {
      final result = jsonDecode(message['content'] as String) as Map;
      final data = result['data'] is Map ? result['data'] as Map : result;
      final id = data['id'];
      if (id is! String || (result['status'] ?? 'completed') != 'completed') {
        return null;
      }
      return ReminderCard(
        key: ValueKey('reminder:$id'),
        todoId: id,
        title: title,
        remindAt: at,
        snapshot: registry.snapshot,
        mutate: registry.mutate,
        language: widget.language,
      );
    } catch (_) {
      return null;
    }
  }

  /// The card under a reply for Maps its turn opened (`maps_open` that
  /// handed over): the place or route, opening it again. Left out when the
  /// reply already links the same place, which shows its own card.
  Widget? _mapsOpenCard(Map message, Map? arguments, String reply) {
    if (message['tool_name'] != 'maps_open') return null;
    try {
      final result = jsonDecode(message['content'] as String) as Map;
      final data = result['data'] is Map ? result['data'] as Map : result;
      if (data['status'] != 'handoff_requested') return null;
    } catch (_) {
      return null;
    }
    final link = mapsOpenLink(arguments);
    final place = link?.place;
    if (link == null || place == null) return null;
    for (final other in appLinks(reply)) {
      final at = other.place;
      if (at?.lat != null &&
          (at!.lat! - place.lat!).abs() < .0005 &&
          (at.lng! - place.lng!).abs() < .0005) {
        return null;
      }
    }
    return _replyWide(
      Padding(
        key: ValueKey('maps-open:${message['tool_call_id']}'),
        padding: const EdgeInsets.only(top: 8),
        child: AppLinkCard(link),
      ),
    );
  }

  /// The card under a reply for a goal its turn set up (`life_create` with
  /// `kind: goal` that completed): the goal as the Goals tab shows it, read
  /// live, opening its detail there. Gone once the goal is.
  Widget? _goalCard(Map message, Map? arguments) {
    if (message['tool_name'] != 'life_create' ||
        arguments == null ||
        arguments['kind'] != 'goal') {
      return null;
    }
    final registry = widget.host.tools?.registry;
    if (registry == null) return null;
    try {
      final result = jsonDecode(message['content'] as String) as Map;
      final data = result['data'] is Map ? result['data'] as Map : result;
      final id = data['id'];
      if (id is! String || (result['status'] ?? 'completed') != 'completed') {
        return null;
      }
      final goal = lifeRow(registry.snapshot(), id);
      if (goal == null || goal['status'] == 'archived') return null;
      final title = '${goal['title'] ?? arguments['title'] ?? ''}';
      final status = goal['status'] as String? ?? 'active';
      final progress = goal['progress'] as Map?;
      final total = progress?['total'] as num? ?? 0;
      final done = progress?['done'] as num? ?? 0;
      final line = switch (status) {
        'paused' => t('已暂停', 'Paused'),
        'completed' => t('已完成', 'Completed'),
        _ when total > 0 => t(
          '已加到目标 · 完成 $done / $total 步',
          'Added to goals · $done of $total steps done',
        ),
        _ => t('已加到目标，点开规划下一步', 'Added to goals. Tap to plan a step'),
      };
      final open = widget.onOpenGoal;
      return _replyWide(
        GoalCard(
          key: ValueKey('chat-goal:$id'),
          emoji: goalEmoji(title),
          title: title,
          line: line,
          quiet: status != 'active',
          surface: Nova.cell,
          margin: const EdgeInsets.only(top: 8),
          onTap: open == null ? null : () => open(id),
          trailing: open == null
              ? null
              : ExcludeSemantics(
                  child: SizedBox.square(
                    dimension: 36,
                    child: Icon(
                      LucideIcons.chevronRight,
                      size: 18,
                      color: Nova.tertiary,
                    ),
                  ),
                ),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  /// The narrowest a link card gets under a short reply.
  static const _linkCardMinWidth = 260.0;

  /// [card] under a reply, no wider than a reply bubble may be.
  static Widget _replyWide(Widget card) => LayoutBuilder(
    key: card.key == null ? null : ValueKey(('reply-wide', card.key)),
    builder: (context, constraints) => !constraints.hasBoundedWidth
        ? card
        : Align(
            alignment: AlignmentDirectional.centerStart,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth * replyWidthShare,
              ),
              child: card,
            ),
          ),
  );

  /// A completed `alarms_create`: the alarm, followed live in [AlarmBook].
  Widget? _alarmCard(Map message, Map arguments) {
    try {
      final result = jsonDecode(message['content'] as String) as Map;
      final data = result['data'] is Map ? result['data'] as Map : result;
      final status = data['status'] ?? result['status'];
      final id = data['alarm_id'];
      final fire = DateTime.tryParse(
        '${data['fire_date'] ?? arguments['fire_date']}',
      );
      final title = arguments['title'];
      if (status != 'completed' && status != 'already_done') return null;
      if (id is! String || fire == null || title is! String) return null;
      return _replyWide(
        AlarmChatCard(
          key: ValueKey('alarm:$id'),
          alarmId: id,
          title: title,
          fire: fire.toLocal(),
          language: widget.language,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Widget? _systemReminderCard(Map message, Map arguments) {
    if (arguments['op'] != 'create') return null;
    try {
      final result = jsonDecode(message['content'] as String) as Map;
      final data = result['data'];
      final reminder = data is Map ? data['reminder'] : null;
      if (result['status'] != 'completed' || reminder is! Map) return null;
      final id = reminder['id'], title = reminder['title'];
      if (id is! String || title is! String) return null;
      final due = reminder['due'];
      return SystemReminderCard(
        key: ValueKey('system_reminder:$id'),
        title: title,
        due: due is String && due.isNotEmpty
            ? DateTime.tryParse(due)?.toLocal()
            : null,
        language: widget.language,
      );
    } catch (_) {
      return null;
    }
  }

  Widget _message(Map message, {Widget? steps, List<Widget> after = const []}) {
    final dimmed =
        _regenerating != null &&
        message['role'] == 'assistant' &&
        message['time'] == _regenerating;
    final view = NovaEnter(
      claim: identical(message, _entering)
          ? () => _arrived.add(_enteringAt!)
          : null,
      child: AnimatedOpacity(
        opacity: dimmed ? .45 : 1,
        duration: NovaMotion.quick,
        child: _messageView(message, steps: steps, after: after),
      ),
    );
    return _revealId != null && message['id'] == _revealId
        ? KeyedSubtree(key: _revealKey, child: view)
        : view;
  }

  /// The message [revealMessage] is bringing on screen, and its row.
  String? _revealId;
  final _revealKey = GlobalKey();
  int? _revealAt;
  int _revealRows = 0;

  /// Scrolls to message [id] of this conversation. The list builds only what
  /// is near the screen: a row not built yet is first approached by its
  /// place in the list, then tried again on the next frame. False when it
  /// could not be shown.
  Future<bool> revealMessage(String id) async {
    final messages =
        widget.host.store.conversations
                .where((c) => c['id'] == widget.conversationId)
                .firstOrNull?['messages']
            as List? ??
        const [];
    if (!messages.any((m) => m is Map && m['id'] == id)) return false;
    atBottom = false;
    setState(() => _revealId = id);
    for (var attempt = 0; attempt < 5; attempt++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !scroll.hasClients) return false;
      final target = _revealKey.currentContext?.findRenderObject();
      if (target != null) {
        await scroll.position.ensureVisible(
          target,
          alignment: 0.1,
          duration: NovaMotion.of(context).reduced
              ? Duration.zero
              : NovaMotion.base,
          curve: NovaMotion.standard,
        );
        return true;
      }
      // The view hides it (an earlier step of a turn, say).
      final at = _revealAt;
      if (at == null) return false;
      final position = scroll.position;
      position.jumpTo(
        position.maxScrollExtent * at / (_revealRows > 1 ? _revealRows - 1 : 1),
      );
    }
    return false;
  }

  Widget _messageView(
    Map message, {
    Widget? steps,
    List<Widget> after = const [],
  }) {
    final reasoning =
        widget.showProcess &&
            message['role'] == 'assistant' &&
            message['reasoning_content'] is String
        ? (message['reasoning_content'] as String).trim()
        : '';
    final rawText = message['content'] as String;
    final text =
        message['role'] == 'user' &&
            widget.host.store.conversation(
                  widget.conversationId,
                )['delegate_origin']
                is String
        ? delegateRequestLabel(rawText)
        : rawText;
    final user = message['role'] == 'user';
    final photos = user
        ? [for (final image in storedImages(message)) image['path'] as String]
        : const <String>[];
    // What the user sees of their own message: the model's markers for
    // attached files and shared text become cards.
    final parts = user
        ? splitUserMessage(text)
        : (text: text, files: const <String>[], quote: '');
    if (text.isEmpty &&
        reasoning.isEmpty &&
        photos.isEmpty &&
        message['interrupted'] != true) {
      return const SizedBox.shrink();
    }
    final process =
        !user &&
        message['interrupted'] != true &&
        (text.isEmpty ||
            message['tool_calls'] is List &&
                (message['tool_calls'] as List).isNotEmpty);
    // Stored, finished text messages only: the streaming draft and the pending
    // user text carry no timestamp, and tool-call envelopes are process steps.
    final actions = user || process || text.isEmpty
        ? null
        : _actions[message['time']];
    final copyText = user
        ? (message['time'] is String
              ? text.split(localAttachmentHeader).first.trimRight()
              : '')
        : actions?.copy ?? (process || message['time'] is! String ? '' : text);
    final regenerate =
        actions?.regenerate == true && _canRegenerate && _regenerating == null;
    // A finished reply can be read aloud from its menu (board read-aloud-1212
    // A); the one being read wears a ring and a stop pill.
    final time = message['time'];
    // Only the reply held, not the whole turn 「复制」 takes (12-12).
    final readable = !user && !process && time is String && text.isNotEmpty;
    final reading = readable && _readingId == time;
    final shown = parts.text;
    // A message NearSide sent on its own says where it came from.
    final envelope = !user && validProactiveEnvelope(message['proactive'])
        ? message['proactive'] as Map
        : null;
    final bubble = _messageBody(
      message,
      shown,
      reasoning,
      user,
      quote: parts.quote,
      steps: steps,
      after: after,
      // Long replies fold once finished: a streaming draft (no time yet)
      // and process steps stay whole.
      fold: !user && !process && message['time'] is String,
      reading: reading,
    );
    final body = photos.isEmpty && parts.files.isEmpty
        ? bubble
        : Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (photos.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: MessageImages(
                    paths: photos,
                    load: _loadImage,
                    language: widget.language,
                  ),
                ),
              if (photos.isNotEmpty && parts.files.isNotEmpty)
                const SizedBox(height: 6),
              if (parts.files.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: MessageFiles(
                    paths: parts.files,
                    onOpen: (path) => unawaited(_openArtifact(path)),
                    language: widget.language,
                  ),
                ),
              if (shown.isNotEmpty ||
                  parts.quote.isNotEmpty ||
                  message['interrupted'] == true) ...[
                const SizedBox(height: 6),
                bubble,
              ],
            ],
          );
    // Always a column, so the reply below keeps its state (an open thought,
    // a table's scroll) when the pill comes and goes.
    final shownBody = !readable
        ? body
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              body,
              if (reading) ...[
                const SizedBox(height: 6),
                ReadingPill(
                  language: widget.language,
                  onStop: () => _stopReading(time),
                ),
              ],
            ],
          );
    final sourced = envelope == null || !widget.proactiveSource
        ? shownBody
        : _proactive(message, envelope, shownBody);
    final id = message['id'];
    final feedback = message['feedback'];
    final onDelete = _onDelete(message);
    return Padding(
      // A message of the same group follows closer, like a process step.
      padding: EdgeInsets.only(
        bottom: process || _groupedWithNext.contains(message) ? 8 : 16,
      ),
      // No row of keys under each message: holding it offers copy,
      // regenerate on the latest reply and, on a proactive message, whether
      // it helped.
      child: copyText.isEmpty && onDelete == null
          ? sourced
          : MessageHold(
              key: ValueKey('message:${message['time']}:${message['role']}'),
              copy: copyText,
              language: widget.language,
              onRegenerate: regenerate
                  ? () => unawaited(_regenerate(message))
                  : null,
              feedback: feedback == 'like' || feedback == 'dislike'
                  ? feedback as String
                  : null,
              onFeedback:
                  envelope != null &&
                      id is String &&
                      !(envelope['kind'] == 'task_progress' &&
                          envelope['urgency'] == 'low')
                  ? (value) => _setFeedback(id, value)
                  : null,
              onDelete: onDelete,
              onReadAloud: readable && widget.speech != null
                  ? reading
                        ? () => _stopReading(time)
                        : () => _readMessage(time, text)
                  : null,
              readingAloud: reading,
              child: sourced,
            ),
    );
  }

  /// Proactive messages whose feedback is being written, by id.
  final _feedbackWriting = <String>{};

  /// Deletes of messages from this chat, each undoable for a while.
  final _deletes = PendingDelete();

  /// The message ids each [_deletes] key hides while it is pending: once
  /// written the store hides them, once undone nothing does.
  final _deleting = <String, List<String>>{};

  void _deletesChanged() =>
      _deleting.removeWhere((key, _) => !_deletes.isHidden(key));

  /// Deletes [message] from the chat, while no reply is being written.
  VoidCallback? _onDelete(Map message) {
    final id = message['id'];
    final host = widget.host;
    if (id is! String ||
        host.busy && host.activeConversationId == widget.conversationId) {
      return null;
    }
    return () {
      // A reply deleted while read aloud takes its pill with it: stop too.
      final time = message['time'];
      if (time is String) _stopReading(time);
      _hide(id);
    };
  }

  void _hide(String id) {
    final store = widget.host.store;
    final conversationId = widget.conversationId;
    final stored = (store.conversation(conversationId)['messages'] as List)
        .cast<Map>();
    final ids = [id, ...hiddenWithReply(stored, id)];
    final key = 'message:$conversationId:$id';
    _deleting[key] = ids;
    _deletes.deleteWithUndo(
      context,
      key: key,
      commit: () => store.hideMessage(conversationId, ids),
      title: t('已删除这条消息', 'Message deleted'),
      // Named as the user calls the assistant: NearSide, not NearSide, in Chinese.
      detail: named(
        t(
          '只是不再显示，NearSide 仍记得',
          'Only hidden here; NearSide still remembers it',
        ),
        assistantNameIn(activeAssistantName, widget.language),
      ),
      language: widget.language,
      // Once written the store hides them: the pending delete lets go.
      reveal: true,
    );
  }

  void _setFeedback(String id, String? value) {
    // One write per message at a time: a choice made while it runs is
    // dropped.
    if (!_feedbackWriting.add(id)) return;
    unawaited(
      widget.host.store
          .setFeedback(widget.conversationId, id, value)
          // A failed write keeps the stored choice.
          .catchError((Object _) {})
          .whenComplete(() => _feedbackWriting.remove(id)),
    );
  }

  /// Messages drawn right above one of the same proactive group, in the
  /// build under way.
  /// The banner over a delegated task's messages in the chat it came from:
  /// its name and how it stands, the whole row opening the task. Like a
  /// proactive message's source line, a little louder.
  Widget _taskBanner(Map message, String context, Map runStatus, String key) {
    final row = widget.host.store.conversations
        .where((row) => row['id'] == context)
        .firstOrNull;
    final request = message['request'];
    final title =
        row?['title'] as String? ??
        (request is String ? delegateRequestLabel(request) : null) ??
        t('任务', 'Task');
    // The run this banner stands over: the task's own status while it is
    // the task's latest run, else how this chat last saw that run.
    final status = row != null && row['delegate_id'] == message['delegate_id']
        ? row['delegate_status']
        : runStatus[message['delegate_id']] ?? message['delegate_status'];
    final (label, ink, wash) = switch (status) {
      'dispatched' => (t('进行中', 'Running'), Nova.accentInk, Nova.wash),
      'returned' => (t('完成', 'Done'), Nova.ok, Nova.ok.withValues(alpha: .12)),
      'cancelled' => (t('已停止', 'Stopped'), Nova.tertiary, Nova.inset),
      _ => (
        t('没做成', 'Didn’t finish'),
        Nova.amber,
        Nova.star.withValues(alpha: .14),
      ),
    };
    void open() => widget.onOpenTask!(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Semantics(
        key: ValueKey(key),
        container: true,
        button: true,
        label: t('任务：$title，$label', 'Task: $title, $label'),
        excludeSemantics: true,
        onTap: open,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: open,
          child: Container(
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: Nova.sheetCell.withValues(alpha: .75),
              border: Border.all(color: Nova.separator),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(LucideIcons.listChecks, size: 14, color: Nova.tertiary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Nova.text,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: wash,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(color: ink, fontSize: 11),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(LucideIcons.chevronRight, size: 14, color: Nova.tertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  final _groupedWithNext = Set<Map>.identity();

  static bool _sameGroup(Map above, Map? below) {
    if (below == null ||
        above['role'] != 'assistant' ||
        below['role'] != 'assistant' ||
        !validProactiveEnvelope(above['proactive']) ||
        !validProactiveEnvelope(below['proactive'])) {
      return false;
    }
    final group = (above['proactive'] as Map)['group'];
    return group is String && group == (below['proactive'] as Map)['group'];
  }

  /// Whether [message] is one a scheduled task sent.
  static bool _scheduled(Map message) {
    final envelope = message['proactive'];
    return validProactiveEnvelope(envelope) &&
        (envelope as Map)['source']['type'] == 'schedule';
  }

  /// [LocalChatPanel.scheduleIds] for the build under way.
  Set<String>? _scheduleIds;

  Widget _proactive(Map message, Map envelope, Widget body) {
    final source = envelope['source'] as Map;
    final id = source['id'] as String;
    final open = widget.onOpenSchedule;
    // One line of source only: the message itself says why now.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ProactiveSource(
          envelope: envelope,
          language: widget.language,
          onOpen:
              source['type'] == 'schedule' &&
                  open != null &&
                  (_scheduleIds ??= widget.scheduleIds?.call() ?? const {})
                      .contains(id)
              ? () {
                  // Deleted since this was drawn: nothing to open.
                  if (widget.scheduleIds?.call().contains(id) == true) {
                    open(id);
                  } else {
                    setState(() {});
                  }
                }
              : null,
        ),
        body,
      ],
    );
  }

  /// Both sides of the conversation read at the same size and rhythm.
  static const _chatWords = TextStyle(
    fontSize: 16,
    height: 1.6,
    letterSpacing: 0,
  );

  Widget _messageBody(
    Map message,
    String text,
    String reasoning,
    bool user, {
    String quote = '',
    Widget? steps,
    List<Widget> after = const [],
    bool fold = false,
    bool reading = false,
  }) {
    final opening = message['nova_welcome'] == true
        ? NovaOpening.from(message)
        : null;
    final words = text.isEmpty
        ? null
        : user
        // Balanced like a reply: no line ends on one lonely character.
        ? TightUserText(text, style: _chatWords)
        : opening != null
        ? NovaOpeningMessage(
            opening: opening,
            language: widget.language,
            onSend: canSendSharedIdea && _openingOnly
                ? (text) => unawaited(sendSharedIdea(text))
                : null,
            onNext: () => unawaited(
              widget.host.store
                  .setOpeningIndex(opening.next.index)
                  // A failed write keeps the topic.
                  .catchError((Object _) => false),
            ),
          )
        : DefaultTextStyle.merge(
            style: _chatWords,
            child: AssistantText(
              text,
              onArtifactLink: _openArtifact,
              showFileLinks: false,
              showAppLinks: false,
            ),
          );
    final extras = <Widget>[
      // Links that open another app, and Tencent Docs files, as cards
      // under the reply, in the order the reply first mentions them.
      if (!user) ..._linkCards(text),
      if (quote.isNotEmpty)
        Padding(
          padding: EdgeInsets.only(top: text.isEmpty ? 0 : 10),
          child: SharedQuote(text: quote, language: widget.language),
        ),
      if (user &&
          (message['voice_transcript_final'] == false ||
              message['voice_input_origin_verified'] == false))
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            t('转写未确认', 'Transcript unconfirmed'),
            style: TextStyle(color: Nova.secondary, fontSize: 12),
          ),
        ),
    ];
    if (user) {
      final bubble = Container(
        constraints: const BoxConstraints(maxWidth: 300),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: novaUserBubble(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [?words, ...extras],
        ),
      );
      final tag = message['tag'];
      final emoji = tag is String ? messageTagEmoji[tag] : null;
      return Align(
        alignment: Alignment.centerRight,
        child: emoji == null
            ? bubble
            : Padding(
                // Room for the badge hanging off the bubble's corner.
                padding: const EdgeInsets.only(left: 14, bottom: 12),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    bubble,
                    Positioned(
                      left: -14,
                      bottom: -12,
                      child: _tagBadge(tag as String, emoji),
                    ),
                  ],
                ),
              ),
      );
    }
    final thinking = reasoning.isEmpty
        ? null
        : ThinkingBlock(
            key: ValueKey('thinking:${message['time']}'),
            text: reasoning,
            language: widget.language,
          );
    // One card per reply: how it got there sits just above it as pills.
    final inCard = words != null && opening == null;
    final header = !inCard || (steps == null && thinking == null)
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [?steps, ?thinking],
          );
    // The fold's key sits in the card: it measures as a last line, so a
    // card hugging short lines still holds it.
    final shownWords = withoutAppLinks(text);
    Widget card(Widget words, [String? more]) => ReplyBubble(
      header: header,
      // Measured as shown: the links that became cards are not in the words.
      measure: more == null ? shownWords : '$shownWords\n\n$more',
      // A draft still arriving has no time yet.
      streaming: message['time'] is! String,
      style: _chatWords,
      reading: reading,
      child: words,
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!inCard) ?steps,
          if (!inCard && thinking != null)
            Padding(
              padding: EdgeInsets.only(bottom: text.isEmpty ? 0 : 6),
              child: thinking,
            ),
          // The opening draws its own bubbles.
          if (words != null)
            opening != null
                ? words
                : fold
                ? ProactiveFold(
                    onOpen: () => unawaited(
                      showMessageReader(
                        context,
                        language: widget.language,
                        child: words,
                      ),
                    ),
                    style: _chatWords,
                    language: widget.language,
                    card: card,
                    settle:
                        identical(message, _settling) &&
                            message['time'] is String
                        ? () => _settled.add(message['time'] as String)
                        : null,
                    child: words,
                  )
                : card(words),
          ...after,
          ...extras,
          if (message['interrupted'] == true)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                message['error'] is String
                    ? _error(
                        message['error'] as String,
                        message['error_detail'] as String?,
                      )
                    : t('这条回复没说完', 'This reply was cut short'),
                style: TextStyle(color: Nova.secondary, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  /// Each as wide as the reply card above it, so their edges line up; under
  /// a reply of a few words they keep a width a card can use.
  List<Widget> _linkCards(String text) {
    final words = withoutAppLinks(text);
    Widget aligned(Widget card) => LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth) return card;
        final most = constraints.maxWidth * replyWidthShare;
        final reply = words.trim().isEmpty
            ? null
            : ReplyBubble.widthFor(
                context,
                words,
                maxWidth: constraints.maxWidth,
                style: _chatWords,
              );
        final width = reply == null
            ? most
            : reply.clamp(math.min(_linkCardMinWidth, most), most).toDouble();
        return SizedBox(width: width, child: card);
      },
    );
    final apps = [
      for (final link in appLinks(text))
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: aligned(AppLinkCard(link)),
        ),
    ];
    final docs = docLinks(text);
    if (docs.isEmpty) return apps;
    final card = Padding(
      padding: const EdgeInsets.only(top: 8),
      child: aligned(DocLinksCard(docs)),
    );
    final docAt = text.indexOf('https://docs.qq.com/');
    final appAt = [
      for (final host in const ['v.didi.cn', 'uri.amap.com', 'amapuri://'])
        if (text.indexOf(host) case final at when at >= 0) at,
    ].fold<int?>(null, (a, b) => a == null || b < a ? b : a);
    return appAt == null || docAt < appAt ? [card, ...apps] : [...apps, card];
  }

  bool get _floatingHeader => widget.headerCollapsed != null;

  /// With a floating header, the strip under it (header, hand-over) moved
  /// below the shell's top cards while any show.
  bool get _stripBelowCards =>
      _floatingHeader &&
      (widget.header != null || widget.phoneRun != null) &&
      (widget.topCards?.value ?? 0) > 0;

  /// How tall that strip last laid out.
  double _stripHeight = 0;

  /// How tall the list's fade into the composer is.
  static const _bottomMelt = 16.0;

  /// Holds the list's subtree as the header starts or stops floating (the
  /// chat leaving its tab and coming back): the tree around it changes, and
  /// without this the list would remount, lose its place and lay out every
  /// row again on its way back to the end.
  ///
  /// One per conversation: another conversation's list starts afresh, so
  /// what a row keeps (a step folded open) never carries over to the row in
  /// the same place of another chat.
  GlobalKey get _listSlot {
    if (_listSlotFor != widget.conversationId) {
      _listSlotFor = widget.conversationId;
      _listSlotKey = GlobalKey(debugLabel: 'chat.list');
    }
    return _listSlotKey;
  }

  String? _listSlotFor;
  GlobalKey _listSlotKey = GlobalKey(debugLabel: 'chat.list');

  Widget _floatOver(Widget? floating, Widget child) {
    final over = KeyedSubtree(key: _listSlot, child: child);
    // Messages fade out just under the folded header instead of being
    // covered by a block of colour (no blur: iOS keeps stale samples
    // behind a BackdropFilter). At rest the list starts below the full
    // header, so nothing is faded.
    // Read where it is laid out: the shell's padding (header and top cards)
    // as this subtree sees it, not as the panel's own context last did.
    final list = _floatingHeader
        ? LayoutBuilder(builder: (context, _) => _floatingStack(context, over))
        : over;
    if (floating == null) return list;
    // What floats (the virtual screen) sits over the fade, never in it: it
    // stays whole wherever it is dragged.
    return Stack(
      fit: StackFit.expand,
      children: [
        list,
        Positioned.fill(key: const ValueKey('chat.floating'), child: floating),
      ],
    );
  }

  Widget _floatingStack(BuildContext context, Widget over) {
    final start =
        MediaQuery.viewPaddingOf(context).top + novaHomeHeaderCollapsedHeight;
    return Stack(
      fit: StackFit.expand,
      children: [
        ShaderMask(
          key: const ValueKey('chat.fade'),
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) {
            final height = rect.height <= 0 ? 1.0 : rect.height;
            // NearSide's one scroll edge, ending where it always has: 40 points
            // under the folded header.
            final (colors, stops) = novaScrollEdgeStops(
              height,
              start + 40 - novaScrollEdgeLength,
            );
            // And melt into the composer at the bottom rather than stop at a
            // hard line; the list's own bottom padding keeps the newest
            // message clear of it at rest.
            // Only on glass, where the composer lets the list show through.
            if (novaGlassAvailable) {
              final melt = (1 - _bottomMelt / height).clamp(stops.last, 1.0);
              colors.addAll(const [Color(0xFF000000), Color(0x00000000)]);
              stops.addAll([melt, 1]);
            }
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: colors,
              stops: stops,
            ).createShader(rect);
          },
          child: over,
        ),
        // What would sit above the list (a phone task strip) floats just
        // under the folded header instead.
        if (widget.header != null || widget.phoneRun != null)
          Positioned(
            // Cards over the top sit at the bottom of the full header: below
            // them, never under them, while they show.
            top: _stripBelowCards ? MediaQuery.paddingOf(context).top : start,
            left: 0,
            right: 0,
            child: _HeightReport(
              onHeight: (height) {
                if (mounted && height != _stripHeight) {
                  setState(() => _stripHeight = height);
                }
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ?widget.header,
                  if (widget.phoneRun != null)
                    PhoneHandoverStrip(
                      tracker: widget.phoneRun!,
                      language: widget.language,
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// The panel as last built. Out of sight ([LocalChatPanel.active] false:
  /// another tab, a list under a task) the shell rebuilding around it
  /// reuses it, so a tab switch does not build every message again. It
  /// still follows its own sources (the store, the host, ...), which rebuild
  /// it from inside; it is built anew once in sight.
  Widget? _panel;

  @override
  Widget build(BuildContext context) {
    final panel = widget.active || _panel == null
        ? _buildPanel(context)
        : _panel!;
    _panel = panel;
    return _belowTopCards(context, panel);
  }

  /// Without the floating header the shell's body starts below its bar, so
  /// the top padding here is only the notices and cards laid over the top of
  /// the pages; start below them so they never cover the header, the
  /// hand-over strip or the first message.
  Widget _belowTopCards(BuildContext context, Widget panel) =>
      _BelowTopCards(enabled: !_floatingHeader, child: panel);

  Widget _buildPanel(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.host,
      widget.host.store,
      ?widget.phoneRun,
      ?widget.calls,
      ?widget.clears,
      _deletes,
      // Cards coming or going move the strip under the floating header,
      // an empty chat included.
      ?widget.topCards,
      if (widget.onUserName != null) UserNameStore.shared.receipt,
    ]),
    builder: (context, _) {
      _scheduleIds = null;
      final host = widget.host;
      final runningHere =
          host.busy && host.activeConversationId == widget.conversationId;
      // Nothing to dictate into while a call owns the composer.
      final voiceInput = dictation != null && widget.onVoiceText == null;
      final conversation = host.store.conversation(widget.conversationId);
      final stored = conversation['messages'] as List;
      final through = _clearing
          ? widget.clearedThrough?.call(widget.conversationId)
          : null;
      final cleared = !_clearing
          ? stored
          : through == null
          ? const []
          : [
              for (final m in stored)
                if (m is Map && keptAfterClear(m, through)) m,
            ];
      // Messages deleted from the chat stay in the history; on screen they
      // are gone at once, before their undo window ends.
      final hidden = {
        ...host.store.hiddenMessageIds(widget.conversationId),
        for (final key in _deletes.hidden) ...?_deleting[key],
      };
      final messages = hidden.isEmpty
          ? cleared
          : [
              for (final m in cleared)
                if (m is! Map || !hidden.contains(m['id'])) m,
            ];
      final weatherReplies = _weatherReplies(messages);
      final localHint = _localHintShown =
          _onLocalModel == true && !host.store.localHintSeen;
      if (messages.isEmpty && canSendSharedIdea) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _openChat());
      }
      // A turn starting marks where its reply will land. Without process
      // view the reply replaces the typing bubble, so it is the one that
      // rises in; with it, the streamed draft already showed it arriving.
      if (runningHere && !_wasRunning) _enterFrom = messages.length;
      _wasRunning = runningHere;
      _entering = null;
      _settling = null;
      if (_enterFrom != null) {
        for (var i = messages.length - 1; i >= _enterFrom!; i--) {
          final m = messages[i];
          if (m is Map && m['role'] == 'assistant') {
            // Without process view the reply rises in; with it, the draft
            // was on screen whole, so a long reply folds from there.
            if (widget.showProcess) {
              _settling = m;
            } else {
              _entering = m;
              _enteringAt = i;
            }
            break;
          }
        }
      }
      _actions = _turnActions(messages, runningHere);
      final messageWidgets = <Widget>[];
      // What the turn being walked made, newest first, by path or artifact.
      final turnFiles = <String, ReplyFile>{};
      final toolSteps = <ToolStep>[];
      final targets = widget.showProcess
          ? toolTargetsByCallId(messages)
          : const <String, ToolTarget>{};
      // Call id of each entry of [toolSteps] (null when the result has none).
      final toolStepCallIds = <String?>[];
      // Phone task id of each entry of [toolSteps] (null for other tools).
      final toolStepTaskIds = <String?>[];
      // Reminders the steps being gathered set, shown under their reply.
      final turnReminders = <Widget>[];
      final callArguments = _toolCallArguments(messages);
      // Cards of hidden steps, by the row of the reply they sit under.
      final hiddenStepCards = <int, List<Widget>>{};
      var firstToolIndex = 0;
      // First [toolSteps] entry after the assistant message walked last: the
      // results of the round now being reached.
      var roundStart = 0;
      var finalReplyShown = false;
      // Widgets stored after the newest group that belong to the same run.
      var runInternalWidgets = 0;
      // The reply added last, while nothing has been added after it: the
      // steps flushed next led to it and join its card.
      Map? replyMessage;
      var replyAt = -1;
      // The message added last and its row: while nothing has been added
      // after it, it is drawn right under the next one added.
      Map? below;
      var belowAt = -1;
      _groupedWithNext.clear();
      int? revealAt;
      // The time of the oldest message drawn so far, and whether a time line
      // already sits above it. Lines go between turns, never inside a group
      // or between a reply and the steps that led to it.
      DateTime? newerAt;
      var newerLined = false;
      // A scheduled task's message has its time above it, gap or not, unless
      // another one sits right above it.
      var newerScheduled = false;
      Widget timeLine(DateTime at) => Padding(
        key: ValueKey('time:${at.toIso8601String()}'),
        padding: const EdgeInsets.only(top: 14, bottom: 8),
        child: Center(
          child: Text(
            chatTimeLabel(at, DateTime.now(), widget.language),
            style: TextStyle(fontSize: 12, color: Nova.tertiary),
          ),
        ),
      );
      void drawn(Map message) {
        final at = DateTime.tryParse('${message['time']}');
        if (at != null) {
          newerAt = at;
          newerLined = false;
          newerScheduled = _scheduled(message);
        }
      }

      void flushTools() {
        if (toolSteps.isEmpty) return;
        final ordered = toolSteps.reversed.toList();
        final taskIds = toolStepTaskIds.reversed.toList();
        // A phone task is one group member per step it took, not one line.
        final steps = <ToolStep>[
          for (var i = 0; i < ordered.length; i++)
            ...(() {
              final run = taskIds[i] == null
                  ? null
                  : widget.phoneRun?.run(taskIds[i]!);
              final phoneSteps = run == null
                  ? null
                  : phoneRunToolSteps(run, widget.language);
              if (phoneSteps == null || phoneSteps.isEmpty) return [ordered[i]];
              // A task that did not complete keeps its own row after its
              // steps, so green steps never hide how it ended.
              return ordered[i].status == 'completed'
                  ? phoneSteps
                  : [...phoneSteps, ordered[i]];
            })(),
        ];
        final onCard =
            replyMessage != null && replyAt == messageWidgets.length - 1;
        final groupKey = 'tools:$firstToolIndex';
        // While the run goes on, only its own plan messages follow it.
        final groupRunning =
            runningHere && messageWidgets.length == runInternalWidgets;
        // A group seen running and now done moves into its reply's card and
        // is built anew there: it opens as the rail and folds in place.
        if (groupRunning) _liveGroups.add(groupKey);
        // Taken by whichever timeline shows the end: the one rebuilt in the
        // card when it mounts, or the one that ran, as it folds in place.
        final fromLive = !groupRunning && _liveGroups.contains(groupKey)
            ? () => _liveGroups.remove(groupKey)
            : null;
        final group = ToolStepGroup(
          key: ValueKey(groupKey),
          steps: steps,
          onCard: onCard,
          running: groupRunning,
          fromLive: fromLive,
          canConfirmChecked: (id) =>
              widget.host.tools?.journal.awaitsConfirmation(id) ?? false,
          onConfirmChecked: (id) async {
            await widget.host.tools?.journal.confirmDeviceTaskChecked(id);
            if (mounted) setState(() {});
          },
        );
        final reminders = turnReminders.reversed.toList();
        turnReminders.clear();
        if (onCard) {
          messageWidgets[replyAt] = _message(
            replyMessage!,
            steps: group,
            after: reminders,
          );
        } else {
          messageWidgets.add(group);
          messageWidgets.addAll(reminders);
        }
        replyMessage = null;
        toolSteps.clear();
        toolStepCallIds.clear();
        toolStepTaskIds.clear();
        roundStart = 0;
      }

      // The task still running has no stored result yet: its live steps close
      // the turn as one group. It stays until that result is stored, even after
      // the run's own `done` event, so the group does not blink out.
      final phone = widget.phoneRun;
      final liveRun = phone?.latest;
      if (runningHere &&
          host.activeTool == 'device_run_task' &&
          liveRun != null &&
          widget.showProcess &&
          liveRun.stepEvents.isNotEmpty &&
          !messages.any(
            (m) =>
                m is Map &&
                m['role'] == 'tool' &&
                m['tool_name'] == 'device_run_task' &&
                (m['content'] as String? ?? '').contains(liveRun.taskId),
          )) {
        messageWidgets.add(
          ToolStepGroup(
            key: ValueKey('phone-run:${liveRun.taskId}'),
            steps: phoneRunToolSteps(liveRun, widget.language),
            running: liveRun.active,
          ),
        );
        runInternalWidgets++;
      }

      // The call being confirmed or held has no stored result yet; it closes
      // the turn as one card, like a running phone task.
      final calls = widget.calls;
      if (runningHere && host.activeTool == 'phone_call' && calls != null) {
        final call = CallCardState.fromController(
          calls,
          t,
          callee: _calleeArgument(host.activeToolArguments),
        );
        if (call != null) {
          messageWidgets.add(
            CallCard(
              key: const ValueKey('call:live'),
              state: call,
              language: widget.language,
              onOpen: widget.onOpenCall,
              onHangUp: () => unawaited(calls.session?.hangup()),
            ),
          );
          runInternalWidgets++;
        }
      }

      // Under the reply that could not read the weather: connect it here.
      if (!runningHere && widget.onConnectWeather != null) {
        if (_weatherBlocked(messages) case final reason?) {
          messageWidgets.add(_weatherConnect(reason));
        }
      }
      // Under a finished task while the model thinks little: where to turn
      // it up.
      final lowThinking = _lowThinkingModel;
      if (!runningHere &&
          widget.onTuneThinking != null &&
          lowThinking != null &&
          !host.store.thinkingHintSeen(lowThinking) &&
          _taskTurnEnded(messages)) {
        messageWidgets.add(_thinkingHint(lowThinking));
      }
      // Under the reply whose skill needed a connection: connect it here.
      if (!runningHere && widget.onConnectSkill != null) {
        if (_skillBlocked(messages) case final connector?
            when widget.canConnectSkill?.call(connector) ?? true) {
          messageWidgets.add(_skillConnect(connector));
        }
      }

      // Delegated tasks' step timelines (feedback 12-10): under the message
      // that handed each over, else under the last message.
      final timelineTasks = widget.taskTimeline == null
          ? const <String>[]
          : widget.timelineTasks?.call() ?? const <String>[];
      final anchored = {
        for (final m in messages)
          if (m is Map && m['space_task'] is String) m['space_task'] as String,
      };
      for (final task in timelineTasks.reversed) {
        if (!anchored.contains(task)) {
          messageWidgets.add(
            KeyedSubtree(
              key: ValueKey('task-timeline:$task'),
              child: widget.taskTimeline!(task),
            ),
          );
        }
      }

      // The files of a turn close it, under its last reply.
      var turnEnd = messageWidgets.length;
      var newTurn = false;
      void flushFiles() {
        if (turnFiles.isEmpty) return;
        final files = turnFiles.values.toList().reversed.toList();
        messageWidgets.insert(
          turnEnd,
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: ReplyFiles(
              key: ValueKey('files:${files.first.key}'),
              files: files,
              onOpen: (target) => unawaited(_openArtifact(target)),
              language: widget.language,
            ),
          ),
        );
        turnFiles.clear();
      }

      // Unsent messages sit where they were sent, by when they failed: the
      // ones newer than every message at the bottom, as before.
      final unsent = _unsentHere();
      var unsentNext = 0;
      void placeUnsent(DateTime? before) {
        var placed = false;
        while (unsentNext < unsent.length &&
            (before == null || !unsent[unsentNext].at.isBefore(before))) {
          if (!placed) {
            flushTools();
            flushFiles();
            placed = true;
          }
          messageWidgets.add(_unsentRow(unsent[unsentNext++]));
        }
        if (!placed) return;
        // Like a user message, it ends the turn above and joins nothing.
        newTurn = true;
        turnEnd = messageWidgets.length;
        replyMessage = null;
        below = null;
      }

      // How each delegated run last stood, as this chat recorded it.
      final runStatus = {
        for (final m in messages)
          if (m is Map &&
              m['delegate_id'] is String &&
              m['delegate_status'] is String)
            m['delegate_id']: m['delegate_status'],
      };
      final bannerKeys = <String>{};
      // Walk backwards so each file keeps its newest version in the turn.
      for (var index = messages.length - 1; index >= 0; index--) {
        var message = messages[index] as Map;
        // A tool round's text may be only whitespace (newlines left around
        // the calls): no words, the same as an empty envelope.
        if (message['role'] == 'assistant' &&
            message['content'] is String &&
            (message['content'] as String).isNotEmpty &&
            (message['content'] as String).trim().isEmpty) {
          message = {...message, 'content': ''};
        }
        final at = DateTime.tryParse('${message['time']}');
        final spoken =
            message['role'] == 'user' ||
            (message['role'] == 'assistant' &&
                '${message['content'] ?? ''}'.trim().isNotEmpty);
        if (spoken &&
            at != null &&
            newerAt != null &&
            !newerLined &&
            toolSteps.isEmpty &&
            turnFiles.isEmpty &&
            !(below != null &&
                belowAt == messageWidgets.length - 1 &&
                _sameGroup(message, below)) &&
            (newerScheduled && !_scheduled(message) ||
                needsChatTime(at, newerAt!))) {
          messageWidgets.add(timeLine(newerAt!));
          newerLined = true;
        }
        if (spoken && at != null) placeUnsent(at.toLocal());
        if (newTurn) {
          turnEnd = messageWidgets.length;
          newTurn = false;
        }
        if (message['role'] == 'user') {
          flushTools();
          flushFiles();
          newTurn = true;
          finalReplyShown = false;
        }
        final child = message['delegate_context'];
        if (child is String &&
            message['delegate_status'] is String &&
            widget.onOpenTask != null) {
          flushTools();
          if (_revealId != null && message['id'] == _revealId) {
            revealAt = messageWidgets.length;
          }
          drawn(message);
          messageWidgets.add(_message(message));
          // One way into the task for its run of messages (board
          // task-delegation-1211 c): a banner over the first of them.
          final older = index > 0 ? messages[index - 1] : null;
          if (older is! Map ||
              older['delegate_id'] != message['delegate_id'] ||
              older['delegate_context'] != child) {
            // A run seen again further up (or an old one with no id)
            // keeps its banner apart from the newest one.
            final base = 'delegate.open:${message['delegate_id']}';
            messageWidgets.add(
              _taskBanner(
                message,
                child,
                runStatus,
                bannerKeys.add(base) ? base : '$base:${message['id']}:$index',
              ),
            );
          }
          continue;
        }
        // A finished call is part of the conversation, not of the process.
        if (message['role'] == 'tool' && message['tool_name'] == 'phone_call') {
          final call = _callResult(message, messages);
          if (call != null) {
            flushTools();
            final internal = messageWidgets.length == runInternalWidgets;
            final card = CallCard(
              key: ValueKey('call:${message['tool_call_id']}'),
              state: call,
              language: widget.language,
              onSetUp: widget.onCallSettings,
            );
            final onDelete = _onDelete(message);
            messageWidgets.add(
              onDelete == null
                  ? card
                  : MessageHold(
                      copy: '',
                      language: widget.language,
                      onDelete: onDelete,
                      child: card,
                    ),
            );
            if (internal) runInternalWidgets++;
            continue;
          }
        }
        if (!widget.showProcess) {
          if (message['role'] == 'tool') {
            // The steps are hidden, but what they made (a goal, a reminder)
            // still shows as a card under the reply they led to.
            final callId = message['tool_call_id'];
            final card =
                _reminderCard(message, callArguments[callId]) ??
                _goalCard(message, callArguments[callId]) ??
                _mapsOpenCard(
                  message,
                  callArguments[callId],
                  '${replyMessage?['content'] ?? ''}',
                );
            if (card != null && replyMessage != null && replyAt >= 0) {
              final cards = hiddenStepCards[replyAt] ??= [];
              // Walking backwards: older results go first.
              cards.insert(0, card);
              messageWidgets[replyAt] = _message(replyMessage!, after: cards);
            }
            continue;
          }
          // A message NearSide sent on its own is not a step of the turn
          // before it, nor does it stand in for that turn's reply.
          if (message['role'] == 'assistant' &&
              !validProactiveEnvelope(message['proactive'])) {
            final reply =
                !finalReplyShown &&
                (message['tool_calls'] is! List ||
                    (message['tool_calls'] as List).isEmpty) &&
                (message['content'] as String? ?? '').trim().isNotEmpty;
            if (reply) {
              finalReplyShown = true;
            } else if (message['interrupted'] == true) {
              message = {...message, 'content': '', 'reasoning_content': ''};
            } else {
              continue;
            }
          }
        }
        // Empty tool-call envelopes have no displayed boundary of their own.
        if (message['role'] == 'assistant' &&
            (message['content'] as String? ?? '').isEmpty &&
            (message['reasoning_content'] as String? ?? '').trim().isEmpty &&
            message['interrupted'] != true) {
          roundStart = toolSteps.length;
          continue;
        }
        // Reasoning that only introduces tool calls is the narration of
        // exactly those calls' steps, not a boundary of the run.
        final reasoning = message['reasoning_content'];
        if (toolSteps.isNotEmpty &&
            message['role'] == 'assistant' &&
            message['interrupted'] != true &&
            (message['content'] as String? ?? '').trim().isEmpty &&
            reasoning is String &&
            reasoning.trim().isNotEmpty) {
          final calls = message['tool_calls'];
          final ids = {
            if (calls is List)
              for (final call in calls)
                if (call is Map && call['id'] is String) call['id'] as String,
          };
          // Without call ids the message introduces the steps of its round.
          final introduced = [
            for (var i = 0; i < toolSteps.length; i++)
              if (ids.isEmpty
                  ? i >= roundStart
                  : toolStepCallIds[i] != null &&
                        ids.contains(toolStepCallIds[i]))
                i,
          ];
          if (introduced.isNotEmpty) {
            final narration = clipNarration(thinkingSummary(reasoning));
            for (final i in introduced) {
              if (toolSteps[i].narration == null) {
                toolSteps[i] = toolSteps[i].withNarration(
                  narration: narration,
                  reasoning: reasoning.trim(),
                );
              }
            }
            firstToolIndex = index;
            roundStart = toolSteps.length;
            continue;
          }
        }
        if (message['role'] == 'tool') {
          final callId = message['tool_call_id'];
          final result = _toolResult(
            message,
            target: callId is String ? targets[callId] : null,
          );
          toolSteps.add(result.step);
          toolStepCallIds.add(callId is String ? callId : null);
          toolStepTaskIds.add(result.taskId);
          if (_reminderCard(message, callArguments[callId]) case final card?) {
            turnReminders.add(card);
          }
          if (_goalCard(message, callArguments[callId]) case final card?) {
            turnReminders.add(card);
          }
          if (_mapsOpenCard(
                message,
                callArguments[callId],
                '${replyMessage?['content'] ?? ''}',
              )
              case final card?) {
            turnReminders.add(card);
          }
          firstToolIndex = index;
          if (result.file case final file?) {
            turnFiles.putIfAbsent(file.key, () => file);
          }
        } else {
          flushTools();
          roundStart = 0;
          if (message['role'] == 'assistant' &&
              message['interrupted'] != true &&
              (message['tool_calls'] is List &&
                      (message['tool_calls'] as List).isNotEmpty ||
                  (message['content'] as String? ?? '').isEmpty)) {
            runInternalWidgets++;
          }
          // Newest first: the attribution goes in before (under) its reply.
          if (weatherReplies[index] case final legal?) {
            messageWidgets.add(_weatherAttribution(legal));
          }
          // Links to files in the reply get a card too.
          if (message['role'] == 'assistant' &&
              widget.host.tools?.registry.workspace != null) {
            final content = message['content'] as String? ?? '';
            for (final uri in AssistantText(
              content,
            ).fileLinks.toList().reversed) {
              final path = Uri.decodeComponent(uri.path);
              turnFiles.putIfAbsent(
                path,
                () => (
                  key: path,
                  target: uri.toString(),
                  name: uri.pathSegments.last,
                ),
              );
            }
          }
          if (_revealId != null && message['id'] == _revealId) {
            revealAt = messageWidgets.length;
          }
          if (belowAt == messageWidgets.length - 1 &&
              _sameGroup(message, below)) {
            _groupedWithNext.add(message);
          }
          final task = message['space_task'];
          if (task is String && timelineTasks.contains(task)) {
            messageWidgets.add(
              KeyedSubtree(
                key: ValueKey('task-timeline:$task'),
                child: widget.taskTimeline!(task),
              ),
            );
          }
          // The message that handed a task over is its timeline alone
          // (feedback 12-11): no "已交给 …" words above it.
          // Only while its timeline stands here: a task ended without
          // steps seen (or after a restart) keeps its words.
          final handOver =
              message['role'] == 'assistant' &&
              task is String &&
              timelineTasks.contains(task);
          if (!handOver) messageWidgets.add(_message(message));
          drawn(message);
          below = message;
          belowAt = messageWidgets.length - 1;
          final content = handOver
              ? ''
              : (message['content'] as String? ?? '').trim();
          if (message['role'] == 'assistant' &&
              content.isNotEmpty &&
              message['nova_welcome'] != true) {
            replyMessage = message;
            replyAt = messageWidgets.length - 1;
          } else {
            replyMessage = null;
          }
        }
      }
      flushTools();
      flushFiles();
      if (newerAt != null && !newerLined) {
        messageWidgets.add(timeLine(newerAt!));
      }
      placeUnsent(null);
      // Rows are shown newest last. Approximate: file cards put in later can
      // shift it by a row.
      _revealRows = messageWidgets.length;
      _revealAt = revealAt == null
          ? null
          : messageWidgets.length - 1 - revealAt;
      final liveReasoning = host.reasoning.trim();
      return LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxHeight < 260;
          final attach = _attachKey();
          return Column(
            children: [
              if (!_floatingHeader) ?widget.header,
              if (widget.phoneRun != null && !_floatingHeader)
                PhoneHandoverStrip(
                  tracker: widget.phoneRun!,
                  language: widget.language,
                ),
              ...[
                Expanded(
                  // Keyed: the header and strip above come and go with the
                  // tab, and the list below them must not remount (and jump
                  // back through every row to its end) when they do.
                  key: const ValueKey('chat.body'),
                  child: _floatOver(
                    widget.floating,
                    messages.isEmpty &&
                            // A task handed over elsewhere into this chat
                            // still shows its timeline (and what it asks).
                            timelineTasks.isEmpty &&
                            !host.busy &&
                            !_failed.any(
                              (u) => u.conversationId == widget.conversationId,
                            ) &&
                            _asking?.conversationId != widget.conversationId
                        // The empty state settles in; the list needs no
                        // fade, since the first message rises into it.
                        ? NovaEnter(
                            animate: true,
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(30),
                                child: Text(
                                  t('从这里开始。', 'Start here.'),
                                  style: TextStyle(
                                    fontSize: 22,
                                    color: Nova.tertiary,
                                    fontWeight: FontWeight.w400,
                                  ),
                                ),
                              ),
                            ),
                          )
                        : _withJump(
                            ListView(
                              controller: scroll,
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: EdgeInsets.fromLTRB(
                                24,
                                20 +
                                    (_floatingHeader
                                        ? MediaQuery.paddingOf(context).top
                                        : 0) +
                                    // The strip moved below the cards sits
                                    // where the list starts: start below it.
                                    (_stripBelowCards ? _stripHeight : 0),
                                24,
                                10 +
                                    (_floatingHeader && novaGlassAvailable
                                        ? _bottomMelt
                                        : 0) +
                                    (widget.bottomReserve?.value ?? 0),
                              ),
                              children: [
                                ...messageWidgets.reversed,
                                if (host.pendingUserText.isNotEmpty &&
                                    host.activeConversationId ==
                                        widget.conversationId)
                                  // Rises in as it is sent; the stored copy
                                  // takes its place without replaying it.
                                  NovaEnter(
                                    animate: true,
                                    child: _messageView({
                                      'role': 'user',
                                      'content': host.pendingUserText,
                                    }),
                                  ),
                                if (widget.onUserName != null &&
                                    (UserNameStore.shared.receiptConversation ==
                                            null ||
                                        UserNameStore
                                                .shared
                                                .receiptConversation ==
                                            widget.conversationId))
                                  if (UserNameStore.shared.receipt.value
                                      case final name?)
                                    _nameReceipt(name),
                                if (widget.showProcess &&
                                    host.draft.trim().isNotEmpty &&
                                    host.activeConversationId ==
                                        widget.conversationId)
                                  NovaEnter(
                                    animate: true,
                                    child: _messageView({
                                      'role': 'assistant',
                                      'content': host.draft,
                                    }),
                                  ),
                                // One slot for "on it": the dots or the activity line come in by
                                // opening their height, and when the reply lands they fade and
                                // close under it instead of vanishing in the frame it appears.
                                NovaPresence(
                                  key: ValueKey(
                                    'chat-busy:${widget.conversationId}',
                                  ),
                                  visible:
                                      host.busy &&
                                      host.activeConversationId ==
                                          widget.conversationId,
                                  child:
                                      (host.busy &&
                                          host.activeConversationId ==
                                              widget.conversationId &&
                                          !widget.showProcess &&
                                          !host.localModelWaking &&
                                          host.localReadingImage == null)
                                      ? TypingBubble(
                                          key: const ValueKey('chat-typing'),
                                          language: widget.language,
                                          tool: host.activeTool == null
                                              ? null
                                              : _toolLabel(host),
                                        )
                                      : (host.busy &&
                                            host.activeConversationId ==
                                                widget.conversationId)
                                      ? ChatActivity(
                                          // Items before it come and go as the reply
                                          // streams; the key keeps it open or folded.
                                          key: const ValueKey('chat-activity'),
                                          label: host.localModelWaking
                                              ? t(
                                                  '正在唤醒本地模型',
                                                  'Waking the on-device model',
                                                )
                                              : host.localReadingImage != null
                                              ? _readingImageLabel(
                                                  host.localReadingImage!,
                                                )
                                              : !widget.showProcess
                                              ? t('正在回复', 'Waiting for reply')
                                              : _toolLabel(host),
                                          summary:
                                              widget.showProcess &&
                                                  host.draft.trim().isEmpty
                                              ? thinkingSummary(liveReasoning)
                                              : null,
                                          startedAt:
                                              host.turnStartedAt ??
                                              DateTime.now(),
                                          language: widget.language,
                                          details: !widget.showProcess
                                              ? null
                                              : Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    if (liveReasoning
                                                        .isNotEmpty)
                                                      Padding(
                                                        padding:
                                                            const EdgeInsets.only(
                                                              bottom: 10,
                                                            ),
                                                        child: ConstrainedBox(
                                                          constraints:
                                                              const BoxConstraints(
                                                                maxHeight: 200,
                                                              ),
                                                          child: SingleChildScrollView(
                                                            child: SelectableText(
                                                              liveReasoning,
                                                              style: TextStyle(
                                                                color: Nova
                                                                    .secondary,
                                                                fontSize: 13,
                                                                height: 1.5,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    if (host.activeTool != null)
                                                      Text(
                                                        host.activeTool!,
                                                        style: TextStyle(
                                                          color: Nova.secondary,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    if (host
                                                        .activeToolArguments
                                                        .isNotEmpty)
                                                      ConstrainedBox(
                                                        constraints:
                                                            const BoxConstraints(
                                                              maxHeight: 160,
                                                            ),
                                                        child: SingleChildScrollView(
                                                          child: SelectableText(
                                                            host.activeToolArguments,
                                                            style:
                                                                const TextStyle(
                                                                  fontFamily:
                                                                      'Menlo',
                                                                  fontSize: 12,
                                                                  height: 1.4,
                                                                ),
                                                          ),
                                                        ),
                                                      )
                                                    else if (liveReasoning
                                                        .isEmpty)
                                                      Text(
                                                        host.localModelWaking
                                                            ? t(
                                                                '正在把模型读进内存，第一次要多等一会儿。',
                                                                'Loading the model into memory; the first reply takes a little longer.',
                                                              )
                                                            : host.draft
                                                                  .trim()
                                                                  .isEmpty
                                                            ? t(
                                                                '正在等待模型输出；收到内容后会显示在这里。',
                                                                'Waiting for model output; received content will appear here.',
                                                              )
                                                            : t(
                                                                '正在接收回复…',
                                                                'Receiving the reply…',
                                                              ),
                                                        style: TextStyle(
                                                          color: Nova.secondary,
                                                          fontSize: 13,
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                                ..._approvalRows(),
                              ],
                            ),
                          ),
                  ),
                ),
                // The error opens above the composer and closes when it is
                // dealt with, the list giving way over one movement.
                NovaPresence(
                  visible:
                      host.error != null &&
                      // Only this chat's own error, or one of no chat (the
                      // model setup): never another conversation's.
                      (host.errorConversationId == null ||
                          host.errorConversationId == widget.conversationId) &&
                      (!_errorShownInChat(host) ||
                          _modelSetupError(host.error!) ||
                          host.error!.startsWith('experience_')),
                  axisAlignment: 1,
                  child: host.error == null
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 8,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // Already a line under the interrupted reply:
                              // only the ways out stay here.
                              if (!_errorShownInChat(host))
                                Text(
                                  key: const ValueKey('chat.error.text'),
                                  host.error == 'tool_rejected' &&
                                          host.errorDetail ==
                                              'invalid_tool_arguments'
                                      ? _error(host.errorDetail!)
                                      : _error(host.error!, host.errorDetail),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Nova.red,
                                    fontSize: 13,
                                  ),
                                ),
                              // The ways out sit together on the line below.
                              TextButtonTheme(
                                data: TextButtonThemeData(
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                  ),
                                ),
                                child: Wrap(
                                  alignment: WrapAlignment.center,
                                  children: [
                                    if (_experienceCodeError(host.error!) &&
                                        widget.onExperienceCode != null)
                                      TextButton(
                                        onPressed: widget.onExperienceCode,
                                        child: Text(
                                          t('兑换体验码', 'Redeem experience code'),
                                        ),
                                      ),
                                    if (widget.onChooseModel != null &&
                                        _modelSetupError(host.error!))
                                      TextButton(
                                        onPressed: widget.onChooseModel,
                                        child: Text(
                                          _noModelError(host.error!)
                                              ? t('配置密钥', 'Add an API key')
                                              : host.experienceModel != null
                                              ? t(
                                                  '配置自己的模型',
                                                  'Set up your own model',
                                                )
                                              : t('选择模型', 'Choose model'),
                                        ),
                                      ),
                                    if (host.error == 'experience_paused' &&
                                        widget.onResumeExperience != null)
                                      TextButton(
                                        key: const ValueKey(
                                          'chat.error.resumeTrial',
                                        ),
                                        onPressed: widget.onResumeExperience,
                                        child: Text(
                                          t('恢复体验模型', 'Resume the trial model'),
                                        ),
                                      ),
                                    if (widget.onLocalModels != null &&
                                        _noModelError(host.error!))
                                      TextButton(
                                        key: const ValueKey(
                                          'chat.error.localModels',
                                        ),
                                        onPressed: widget.onLocalModels,
                                        child: Text(
                                          t('用本地模型', 'Use a local model'),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
                NovaPresence(
                  visible: _draftImages.isNotEmpty,
                  axisAlignment: 1,
                  child: Container(
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final image in _draftImages)
                          NovaEnter(
                            key: ValueKey('draft-image:${image['path']}'),
                            animate: true,
                            child: _DraftImage(
                              path: image['path'] as String,
                              load: _loadImage,
                              removeLabel: t('移除图片', 'Remove image'),
                              onRemove: () =>
                                  setState(() => attachments.remove(image)),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                NovaPresence(
                  visible: _draftFiles.isNotEmpty,
                  axisAlignment: 1,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Wrap(
                      spacing: 8,
                      children: [
                        for (final file in _draftFiles)
                          NovaEnter(
                            key: ValueKey('draft-file:${file['path']}'),
                            animate: true,
                            child: InputChip(
                              avatar: const Icon(
                                LucideIcons.paperclip,
                                size: 16,
                              ),
                              label: Text(
                                pathBaseName(file['path'] as String) ?? 'File',
                              ),
                              onDeleted: () =>
                                  setState(() => attachments.remove(file)),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                NovaPresence(
                  visible: localHint,
                  axisAlignment: 1,
                  child: localHint ? _localHint() : const SizedBox.shrink(),
                ),
                if (widget.shellJobs != null)
                  ShellJobPill(
                    jobs: widget.shellJobs!,
                    language: widget.language,
                    onOpen: widget.onOpenLocalUrl,
                  ),
                if (voiceInput)
                  DictationStatus(
                    dictation: dictation!,
                    mode: _mode,
                    language: widget.language,
                    onSettings: () => unawaited(_dictationSettings()),
                    sends: _sendsOnRelease(
                      dictation!.busy ? _dictationBase : input.text,
                    ),
                  ),
                // Not while talking or with files attached: "@" then only
                // goes to NearSide here, so offering devices would mislead.
                if (widget.onTaskText == null &&
                    widget.onVoiceText == null &&
                    attachments.isEmpty &&
                    widget.mentionTargets != null)
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: input,
                    builder: (context, value, _) => _mentionMenu(value.text),
                  ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                    child: NovaGlass(
                      fallback: novaFloating(context, radius: 28),
                      radius: 28,
                      // Recording turns the whole pill the pad's colour.
                      tint: voiceInput
                          ? DictationPad.glassTint(dictation!, _mode)
                          : null,
                      child: _GlassGrow(
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              attach,
                              Expanded(
                                // Typing and talking trade places by
                                // crossfade; the pill's height follows.
                                child: NovaSwitcher(
                                  duration: NovaMotion.quick,
                                  style: NovaSwitch.fade,
                                  alignment: Alignment.centerLeft,
                                  child: voiceInput && _mode.pad
                                      ? DictationPad(
                                          key: const ValueKey('composer.pad'),
                                          dictation: dictation!,
                                          mode: _mode,
                                          language: widget.language,
                                          enabled:
                                              widget.active &&
                                              !widget.voiceBusy &&
                                              !host.busy,
                                          hasDraft: input.text.isNotEmpty,
                                          onBegin: _beginDictation,
                                        )
                                      : ConstrainedBox(
                                          key: const ValueKey('composer.field'),
                                          constraints: BoxConstraints(
                                            maxHeight: compact
                                                ? (constraints.maxHeight * .45)
                                                      .clamp(36, 90)
                                                      .toDouble()
                                                : 150,
                                          ),
                                          child: TextField(
                                            controller: input,
                                            focusNode: _inputFocus,
                                            enabled: dictation?.busy != true,
                                            onTapOutside: (_) => FocusManager
                                                .instance
                                                .primaryFocus
                                                ?.unfocus(),
                                            minLines: 1,
                                            maxLines: 5,
                                            textCapitalization:
                                                TextCapitalization.sentences,
                                            style: const TextStyle(
                                              fontSize: 16,
                                              height: 1.4,
                                            ),
                                            decoration: InputDecoration(
                                              hintMaxLines: 1,
                                              hintText: t(
                                                '想聊点什么？',
                                                'What’s on your mind?',
                                              ),
                                              filled: false,
                                              border: InputBorder.none,
                                              enabledBorder: InputBorder.none,
                                              focusedBorder: InputBorder.none,
                                              contentPadding:
                                                  const EdgeInsets.symmetric(
                                                    vertical: 13,
                                                  ),
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                              if (voiceInput)
                                // Typed text owns the row: the voice key steps
                                // aside so only send remains.
                                ValueListenableBuilder<TextEditingValue>(
                                  valueListenable: input,
                                  builder: (context, value, _) =>
                                      DictationCollapse(
                                        collapsed:
                                            value.text.trim().isNotEmpty &&
                                            !_mode.pad &&
                                            !dictation!.busy,
                                        child: DictationToggle(
                                          dictation: dictation!,
                                          mode: _mode,
                                          language: widget.language,
                                          focus: _inputFocus,
                                          enabled: !widget.voiceBusy,
                                          onChoose: _choose,
                                        ),
                                      ),
                                ),
                              DictationCollapse(
                                collapsed: _mode.holding,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ValueListenableBuilder<TextEditingValue>(
                                      valueListenable: input,
                                      builder: (context, value, _) {
                                        final empty =
                                            value.text.trim().isEmpty &&
                                            attachments.isEmpty;
                                        // A running delegated task shares this key: it
                                        // stops the task while there is nothing to send.
                                        final stopTask =
                                            !runningHere &&
                                            widget.externalTaskBusy &&
                                            widget.onCancelExternalTask !=
                                                null &&
                                            empty;
                                        final stop = runningHere || stopTask;
                                        // Live voice starts from the header's
                                        // call key, so this key only sends or
                                        // stops.
                                        return ComposerSendKey(
                                          visible: stop || !empty,
                                          child: ComposerSendGlass(
                                            child: IconButton.filled(
                                              tooltip: runningHere
                                                  ? t('停止', 'Stop')
                                                  : stopTask
                                                  ? t('停止任务', 'Stop task')
                                                  : t('发送', 'Send'),
                                              style: IconButton.styleFrom(
                                                backgroundColor: Nova.accent,
                                                foregroundColor: Nova.onAccent,
                                                disabledBackgroundColor:
                                                    Nova.separator,
                                                disabledForegroundColor:
                                                    Nova.tertiary,
                                              ),
                                              onPressed: stopTask
                                                  ? widget.onCancelExternalTask
                                                  : dictation?.busy == true ||
                                                        pickingAttachment ||
                                                        (!runningHere && empty)
                                                  ? null
                                                  : _send,
                                              icon: NovaSwitcher.icon(
                                                child: Icon(
                                                  stop
                                                      ? LucideIcons.square
                                                      : LucideIcons.arrowUp,
                                                  key: ValueKey(stop),
                                                  size: 22,
                                                ),
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      );
    },
  );
}

/// A picked photo waiting in the composer, with a corner key to drop it.
class _DraftImage extends StatelessWidget {
  const _DraftImage({
    required this.path,
    required this.load,
    required this.onRemove,
    required this.removeLabel,
  });
  final String path;
  final ImageLoader load;
  final VoidCallback onRemove;
  final String removeLabel;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 68,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          top: 4,
          right: 4,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: WorkspaceImage(
              path: path,
              load: load,
              cacheWidth: (64 * MediaQuery.devicePixelRatioOf(context)).round(),
            ),
          ),
        ),
        Positioned(
          top: -6,
          right: -6,
          child: IconButton(
            tooltip: removeLabel,
            onPressed: onRemove,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            icon: Container(
              width: 20,
              height: 20,
              decoration: const BoxDecoration(
                color: Colors.black87,
                shape: BoxShape.circle,
              ),
              child: const Icon(LucideIcons.x, size: 12, color: Colors.white),
            ),
          ),
        ),
      ],
    ),
  );
}

/// Why the attach key cannot be used right now.
enum _AttachBlock { noWorkspace, inCall }

/// The glass composer growing with its text on the release spring. Off
/// glass, and under Reduce Motion, it simply changes size, as on dev (no
/// AnimatedSize at all: a zero duration would re-dirty its own layout).
class _GlassGrow extends StatelessWidget {
  const _GlassGrow({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!novaGlassAvailable || NovaMotion.of(context).reduced) return child;
    return AnimatedSize(
      duration: springDuration(NovaMotion.release),
      curve: NovaSpringCurve(NovaMotion.release),
      alignment: Alignment.bottomCenter,
      // The send key buds a little past its slot.
      clipBehavior: Clip.none,
      child: child,
    );
  }
}

/// An approval asked in the chat, answered on its card.
class _InlineApproval {
  _InlineApproval({required this.conversationId, required this.ask});
  final String conversationId;
  final ApprovalAsk ask;
  final answer = Completer<bool>();
  bool expired = false;
}

/// A message that never reached its conversation.
class _Unsent {
  _Unsent({
    required this.conversationId,
    required this.draft,
    required this.files,
    required this.at,
  });
  final String conversationId, draft;
  final List<Map<String, dynamic>> files;

  /// When the send failed: where it sits among the messages.
  final DateTime at;

  /// A resend is under way.
  bool sending = false;

  /// How many messages its conversation held when the resend began.
  int from = 0;

  /// It failed just now and has not been drawn yet: the first build shows
  /// it turning from the message being sent into a failed one.
  bool arrive = false;

  bool takeArrival() {
    final was = arrive;
    arrive = false;
    return was;
  }
}

/// Reports its child's height after each layout that changes it.
class _HeightReport extends SingleChildRenderObjectWidget {
  const _HeightReport({required this.onHeight, super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeightReport(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderHeightReport render) =>
      render.onHeight = onHeight;
}

class _RenderHeightReport extends RenderProxyBox {
  _RenderHeightReport(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _last) return;
    _last = height;
    // Not during layout; and not once this has left the tree.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(height);
    });
  }
}

enum _Jump { hidden, arrow, fresh }

/// The key that takes the chat back to its latest message. It comes in on
/// [NovaMotion.settleScale] and a fade and goes 0.7× as fast; its words
/// change by crossfade, the pill's width following.
class _JumpKey extends StatelessWidget {
  const _JumpKey({
    required this.jump,
    required this.language,
    required this.onTap,
  });
  final _Jump jump;
  final String language;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final motion = NovaMotion.of(context);
    final shown = jump != _Jump.hidden;
    final zh = language == 'zh';
    final d = shown ? NovaMotion.base : NovaMotion.exit(NovaMotion.base);
    final curve = shown ? NovaMotion.enter : NovaMotion.leave;
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        key: const ValueKey('chat.jump'),
        opacity: shown ? 1 : 0,
        duration: d,
        curve: curve,
        child: AnimatedScale(
          scale: shown ? 1 : motion.settleScale,
          duration: motion.reduced ? Duration.zero : d,
          curve: curve,
          child: Semantics(
            button: true,
            label: zh ? '回到最新' : 'Jump to latest',
            excludeSemantics: true,
            onTap: shown ? onTap : null,
            child: NovaPressable(
              onTap: onTap,
              child: Container(
                constraints: const BoxConstraints(minHeight: 36, minWidth: 36),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: novaSurface(
                  context,
                  level: NovaLevel.lifted,
                  radius: BorderRadius.circular(18),
                ),
                child: NovaSwitcher(
                  duration: NovaMotion.quick,
                  style: NovaSwitch.fade,
                  sized: true,
                  child: jump == _Jump.fresh
                      ? Row(
                          key: const ValueKey('fresh'),
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              zh ? '新消息' : 'New',
                              style: TextStyle(
                                color: Nova.accent,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              LucideIcons.arrowDown,
                              size: 14,
                              color: Nova.accent,
                            ),
                          ],
                        )
                      : Padding(
                          key: const ValueKey('arrow'),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          child: Icon(
                            LucideIcons.arrowDown,
                            size: 14,
                            color: Nova.secondary,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [LocalChatPanel]'s room for the cards over the pages: while [enabled],
/// the panel starts below the top inset and sees none of it. The same tree
/// either way, so the panel never remounts (and its list never loses its
/// place) as the chat's header starts or stops floating on a tab switch;
/// and only this reads the inset, which glides on every frame of the header
/// changing height.
class _BelowTopCards extends StatelessWidget {
  const _BelowTopCards({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      top: enabled ? MediaQuery.paddingOf(context).top : 0,
    ),
    child: MediaQuery.removePadding(
      context: context,
      removeTop: enabled,
      child: child,
    ),
  );
}
