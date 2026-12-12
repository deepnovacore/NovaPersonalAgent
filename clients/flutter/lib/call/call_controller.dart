import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import '../voice/voice_provider.dart';
import 'call_answering.dart';
import 'call_platform.dart';
import 'call_records.dart';
import 'call_session.dart';
import 'call_task.dart';
import '../persona/persona.dart' show named;

/// A call waiting for the owner's decision. Editable until confirmed.
class CallProposal {
  CallProposal(this.task, this.readiness, this.voice);
  CallTask task;
  CallReadiness readiness;

  /// Whether a voice service is configured for the agent to speak with.
  bool voice;
  bool get ready => readiness.ready && voice;
  final decision = Completer<CallTask?>();
}

/// Entry point for "call this number about this". Every call needs the owner
/// to confirm the exact number and purpose on screen; nothing dials without it.
class CallController extends ChangeNotifier {
  CallController({
    required this.platform,
    required this.createProvider,
    required this.present,
    this.voiceReady,
    this.openVoiceSettings,
    this.beforeCall,
    this.afterCall,
    this.loadMonitor,
    this.saveMonitor,
    this.loadAnswering,
    this.saveAnswering,
    this.deliverMessage,
    this.records,
    this.language = _zh,
    this.confirmWindow = const Duration(minutes: 2),
    this.clock = DateTime.now,
  });
  static String _zh() => 'zh';
  final CallPlatform platform;

  /// The owner's configured voice service, or null when none is set up.
  final Future<VoiceProvider?> Function() createProvider;

  /// Cheap check that a voice service is configured; assumed true when absent.
  final Future<bool> Function()? voiceReady;
  final Future<void> Function()? openVoiceSettings;

  /// Shows the call surface, which follows this controller until it is idle.
  final void Function() present;

  /// Releases the microphone and speaker held by a live voice chat, and
  /// restores them afterwards.
  final Future<void> Function()? beforeCall;
  final Future<void> Function(CallOutcome outcome)? afterCall;
  final String Function() language;
  final Duration confirmWindow;

  /// The owner's saved listening choice, kept across calls.
  final Future<CallMonitorMode?> Function()? loadMonitor;
  final Future<void> Function(CallMonitorMode mode)? saveMonitor;
  CallMonitorMode monitorMode = CallMonitorMode.farEnd;
  bool _monitorLoaded = false;

  /// Answering incoming calls: the saved choices, and where a finished call's
  /// message for the owner goes (their main conversation).
  final Future<CallAnsweringConfig> Function()? loadAnswering;
  final Future<void> Function(CallAnsweringConfig config)? saveAnswering;
  final Future<void> Function(String text)? deliverMessage;

  /// The owner's call log; null keeps no log.
  final CallRecordStore? records;
  final DateTime Function() clock;
  CallAnsweringConfig answering = const CallAnsweringConfig();
  StreamSubscription<Map<String, Object?>>? _events;
  String? _pendingOffer;
  final _goneOffers = <String>{};
  static const answerSeconds = 180;

  CallProposal? proposal;
  CallSession? session;
  CallOutcome? outcome;

  /// The outgoing call the pending `phone_call` request placed, while that
  /// request runs; never an answered incoming call or an earlier call.
  /// Null once that call ends, even while its record is still being written,
  /// so an incoming call answered meanwhile is never taken for it.
  CallSession? get placedCall =>
      _placing && identical(session, _placed) ? _placed : null;

  /// A `phone_call` request is between its proposal and its result.
  bool get placing => _placing;
  bool _placing = false;
  CallSession? _placed;
  bool get idle =>
      !_requesting &&
      proposal == null &&
      session == null &&
      _pendingOffer == null;

  /// A request is between its first check and its proposal: no second one
  /// may start meanwhile.
  bool _requesting = false;

  /// Called once by the app: restores the answering choices, tells the native
  /// side, and starts listening for offers.
  Future<void> start() async {
    if (_events != null) return;
    _events = platform.events.listen(_onEvent);
    try {
      answering = await loadAnswering?.call() ?? answering;
    } catch (_) {}
    notifyListeners();
    await _push();
    unawaited(refreshStanding());
  }

  Future<void> setAnswering(CallAnsweringConfig config) async {
    answering = config;
    notifyListeners();
    try {
      await saveAnswering?.call(config);
    } catch (_) {}
    await _push();
    unawaited(refreshStanding());
  }

  /// Answering is on and could really pick up: the phone is set up and a
  /// voice service is there. Null until first checked.
  bool? standingBy;

  Future<void> refreshStanding() async {
    var next = false;
    if (answering.enabled) {
      try {
        next = (await platform.status()).ready && await _voice();
      } catch (_) {}
    }
    if (next == standingBy) return;
    standingBy = next;
    notifyListeners();
  }

  Future<void> _push() async {
    try {
      await platform.configureAnswering(answering);
    } catch (_) {}
  }

  bool _disposed = false;

  /// Work that outlives the page (a call finishing) must not notify a
  /// disposed controller.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_events?.cancel());
    final live = session;
    if (live != null) unawaited(live.hangup());
    super.dispose();
  }

  void _onEvent(Map<String, Object?> e) {
    final offer = e['offerId'];
    if (offer is! String) return;
    switch (e['type']) {
      case 'incoming_offer':
        final number = e['number'];
        unawaited(_offered(offer, number: number is String ? number : ''));
      case 'offer_gone':
        if (_pendingOffer == offer) _goneOffers.add(offer);
    }
  }

  Future<void> _decline(String offer) async {
    try {
      await platform.declineOffer(offer);
    } catch (_) {}
  }

  Future<void> _tell(String title, String text) async {
    try {
      await platform.notifyResult(title, text);
    } catch (_) {}
  }

  /// The owner tapped "Let NearSide answer". Quiet: no call sheet is presented.
  Future<void> _offered(String offer, {String number = ''}) async {
    if (!idle || !answering.enabled) {
      await _decline(offer);
      return;
    }
    _pendingOffer = offer;
    final zh = language() == 'zh';
    var prepared = false;
    final CallOutcome? result;
    try {
      result = await _answer(offer, zh, () => prepared = true);
    } finally {
      session = null;
      _forget(offer);
      notifyListeners();
    }
    if (result == null) return;
    // Codes and durations only: never the number or what was said.
    debugPrint(
      '[NovaCall] answered ended status=${result.status.name} '
      'reason=${result.reason} connected_ms=${result.connectedMs} '
      'lines=${result.transcript.length}',
    );
    if (result.connectedMs > 0) {
      await _report(result, zh);
      await _log(result, incoming: true, number: number);
    } else if (result.status == CallStatus.failed &&
        result.reason != 'offer_gone') {
      // The owner let NearSide answer and it could not: never leave that silent.
      await _tell(
        named(zh ? 'NearSide 没接上这通电话' : 'NearSide could not take the call'),
        zh
            ? '语音服务连接太慢或不可用，这通电话没有被接起。'
            : 'The voice service was too slow or unavailable, so the call was not picked up.',
      );
    }
    if (prepared) {
      try {
        await afterCall?.call(result);
      } catch (_) {}
    }
  }

  /// Null when the offer was declined or dropped before any call began.
  Future<CallOutcome?> _answer(
    String offer,
    bool zh,
    void Function() prepared,
  ) async {
    VoiceProvider? provider;
    try {
      provider = await createProvider();
      if (provider == null) {
        await _decline(offer);
        await _tell(
          named('NearSide'),
          named(
            zh
                ? '没有设置语音服务，NearSide 没能接这通电话。请在 NearSide 的语音设置里配置。'
                : "No voice service is set up, so NearSide could not answer. Set one up in NearSide's voice settings.",
          ),
        );
        return null;
      }
      if (_goneOffers.contains(offer)) {
        await _quietly(provider.close);
        return null;
      }
      await beforeCall?.call();
      prepared();
      final live = session = CallSession.answering(
        platform: platform,
        provider: provider,
        ownerName: answering.ownerName,
        note: answering.note,
        greeting: answering.greeting,
        language: language(),
        maxSeconds: answerSeconds,
        begin: (p) {
          if (_goneOffers.contains(offer)) {
            throw PlatformException(code: 'offer_gone');
          }
          return p.answer(offer, maxSeconds: answerSeconds);
        },
      )..addListener(notifyListeners);
      notifyListeners();
      final done = await live.run();
      live.removeListener(notifyListeners);
      return done;
    } catch (_) {
      await _quietly(() async => provider?.close());
      return const CallOutcome(CallStatus.failed, reason: 'calls_unavailable');
    }
  }

  void _forget(String offer) {
    if (_pendingOffer == offer) _pendingOffer = null;
    _goneOffers.remove(offer);
  }

  Future<void> _report(CallOutcome r, bool zh) async {
    final seconds = (r.connectedMs / 1000).round().clamp(1, 86400);
    final at = clock().subtract(Duration(milliseconds: r.connectedMs));
    String two(int n) => n.toString().padLeft(2, '0');
    final time = '${two(at.hour)}:${two(at.minute)}';
    final lines = StringBuffer(
      named(
        zh
            ? '📞 NearSide 替你接了一通电话 · $time · 约 $seconds 秒'
            : '📞 NearSide took a call for you · $time · about $seconds s',
      ),
    );
    if (r.result.isNotEmpty) {
      lines.write('\n\n${zh ? '结果' : 'Result'}: ${r.result}');
    }
    // With a call log, what was said stays in it (encrypted on this phone)
    // rather than in the chat, which a remote model may read back.
    if (records != null) {
      lines.write(
        zh
            ? '\n\n文字记录在「AI 接打电话 › 记录」。'
            : '\n\nThe transcript is in AI calls › Log.',
      );
    } else if (r.transcript.isNotEmpty) {
      lines.write('\n');
      for (final c in r.transcript) {
        final who = c.agent ? named('NearSide') : (zh ? '对方' : 'Caller');
        lines.write('\n$who${zh ? '：' : ': '}${c.text.trim()}');
      }
    }
    if (r.status == CallStatus.takenOver) {
      lines.write(
        zh ? '\n\n（你中途接管了这通电话。）' : '\n\n(You took over the call partway.)',
      );
    } else if (r.status == CallStatus.failed) {
      lines.write(
        zh
            ? '\n\n（通话中途出了问题，记录可能不完整，建议回拨确认。）'
            : '\n\n(Something went wrong during the call; the record may be incomplete. Consider calling back.)',
      );
    }
    await _quietly(() async => deliverMessage?.call(lines.toString()));
    final summary = r.result.isEmpty
        ? (zh ? '点开查看通话记录' : 'Open NearSide for the call record')
        : String.fromCharCodes(r.result.runes.take(120));
    await _tell(
      named(zh ? 'NearSide 替你接了一通电话' : 'NearSide took a call for you'),
      summary,
    );
  }

  Future<void> _log(
    CallOutcome result, {
    required bool incoming,
    String number = '',
    String callee = '',
    String goal = '',
  }) => _quietly(
    () async => records?.add(
      CallRecord.fromOutcome(
        result,
        incoming: incoming,
        endedAt: clock(),
        number: number,
        callee: callee,
        goal: goal,
      ),
    ),
  );

  static Future<void> _quietly(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {}
  }

  /// Tool entry. Returns a result for the model; never throws to it.
  Future<Map<String, dynamic>> request(Map<String, dynamic> arguments) async {
    if (!idle) return {'status': 'refused', 'reason': 'call_in_progress'};
    _requesting = true;
    try {
      return await _request(arguments);
    } finally {
      _requesting = false;
    }
  }

  Future<Map<String, dynamic>> _request(Map<String, dynamic> arguments) async {
    final CallTask task;
    try {
      final parsed = CallTask.fromArguments(arguments, language: language());
      final number = await platform.validate(parsed.number);
      task = parsed.copyWith(
        number: number,
        candidates: await _validCandidates(parsed.candidates, number),
      );
    } on FormatException catch (e) {
      return {'status': 'refused', 'reason': 'invalid_${e.message}'};
    } on PlatformException catch (e) {
      return {'status': 'refused', 'reason': e.code};
    } catch (_) {
      return {'status': 'refused', 'reason': 'calls_unavailable'};
    }
    final CallReadiness readiness;
    try {
      readiness = await platform.status();
    } catch (_) {
      return {'status': 'refused', 'reason': 'calls_unavailable'};
    }
    if (!readiness.supported) {
      return {'status': 'refused', 'reason': 'unsupported'};
    }
    await ensureMonitorLoaded();
    final voice = await _voice();
    final pending = proposal = CallProposal(task, readiness, voice);
    _requesting = false;
    outcome = null;
    _placing = true;
    _placed = null;
    notifyListeners();
    present();
    try {
      return await _decideAndRun(pending);
    } finally {
      _placing = false;
      _placed = null;
    }
  }

  Future<Map<String, dynamic>> _decideAndRun(CallProposal pending) async {
    final confirmed = await pending.decision.future.timeout(
      confirmWindow,
      onTimeout: () => null,
    );
    if (!pending.decision.isCompleted) pending.decision.complete(null);
    // Who was called, for the call card in the conversation.
    Map<String, dynamic> named(CallOutcome o, CallTask t) => {
      ...o.toToolResult(),
      if (t.callee.isNotEmpty) 'callee': t.callee,
    };
    if (confirmed == null) {
      if (identical(proposal, pending)) proposal = null;
      notifyListeners();
      return named(
        const CallOutcome(CallStatus.declined, reason: 'owner_declined'),
        pending.task,
      );
    }
    final result = await _run(confirmed);
    return named(result, confirmed);
  }

  /// The candidates the platform accepts, with their dialable numbers. Others
  /// are dropped. When any were supplied, the task's own [number] stays
  /// choosable: it leads the list unless a candidate already carries it.
  Future<List<CallCandidate>> _validCandidates(
    List<CallCandidate> supplied,
    String number,
  ) async {
    if (supplied.isEmpty) return const [];
    final valid = <CallCandidate>[];
    for (final c in supplied) {
      try {
        final dialable = await platform.validate(c.number);
        if (!valid.any((v) => v.number == dialable)) {
          valid.add(c.withNumber(dialable));
        }
      } catch (_) {}
    }
    if (!valid.any((c) => c.number == number)) {
      valid.insert(0, CallCandidate(name: '', number: number));
    }
    return List.unmodifiable(valid.take(CallTask.maxCandidates));
  }

  /// Reads the saved choice once; later changes go through [setMonitor].
  Future<void> ensureMonitorLoaded() async {
    if (_monitorLoaded) return;
    _monitorLoaded = true;
    try {
      monitorMode = await loadMonitor?.call() ?? monitorMode;
    } catch (_) {}
  }

  /// Saved for the next call; a call already in progress keeps its mode.
  Future<void> setMonitor(CallMonitorMode mode) async {
    monitorMode = mode;
    _monitorLoaded = true;
    notifyListeners();
    try {
      await saveMonitor?.call(mode);
    } catch (_) {}
  }

  Future<void> refreshReadiness() async {
    final pending = proposal;
    if (pending == null) return;
    try {
      pending.readiness = await platform.status();
    } catch (_) {}
    pending.voice = await _voice();
    notifyListeners();
  }

  Future<bool> _voice() async {
    try {
      return await voiceReady?.call() ?? true;
    } catch (_) {
      return false;
    }
  }

  Future<void> setUpVoice() async {
    try {
      await openVoiceSettings?.call();
    } catch (_) {}
    await refreshReadiness();
  }

  /// One-time setup from the confirmation card. Returns a failure code or null.
  Future<String?> setUp() async {
    String? error;
    try {
      error = await platform.prepare();
      if (error == null && !await platform.requestPhonePermission()) {
        error = 'phone_permission_denied';
      }
    } catch (_) {
      error = 'calls_unavailable';
    }
    await refreshReadiness();
    return error;
  }

  void confirm(CallTask edited) {
    final pending = proposal;
    if (pending == null || pending.decision.isCompleted) return;
    if (!pending.ready) return;
    pending.decision.complete(edited);
  }

  void decline() {
    final pending = proposal;
    if (pending != null && !pending.decision.isCompleted) {
      pending.decision.complete(null);
    }
  }

  void dismissOutcome() {
    outcome = null;
    notifyListeners();
  }

  Future<CallOutcome> _run(CallTask task) async {
    CallOutcome result;
    try {
      // The number may have been edited on the card.
      final number = await platform.validate(task.number);
      final provider = await createProvider();
      if (provider == null) {
        result = const CallOutcome(
          CallStatus.failed,
          reason: 'voice_not_configured',
        );
      } else {
        await beforeCall?.call();
        // The page went away while the call was being set up: dial nothing.
        if (_disposed) {
          await _quietly(provider.close);
          throw StateError('call_controller_disposed');
        }
        final live = session = _placed = CallSession(
          platform: platform,
          provider: provider,
          task: task.copyWith(number: number),
          monitorMode: monitorMode,
        )..addListener(notifyListeners);
        proposal = null;
        notifyListeners();
        result = await live.run();
        live.removeListener(notifyListeners);
      }
    } on PlatformException catch (e) {
      result = CallOutcome(CallStatus.failed, reason: e.code);
    } catch (_) {
      result = const CallOutcome(
        CallStatus.failed,
        reason: 'calls_unavailable',
      );
    }
    // Codes and durations only: never the number or what was said.
    debugPrint(
      '[NovaCall] ended status=${result.status.name} reason=${result.reason} '
      'connected_ms=${result.connectedMs} lines=${result.transcript.length}',
    );
    proposal = null;
    session = null;
    outcome = result;
    notifyListeners();
    // A call nothing was dialled for (declined, set-up failures) is no record.
    if (result.connectedMs > 0 ||
        const [
          CallStatus.unanswered,
          CallStatus.busy,
          CallStatus.noVoice,
        ].contains(result.status)) {
      await _log(
        result,
        incoming: false,
        number: task.number,
        callee: task.callee,
        goal: task.goal,
      );
    }
    try {
      await afterCall?.call(result);
    } catch (_) {}
    return result;
  }
}
