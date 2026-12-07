import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:nova_audio/nova_audio.dart';

import '../agent_core/model_client.dart' show AgentFailure;
import '../protocol/request_id.dart';
import '../protocol/wire.dart';
import 'audio_owner.dart';
import 'cascaded/ports.dart';
import 'providers/realtime_socket.dart' show StreamingPcm16Resampler;
import 'voice_media.dart';
import 'voice_provider_factory.dart';
import 'voice_settings.dart';

enum SpeechOutcome {
  /// Played to the end.
  completed,

  /// Stopped by the user, by a newer clip, or by the app leaving the foreground.
  stopped,

  /// A call or dictation owns audio. Nothing was taken over.
  inUse,

  /// No usable speech service is configured on this phone.
  unavailable,

  /// Synthesis or playback failed; see [SpeechResult.code].
  failed,
}

class SpeechResult {
  const SpeechResult(this.outcome, [this.code]);
  final SpeechOutcome outcome;
  final String? code;
  bool get ok => outcome == SpeechOutcome.completed;
}

enum SpeechPhase { idle, loading, playing }

class _Run {
  _Run(this.tag);
  final Object tag;
  final cancel = CascadeCancellation();
  final stopped = Completer<void>();
  final finished = Completer<void>();
  OwnedAudioPort? port;
}

/// Speaks short text with the phone's own speech service through the shared
/// native audio port. At most one clip plays at a time. Audio is never taken
/// from a call or dictation, and is released whenever playback ends, fails,
/// is stopped, or the app leaves the foreground.
class SpeechPlayer extends ChangeNotifier with WidgetsBindingObserver {
  SpeechPlayer({
    required this.audio,
    required this.owner,
    Future<VoiceConfiguration?> Function()? readConfiguration,
    CascadeTts Function(VoiceConfiguration)? createTts,
    this.cacheClips = 5,
    this.endGrace = const Duration(seconds: 2),
  }) : readConfiguration = readConfiguration ?? VoiceSettings().readForSpeech,
       createTts = createTts ?? createVoiceTts {
    WidgetsBinding.instance.addObserver(this);
  }
  final AudioPort audio;
  final AudioOwner owner;
  final Future<VoiceConfiguration?> Function() readConfiguration;
  final CascadeTts Function(VoiceConfiguration) createTts;
  final int cacheClips;

  /// Added to the clip length when no native playback event arrives.
  final Duration endGrace;

  /// Native playback is 24 kHz mono PCM16 (the same as calls).
  static const sampleRate = 24000;

  /// Native ledger limit is 60 s of outstanding audio; stay under it.
  static const maxClipBytes = sampleRate * 2 * 50;

  /// The whole clip, every segment together (the Host allows 20 s; a phone
  /// on a slower link gets a little more).
  static const synthesisTimeout = Duration(seconds: 30);
  final _cache = <String, Uint8List>{};
  _Run? _run;

  /// The one player currently loading or playing, across the whole app.
  static SpeechPlayer? _current;
  Object? tag;
  SpeechPhase phase = SpeechPhase.idle;
  bool _disposed = false;
  bool get active => _run != null;
  int get cachedClips => _cache.length;

  void _set(Object? nextTag, SpeechPhase next) {
    if (_disposed) return;
    tag = nextTag;
    phase = next;
    notifyListeners();
  }

  /// Same message, script and voice settings (never the key) hit the same clip.
  static String cacheKey(String id, String text, VoiceConfiguration c) => [
    id,
    text,
    c.ttsProvider.name,
    c.tts.endpoint,
    c.tts.model,
    c.tts.voice,
    c.tts.resourceId,
  ].join('\u0000');

  /// Stops the current clip, if any, and returns once audio is released.
  Future<void> stop() async {
    final run = _run;
    if (run == null) return;
    if (!run.stopped.isCompleted) run.stopped.complete();
    run.cancel.cancel();
    await run.finished.future;
  }

  /// Stops whatever any player in the app is loading or playing (a message or
  /// a settings preview) and returns once its audio is released.
  /// Bounded: if the native layer never lets go, the caller finds audio in use.
  static Future<void> yieldAudio() async {
    _yields++;
    await _current?.stop().timeout(yieldLimit, onTimeout: () {});
  }

  static const yieldLimit = Duration(seconds: 3);

  /// A clip still queued behind another when audio is yielded never starts.
  static int _yields = 0;

  /// Speaks [text]. [id] names the clip for caching; null never caches (a
  /// preview). [config] overrides the saved settings (an unsaved draft).
  /// [proceed] is asked once more after any wait for an earlier clip to stop,
  /// right before this one takes over; false means it is no longer wanted.
  Future<SpeechResult> speak(
    Object ownerTag,
    String text, {
    String? id,
    VoiceConfiguration? config,
    bool Function()? proceed,
  }) async {
    final yields = _yields, other = _current;
    if (other != null && other != this) await other.stop();
    // Two taps can both be waiting here; whoever resumes last stops the other.
    do {
      await stop();
    } while (_run != null);
    if (_disposed || yields != _yields || proceed?.call() == false) {
      return const SpeechResult(SpeechOutcome.stopped);
    }
    final run = _run = _Run(ownerTag);
    _current = this;
    _set(ownerTag, SpeechPhase.loading);
    try {
      return await _speak(run, text, id, config);
    } catch (error) {
      return SpeechResult(
        run.stopped.isCompleted ? SpeechOutcome.stopped : SpeechOutcome.failed,
        error is CascadeFailure ? error.code : 'speech_failed',
      );
    } finally {
      run.cancel.cancel();
      final port = run.port;
      run.port = null;
      try {
        // Release even after an error; a failed teardown must not leak.
        await port?.stop();
      } catch (_) {}
      if (port != null) unawaited(port.dispose().catchError((Object _) {}));
      if (identical(_run, run)) {
        _run = null;
        if (identical(_current, this)) _current = null;
        _set(null, SpeechPhase.idle);
      }
      if (!run.finished.isCompleted) run.finished.complete();
    }
  }

  Future<SpeechResult> _speak(
    _Run run,
    String text,
    String? id,
    VoiceConfiguration? given,
  ) async {
    const stopped = SpeechResult(SpeechOutcome.stopped);
    bool alive() => !run.stopped.isCompleted && !_disposed;
    var config = given;
    String? unavailable;
    if (config == null) {
      try {
        config = await readConfiguration();
      } on AgentFailure catch (failure) {
        // The trial gateway's own trouble is told as such.
        unavailable = failure.code;
        config = null;
      } catch (_) {
        config = null;
      }
    }
    if (!alive()) return stopped;
    if (config == null) {
      return SpeechResult(SpeechOutcome.unavailable, unavailable);
    }
    // Do not spend synthesis on audio somebody else holds.
    if (owner.busy) return const SpeechResult(SpeechOutcome.inUse);
    final key = id == null ? null : cacheKey(id, text, config);
    var pcm = key == null ? null : _cache.remove(key);
    if (pcm == null) {
      final CascadeTts tts;
      try {
        tts = createTts(config);
      } catch (_) {
        return const SpeechResult(SpeechOutcome.unavailable);
      }
      pcm = await _synthesize(run, tts, text);
      if (!alive()) return stopped;
    }
    if (key != null) {
      _cache[key] = pcm;
      while (_cache.length > cacheClips) {
        _cache.remove(_cache.keys.first);
      }
    }
    if (owner.busy) return const SpeechResult(SpeechOutcome.inUse);
    final port = run.port = OwnedAudioPort(audio, owner);
    try {
      await port.startRelay(
        generation: owner.nextGeneration(),
        capture: false,
        threshold: .035,
      );
    } on StateError catch (error) {
      return SpeechResult(
        error.message == 'audio_in_use'
            ? SpeechOutcome.inUse
            : SpeechOutcome.failed,
        'audio_unavailable',
      );
    } catch (_) {
      return const SpeechResult(SpeechOutcome.failed, 'audio_unavailable');
    }
    if (!alive()) return stopped;
    return _play(run, port, pcm);
  }

  /// Adapters take at most 256 characters at a time, like a call's segments.
  static const maxSegment = 256;
  static List<String> segments(String text) {
    final out = <String>[];
    var rest = text.trim();
    while (rest.length > maxSegment) {
      final head = rest.substring(0, maxSegment);
      var end = head.lastIndexOf(RegExp(r'[。！？.!?；;，,\n]')) + 1;
      if (end == 0) {
        // Never split a UTF-16 surrogate pair.
        final last = rest.codeUnitAt(maxSegment - 1);
        end = last >= 0xD800 && last <= 0xDBFF ? maxSegment - 1 : maxSegment;
      }
      final segment = rest.substring(0, end).trim();
      if (segment.isNotEmpty) out.add(segment);
      rest = rest.substring(end).trim();
    }
    if (rest.isNotEmpty) out.add(rest);
    return out;
  }

  Stream<CascadeAudio> _chunks(
    CascadeTts tts,
    String text,
    CascadeCancellation cancel,
  ) async* {
    for (final segment in segments(text)) {
      yield* tts.synthesize(segment, cancel);
    }
  }

  Future<Uint8List> _synthesize(_Run run, CascadeTts tts, String text) async {
    final out = BytesBuilder(copy: false);
    StreamingPcm16Resampler? resampler;
    int? rate;
    final aborted = run.stopped.future.then<bool>(
      (_) => throw const CascadeFailure('cancelled'),
    );
    // A failed future nobody awaits must not surface as an unhandled error.
    unawaited(aborted.then<void>((_) {}, onError: (Object _) {}));
    // Each provider caps one request; this caps the whole clip, so a stalled
    // service ends in the text instead of a spinner that never stops.
    final late = Completer<bool>();
    final timer = Timer(
      synthesisTimeout,
      () => late.completeError(const CascadeFailure('tts_timeout')),
    );
    unawaited(late.future.then<void>((_) {}, onError: (Object _) {}));
    // Cancelling the run also closes the provider's network request.
    final chunks = StreamIterator(_chunks(tts, text, run.cancel));
    try {
      while (await Future.any([chunks.moveNext(), aborted, late.future])) {
        final chunk = chunks.current;
        if (chunk.pcm.isEmpty ||
            chunk.pcm.length.isOdd ||
            chunk.sampleRate < 8000 ||
            chunk.sampleRate > 48000 ||
            (rate != null && rate != chunk.sampleRate)) {
          throw const CascadeFailure('invalid_tts_audio');
        }
        // The provider declares its own rate; native output is fixed at 24 kHz.
        rate = chunk.sampleRate;
        final bytes = rate == sampleRate
            ? chunk.pcm
            : (resampler ??= StreamingPcm16Resampler(
                rate,
                sampleRate,
              )).convert(chunk.pcm);
        out.add(bytes);
        if (out.length > maxClipBytes) {
          throw const CascadeFailure('tts_audio_overflow');
        }
      }
    } finally {
      timer.cancel();
      run.cancel.cancel();
      unawaited(chunks.cancel().catchError((Object _) {}));
    }
    final pcm = out.takeBytes();
    if (pcm.isEmpty) throw const CascadeFailure('incomplete_tts_audio');
    return pcm;
  }

  Future<SpeechResult> _play(
    _Run run,
    OwnedAudioPort port,
    Uint8List pcm,
  ) async {
    final identity = PlaybackIdentity(requestId(), 1);
    final done = Completer<SpeechResult>();
    void finish(SpeechResult result) {
      if (!done.isCompleted) done.complete(result);
    }

    final subscription = port.events.listen((event) {
      if (event['kind'] == 'stopped') {
        finish(const SpeechResult(SpeechOutcome.failed, 'audio_stopped'));
      } else if (event['kind'] == 'control' && event['control'] is Map) {
        final control = event['control'] as Map;
        if (control['utterance_id'] != identity.utteranceId ||
            control['generation_epoch'] != identity.epoch) {
          return;
        }
        switch (control['type']) {
          case 'playback.started' || 'playback.progress':
            if (phase != SpeechPhase.playing) {
              _set(run.tag, SpeechPhase.playing);
            }
          case 'playback.done':
            finish(const SpeechResult(SpeechOutcome.completed));
          case 'playback.stopped' || 'playback.cleared':
            finish(const SpeechResult(SpeechOutcome.stopped));
        }
      }
    });
    try {
      var sequence = 0;
      for (var offset = 0; offset < pcm.length; offset += Wire.maxPCM) {
        final end = (offset + Wire.maxPCM).clamp(0, pcm.length);
        await port
            .enqueue(
              voiceFrame(
                identity,
                sequence++,
                Uint8List.sublistView(pcm, offset, end),
              ),
            )
            .timeout(const Duration(seconds: 2));
        if (run.stopped.isCompleted) {
          return const SpeechResult(SpeechOutcome.stopped);
        }
      }
      await port.terminal(identity.utteranceId, identity.epoch);
      if (phase != SpeechPhase.playing) _set(run.tag, SpeechPhase.playing);
      // The native event is authoritative; the clip length is only a backstop.
      final backstop = Duration(milliseconds: pcm.length ~/ 48) + endGrace;
      final timer = Timer(
        backstop,
        () => finish(const SpeechResult(SpeechOutcome.completed)),
      );
      unawaited(
        run.stopped.future.then(
          (_) => finish(const SpeechResult(SpeechOutcome.stopped)),
        ),
      );
      try {
        return await done.future;
      } finally {
        timer.cancel();
      }
    } on TimeoutException {
      return const SpeechResult(SpeechOutcome.failed, 'audio_stalled');
    } catch (_) {
      return const SpeechResult(SpeechOutcome.failed, 'audio_unavailable');
    } finally {
      unawaited(subscription.cancel());
      // Drop anything still queued before the port is released.
      try {
        await port.clear(identity.utteranceId, identity.epoch);
      } catch (_) {}
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(stop());
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    WidgetsBinding.instance.removeObserver(this);
    final stopping = stop();
    _disposed = true;
    if (identical(_current, this)) _current = null;
    _cache.clear();
    unawaited(stopping.catchError((Object _) {}));
    super.dispose();
  }
}
