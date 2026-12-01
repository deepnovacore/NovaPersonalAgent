import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../voice/cascaded/ports.dart';
import '../voice/voice_settings.dart';
import 'local_model_catalog.dart';
import 'local_model_manager.dart';
import 'local_runtime.dart';

/// Capture is 16 kHz mono PCM16, as for every cloud recogniser.
const _asrSampleRate = 16000;

/// Same bound as the cloud adapters: about 65 s of capture.
const _maxAsrBytes = 2080000;

CascadeFailure _failure(Object error) => error is CascadeFailure
    ? error
    : CascadeFailure(
        error is LocalModelException &&
                const {
                  'local_model_missing',
                  'local_model_unavailable',
                  'local_model_unsupported',
                  'local_model_background',
                  'cancelled',
                }.contains(error.code)
            ? error.code
            : 'local_speech_failed',
      );

/// The installed model [id] of [stage] and its sherpa-onnx kind. Runnability is
/// [LocalModel.runsOnIos], checked by [LocalRuntime.installedModel]. [epoch] is read before the
/// lookup, so a backgrounding during it is caught before the speech engine is marked in use.
Future<({String directory, String kind})> _installed(
  LocalRuntime runtime,
  String id,
  String stage,
  int epoch,
) async {
  try {
    final (:model, :directory) = await runtime.installedModel(id, stage);
    runtime.ensureSpeechCurrent(epoch);
    runtime.speechUsed();
    return (directory: directory, kind: model.kind!);
  } catch (error) {
    throw _failure(error);
  }
}

/// Re-checks the foreground right before an engine call and before publishing anything the
/// engine returned: a result that outlived an unload is never delivered.
void _ensureCurrent(LocalRuntime runtime, int epoch) {
  try {
    runtime.ensureSpeechCurrent(epoch);
  } catch (error) {
    throw _failure(error);
  }
}

class LocalAsr implements CascadeAsr {
  LocalAsr({required this.model, this._runtime});
  final String model;
  final LocalRuntime? _runtime;
  LocalRuntime get runtime => _runtime ?? LocalRuntime.instance;

  @override
  Stream<CascadeTranscript> transcribe(
    Uint8List pcm16,
    CascadeCancellation cancel,
  ) async* {
    if (pcm16.isEmpty || pcm16.length.isOdd || pcm16.length > _maxAsrBytes) {
      throw const CascadeFailure('invalid_input_audio');
    }
    cancel.check();
    final epoch = runtime.speechEpoch;
    final (:directory, :kind) = await _installed(runtime, model, 'asr', epoch);
    cancel.check();
    _ensureCurrent(runtime, epoch);
    // The engine cannot stop mid-utterance; cancellation abandons its result.
    final cancelled = Completer<String>();
    final remove = cancel.onCancel(() {
      if (!cancelled.isCompleted) {
        cancelled.completeError(const CascadeFailure('cancelled'));
      }
    });
    final String text;
    try {
      text = await Future.any([
        runtime.speech.transcribe(
          pcm16,
          sampleRate: _asrSampleRate,
          directory: directory,
          kind: kind,
        ),
        cancelled.future,
      ]);
    } catch (error) {
      cancel.check();
      // An engine failure caused by an unload reads as that unload.
      _ensureCurrent(runtime, epoch);
      throw _failure(error);
    } finally {
      remove();
    }
    cancel.check();
    _ensureCurrent(runtime, epoch);
    if (text.length > 4000) throw const CascadeFailure('transcript_overflow');
    yield CascadeTranscript(text.trim(), isFinal: true);
  }
}

/// [text] as the offline voice (Kokoro) can say it. It reads English only from its lexicon and
/// silently skips any other word, which takes names like iPhone, GitHub or MLX out of a reply.
/// Split at their case changes and spelled out, their parts are in it: `iPhone` → `i Phone`,
/// `GitHub` → `Git Hub`, `MLX` → `M L X`, `ChatGPT` → `Chat G P T`. Checked by ear and by
/// recognising the synthesised audio again.
///
/// Emoji, `~`, markdown marks and other symbols have no reading and only make the engine log
/// errors, so they are dropped; ℃ is read as 度 in Chinese text and as degrees otherwise.
String kokoroSpeakable(String text) => text
    .replaceAll(
      _cjkText.hasMatch(text) ? '℃' : RegExp(r'\s*℃'),
      _cjkText.hasMatch(text) ? '度' : ' degrees',
    )
    .replaceAll(_unspeakable, '')
    .replaceAllMapped(
      RegExp(r'(?<=[a-z])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])'),
      (_) => ' ',
    )
    .replaceAllMapped(
      RegExp(r'(?<![A-Za-z])[A-Z]{2,4}(?![A-Za-z])'),
      (match) => match[0]!.split('').join(' '),
    );

final _cjkText = RegExp(r'[\u3400-\u9fff]');

final _unspeakable = RegExp(
  r'[\p{So}\p{Sk}\p{Cs}\p{Co}\u200d\ufe0e\ufe0f~*#`_|^<>\[\]{}]',
  unicode: true,
);

class LocalTts implements CascadeTts {
  LocalTts({required this.model, this.voice = '', this._runtime});
  final String model;

  /// Speaker id as text; empty keeps the engine's default speaker.
  final String voice;
  final LocalRuntime? _runtime;
  LocalRuntime get runtime => _runtime ?? LocalRuntime.instance;

  @override
  Stream<CascadeAudio> synthesize(
    String text,
    CascadeCancellation cancel,
  ) async* {
    if (text.isEmpty || text.length > 256) {
      throw const CascadeFailure('invalid_tts_segment');
    }
    cancel.check();
    final epoch = runtime.speechEpoch;
    final (:directory, :kind) = await _installed(runtime, model, 'tts', epoch);
    cancel.check();
    _ensureCurrent(runtime, epoch);
    final speakable = kind == 'kokoro' ? kokoroSpeakable(text) : text;
    // Nothing left to say ("🌙", "~"): no audio rather than an engine error.
    if (speakable.trim().isEmpty) return;
    final chunks = StreamIterator(
      runtime.speech.synthesize(
        speakable,
        directory: directory,
        kind: kind,
        speakerId: int.tryParse(voice),
      ),
    );
    // Cancelling the iterator cancels synthesis and ends a pending moveNext.
    final remove = cancel.onCancel(() => unawaited(chunks.cancel()));
    final watch = Stopwatch()..start();
    var audioMs = 0.0;
    try {
      while (await chunks.moveNext()) {
        cancel.check();
        _ensureCurrent(runtime, epoch);
        final (:pcm16, :sampleRate) = chunks.current;
        if (pcm16.length.isOdd || sampleRate < 8000 || sampleRate > 48000) {
          throw const CascadeFailure('invalid_tts_audio_format');
        }
        audioMs += pcm16.length / 2 / sampleRate * 1000;
        // The player and the cascade take at most 24000 bytes per chunk.
        for (var i = 0; i < pcm16.length; i += 24000) {
          cancel.check();
          _ensureCurrent(runtime, epoch);
          yield CascadeAudio(
            Uint8List.sublistView(
              pcm16,
              i,
              i + 24000 > pcm16.length ? pcm16.length : i + 24000,
            ),
            sampleRate: sampleRate,
          );
        }
      }
      cancel.check();
      if (!kReleaseMode && audioMs > 0) {
        // Real-time factor on the device; above 1 the pacer has to buffer. Also kept beside the
        // models (local-models/tts-rtf.log), where a device's container can be read back.
        final line =
            '${DateTime.now().toIso8601String()} chars=${text.length} '
            'synth=${watch.elapsedMilliseconds}ms audio=${audioMs.round()}ms '
            'rtf=${(watch.elapsedMilliseconds / audioMs).toStringAsFixed(2)}';
        debugPrint('[LocalTts] $line');
        try {
          File(
            '${File(directory).parent.path}/tts-rtf.log',
          ).writeAsStringSync('$line\n', mode: FileMode.append);
        } catch (_) {}
      }
    } on CascadeFailure {
      rethrow;
    } catch (error) {
      cancel.check();
      _ensureCurrent(runtime, epoch);
      throw _failure(error);
    } finally {
      remove();
      await chunks.cancel();
    }
  }
}

/// Dictation's settings with the local fallback: a usable cloud ASR always wins; with none,
/// the default on-device recogniser is used when it is installed; otherwise [read]'s own
/// result (null or failure) stands unchanged.
Future<VoiceConfiguration?> Function() withLocalDictationFallback(
  Future<VoiceConfiguration?> Function() read, {
  Future<bool> Function()? localAsrInstalled,
}) => () async {
  Object? failure;
  StackTrace? stack;
  try {
    final configuration = await read();
    if (configuration != null) return configuration;
  } catch (error, trace) {
    failure = error;
    stack = trace;
  }
  final installed =
      await (localAsrInstalled ??
              () => LocalRuntime.instance.installed(iosDefaultAsrId))()
          .catchError((Object _) => false);
  if (installed) {
    return const VoiceConfiguration().copyWith(
      asrProvider: SpeechProvider.local,
      asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
    );
  }
  if (failure != null) Error.throwWithStackTrace(failure, stack!);
  return null;
};
