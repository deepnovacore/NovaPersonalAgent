import 'dart:async';

import 'package:flutter/foundation.dart';

import 'avatar_contract.dart';
import 'avatar_synced_voice_provider.dart';

abstract interface class AvatarCallHost {
  bool get muted;
  Future<void> toggleMute();
  Future<void> stop();
  void setAvatarEnabled(bool on);

  /// Fires when [muted] may have changed outside the call page.
  Listenable? get changes;
}

class AvatarCallController implements AvatarCallState {
  AvatarCallController({
    required this._look,
    this._lookFor,
    required AvatarCallFeed feed,
    required AvatarCallHost host,
    this.showStats = false,
    this.onMattingChanged,
    Duration Function()? uptime,
  }) : _feed = feed,
       _host = host {
    final stopwatch = Stopwatch()..start();
    _uptime = uptime ?? (() => stopwatch.elapsed);
    micMuted.value = _desiredMute = host.muted;
    host.changes?.addListener(_hostChanged);
    feed.frame.addListener(_refresh);
    feed.phase.addListener(_refresh);
    feed.stats.addListener(_refresh);
    feed.matting.addListener(_refresh);
    feed.mattingRequested.addListener(_refresh);
    _subscription = feed.turns.listen(_onTurn);
    _refresh();
  }

  final AvatarLook _look;
  final AvatarLook? Function(String character)? _lookFor;

  /// The relay's verified character, when reported, selects the look;
  /// otherwise the look given at construction.
  @override
  AvatarLook get look => switch (_feed.character.value) {
    final String character => _lookFor?.call(character) ?? _look,
    null => _look,
  };
  final AvatarCallFeed _feed;
  @override
  ValueListenable<AvatarCallMode> get mode => _feed.mode;
  final AvatarCallHost _host;
  final bool showStats;
  final void Function(bool)? onMattingChanged;
  @override
  final ValueNotifier<AvatarMattingState> matting = ValueNotifier(
    const AvatarMattingState(),
  );

  @override
  final ValueNotifier<bool> mattingRequested = ValueNotifier(false);

  @override
  void setMattingEnabled(bool enabled) {
    if (!_ended) onMattingChanged?.call(enabled);
  }

  late final Duration Function() _uptime;
  late final StreamSubscription<AvatarFeedEvent> _subscription;
  Timer? _timer;
  Duration? _started;
  Future<void>? _stopping;
  bool _ended = false, _disposed = false, _muting = false;
  bool _desiredMute = false;

  @override
  final ValueNotifier<AvatarFrame?> frame = ValueNotifier<AvatarFrame?>(null);
  @override
  final ValueNotifier<AvatarCallPhase> phase = ValueNotifier(
    AvatarCallPhase.connecting,
  );
  @override
  final ValueNotifier<List<AvatarTurn>> turns = ValueNotifier<List<AvatarTurn>>(
    const [],
  );
  @override
  final ValueNotifier<Duration> elapsed = ValueNotifier(Duration.zero);
  @override
  final ValueNotifier<bool> micMuted = ValueNotifier(false);
  @override
  final ValueNotifier<bool> userCameraOn = ValueNotifier(false);
  @override
  final ValueNotifier<bool> novaVideoOn = ValueNotifier(true);
  @override
  final ValueNotifier<AvatarSyncStats?> stats = ValueNotifier<AvatarSyncStats?>(
    null,
  );

  void _refresh() {
    if (_ended) return;
    matting.value = _feed.matting.value;
    mattingRequested.value = _feed.mattingRequested.value;
    final sourcePhase = _feed.phase.value;
    if (sourcePhase == AvatarCallPhase.ended) {
      _end();
      return;
    }
    if (sourcePhase == AvatarCallPhase.failed) {
      _updateElapsed();
      _timer?.cancel();
    }
    phase.value = novaVideoOn.value || sourcePhase == AvatarCallPhase.failed
        ? sourcePhase
        : AvatarCallPhase.voiceOnly;
    frame.value = novaVideoOn.value ? _feed.frame.value : null;
    stats.value = showStats ? _feed.stats.value : null;
    if (_started == null &&
        (phase.value == AvatarCallPhase.live ||
            phase.value == AvatarCallPhase.voiceOnly)) {
      _started = _uptime();
      _timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _updateElapsed(),
      );
    }
  }

  void _updateElapsed() {
    if (_started == null || _disposed) return;
    final duration = _uptime() - _started!;
    if (duration > elapsed.value) elapsed.value = duration;
  }

  void _onTurn(AvatarFeedEvent event) {
    if (_ended) return;
    final (id, role) = switch (event) {
      UserText(:final itemId) => (itemId, AvatarTurnRole.user),
      NovaText(:final turnId) => (turnId, AvatarTurnRole.nova),
      NovaTurnEnded(:final turnId) => (turnId, AvatarTurnRole.nova),
    };
    final list = [...turns.value];
    final index = list.indexWhere((turn) => turn.id == id && turn.role == role);
    final previous = index < 0 ? null : list[index];
    if (previous?.interrupted == true) return;
    var text = previous?.text ?? '';
    if (event is NovaText) {
      text += event.delta;
    } else if (event is NovaTurnEnded &&
        event.interrupted &&
        event.fullText.length > text.length) {
      // Only an interrupted turn needs the text that was never played, to draw
      // the struck-through tail. A normal end keeps the paced text: the rest
      // is still being spoken and arrives with the playhead.
      text = event.fullText;
    }
    final next = switch (event) {
      UserText(:final text, :final isFinal) => AvatarTurn(
        id: id,
        role: role,
        text: text,
        isFinal: isFinal,
      ),
      NovaText() => AvatarTurn(
        id: id,
        role: role,
        text: text,
        isFinal: previous?.isFinal ?? false,
      ),
      NovaTurnEnded(:final interrupted, :final spokenChars) => AvatarTurn(
        id: id,
        role: role,
        text: text,
        isFinal: true,
        interrupted: interrupted,
        spokenChars: interrupted ? spokenChars?.clamp(0, text.length) : null,
      ),
    };
    if (index < 0) {
      list.add(next);
    } else {
      list[index] = next;
    }
    if (list.length > 200) list.removeRange(0, list.length - 200);
    turns.value = List.unmodifiable(list);
  }

  @override
  void setMicMuted(bool muted) {
    if (_ended) return;
    _desiredMute = muted;
    if (!_muting) unawaited(_syncMute());
  }

  Future<void> _syncMute() async {
    _muting = true;
    try {
      while (!_ended && _host.muted != _desiredMute) {
        final before = _host.muted;
        await _host.toggleMute();
        if (_host.muted == before) break;
      }
    } catch (_) {
      // Keep displaying the actual host state when the device rejects a toggle.
    } finally {
      _muting = false;
      if (!_ended) micMuted.value = _host.muted;
    }
  }

  @override
  void setUserCamera(bool on) {
    if (_ended) return;
    // No uplink camera in this client: the switch only reflects the request.
    userCameraOn.value = on;
  }

  @override
  void setNovaVideo(bool on) {
    if (_ended || novaVideoOn.value == on) return;
    _host.setAvatarEnabled(on);
    novaVideoOn.value = on;
    _refresh();
  }

  void _hostChanged() {
    if (_ended || _muting) return;
    micMuted.value = _desiredMute = _host.muted;
  }

  void _end() {
    if (_ended) return;
    _ended = true;
    _host.changes?.removeListener(_hostChanged);
    userCameraOn.value = false;
    _updateElapsed();
    _timer?.cancel();
    _feed.frame.removeListener(_refresh);
    _feed.phase.removeListener(_refresh);
    _feed.stats.removeListener(_refresh);
    _feed.matting.removeListener(_refresh);
    _feed.mattingRequested.removeListener(_refresh);
    unawaited(_subscription.cancel());
    frame.value = null;
    stats.value = null;
    phase.value = AvatarCallPhase.ended;
  }

  @override
  Future<void> hangUp() {
    _end();
    return _stopping ??= Future.sync(_host.stop);
  }

  void dispose() {
    if (_disposed) return;
    unawaited(hangUp().catchError((Object _) {}));
    _disposed = true;
    frame.dispose();
    phase.dispose();
    turns.dispose();
    elapsed.dispose();
    micMuted.dispose();
    userCameraOn.dispose();
    novaVideoOn.dispose();
    stats.dispose();
    matting.dispose();
    mattingRequested.dispose();
  }
}
