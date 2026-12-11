import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/widgets.dart';
import 'package:nova_audio/nova_audio.dart';
import '../local_models/local_speech.dart';
import '../agent_core/model_client.dart' show AgentFailure;
import '../voice/audio_owner.dart';
import '../voice/cascaded/ports.dart';
import '../voice/speech_player.dart';
import '../voice/voice_provider_factory.dart';
import '../voice/voice_settings.dart';

class _DictationRun {
  _DictationRun(this.generation);
  final int generation;
  final pcm = BytesBuilder(copy: true);
  final cancel = CascadeCancellation();
  CascadeAsr? asr;

  /// Settings read and recognizer made; runs while the microphone captures.
  Future<void>? ready;
  bool startSubmitted = false, accepting = false;

  /// The native capture is running ([relayed]) and has delivered audio
  /// ([live]); only then does the pad light up and buzz.
  bool relayed = false, live = false;
  Timer? firstFrame;
  Future<void>? stopping;
}

/// Loudness and length of the running capture, for display only. Notifies on
/// its own so a waveform never rebuilds the page around it.
class DictationMeter extends ChangeNotifier {
  static const bars = 64;

  /// 80 ms of 16 kHz mono PCM16 per bar.
  static const _barSamples = 1280;
  final levels = List<double>.filled(bars, 0, growable: true);
  double _square = 0;
  int _samples = 0, _total = 0;
  Duration get captured => Duration(milliseconds: _total ~/ 16);

  void _add(Uint8List pcm) {
    final data = ByteData.sublistView(pcm);
    var moved = false;
    for (var i = 0; i + 1 < pcm.length; i += 2) {
      final sample = data.getInt16(i, Endian.little) / 32768;
      _square += sample * sample;
      _total++;
      if (++_samples < _barSamples) continue;
      levels
        ..removeAt(0)
        ..add(min(1, sqrt(_square / _samples) * 8));
      _square = 0;
      _samples = 0;
      moved = true;
    }
    if (moved) notifyListeners();
  }

  void _reset() {
    if (_total == 0) return;
    levels.fillRange(0, bars, 0);
    _square = 0;
    _samples = _total = 0;
    notifyListeners();
  }
}

/// Explicit microphone capture followed by configured API ASR. The only output
/// is draft text: this controller never sends messages or invokes LLM/tools/TTS.
class PhoneDictation extends ChangeNotifier with WidgetsBindingObserver {
  PhoneDictation({
    required this.onText,
    required AudioPort audio,
    required this.requestMicrophone,
    required AudioOwner audioOwner,
    Future<VoiceConfiguration?> Function()? readConfiguration,
    CascadeAsr Function(VoiceConfiguration)? createAsr,
    Future<bool> Function()? localAsrInstalled,
    this.available,
  }) : _audio = OwnedAudioPort(
         audio is OwnedAudioPort ? audio.native : audio,
         audioOwner,
       ),
       // Without a usable cloud recogniser, an installed on-device one is used.
       readConfiguration = withLocalDictationFallback(
         readConfiguration ?? VoiceSettings().readForDictation,
         localAsrInstalled: localAsrInstalled,
       ),
       createAsr =
           createAsr ?? ((config) => createVoiceAsr(config, dictation: true)) {
    WidgetsBinding.instance.addObserver(this);
    _events = _audio.events.listen(
      _onAudio,
      onError: (Object _) {
        if (_run != null) _fail('dictation_unavailable');
      },
    );
  }
  final ValueChanged<String> onText;
  final Future<bool> Function() requestMicrophone;

  /// Whether dictation is set up at all, answered from the phone alone. With
  /// it, the full read (which may lease a trial token) runs alongside the
  /// capture; without it, the read finishes before the microphone is asked.
  final Future<bool> Function()? available;
  final Future<VoiceConfiguration?> Function() readConfiguration;
  final CascadeAsr Function(VoiceConfiguration) createAsr;
  final OwnedAudioPort _audio;
  late final StreamSubscription<Map<String, Object?>> _events;
  static const limit = Duration(seconds: 45);
  static final _maxCaptureBytes = 16000 * 2 * limit.inSeconds;
  final meter = DictationMeter();
  _DictationRun? _run;
  int _generation = 0;
  Future<void> _teardown = Future.value();
  bool _teardownFailed = false;
  String partial = '', notice = '';
  bool starting = false,
      recording = false,
      transcribing = false,
      _disposed = false;
  Timer? _limit;
  bool get busy => starting || recording || transcribing;
  bool _owns(_DictationRun run) =>
      !_disposed && identical(_run, run) && !run.cancel.isCancelled;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// Language is retained for composer compatibility; ASR detects speech language.
  Future<void> begin(String language) async {
    if (busy || _disposed) return;
    final run = _run = _DictationRun(++_generation);
    starting = true;
    notice = '';
    partial = '';
    _changed();
    try {
      await _teardown;
      if (!_owns(run)) return;
      // Speech yields to the microphone only after this run is visibly
      // starting, so a release or cancel while it stops is not lost.
      await SpeechPlayer.yieldAudio();
      if (!_owns(run)) return;
      if (_teardownFailed) throw const CascadeFailure('dictation_unavailable');
      final ready = run.ready = _prepare(run);
      final check = available;
      Future<bool>? settled;
      if (check == null) {
        await ready;
      } else {
        // Read alongside the capture, not before it: a trial token can take
        // seconds, and the first words come as soon as the pad lights up.
        unawaited(
          ready.then<void>(
            (_) {},
            onError: (Object error) {
              if (!_owns(run)) return;
              notice = _beginNotice(error);
              unawaited(cancel());
            },
          ),
        );
        // Even the phone-only check reads secure storage (about half a second
        // on a device), so it too runs while the microphone starts. The pad
        // offers itself only once dictation was set up, so this rarely fails.
        settled = check().catchError((Object _) => false);
      }
      if (!_owns(run)) return;
      if (!await requestMicrophone()) {
        throw const CascadeFailure('microphone_denied');
      }
      if (!_owns(run)) return;
      run.startSubmitted = true;
      run.accepting = true;
      await _audio.startRelay(
        generation: run.generation,
        capture: true,
        threshold: .035,
        echoCancellation: false,
      );
      if (!_owns(run)) {
        await _stop(run);
        return;
      }
      run.relayed = true;
      if (run.pcm.length > 0) {
        _goLive(run);
      } else {
        run.firstFrame = Timer(firstFrameLimit, () {
          if (_owns(run) && !run.live) _fail('dictation_unavailable');
        });
      }
      if (settled != null && !await settled) {
        throw const CascadeFailure('dictation_settings_required');
      }
    } catch (error) {
      if (_owns(run)) {
        notice = _beginNotice(error);
        await cancel();
      }
    }
  }

  /// How long a started microphone may stay silent before dictation gives up.
  static const firstFrameLimit = Duration(seconds: 3);

  /// Audio is arriving: only now is the user told to speak.
  void _goLive(_DictationRun run) {
    if (!run.relayed || run.live || !_owns(run)) return;
    run.live = true;
    run.firstFrame?.cancel();
    starting = false;
    recording = true;
    _limit = Timer(limit, () => unawaited(finish()));
    _changed();
  }

  static String _beginNotice(Object error) =>
      error is CascadeFailure &&
          [
            'dictation_settings_required',
            'microphone_denied',
            'experience_busy',
            'experience_inactive',
          ].contains(error.code)
      ? error.code
      : error is StateError && error.message == 'audio_in_use'
      ? 'audio_in_use'
      : 'dictation_unavailable';

  Future<void> _prepare(_DictationRun run) async {
    final VoiceConfiguration? configuration;
    try {
      configuration = await readConfiguration();
    } catch (error) {
      // The trial's own trouble, not a missing setting.
      if (error is AgentFailure &&
          (error.code == 'experience_busy' ||
              error.code == 'experience_inactive')) {
        throw CascadeFailure(error.code);
      }
      throw const CascadeFailure('dictation_settings_required');
    }
    if (configuration == null) {
      throw const CascadeFailure('dictation_settings_required');
    }
    try {
      run.asr = createAsr(configuration);
    } catch (_) {
      throw const CascadeFailure('dictation_settings_required');
    }
  }

  void _onAudio(Map<String, Object?> event) {
    final run = _run;
    if (run == null ||
        !_owns(run) ||
        !run.accepting ||
        event['generation'] != run.generation) {
      return;
    }
    if (event['kind'] == 'stopped') {
      _fail('dictation_unavailable');
      return;
    }
    if (event['kind'] != 'pcm') return;
    final pcm = event['pcm'];
    if (pcm is! Uint8List ||
        pcm.isEmpty ||
        pcm.length.isOdd ||
        pcm.length > 65536) {
      _fail('dictation_unavailable');
      return;
    }
    final remaining = _maxCaptureBytes - run.pcm.length;
    final kept = pcm.length > remaining
        ? Uint8List.sublistView(pcm, 0, remaining)
        : pcm;
    run.pcm.add(kept);
    meter._add(kept);
    _goLive(run);
    if (run.pcm.length == _maxCaptureBytes) {
      run.accepting = false;
      unawaited(finish());
    }
  }

  void _fail(String code) {
    notice = code;
    unawaited(cancel());
  }

  Future<void> _stop(_DictationRun run) {
    run.accepting = false;
    final existing = run.stopping;
    if (existing != null) return existing;
    final stop = run.stopping = run.startSubmitted
        ? _audio.stop()
        : Future<void>.value();
    _teardown = stop.catchError((Object _) {
      _teardownFailed = true;
    });
    return stop;
  }

  Future<void> finish() async {
    if (starting) {
      await cancel();
      return;
    }
    final run = _run;
    if (run == null || !recording) return;
    recording = false;
    transcribing = true;
    _limit?.cancel();
    meter._reset();
    _changed();
    try {
      // The capture owner is released before any audio reaches the ASR service.
      await _stop(run);
      if (!_owns(run)) return;
      final pcm = run.pcm.takeBytes();
      if (pcm.isEmpty) {
        notice = 'dictation_empty';
        return;
      }
      await run.ready;
      if (!_owns(run)) return;
      final text = (await _transcribe(run, pcm)).trim();
      if (!_owns(run)) return;
      if (text.isEmpty) {
        notice = 'dictation_empty';
      } else {
        onText(text);
      }
    } catch (error) {
      if (_owns(run)) {
        notice = error is CascadeFailure && _experienceRefusal(error.code)
            ? error.code
            : _beginNotice(error);
      }
    } finally {
      run.cancel.cancel();
      run.pcm.clear();
      if (identical(_run, run)) {
        _run = null;
        starting = recording = transcribing = false;
        partial = '';
        _changed();
      }
    }
  }

  static bool _experienceRefusal(String code) =>
      code == 'experience_quota_exhausted' ||
      code == 'experience_busy' ||
      code == 'experience_inactive';

  Future<String> _transcribe(_DictationRun run, Uint8List pcm) async {
    final done = Completer<String>();
    var text = '', count = 0;
    void fail([Object? error]) {
      if (!done.isCompleted) {
        done.completeError(
          error is CascadeFailure && _experienceRefusal(error.code)
              ? error
              : const CascadeFailure('dictation_unavailable'),
        );
      }
    }

    final remove = run.cancel.onCancel(fail);
    final timer = Timer(const Duration(seconds: 120), fail);
    StreamSubscription<CascadeTranscript>? subscription;
    try {
      subscription = run.asr!
          .transcribe(pcm, run.cancel)
          .listen(
            (event) {
              if (!_owns(run) || done.isCompleted) return;
              if (++count > 256 || event.text.length > 4000) {
                fail();
                return;
              }
              text = event.replace ? event.text : text + event.text;
              if (text.length > 4000) {
                fail();
                return;
              }
              partial = text;
              _changed();
              if (event.isFinal && !done.isCompleted && _owns(run)) {
                done.complete(text);
              }
            },
            onError: (Object error) => fail(error),
            onDone: fail,
          );
      return await done.future;
    } finally {
      timer.cancel();
      remove();
      // Cancellation must settle the UI even if a provider ignores cancellation.
      unawaited(subscription?.cancel().catchError((Object _) {}));
    }
  }

  Future<void> cancel() async {
    final run = _run;
    _run = null;
    _limit?.cancel();
    run?.firstFrame?.cancel();
    run?.cancel.cancel();
    run?.pcm.clear();
    if (!_disposed) meter._reset();
    starting = recording = transcribing = false;
    partial = '';
    _changed();
    if (run != null) {
      try {
        await _stop(run);
      } catch (_) {
        if (!_disposed) notice = 'dictation_unavailable';
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The microphone permission prompt itself can temporarily make iOS inactive.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(cancel());
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(() async {
      await cancel();
      await _events.cancel();
      try {
        await _audio.dispose();
      } catch (_) {}
    }());
    meter.dispose();
    super.dispose();
  }
}
