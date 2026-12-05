import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Kokoro v1.1 speaker `zf_001` (ids 3-57 are Mandarin female, 58-102
/// Mandarin male). Chosen because its synthesis round-trips cleanly through
/// SenseVoice; nobody has judged it by ear yet.
const int kokoroDefaultSpeakerId = 3;

/// Kokoro v1.1 speaker `af_maple` (ids 0-2 are English: af_maple, af_sol,
/// bf_vale), the default when the app speaks English. Not judged by ear yet
/// either.
const int kokoroEnglishSpeakerId = 0;

const _asrKinds = {'sense-voice'};
const _ttsKinds = {'kokoro'};

/// A request that was submitted before [LocalSpeech.unload] and had not started when it ran.
/// Nothing submitted before an unload runs after it.
class SpeechUnloadedException implements Exception {
  const SpeechUnloadedException();

  @override
  String toString() => 'SpeechUnloadedException: speech models were unloaded';
}

/// Receives one finished sentence; return false to stop generation.
typedef SpeechChunkSink = bool Function(Float32List samples, int sampleRate);

/// The native seam. One instance lives inside the worker isolate and may
/// block it freely.
abstract interface class SpeechEngine {
  String transcribe(
    Float32List samples,
    int sampleRate,
    String directory,
    String kind,
  );

  void synthesize(
    String text,
    String directory,
    String kind,
    int speakerId,
    double speed,
    SpeechChunkSink onChunk,
  );

  void dispose();
}

/// Called inside the worker isolate; must be sendable (a top-level function,
/// a constructor tear-off, or a closure over sendable values).
typedef SpeechEngineFactory = SpeechEngine Function();

/// On-device ASR and TTS. All sherpa-onnx work runs in one long-lived worker
/// isolate, so nothing here blocks the calling isolate.
class LocalSpeech {
  LocalSpeech._(this._factory);

  /// Uses [factory] instead of sherpa-onnx; for tests.
  LocalSpeech.withEngine(SpeechEngineFactory factory) : _factory = factory;

  static final LocalSpeech instance = LocalSpeech._(SherpaSpeechEngine.new);

  final SpeechEngineFactory _factory;
  Future<_Worker>? _worker;
  Future<void>? _stopping;

  /// Bumped by [unload]; a request that read an older value never reaches a worker.
  int _generation = 0;

  /// [directory] is an installed catalog model dir; [kind] is the catalog
  /// `kind` ('sense-voice').
  Future<String> transcribe(
    Uint8List pcm16, {
    required int sampleRate,
    required String directory,
    String kind = 'sense-voice',
  }) async {
    if (!_asrKinds.contains(kind)) {
      throw UnsupportedError('Unsupported speech recognition kind: $kind');
    }
    if (sampleRate <= 0) {
      throw ArgumentError.value(sampleRate, 'sampleRate');
    }
    final generation = _generation;
    final worker = await _ensureWorker();
    // An unload while the worker was starting wins: the request is never submitted.
    if (generation != _generation) throw const SpeechUnloadedException();
    return worker.transcribe(pcm16, sampleRate, directory, kind);
  }

  /// Emits PCM16 mono chunks as sentences finish; [kind] 'kokoro'.
  /// sampleRate comes with each chunk. Cancelling the subscription stops
  /// generation after the sentence in progress.
  Stream<({Uint8List pcm16, int sampleRate})> synthesize(
    String text, {
    required String directory,
    String kind = 'kokoro',
    int? speakerId,
    double speed = 1.0,
  }) {
    if (!_ttsKinds.contains(kind)) {
      return Stream.error(
        UnsupportedError('Unsupported speech synthesis kind: $kind'),
      );
    }
    if (!(speed > 0)) {
      return Stream.error(ArgumentError.value(speed, 'speed'));
    }
    late final StreamController<({Uint8List pcm16, int sampleRate})> out;
    var cancelled = false;
    void Function()? cancel;
    out = StreamController(
      onListen: () async {
        final generation = _generation;
        final _Worker worker;
        try {
          worker = await _ensureWorker();
          if (generation != _generation) throw const SpeechUnloadedException();
        } catch (error, stack) {
          if (cancelled) return;
          out.addError(error, stack);
          await out.close();
          return;
        }
        if (cancelled) return;
        cancel = worker.synthesize(
          out,
          text,
          directory,
          kind,
          speakerId ?? kokoroDefaultSpeakerId,
          speed,
        );
      },
      onCancel: () {
        cancelled = true;
        cancel?.call();
      },
    );
    return out.stream;
  }

  /// Frees both models and stops the isolate (called on background / memory
  /// warning). Every request not finished yet fails with [SpeechUnloadedException]: queued ones
  /// never run, in-flight synthesis is stopped and an in-flight transcription's result is dropped.
  Future<void> unload() async {
    _generation++;
    final current = _worker;
    if (current == null) return _stopping;
    _worker = null;
    final stopping = () async {
      final _Worker worker;
      try {
        worker = await current;
      } catch (_) {
        return;
      }
      await worker.shutdown();
    }();
    _stopping = stopping;
    await stopping;
    if (identical(_stopping, stopping)) _stopping = null;
  }

  Future<_Worker> _ensureWorker() {
    final existing = _worker;
    if (existing != null) return existing;
    late final Future<_Worker> spawned;
    spawned = () async {
      await _stopping;
      final worker = await _Worker.spawn(_factory);
      unawaited(
        worker.exited.then((_) {
          if (identical(_worker, spawned)) _worker = null;
        }),
      );
      return worker;
    }();
    _worker = spawned;
    spawned.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_worker, spawned)) _worker = null;
      },
    );
    return spawned;
  }
}

/// PCM16 little-endian mono to Float32 in [-1, 1).
Float32List pcm16ToFloat32(Uint8List pcm16) {
  if (pcm16.lengthInBytes.isOdd) {
    throw ArgumentError('PCM16 data has an odd number of bytes');
  }
  final bytes = ByteData.sublistView(pcm16);
  final out = Float32List(pcm16.lengthInBytes ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = bytes.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}

/// Float32 (clamped to [-1, 1]) to PCM16 little-endian mono.
Uint8List float32ToPcm16(Float32List samples) {
  final out = Uint8List(samples.length * 2);
  final bytes = ByteData.sublistView(out);
  for (var i = 0; i < samples.length; i++) {
    final s = samples[i].isNaN ? 0.0 : samples[i].clamp(-1.0, 1.0);
    bytes.setInt16(i * 2, (s * 32767).round(), Endian.little);
  }
  return out;
}

/// sherpa-onnx 2.0.3 implementation. Each model loads on first use and stays
/// resident until [dispose]; a different directory reloads it.
class SherpaSpeechEngine implements SpeechEngine {
  SherpaSpeechEngine({this.numThreads = 2}) {
    sherpa.initBindings();
  }

  /// 2 measured fastest on the simulator; 4 was no faster for TTS.
  final int numThreads;
  sherpa.OfflineRecognizer? _asr;
  String? _asrDirectory;
  sherpa.OfflineTts? _tts;
  String? _ttsDirectory;

  @override
  String transcribe(
    Float32List samples,
    int sampleRate,
    String directory,
    String kind,
  ) {
    if (!_asrKinds.contains(kind)) throw UnsupportedError(kind);
    final asr = _loadAsr(directory);
    final stream = asr.createStream();
    try {
      stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
      asr.decode(stream);
      return asr.getResult(stream).text.trim();
    } finally {
      stream.free();
    }
  }

  @override
  void synthesize(
    String text,
    String directory,
    String kind,
    int speakerId,
    double speed,
    SpeechChunkSink onChunk,
  ) {
    if (!_ttsKinds.contains(kind)) throw UnsupportedError(kind);
    final tts = _loadTts(directory);
    final sampleRate = tts.sampleRate;
    tts.generateWithConfig(
      text: text,
      config: sherpa.OfflineTtsGenerationConfig(sid: speakerId, speed: speed),
      // Called once per sentence (maxNumSentences: 1); 0 stops generation.
      onProgress: (samples, _) => onChunk(samples, sampleRate) ? 1 : 0,
    );
  }

  @override
  void dispose() {
    _asr?.free();
    _tts?.free();
    _asr = _tts = null;
    _asrDirectory = _ttsDirectory = null;
  }

  sherpa.OfflineRecognizer _loadAsr(String directory) {
    final current = _asr;
    if (current != null && _asrDirectory == directory) return current;
    current?.free();
    _asr = _asrDirectory = null;
    final asr = sherpa.OfflineRecognizer(
      sherpa.OfflineRecognizerConfig(
        model: sherpa.OfflineModelConfig(
          senseVoice: sherpa.OfflineSenseVoiceModelConfig(
            model: _require(directory, ['model.int8.onnx', 'model.onnx']),
            language: 'auto',
            // Off: the 2025-09-09 Cantonese fine-tune drops the first
            // Chinese word with it, and a phone may still run that version
            // until its update replaces it. (The 2024-07-17 default would
            // only gain punctuation and digits.)
            useInverseTextNormalization: false,
          ),
          tokens: _require(directory, ['tokens.txt']),
          numThreads: numThreads,
          debug: false,
        ),
      ),
    );
    _asrDirectory = directory;
    return _asr = asr;
  }

  sherpa.OfflineTts _loadTts(String directory) {
    final current = _tts;
    if (current != null && _ttsDirectory == directory) return current;
    current?.free();
    _tts = _ttsDirectory = null;
    final tts = sherpa.OfflineTts(
      sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          kokoro: sherpa.OfflineTtsKokoroModelConfig(
            model: _require(directory, ['model.int8.onnx', 'model.onnx']),
            voices: _require(directory, ['voices.bin']),
            tokens: _require(directory, ['tokens.txt']),
            lexicon: _existing(directory, [
              'lexicon-us-en.txt',
              'lexicon-zh.txt',
            ]),
          ),
          numThreads: numThreads,
          debug: false,
        ),
        // Without these, digits are silently skipped.
        ruleFsts: _existing(directory, [
          'date-zh.fst',
          'phone-zh.fst',
          'number-zh.fst',
        ]),
        maxNumSentences: 1,
      ),
    );
    _ttsDirectory = directory;
    return _tts = tts;
  }

  static String _require(String directory, List<String> names) {
    for (final name in names) {
      final path = '$directory/$name';
      if (File(path).existsSync()) return path;
    }
    throw FileSystemException('Missing ${names.join(' or ')}', directory);
  }

  static String _existing(String directory, List<String> names) => [
    for (final name in names)
      if (File('$directory/$name').existsSync()) '$directory/$name',
  ].join(',');
}

// Worker protocol. Everything below is private; classes are sent between
// isolates of the same group.

final class _Transcribe {
  const _Transcribe(
    this.id,
    this.pcm16,
    this.sampleRate,
    this.directory,
    this.kind,
  );
  final int id;
  final Uint8List pcm16;
  final int sampleRate;
  final String directory;
  final String kind;
}

final class _Synthesize {
  const _Synthesize(
    this.id,
    this.text,
    this.directory,
    this.kind,
    this.speakerId,
    this.speed,
    this.stopAddress,
  );
  final int id;
  final String text;
  final String directory;
  final String kind;
  final int speakerId;
  final double speed;

  /// Address of an Int32 the caller sets to 1 to stop. The worker is busy in
  /// synchronous FFI while generating, so a message could not reach it.
  final int stopAddress;
}

final class _Unload {
  const _Unload();
}

final class _Result {
  const _Result(this.id, this.text);
  final int id;
  final String text;
}

final class _Chunk {
  const _Chunk(this.id, this.pcm16, this.sampleRate);
  final int id;
  final Uint8List pcm16;
  final int sampleRate;
}

final class _Done {
  const _Done(this.id);
  final int id;
}

final class _Failure {
  const _Failure(this.id, this.error, this.stack);
  final int id;
  final Object error;
  final String stack;
}

class _Pending {
  _Pending.result(this.result) : chunks = null, stop = null;
  _Pending.chunks(this.chunks, this.stop) : result = null;

  final Completer<String>? result;
  final StreamController<({Uint8List pcm16, int sampleRate})>? chunks;
  final Pointer<Int32>? stop;

  void fail(Object error, StackTrace stack) {
    settle(error, stack);
    _free();
  }

  /// Fails the caller now; the worker may still report on this request later.
  void settle(Object error, StackTrace stack) {
    if (result case final result? when !result.isCompleted) {
      result.completeError(error, stack);
    }
    if (chunks case final chunks? when !chunks.isClosed) {
      chunks.addError(error, stack);
      chunks.close();
    }
  }

  void _free() {
    if (stop case final stop?) calloc.free(stop);
  }
}

class _Worker {
  _Worker._(this._port) {
    _port.listen(_onMessage);
    _ready.future.ignore();
  }

  final ReceivePort _port;
  final _ready = Completer<SendPort>();
  final _exited = Completer<void>();
  final _pending = <int, _Pending>{};

  /// Requests not sent yet. The worker gets one at a time, so an unload can withdraw
  /// everything that has not started.
  final _queue = Queue<(int, Object)>();
  int? _running;
  late SendPort _commands;
  var _nextId = 0;
  var _closed = false, _unloading = false;

  Future<void> get exited => _exited.future;

  static Future<_Worker> spawn(SpeechEngineFactory factory) async {
    final port = ReceivePort();
    final worker = _Worker._(port);
    try {
      await Isolate.spawn(
        _workerMain,
        (port.sendPort, factory),
        onError: port.sendPort,
        onExit: port.sendPort,
        debugName: 'LocalSpeech',
      );
      worker._commands = await worker._ready.future;
    } catch (_) {
      worker._close(StateError('Speech worker failed to start'));
      rethrow;
    }
    return worker;
  }

  Future<String> transcribe(
    Uint8List pcm16,
    int sampleRate,
    String directory,
    String kind,
  ) {
    final id = _register(_Pending.result(Completer<String>()));
    final completer = _pending[id]!.result!;
    _submit(id, _Transcribe(id, pcm16, sampleRate, directory, kind));
    return completer.future;
  }

  /// Returns the cancel hook.
  void Function() synthesize(
    StreamController<({Uint8List pcm16, int sampleRate})> out,
    String text,
    String directory,
    String kind,
    int speakerId,
    double speed,
  ) {
    if (_closed || _unloading) {
      out.addError(
        _unloading
            ? const SpeechUnloadedException()
            : StateError('Speech worker stopped'),
      );
      out.close();
      return () {};
    }
    final stop = calloc<Int32>()..value = 0;
    final id = _register(_Pending.chunks(out, stop));
    _submit(
      id,
      _Synthesize(id, text, directory, kind, speakerId, speed, stop.address),
    );
    return () {
      // Freed only when the worker reports done, so this stays valid.
      if (_pending.containsKey(id)) stop.value = 1;
    };
  }

  Future<void> shutdown() {
    if (!_closed && !_unloading) {
      _unloading = true;
      const error = SpeechUnloadedException();
      final stack = StackTrace.current;
      // Never sent, so the worker never touches their stop flags.
      for (final (id, _) in _queue) {
        _pending.remove(id)?.fail(error, stack);
      }
      _queue.clear();
      // Still running: stop it and drop its outcome; its entry stays until the worker reports.
      if (_pending[_running] case final running?) {
        running.stop?.value = 1;
        running.settle(error, stack);
      }
      _commands.send(const _Unload());
    }
    return exited;
  }

  int _register(_Pending pending) {
    if (_unloading) throw const SpeechUnloadedException();
    if (_closed) throw StateError('Speech worker stopped');
    final id = _nextId++;
    _pending[id] = pending;
    return id;
  }

  void _submit(int id, Object message) {
    if (_running == null) {
      _running = id;
      _commands.send(message);
    } else {
      _queue.add((id, message));
    }
  }

  /// The worker reported the end of [id]; the next queued request goes out.
  void _finished(int id) {
    if (_running != id) return;
    _running = null;
    if (_queue.isEmpty || _closed || _unloading) return;
    final (next, message) = _queue.removeFirst();
    _running = next;
    _commands.send(message);
  }

  void _onMessage(Object? message) {
    switch (message) {
      case SendPort commands:
        _ready.complete(commands);
      case _Result(:final id, :final text):
        final result = _pending.remove(id)?.result;
        if (result != null && !result.isCompleted) result.complete(text);
        _finished(id);
      case _Chunk(:final id, :final pcm16, :final sampleRate):
        final chunks = _pending[id]?.chunks;
        if (chunks != null && chunks.hasListener && !chunks.isClosed) {
          chunks.add((pcm16: pcm16, sampleRate: sampleRate));
        }
      case _Done(:final id):
        final pending = _pending.remove(id);
        pending?.chunks?.close();
        pending?._free();
        _finished(id);
      case _Failure(:final id, :final error, :final stack):
        _pending.remove(id)?.fail(error, StackTrace.fromString(stack));
        _finished(id);
      case [final Object? error, final Object? stack]:
        // Uncaught error in the worker; the isolate exits next.
        _close(RemoteError('$error', '$stack'));
      case null:
        _close(StateError('Speech worker exited'));
    }
  }

  void _close(Object error) {
    if (_closed) return;
    _closed = true;
    final pending = _pending.values.toList();
    _pending.clear();
    _queue.clear();
    _running = null;
    for (final p in pending) {
      p.fail(error, StackTrace.current);
    }
    if (!_ready.isCompleted) _ready.completeError(error);
    _port.close();
    _exited.complete();
  }
}

void _workerMain((SendPort, SpeechEngineFactory) args) {
  final (out, factory) = args;
  final inbox = RawReceivePort();
  SpeechEngine? engine;

  void fail(int id, Object error, StackTrace stack) {
    try {
      out.send(_Failure(id, error, '$stack'));
    } catch (_) {
      // The error object was not sendable.
      out.send(_Failure(id, RemoteError('$error', '$stack'), '$stack'));
    }
  }

  inbox.handler = (Object? message) {
    switch (message) {
      case _Transcribe m:
        try {
          final samples = pcm16ToFloat32(m.pcm16);
          engine ??= factory();
          out.send(
            _Result(
              m.id,
              engine!.transcribe(samples, m.sampleRate, m.directory, m.kind),
            ),
          );
        } catch (error, stack) {
          fail(m.id, error, stack);
        }
      case _Synthesize m:
        final stop = Pointer<Int32>.fromAddress(m.stopAddress);
        try {
          if (stop.value == 0) {
            engine ??= factory();
            Object? sinkError;
            StackTrace? sinkStack;
            engine!.synthesize(
              m.text,
              m.directory,
              m.kind,
              m.speakerId,
              m.speed,
              (samples, sampleRate) {
                if (stop.value != 0) return false;
                try {
                  out.send(_Chunk(m.id, float32ToPcm16(samples), sampleRate));
                } catch (error, stack) {
                  sinkError = error;
                  sinkStack = stack;
                  return false;
                }
                return stop.value == 0;
              },
            );
            if (sinkError case final error?) {
              Error.throwWithStackTrace(error, sinkStack!);
            }
          }
          out.send(_Done(m.id));
        } catch (error, stack) {
          fail(m.id, error, stack);
        }
      case _Unload _:
        try {
          engine?.dispose();
        } finally {
          engine = null;
          inbox.close();
          Isolate.exit();
        }
    }
  };
  out.send(inbox.sendPort);
}
