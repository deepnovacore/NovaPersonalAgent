import 'dart:async';
import 'dart:convert';
import 'package:flutter/widgets.dart';
import '../context/secure_persistence.dart';
import '../conversation/local_conversation_store.dart';
import '../personal/life_host.dart';
import 'agent_core_host.dart';
import '../context/messages_read.dart';
import 'agent_workspace.dart';
import 'workspace_shell.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'background_execution.dart';
import 'model_settings.dart';
import 'tool_registry.dart';
import 'web_fetch.dart';
import 'schedule_repository.dart';
import 'schedule_time.dart';
import 'model_client.dart';
import 'schedule_wake.dart';
import '../space/space_language.dart';
import '../ui/reason_copy.dart' show hasReasonCopy, humanReason;
import '../services/preferences.dart' show savedAppLanguage;
import '../sync/background_owner.dart';
import '../sync/space_schedules.dart' show noticeTag;

/// 15 §3.2 on the phone: in a synced Space the `work` log decides which
/// device runs each slot (set by the app while the Space's logs are attached).
abstract interface class ScheduleSpaceGate {
  /// `run`, `wait`, `skip` (another device has it) or `missed`.
  Future<String> gate(Map<String, dynamic> run, {required bool foreground});

  /// A run this phone settled: its result to the log, a notice to the
  /// others. Only a slot this phone holds and has not reported reads
  /// [result], null when no answer is stored.
  Future<void> finished(
    Map<String, dynamic> run,
    Future<String?> Function() result,
  );

  /// "立即执行" (board schedule-run-now-1212), before its run is claimed:
  /// the log is read first, so a pause or removal on another device counts.
  /// The reason it may not run, or null.
  Future<String?> beforeManual(String scheduleId);

  /// A manual run this phone claimed: its claim goes to the log under the
  /// moment it was asked, so the others see it and [finished] reports it.
  void claimManual(Map<String, dynamic> run);
}

/// Deletes one run's task conversation and tool journal from secure storage.
Future<void> purgeScheduleRunStorage(String runId) async {
  await SecureContextPersistence('nova.schedule.task.$runId').delete();
  await SecureContextPersistence('nova.schedule.tools.$runId').delete();
}

/// The message a scheduled run's [status] becomes in the main conversation;
/// the notification and a Space push carry the same id.
String scheduleMessageId(String runId, String status) => status == 'completed'
    ? 'scheduled-result:$runId'
    : 'scheduled-outcome:$runId';

/// Whether a run that ended with [status] becomes a main-conversation
/// message. A cancelled run does not; a missed slot of a shared Space is the
/// log's business. A notice points at [scheduleMessageId] only when true.
bool scheduleRunMessaged(String status) => switch (status) {
  'completed' || 'failed' || 'outcome_unknown' => true,
  'missed' => !BackgroundGate.shared(),
  _ => false,
};

/// The message id a notice about this run may point at, or null.
String? scheduleNoticeMessage(
  String runId,
  String status, {
  bool manual = false,
}) => !manual && scheduleRunMessaged(status)
    ? scheduleMessageId(runId, status)
    : null;

/// A run asked for with 「立即执行」: its result stays with the task (its
/// detail page) and is not posted to the main conversation.
bool scheduleRunManual(Map run) => run['trigger'] == 'manual';

/// A run's display name: its title, or a generic one.
String scheduleRunName(Map definition) {
  final raw = definition['title'];
  return raw is String && raw.trim().isNotEmpty
      ? raw.trim()
      : spaceText('定时任务', 'Scheduled task');
}

/// The fixed notification and chat wording for a run that ended with
/// [outcome] (`completed`, `failed`, `outcome_unknown` or `missed`).
(String, String) scheduleOutcomeCopy(Map definition, String outcome) {
  final name = scheduleRunName(definition);
  return switch (outcome) {
    'completed' => (
      spaceText('定时任务完成：$name', 'Scheduled task done: $name'),
      spaceText('点按查看结果', 'Tap to see the result'),
    ),
    'failed' => (
      spaceText('定时任务未完成：$name', 'Scheduled task did not finish: $name'),
      spaceText('点按查看详情', 'Tap for details'),
    ),
    'missed' => (
      spaceText('定时任务已错过：$name', 'Scheduled task missed: $name'),
      spaceText(
        '计划时间后 2 小时内未执行，本次已错过。',
        'It did not run within 2 hours of the scheduled time and was missed.',
      ),
    ),
    _ => (
      spaceText('定时任务结果未知：$name', 'Scheduled task outcome unknown: $name'),
      spaceText(
        '部分操作可能已执行，请核对结果',
        'Some actions may have run. Please check the result.',
      ),
    ),
  };
}

/// The main-conversation wording for a run that ended with [outcome]:
/// what the notification says, but with the reason itself instead of a
/// pointer to the app the reader is already in (feedback 12-12 ⑤).
String scheduleOutcomeMessage(
  Map definition,
  String outcome, {
  Object? reason,
  Object? detail,
  bool tookOver = false,
}) {
  final name = scheduleRunName(definition);
  final language = spacePlatformLanguage();
  final why = scheduleReasonText(reason, detail, language: language);
  // T7: this phone ran it because the device that takes `auto` tasks (a
  // computer, another phone, or none at all) was not seen in time.
  final took = tookOver
      ? '\n${spaceText('由这台手机接手执行。', 'This phone took over and ran it.')}'
      : '';
  String withReason(String title) =>
      (why.isEmpty
          ? title
          : '$title\n${spaceText('原因：$why', 'Reason: $why')}') +
      took;
  return switch (outcome) {
    'failed' => withReason(
      spaceText('定时任务未完成：$name', 'Scheduled task did not finish: $name'),
    ),
    'missed' => switch (scheduleOutcomeCopy(definition, outcome)) {
      (final title, final body) => '$title\n$body',
    },
    _ => withReason(
      spaceText(
        '定时任务结果未知：$name\n部分操作可能已执行，请核对结果。',
        'Scheduled task outcome unknown: $name\n'
            'Some actions may have run; please check the result.',
      ),
    ),
  };
}

/// A run's reason in words: the code's copy, with what the provider or the
/// exception said beside it. A code with no words of its own would read only
/// "check the task", so the detail stands in for it (feedback 12-14).
String scheduleReasonText(
  Object? reason,
  Object? detail, {
  required String language,
}) {
  final why = humanReason(reason, language: language);
  if (why.isEmpty) return why;
  final code = reason is String ? reason.trim() : '';
  final said = detail is String ? detail.trim() : '';
  String beside(String text) =>
      language == 'zh' ? '$why（$text）' : '$why ($text)';
  // Words of its own (or prose): the detail, if any, goes beside them.
  if (hasReasonCopy(code) || why == code) {
    return said.isEmpty ? why : beside(said);
  }
  // A code with only the generic fallback: the detail replaces it, or else
  // the code itself is shown so the run can still be traced.
  return said.isNotEmpty ? said : beside(code);
}

/// One app-owned scheduler and writer. OS wakeups call wake(), not a second loop.
class ScheduledAgentRunner extends ChangeNotifier with WidgetsBindingObserver {
  ScheduledAgentRunner(
    this.repository,
    this.life,
    this.models, {
    this.clientFactory,
    this.workspace,
    this.headless = false,
    this.experienceModel,
    ScheduleWake? nativeWake,
    // ignore: prefer_initializing_formals
  }) : _nativeWake = nativeWake;
  final ScheduleRepository repository;
  final LifeHost life;
  final ModelSettings models;
  final ModelClient Function()? clientFactory;
  final AgentWorkspace? workspace;

  /// The experience-code model, for a person with no model of their own;
  /// null when no code is redeemed or its credential cannot be read.
  final Future<ModelConfiguration?> Function()? experienceModel;

  /// The model a schedule is created with and runs on: the person's own, or
  /// else the experience-code model. [failed] hears why the experience model
  /// could not be had (an `experience_*` code), so a run says that instead
  /// of "no model".
  Future<ModelConfiguration?> resolveModel({
    void Function(String code)? failed,
  }) async {
    final own = await models.read();
    if (own != null) return own;
    try {
      return await experienceModel?.call();
    } catch (failure) {
      // An unreadable credential or an unreachable gateway reads as no model.
      debugPrint('[Schedule] experience model unavailable: $failure');
      failed?.call(
        failure is AgentFailure && failure.code.startsWith('experience_')
            ? failure.code
            : 'experience_unavailable',
      );
      return null;
    }
  }

  /// Set while a synced Space's logs are attached; without it a synced Space
  /// runs nothing new (the headless engine has no hub link).
  ScheduleSpaceGate? space;

  /// Answers `web.search` in runs with the web scope. The app sets its own
  /// search so the user's key and the sources' rest periods are shared; the
  /// background engine, which has no key store open, uses the keyless ones.
  Future<Map<String, dynamic>> Function(String query, int count)? search;

  /// Answers `messages.read` in runs with the knowledge scope: connected
  /// messages read on this phone or on the computer that syncs them (board
  /// connector-read-1211). The second argument is the `endpoint|model`. Set
  /// by the app, never in the background engine: a run that needs it there
  /// waits for the foreground.
  Future<Map<String, dynamic>> Function(Map<String, dynamic>, String?)?
  readMessages;

  /// Pulses when message consent changes; a run holding messages it read is
  /// then cut off, as in chat. Set with [readMessages].
  Listenable? messagesAccessChanged;
  AgentCoreHost? _active;
  String? activeRun;
  ApprovalOffer? pendingApproval;
  Completer<bool>? _approval;
  void Function()? _onBackground;
  Timer? _timer;
  bool _disposed = false;
  Future<void>? _wakeInFlight;
  late bool foreground = !headless;
  String? wakeError;
  final ScheduleWake? _nativeWake;
  final bool headless;
  bool? _configured;
  var _osWakes = 0;

  /// Left the screen; `inactive` (Control Center, a system prompt) has not.
  var _away = false;

  bool get _systemBounded => headless || _osWakes > 0;

  /// A run's answer for the page; a missing result reads as a placeholder.
  Future<String> result(String runId) async => switch (await _answer(runId)) {
    null => '暂无已保存的结果。',
    '' => '暂无完整回复，请参考任务状态。',
    final text => text,
  };

  /// A run's answer, or null when none is stored.
  Future<String?> storedResult(String runId) async {
    final text = await _answer(runId);
    return text == null || text.isEmpty ? null : text;
  }

  /// A run's stored answer: null when no result is stored, empty when the
  /// result holds no answer.
  Future<String?> _answer(String runId) async {
    repository.run(runId); // Reject arbitrary storage-key reads.
    final raw = await SecureContextPersistence(
      'nova.schedule.task.$runId',
    ).read();
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map;
    return (data['conversations'] as List)
        .expand((c) => c['messages'] as List)
        .where(
          (m) =>
              m['role'] == 'assistant' &&
              m['content'] is String &&
              (m['content'] as String).isNotEmpty,
        )
        .map((m) => m['content'] as String)
        .join('\n\n');
  }

  static Future<ScheduledAgentRunner> open(
    LifeHost life,
    ModelSettings models, {
    bool headless = false,
    AgentWorkspace? workspace,
    Future<ModelConfiguration?> Function()? experienceModel,
  }) async {
    final nativeWake = ScheduleWake();
    await nativeWake.acquire(headless: headless);
    try {
      await life.open();
      final repository = ScheduleRepository(
        SecureContextPersistence('nova.local.schedules.v1'),
        deviceId: life.publication.deviceId,
        clock: ScheduleClock(),
        purgeRun: purgeScheduleRunStorage,
      );
      await repository.open();
      final sharedWorkspace =
          workspace ??
          (AgentWorkspace.supportsPlatform(defaultTargetPlatform)
              ? await AgentWorkspace.open()
              : null);
      final runner = ScheduledAgentRunner(
        repository,
        life,
        models,
        workspace: sharedWorkspace,
        headless: headless,
        experienceModel: experienceModel,
        nativeWake: nativeWake,
      );
      runner.start();
      await nativeWake.attach(runner.osWake, runner.expire);
      return runner;
    } catch (_) {
      await nativeWake.release();
      rethrow;
    }
  }

  void start() {
    WidgetsBinding.instance.addObserver(this);
    repository.addListener(_changed);
    final state = WidgetsBinding.instance.lifecycleState;
    _away = _isAway(state);
    foreground =
        !headless &&
        (WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed);
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (foreground) unawaited(wake());
    });
    if (foreground) unawaited(wake());
  }

  void _changed() {
    final enabled = repository.items.any((item) => item['enabled'] == true);
    if (_configured != enabled) {
      _configured = enabled;
      unawaited(
        _nativeWake?.configure(enabled).catchError((Object _) {
              wakeError = '系统后台调度未启用，打开应用时仍会检查任务。';
            }) ??
            Future.value(),
      );
    }
    if (!_disposed) notifyListeners();
  }

  static bool _isAway(AppLifecycleState? state) =>
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.detached;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = !headless && state == AppLifecycleState.resumed;
    _away = _isAway(state);
    if (!foreground) _onBackground?.call();
    if (foreground) unawaited(wake());
  }

  /// A wake the system started and will end through [expire].
  Future<void> osWake() {
    _osWakes++;
    ScheduleWake.osWakes.value++;
    return wake().whenComplete(() => _osWakes--);
  }

  Future<void> wake() {
    if (_disposed) {
      return Future.value();
    }
    // In a synced Space the planner decides per slot (15 §3.2), not the owner.
    if (!BackgroundGate.shared() &&
        !BackgroundGate.allows(BackgroundWork.all)) {
      return Future.value();
    }
    return _wakeInFlight ??= _wake().whenComplete(() => _wakeInFlight = null);
  }

  /// 15 §3.2: what the Space says about a queued run. Settles one another
  /// device has, or nobody ran in time; true when it may start now.
  Future<bool> _admit(Map<String, dynamic> run) async {
    if (!BackgroundGate.shared()) return true;
    final decision = space == null
        ? 'wait'
        : await space!.gate(run, foreground: foreground);
    if (decision == 'run') return true;
    if (decision != 'wait') {
      await repository.settleElsewhere(
        run['run_id'],
        decision == 'skip' ? 'skipped' : 'missed',
        decision == 'skip' ? 'ran_elsewhere' : 'missed_slot',
      );
    }
    return false;
  }

  /// Ended runs that may hold a slot of the Space (a won slot missed too).
  static const _ended = {
    'completed',
    'failed',
    'outcome_unknown',
    'cancelled',
    'missed',
  };

  Future<void> _wake() async {
    _expired = false;
    try {
      // An expired run settles before the next slot is collected, so it
      // does not cost that slot.
      if (BackgroundGate.shared() && space != null) {
        for (final run in repository.runs.where(
          (r) => r['status'] == 'claimed',
        )) {
          try {
            if (await space!.gate(run, foreground: false)
                case 'skip' || 'missed') {
              await _admit(run);
            }
          } catch (_) {
            // Looked at again below.
          }
        }
      }
      // A synced Space collects new slots only with its logs attached: a run
      // still waiting from the last slot must settle first (the headless
      // engine and a cold start have no link yet).
      if (!BackgroundGate.shared() || space != null) {
        await repository.claimDue();
      }
      var failed = false;
      for (final queued in repository.runs.where(
        (r) => r['status'] == 'claimed' || r['status'] == 'deferred',
      )) {
        // The system's time is up: nothing more starts without its lease.
        if (_disposed || _expired) break;
        // iOS suspends an app that left the screen: what has not started
        // waits for the app or the next OS wake.
        if (_away &&
            !_systemBounded &&
            defaultTargetPlatform == TargetPlatform.iOS) {
          break;
        }
        try {
          // A rule deleted meanwhile takes its unstarted runs with it.
          final run = repository.runs
              .where((r) => r['run_id'] == queued['run_id'])
              .firstOrNull;
          if (run == null) continue;
          if (run['status'] == 'deferred') {
            // Parked by a background wake: start over now that the user can
            // answer, unless the slot is past the two-hour catch-up window.
            // Checked right before starting so a stale release cannot linger.
            if (!foreground) continue;
            final scheduled = DateTime.parse(run['slot']['scheduled_at']);
            final fresh = !repository.now().isAfter(
              scheduled.add(const Duration(hours: 2)),
            );
            if (fresh) await purgeScheduleRunStorage(run['run_id']);
            await repository.releaseDeferred(run['run_id'], resume: fresh);
            if (!fresh) continue;
          } else if (run['status'] != 'claimed') {
            continue;
          }
          // A released run too: it may have been parked before this phone
          // joined the Space.
          if (!await _admit(repository.run(run['run_id']))) continue;
          if (_expired) break;
          await _execute(repository.run(run['run_id']));
        } catch (_) {
          // One unreadable run must not starve the rules queued behind it.
          failed = true;
        }
      }
      // Every run this phone won and settled reports to the log, those an
      // interrupted process left `outcome_unknown` included (once each).
      if (BackgroundGate.shared() && space != null) {
        for (final done in repository.runs.where(
          (r) => _ended.contains(r['status']),
        )) {
          try {
            await space!.finished(done, () => storedResult(done['run_id']));
          } catch (_) {
            // Next wake.
          }
        }
      }
      if (failed) throw StateError('run_failed');
      wakeError = null;
    } catch (_) {
      wakeError = '等待下次唤醒或打开应用后继续检查。';
    } finally {
      _changed();
    }
  }

  /// A run that ended while NearSide was not on screen; the page shows the rest.
  Future<void> _announce(String runId, Map definition, String outcome) async {
    if (foreground || _nativeWake == null) return;
    final (title, body) = scheduleOutcomeCopy(definition, outcome);
    final run = repository.runs.where((r) => r['run_id'] == runId).firstOrNull;
    final schedule = run?['schedule_id'];
    try {
      await _nativeWake.notifyResult(
        'schedule.$runId',
        title,
        body,
        message: scheduleNoticeMessage(
          runId,
          outcome,
          manual: run != null && scheduleRunManual(run),
        ),
        // The result stands in for the "time's up" reminder (15 §3.5).
        remind: schedule is String ? noticeTag(schedule) : null,
      );
    } catch (_) {
      // Best effort: the run row already holds the outcome.
    }
  }

  /// Runs [scheduleId] once now on this phone, outside its rule and the
  /// Space's choice of device. Returns the run id; the outcome lands in the
  /// run like any other. In a synced Space the log is read first (paused or
  /// removed there, it does not run) and the run is claimed there, so the
  /// others see it and its result.
  Future<String> runNow(String scheduleId) async {
    if (_disposed) throw StateError('schedule_disposed');
    // One run at a time: a wake or another manual run finishes first, and
    // this one holds the slot until it ends (a wake meanwhile waits on it).
    while (_wakeInFlight != null) {
      await _wakeInFlight;
    }
    if (_disposed) throw StateError('schedule_disposed');
    final done = Completer<void>();
    _wakeInFlight = done.future;
    try {
      final shared = BackgroundGate.shared() ? space : null;
      final refused = await shared?.beforeManual(scheduleId);
      if (refused != null) throw StateError(refused);
      if (_disposed) throw StateError('schedule_disposed');
      final run = await repository.claimManual(scheduleId);
      shared?.claimManual(run);
      await _execute(run);
      return run['run_id'] as String;
    } finally {
      _wakeInFlight = null;
      // A wake asked for meanwhile (a system wake included) got this run
      // instead: the queue is checked now, and whoever waited on this run
      // waits for that check too.
      done.complete(_disposed ? null : wake());
    }
  }

  /// When [scheduleId] last completed on this phone, by its slot.
  DateTime? _lastCompleted(String? scheduleId) {
    DateTime? last;
    for (final r in repository.runs) {
      if (r['schedule_id'] != scheduleId || r['status'] != 'completed') {
        continue;
      }
      final at = DateTime.tryParse(
        ((r['slot'] as Map?)?['scheduled_at'] as String?) ?? '',
      );
      if (at != null && (last == null || at.isAfter(last))) last = at;
    }
    return last;
  }

  @visibleForTesting
  Future<void> executeForTest(Map<String, dynamic> run) => _execute(run);

  Future<void> _execute(Map<String, dynamic> run) async {
    final id = run['run_id'] as String,
        revision = run['control_revision'] as int,
        definition = run['definition'] as Map;
    final store = ConversationStore(
      SecureContextPersistence('nova.schedule.task.$id'),
    );
    final journal = ToolJournal(
      SecureContextPersistence('nova.schedule.tools.$id'),
    );
    // Reserved before the first storage write so a delete cannot race it.
    activeRun = id;
    // A parked run starts again under its own id.
    _expiredRun = null;
    AgentCoreHost? agent;
    var deferred = false, granted = false;
    // A model request has gone out: before that, nothing of the run happened.
    // AgentCoreHost asks [beforeModel] once as the turn starts (before the
    // message is written) and again right before each request, so the
    // second call is the first request.
    var checks = 0;
    bool requested() => checks > 1;
    // The system's time ran out before the first request: nothing has run,
    // so it is parked and starts over in the foreground.
    Future<bool> parkUnstarted() async {
      if (!_expired || requested() || journal.hasUnresolved) return false;
      await repository.checkpoint(
        id,
        revision,
        'deferred',
        reason: 'wake_expired',
      );
      return true;
    }

    Future<void> park() async {
      await repository.checkpoint(
        id,
        revision,
        'deferred',
        reason: 'approval_requires_foreground',
      );
      try {
        await _nativeWake?.notifyWaiting();
      } catch (_) {
        // The run stays parked and is picked up on the next foreground wake.
      }
    }

    try {
      // Admission: a schedule bound to the on-device model, or one whose selected model is now
      // on-device, never creates, binds or starts a task; that model only chats in the foreground.
      final provider = definition['provider'];
      String? modelFailure;
      final config = await resolveModel(failed: (code) => modelFailure = code);
      // The system's time ran out while this was admitted or read: still
      // claimed, it starts on the next wake.
      if (_expired) return;
      if ((provider is String && provider.startsWith('$localModelEndpoint|')) ||
          config?.isLocal == true) {
        await repository.checkpoint(
          id,
          revision,
          'failed',
          reason: 'local_model_unsupported',
        );
        return;
      }
      await store.open();
      await journal.open();
      final taskId = await store.create();
      await repository.bindTask(id, taskId);
      // A definition from the Space runs on this phone's model of the moment,
      // kept for the whole run.
      final bound =
          definition['provider'] == ScheduleRepository.spaceProvider &&
              config != null
          ? '${config.endpoint}|${config.model}'
          : definition['provider'];
      if (config == null || '${config.endpoint}|${config.model}' != bound) {
        await repository.checkpoint(
          id,
          revision,
          'failed',
          // No model at all is its own, fixable reason; a trial model that
          // could not be had says why.
          reason: config == null
              ? modelFailure ?? 'model_settings_required'
              : 'provider_authorization_changed',
        );
        return;
      }
      final scopes = definition['context'] as Map,
          readsMessages = scopes['messages'] == true,
          permission = definition['permission'] ?? 'read_only',
              // Anything but the two known write modes is read-only.
              writes =
              permission == 'confirm' || permission == 'auto',
              // The background engine holds a read-only Life store, so an
              // unattended write there can never land; confirm parks it instead.
              lifeWrites =
              writes && !(headless && permission == 'auto');
      final registry = ToolRegistry(
        snapshot: life.snapshot,
        mutate: life.mutate,
        hasConflict: () => life.hasConflict,
        fetch: SafeWebFetch().fetch,
        guardedFetch: SafeWebFetch().fetch,
        search: search,
        // Connected messages need the messages scope, as on the computer; the
        // processing grant then decides which model receives them.
        readMessages: readsMessages ? readMessages : null,
        workspace: workspace,
        // Each host owns cancellation; native execution coordinates the shared root.
        shell: workspace == null ? null : WorkspaceShell(workspace!),
        allowedNames: {
          if (scopes['life'] == true) ...[
            'life.list',
            'life.get',
            if (lifeWrites) ...['life.create', 'life.update'],
          ],
          if (scopes['web'] == true) ...['web.search', 'web.fetch'],
          if (readsMessages && readMessages != null) 'messages.read',
          if (scopes['workspace'] == true) ...[
            'file.read',
            if (writes) ...['file.write', 'file.edit', 'shell.execute'],
          ],
        },
        automaticExecution: permission == 'auto',
        requireApproval: permission == 'confirm'
            ? (tool, _) => tool.risk != 'read'
            : null,
      );
      final host = agent = AgentCoreHost(
        store: store,
        settings: models,
        tools: ToolRunner(registry: registry, journal: journal),
        // iOS refuses a first lease off screen, which would cancel the run
        // before its first request; an OS wake bounds it through expire().
        backgroundExecution: _systemBounded ? null : BackgroundExecution(),
        clientFactory: clientFactory,
        experienceModel: experienceModel == null
            ? null
            : () async =>
                  await experienceModel!() ??
                  (throw const AgentFailure('model_settings_required')),
        experienceForUnattended: true,
        profileAccessChanged: readsMessages ? messagesAccessChanged : null,
        beforeModel: (config) async {
          if ('${config.endpoint}|${config.model}' != bound ||
              repository.run(id)['control_revision'] != revision) {
            throw StateError('authorization_changed');
          }
          checks++;
        },
      );
      _active = host;
      _changed();
      await repository.checkpoint(id, revision, 'running');
      final language = await savedAppLanguage();
      if (await parkUnstarted()) return;
      if (readsMessages && readMessages == null && headless) {
        // The background engine has neither Feishu nor the Space link open:
        // rather than run without the messages it was made for, the run waits
        // for the app, like one that needs an approval.
        await repository.checkpoint(
          id,
          revision,
          'deferred',
          reason: 'messages_require_foreground',
        );
        try {
          await _nativeWake?.notifyWaiting(
            reason: 'messages_require_foreground',
          );
        } catch (_) {
          // Picked up on the next foreground wake.
        }
        return;
      }
      // The messages window is the runtime's, not the model's guess (board
      // connector-read-1211): since this task last completed, or one period.
      final window = readsMessages && readMessages != null
          ? scheduledMessagesWindow(
              definition['rule'] as Map,
              _lastCompleted(run['schedule_id'] as String?),
              DateTime.now(),
            )
          : null;
      final messagesLine = !readsMessages
          ? ''
          : window == null
          ? '\nConnected messages cannot be read on this device now: say so in the result instead of guessing their content.'
          : '\nConnected messages for this run: call messages.read with since=${window.since.toIso8601String()} and before=${window.before.toIso8601String()} (since this task last completed, or one period), following next_cursor. If coverage is incomplete or the messages are unavailable, say so in the result.';
      await host.send(
        taskId,
        language: language,
        'Scheduled task authorized by the user. Goal: ${definition['goal']}\nAcceptance: ${definition['acceptance']}$messagesLine\nDeliver the result itself as the reply the user reads now (a lesson when the goal is a lesson, the summary when it is a summary), not a log of steps, checks or how the task was run. A denied action or unknown outcome is not success: say so plainly. Do not broaden the selected context or execution scope.',
        userAuthored: false,
        approve: (offer) async {
          if (!foreground && !granted) {
            // Nobody can answer in the background: park the run for the
            // foreground instead of holding the short wake window open.
            // Until something was approved only reads have run, so starting
            // over later repeats no effect.
            deferred = true;
            host.cancel();
            return false;
          }
          await repository.checkpoint(id, revision, 'waiting_approval');
          pendingApproval = offer;
          _approval = Completer<bool>();
          // Leaving the app before the first answer parks the run as well.
          _onBackground = granted
              ? null
              : () {
                  deferred = true;
                  host.cancel();
                  approve(false);
                };
          _changed();
          if (!foreground) {
            _onBackground == null
                ? await _nativeWake?.notifyWaiting()
                : _onBackground!();
          }
          final accepted = await _approval!.future.timeout(
            const Duration(minutes: 2),
            onTimeout: () => false,
          );
          _approval = null;
          _onBackground = null;
          pendingApproval = null;
          if (deferred) return false;
          if (repository.run(id)['control_revision'] != revision) return false;
          await repository.checkpoint(id, revision, 'running');
          _changed();
          final allowed = accepted && foreground && !_disposed;
          granted |= allowed;
          return allowed;
        },
      );
      if (repository.run(id)['control_revision'] != revision) return;
      if (deferred && !journal.hasUnresolved) {
        await park();
        return;
      }
      if (await parkUnstarted()) return;
      final outcome = journal.hasUnresolved
          ? 'outcome_unknown'
          : host.lastTurnCompleted
          ? 'completed'
          : 'failed';
      // The system's time ran out (expire() cancels the host): not a stop.
      final expired = _expiredRun == id && !host.lastTurnCompleted;
      final reason = expired
          ? 'background_expired'
          : host.error ??
                (host.lastTurnCompleted ? null : 'task_not_completed');
      await repository.checkpoint(
        id,
        revision,
        outcome,
        reason: reason,
        // An unexpected exception's text stays in the log, not on the run.
        detail: expired || host.error == null || reason == 'local_chat_failed'
            ? null
            : host.errorDetail,
      );
      await _announce(id, definition, outcome);
    } catch (failure) {
      final current = repository.runs
          .where((r) => r['run_id'] == id)
          .firstOrNull;
      if (current != null &&
          current['control_revision'] == revision &&
          ![
            'completed',
            'failed',
            'outcome_unknown',
            'deferred',
          ].contains(current['status'])) {
        // Nothing has run before the task starts; later the outcome is unknown.
        final status = current['status'],
            bound = status == 'claimed' || status == 'bound';
        if (deferred &&
            (status == 'running' || status == 'waiting_approval') &&
            !journal.hasUnresolved) {
          await park();
        } else if (status == 'running' && await parkUnstarted()) {
          // Ended by the wake's expiry before its first request.
        } else {
          // The exception's text is for the log only: the run keeps its code.
          debugPrint('[Schedule] run $id stopped: $failure');
          await repository.checkpoint(
            id,
            revision,
            bound ? 'failed' : 'outcome_unknown',
            reason: bound
                ? 'initialization_failed'
                : _expiredRun == id
                ? 'background_expired'
                : 'interrupted',
          );
          await _announce(id, definition, bound ? 'failed' : 'outcome_unknown');
        }
      }
    } finally {
      agent?.dispose();
      _active = null;
      activeRun = null;
      pendingApproval = null;
      _approval = null;
      _onBackground = null;
      _changed();
    }
  }

  /// Refuses while that rule is executing here; cancel the run first.
  Future<void> deleteSchedule(String id, int revision) async {
    final active = activeRun;
    if (active != null &&
        repository.runs.any(
          (r) => r['run_id'] == active && r['schedule_id'] == id,
        )) {
      throw StateError('schedule_running');
    }
    await repository.delete(id, revision);
  }

  void approve(bool allow) {
    if (_approval != null && !_approval!.isCompleted) {
      _approval!.complete(allow && foreground);
    }
  }

  Future<void> cancel(String id, int revision) async {
    await repository.cancel(id, revision);
    if (activeRun == id) {
      approve(false);
      _active?.cancel();
    }
  }

  /// Set by [expire] until the next wake: the runs queued behind wait.
  bool _expired = false;

  /// The run [expire] cut off, so it reads as the system's doing rather
  /// than a stop.
  String? _expiredRun;

  void expire() {
    _expired = true;
    // Not on dispose: the app closing a runner is no system deadline.
    if (_active != null && !_disposed) _expiredRun = activeRun;
    approve(false);
    _active?.cancel();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    repository.removeListener(_changed);
    expire();
    unawaited(
      (_wakeInFlight ?? Future.value()).whenComplete(
        () => _nativeWake?.release() ?? Future.value(),
      ),
    );
    super.dispose();
  }
}
