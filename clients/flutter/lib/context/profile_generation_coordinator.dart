import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../personal/local_life.dart';
import '../sync/background_owner.dart';

/// A failed output must not trigger another paid Profile round automatically.
/// Preserve the actual failure for permission, budget and network diagnostics.
class ProfileGenerationTerminalFailure implements Exception {
  const ProfileGenerationTerminalFailure(this.cause);
  final Object cause;
  @override
  String toString() => cause.toString();
}

enum ProfileGenerationPhase {
  waiting,
  working,
  continuing,
  paused,
  blocked,
  failed,
  ready,
}

class ProfileGenerationSnapshot {
  const ProfileGenerationSnapshot({
    required this.scope,
    required this.complete,
    required this.hasResult,
    required this.covered,
    required this.total,
    this.pendingOutput = false,
    this.outputBatches = 0,
  });
  final String scope;
  final bool complete, hasResult, pendingOutput;
  final int outputBatches;
  final int covered, total;
}

/// One foreground application owner. Navigation never creates another scheduler.
/// Durable attempts are written before work; input policy owns model access.
class ProfileGenerationCoordinator extends ChangeNotifier
    with WidgetsBindingObserver {
  ProfileGenerationCoordinator({
    required this.persistence,
    required this.inspect,
    required this.generate,
    required this.cancel,
    required this.failureCode,
    int Function()? processedRecords,
    DateTime Function()? now,
    this.autoSchedule = true,
    this.pauseAfterRound = false,
    this.inputs = const [],
    this.progress,
    this.retryBase = const Duration(seconds: 30),
    this.roundDelay = const Duration(seconds: 3),
    this.onExplicitRetry,
    this.yieldTo,
    this.yieldPoll = const Duration(seconds: 5),
    this.refreshHostCards,
    this.gatedPoll = const Duration(minutes: 10),
    this.allowsRun,
  }) : now = now ?? DateTime.now,
       processedRecords = processedRecords ?? (() => 0);
  final LifePersistence persistence;
  final Future<ProfileGenerationSnapshot?> Function() inspect;
  final Future<void> Function({
    required bool savedObservationsOnly,
    required int? maxNewBatches,
  })
  generate;
  final VoidCallback cancel;

  /// Must return the product's allowlisted error code, never exception prose.
  final String Function(Object) failureCode;
  final int Function() processedRecords;
  final DateTime Function() now;
  final bool autoSchedule;

  /// Bounded acceptance runs finish and persist before stopping new rounds.
  /// Normal application builds leave this false.
  final bool pauseAfterRound;
  final List<Listenable> inputs;
  final Listenable? progress;
  final Duration retryBase, roundDelay;

  /// Called when the user explicitly retries, before the next run starts.
  final VoidCallback? onExplicitRetry;

  /// True while something with priority (a reply streaming to the user) is
  /// using the model: no new round starts, and the check comes back after
  /// [yieldPoll].
  final bool Function()? yieldTo;
  final Duration yieldPoll;

  /// Publishes the cards the host writes without a model (calendar,
  /// reminders, to-dos). It runs even while another device owns background
  /// work: the ownership gate holds model rounds only.
  final Future<void> Function()? refreshHostCards;

  /// How soon a device that does not own background work checks again, so its
  /// host cards stay current and it notices when ownership comes back.
  final Duration gatedPoll;

  /// Whether model rounds may run on this device (D14): the Space's owner
  /// decision, or the user's choice to update here too. Defaults to the
  /// owner decision alone.
  final bool Function()? allowsRun;

  DateTime? _hostCardsAt;

  /// Whether the app left the foreground at any point of the round under
  /// way. A failure of such a round is the system's doing, not the model's.
  bool _backgrounded = false;
  Map<String, dynamic> _record = {};
  Timer? _timer, _heartbeat;
  bool _opened = false,
      _disposed = false,
      _checking = false,
      _foreground = true;
  Future<void>? _opening;
  Future<void> _writes = Future.value();
  ProfileGenerationPhase phase = ProfileGenerationPhase.waiting;
  String? code;
  int covered = 0, total = 0, revision = 0;
  bool get working => phase == ProfileGenerationPhase.working;
  bool get manuallyPaused => _record['manual_pause'] == true;
  bool get hasResult => covered > 0;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start() => _opening ??= _start();
  Future<void> _start() async {
    try {
      final raw = await persistence.read();
      if (raw != null && raw != 'null') {
        final value = jsonDecode(raw);
        if (value is! Map<String, dynamic> || value['version'] != 1) {
          throw const FormatException('generation_state');
        }
        _record = value;
      }
      if (_disposed) return;
      // One-time migration: hard-cap acceptance builds persisted this terminal
      // code with an explicit-retry latch. Accounting-only builds drop the
      // latch (before the explicit-retry early exit) so the run can continue.
      // Manual pause is preserved and repeated starts are idempotent.
      if (_record['terminal_code'] == 'profile_budget_exhausted') {
        // Drop the cap-era fields; every removed budget key shares this prefix.
        final legacy = [
          for (final key in _record.keys)
            if (key == 'terminal_code' ||
                key == 'requires_explicit_retry' ||
                key == 'error_code' ||
                key.startsWith('budget_'))
              key,
        ];
        for (final key in legacy) {
          _record.remove(key);
        }
        _record['retry_count'] = 0;
        _record['stage'] = 'saved';
        await _save();
      }
      if (_record['status'] == 'running') {
        _record['stage'] = 'saved';
        // A round the system ended while the app was in the background is
        // not a failed attempt: it never counts toward the terminal state.
        if (_record['backgrounded'] != true) {
          _record['retry_count'] = (_record['retry_count'] as int? ?? 0) + 1;
          if ((_record['retry_count'] as int) >= 3) {
            _record['terminal_code'] = 'profile_interrupted';
          }
        }
        _record.remove('backgrounded');
        _record['status'] = 'interrupted';
        await _save();
      }
      _opened = true;
      if (manuallyPaused) phase = ProfileGenerationPhase.paused;
      for (final input in inputs) {
        input.addListener(wake);
      }
      progress?.addListener(_notify);
      if (autoSchedule) {
        WidgetsBinding.instance.addObserver(this);
        _foreground =
            WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.inactive;
        _heartbeat = Timer.periodic(const Duration(seconds: 30), (_) => wake());
      }
      wake();
    } catch (_) {
      phase = ProfileGenerationPhase.blocked;
      code = 'generation_state_unavailable';
      _notify();
    }
  }

  Future<void> _save() {
    final encoded = jsonEncode({'version': 1, ..._record});
    final next = _writes.then((_) => persistence.write(encoded));
    _writes = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  void wake() {
    if (_disposed || !_opened || !_foreground || !autoSchedule) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 300), () => unawaited(poll()));
  }

  void _schedule() {
    if (_disposed || !_foreground || !autoSchedule) return;
    _timer?.cancel();
    final at = _record['next_at'] as int? ?? now().millisecondsSinceEpoch;
    final delay = Duration(
      milliseconds: math.max(300, at - now().millisecondsSinceEpoch),
    );
    _timer = Timer(delay, () => unawaited(poll()));
  }

  Future<void> poll() async {
    if (!_opened || _disposed || !_foreground || _checking) return;
    if (!(allowsRun?.call() ?? BackgroundGate.allows(BackgroundWork.all))) {
      // The 30 s heartbeat wakes this often; the host cards need no more
      // than one refresh a minute.
      final at = now();
      if (_hostCardsAt == null ||
          at.difference(_hostCardsAt!) >= const Duration(minutes: 1)) {
        _hostCardsAt = at;
        _checking = true;
        try {
          await refreshHostCards?.call();
        } catch (_) {
          // Host cards are a head start; the owner's run covers the records.
        } finally {
          _checking = false;
        }
      }
      if (_disposed || !_foreground || !autoSchedule) return;
      _timer?.cancel();
      _timer = Timer(gatedPoll, () => unawaited(poll()));
      return;
    }
    if (manuallyPaused) {
      phase = ProfileGenerationPhase.paused;
      _notify();
      return;
    }
    if (_record['requires_explicit_retry'] == true &&
        _record['terminal_code'] is String) {
      phase = ProfileGenerationPhase.blocked;
      code = _record['terminal_code'] as String;
      _notify();
      return;
    }
    if (yieldTo?.call() ?? false) {
      _timer?.cancel();
      if (autoSchedule) _timer = Timer(yieldPoll, () => unawaited(poll()));
      return;
    }
    _checking = true;
    try {
      final snapshot = await inspect();
      if (_disposed || !_foreground || manuallyPaused) return;
      if (snapshot == null) {
        phase = ProfileGenerationPhase.waiting;
        code = null;
        _notify();
        return;
      }
      covered = snapshot.covered;
      total = snapshot.total;
      if (_record['scope'] != snapshot.scope) {
        _record = {
          'scope': snapshot.scope,
          'stage': 'saved',
          'last_covered': snapshot.covered,
          'retry_count': 0,
        };
      }
      if (snapshot.complete) {
        _record['completed'] = true;
        phase = ProfileGenerationPhase.ready;
        code = null;
        _notify();
        return;
      }
      if (_record['terminal_code'] != null) {
        phase = ProfileGenerationPhase.blocked;
        code = _record['terminal_code'] as String;
        _notify();
        return;
      }
      final nextAt = _record['next_at'] as int? ?? 0;
      if (nextAt > now().millisecondsSinceEpoch) {
        phase = _record['error_code'] == null
            ? ProfileGenerationPhase.continuing
            : ProfileGenerationPhase.failed;
        code = _record['error_code'] as String?;
        _notify();
        _schedule();
        return;
      }
      _record['completed'] = false;
      final savedOnly = _record['stage'] == 'saved';
      final before = _record['last_covered'] as int? ?? 0;
      _record['status'] = 'running';
      _record.remove('backgrounded');
      _backgrounded = false;
      // A process killed during a request cannot immediately replay on restart.
      _record['next_at'] = now()
          .add(const Duration(minutes: 2))
          .millisecondsSinceEpoch;
      await _save();
      if (!_disposed && !_foreground) {
        // Left during the save: not a failed attempt, and no 2-minute wait.
        _backgrounded = true;
        _record['backgrounded'] = true;
        _record.remove('next_at');
        await _save();
      }
      if (_disposed || !_foreground || manuallyPaused) return;
      phase = ProfileGenerationPhase.working;
      code = null;
      _notify();
      try {
        await generate(
          savedObservationsOnly: savedOnly,
          maxNewBatches: savedOnly ? 0 : 4,
        );
        if (_disposed) return;
        final after = await inspect();
        if (_disposed) return;
        _record['stage'] = after?.pendingOutput == true ? 'saved' : 'collect';
        _record['retry_count'] = 0;
        _record.remove('error_code');
        _record['last_covered'] = math.max(before, processedRecords());
        if (after != null && after.scope == snapshot.scope) {
          covered = after.covered;
          total = after.total;
          _record['completed'] = after.complete;
        }
        phase = _record['completed'] == true
            ? ProfileGenerationPhase.ready
            : ProfileGenerationPhase.continuing;
        final publicationAdvanced =
            after != null &&
            after.scope == snapshot.scope &&
            (after.outputBatches > snapshot.outputBatches ||
                after.covered > snapshot.covered ||
                after.hasResult && !snapshot.hasResult);
        if (_record['completed'] != true &&
            processedRecords() <= before &&
            !publicationAdvanced) {
          final retries = (_record['no_progress_count'] as int? ?? 0) + 1;
          _record['no_progress_count'] = retries;
          _record['retry_count'] = retries;
          _record['error_code'] = code = 'profile_no_progress';
          if (retries >= 3) _record['terminal_code'] = code;
          phase = retries >= 3
              ? ProfileGenerationPhase.blocked
              : ProfileGenerationPhase.failed;
        } else {
          _record.remove('no_progress_count');
        }
        revision++;
      } catch (error) {
        if (_disposed) return;
        code = failureCode(error);
        final explicitRetry = error is ProfileGenerationTerminalFailure;
        final progressed = processedRecords() > before;
        _record['last_covered'] = math.max(before, processedRecords());
        if (!explicitRetry &&
            (savedOnly &&
                    {
                      'profile_no_saved_observations',
                      'profile_no_progress',
                      'profile_result_more_complete',
                    }.contains(code) ||
                progressed &&
                    {
                      'profile_round_no_observations',
                      'profile_result_more_complete',
                    }.contains(code))) {
          _record['stage'] = 'collect';
          // A cache-only probe is not a successful paid retry. Preserve the
          // failure count so network errors cannot alternate forever with misses.
          if (!savedOnly) _record['retry_count'] = 0;
          _record.remove('error_code');
          code = null;
          phase = ProfileGenerationPhase.continuing;
        } else if (!explicitRetry &&
            (manuallyPaused ||
                !_foreground &&
                    {'cancelled', 'profile_cancelled'}.contains(code))) {
          phase = manuallyPaused
              ? ProfileGenerationPhase.paused
              : ProfileGenerationPhase.continuing;
        } else if (!explicitRetry &&
            _backgrounded &&
            _backgroundInterruption.contains(code)) {
          // The app was not in the foreground: a dropped connection, a
          // timeout or an expired lease is expected there. Saved stages
          // stay; the next round picks up without counting this one.
          _record['stage'] = 'saved';
          _record.remove('error_code');
          code = null;
          phase = ProfileGenerationPhase.continuing;
        } else {
          if (code != 'profile_no_progress') _record['stage'] = 'saved';
          final count = (_record['retry_count'] as int? ?? 0) + 1;
          _record['retry_count'] = count;
          _record['error_code'] = code;
          final terminal =
              explicitRetry ||
              {
                'authorization_changed',
                'processing_not_allowed',
                'processing_consent_required',
                'local_host_required',
                'provider_changed',
                'model_required',
                'connector_unavailable',
                'source_expired',
                'profile_checkpoint_storage_full',
                'profile_budget_unavailable',
                'profile_budget_usage_invalid',
                'profile_budget_usage_exceeds_reservation',
                'profile_selection_invalid',
                'profile_timeline_checkpoint_invalid',
                'profile_timeline_invalid',
                'profile_timeline_partial',
                'profile_result_capacity',
                'profile_context_too_large',
              }.contains(code) ||
              count >= 3;
          if (terminal) {
            _record['terminal_code'] = code;
            if (explicitRetry) _record['requires_explicit_retry'] = true;
          }
          phase = terminal
              ? ProfileGenerationPhase.blocked
              : ProfileGenerationPhase.failed;
        }
      }
      if (_disposed) return;
      if (pauseAfterRound) {
        _record['manual_pause'] = true;
        _record['stage'] = 'saved';
      }
      _record['status'] = manuallyPaused ? 'paused' : 'idle';
      if (manuallyPaused) phase = ProfileGenerationPhase.paused;
      final retries = _record['retry_count'] as int? ?? 0;
      _record['next_at'] = now()
          .add(
            retries == 0
                ? roundDelay
                : retryBase * (1 << math.min(retries - 1, 4)),
          )
          .millisecondsSinceEpoch;
      await _save();
      _notify();
      if (_record['completed'] != true &&
          _record['terminal_code'] == null &&
          !manuallyPaused) {
        _schedule();
      }
    } catch (error) {
      if (!_disposed) {
        phase = ProfileGenerationPhase.blocked;
        code = failureCode(error);
        _notify();
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> pause() async {
    _record['manual_pause'] = true;
    _record['stage'] = 'saved';
    phase = ProfileGenerationPhase.paused;
    _timer?.cancel();
    cancel();
    _notify();
    try {
      await _save();
    } catch (_) {
      code = 'generation_state_unavailable';
    }
  }

  Future<void> retry() async {
    onExplicitRetry?.call();
    _record.remove('manual_pause');
    _record.remove('terminal_code');
    _record.remove('requires_explicit_retry');
    _record.remove('error_code');
    _record.remove('no_progress_count');
    _record['retry_count'] = 0;
    _record['next_at'] = 0;
    phase = ProfileGenerationPhase.waiting;
    code = null;
    try {
      await _save();
      wake();
    } catch (_) {
      phase = ProfileGenerationPhase.blocked;
      code = 'generation_state_unavailable';
    }
    _notify();
  }

  /// What leaving the foreground does to a request: the connection drops,
  /// the reply is cut short or the time runs out. Only these are forgiven;
  /// any other failure means the same wherever the app is.
  static const _backgroundInterruption = {
    'cancelled',
    'profile_cancelled',
    'profile_deadline',
    'model_request_failed',
    'model_response_failed',
    'model_timeout',
    'model_stream_interrupted',
  };

  void setForeground(bool value) {
    _foreground = value;
    if (!value) {
      if (working || _record['status'] == 'running') {
        _backgrounded = true;
        _record['backgrounded'] = true;
        unawaited(_save().catchError((Object _) {}));
      }
      _timer?.cancel();
      // Stop new rounds, but let an already paid bounded round finish and save.
    } else {
      wake();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    setForeground(state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _heartbeat?.cancel();
    cancel();
    for (final input in inputs) {
      input.removeListener(wake);
    }
    progress?.removeListener(_notify);
    if (autoSchedule) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
