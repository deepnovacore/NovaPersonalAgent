import 'dart:async';

import 'package:flutter/services.dart';

/// Native side of on-device models: background downloads, hashing, archives and device facts.
///
/// Failures are [PlatformException]s with codes `cancelled`, `download_failed`, `size_mismatch`,
/// `archive_invalid`, `io_error` or `invalid_arguments`.
///
/// Implemented on iOS (background URLSession) and Android (resumable HTTP transfers kept alive by a
/// `dataSync` foreground service), with the same arguments, results, errors and events.
class NovaLocalAi {
  NovaLocalAi._();
  static final NovaLocalAi instance = NovaLocalAi._();

  static const _channel = MethodChannel('nova/local_ai/v1');
  static const _events = EventChannel('nova/local_ai/events');

  /// One native subscription shared by every listener; other event types (`llm`, …) share the channel.
  late final Stream<Map<Object?, Object?>> events = _events
      .receiveBroadcastStream()
      .map((event) => event as Map<Object?, Object?>);

  /// Downloads [url] to [partPath] in a background URLSession, resuming paused data for the same URL.
  /// Completes once [partPath] holds exactly [expectedBytes]. With [allowExpensive] false the task
  /// never uses cellular or a personal hotspot: the system holds it until Wi-Fi. A running download
  /// of [key] keeps the policy it started with until it is paused with [cancelFetch].
  Future<void> fetch({
    required String key,
    required Uri url,
    required String partPath,
    required int expectedBytes,
    bool allowExpensive = true,
  }) => _channel.invokeMethod<void>('fetch', {
    'key': key,
    'url': url.toString(),
    'partPath': partPath,
    'expectedBytes': expectedBytes,
    'allowExpensive': allowExpensive,
  });

  /// The network right now: [expensive] is cellular or a personal hotspot, [constrained] is Low
  /// Data Mode. An unknown path reads as neither, and not [satisfied].
  Future<({bool expensive, bool constrained, bool satisfied})>
  networkPath() async {
    final path = await _channel.invokeMapMethod<String, Object?>('networkPath');
    return (
      expensive: path?['expensive'] == true,
      constrained: path?['constrained'] == true,
      satisfied: path?['satisfied'] == true,
    );
  }

  /// Throttled to at most five events per second per key.
  Stream<({String key, int receivedBytes})> get downloadProgress => events
      .where((event) => event['type'] == 'download')
      .map(
        (event) => (
          key: event['key'] as String,
          receivedBytes: (event['receivedBytes'] as num).toInt(),
        ),
      );

  /// Pauses the download for [key]; its pending [fetch] fails with `cancelled`. Resume data is saved first.
  Future<void> cancelFetch(String key) =>
      _channel.invokeMethod<void>('cancelFetch', {'key': key});

  /// Bytes already on disk for [partPath], including a paused download's progress.
  Future<int> receivedBytes(String partPath) async =>
      await _channel.invokeMethod<int>('receivedBytes', {
        'partPath': partPath,
      }) ??
      0;

  /// Lowercase hex digest.
  Future<String> sha256(String path) async =>
      (await _channel.invokeMethod<String>('sha256', {'path': path}))!;

  /// Extracts regular files matching [rules] (`*`, `dir/` or an exact path below the archive's top-level
  /// directory) into [directory] and returns the written relative paths.
  Future<List<String>> extractTarBz2(
    String archivePath,
    String directory,
    List<String> rules,
  ) async => (await _channel.invokeListMethod<String>('extractTarBz2', {
    'archive': archivePath,
    'directory': directory,
    'rules': rules,
  }))!;

  Future<int?> freeDiskBytes(String path) =>
      _channel.invokeMethod<int>('freeDiskBytes', {'path': path});

  Future<int> physicalMemoryBytes() async =>
      (await _channel.invokeMethod<int>('physicalMemoryBytes'))!;

  Future<void> excludeFromBackup(String path) =>
      _channel.invokeMethod<void>('excludeFromBackup', {'path': path});

  // ---------------------------------------------------------------------------
  // On-device LLM: chat only, no tools, one MLX model loaded at a time. Every model reads pictures.
  //
  // Wire contract (method channel `nova/local_ai/v1`, event channel `nova/local_ai/events`):
  //   llm.load     {directory: String, contextTokens: int, imageMaxTokens?: int, visionGpu?: bool}
  //                completes once the model is ready. The last two are Android-only (llama.cpp:
  //                `directory` holds model.gguf and mmproj.gguf) and never sent to iOS.
  //   llm.generate {id: String, messages: [{role, content, images?}], maxTokens: int, thinking: bool}
  //                returns immediately; roles are system/user/assistant; `images` is a list of encoded
  //                pictures (bytes) on a user turn. Output is pushed as events:
  //                  {type:'llm', id, text: String}        answer delta
  //                  {type:'llm', id, reasoning: String}   thinking delta (only with thinking:true)
  //                  {type:'llm', id, image:int, images:int}  Android only: started reading picture
  //                                                        `image` (1-based) of `images`
  //                  {type:'llm', id, done:true, promptTokens:int, outputTokens:int}   last event
  //                  {type:'llm', id, error: code}         last event
  //   llm.cancel   {id: String?}  stops that generation (null: whatever is running); its last event
  //                is error `cancelled`. Unknown or finished ids are ignored.
  //   llm.unload   {}  frees the model; a running generation ends with error `cancelled`.
  //   {type:'llm_unloaded', reason:'background'|'request'}  pushed whenever the engine
  //                drops the model, including on its own (app backgrounded). A memory warning
  //                only sheds caches; the model and a running generation stay.
  // Error codes (PlatformException codes for methods, `error` values for events): `not_loaded`,
  // `busy`, `load_failed`, `generation_failed`, `cancelled`, `context_overflow`,
  // `engine_unavailable`, `invalid_arguments`, and `background` (llm.load / llm.generate called
  // while the app is not in the foreground, or a load that completed in the background, which also
  // pushes `llm_unloaded` with reason `background`). Two concurrent llm.load calls for the same
  // directory with different contextTokens: the earlier fails with `cancelled`, only the newest
  // succeeds; with that model already loaded a new contextTokens takes effect at once.
  // Android runs llama.cpp with the same calls, events and error codes; an Android build whose
  // engine cannot start fails llm.load with `engine_unavailable`.
  // The native engine is one per process, shared by every Flutter engine: a generation's `llm`
  // events go only to the engine whose event channel was being listened to when it called
  // llm.generate (so [llmGenerate] subscribes first), while `llm_unloaded` and download progress
  // go to every listening engine. `llm.cancel {id: null}` and `llm.unload` act process-wide.
  // If the event channel ends before a generation's last event, that generation fails with
  // `model_stream_interrupted` (raised on this side, never sent by the engine).

  var _llmSequence = 0;
  String? _llmCurrent;

  Future<void> llmLoad({
    required String directory,
    required int contextTokens,
    int? imageMaxTokens,
    bool visionGpu = false,
  }) => _channel.invokeMethod<void>('llm.load', {
    'directory': directory,
    'contextTokens': contextTokens,
    'imageMaxTokens': ?imageMaxTokens,
    if (visionGpu) 'visionGpu': true,
  });

  /// Single-subscription stream of one generation. It ends after [LocalLlmDone] and fails with a
  /// [PlatformException] carrying the engine's error code, or `model_stream_interrupted` when the
  /// event channel closes first. Cancelling the subscription sends
  /// `llm.cancel`; events of any other generation are ignored.
  Stream<LocalLlmEvent> llmGenerate(
    List<Map<String, Object>> messages, {
    int maxTokens = 1024,
    bool thinking = false,
  }) {
    final id = 'llm-${++_llmSequence}-${DateTime.now().microsecondsSinceEpoch}';
    late final StreamController<LocalLlmEvent> controller;
    StreamSubscription<Map<Object?, Object?>>? events;
    var finished = false;
    void finish([Object? error]) {
      if (finished) return;
      finished = true;
      if (_llmCurrent == id) _llmCurrent = null;
      if (error != null) controller.addError(error);
      unawaited(controller.close());
      unawaited(events?.cancel());
    }

    controller = StreamController<LocalLlmEvent>(
      onListen: () {
        _llmCurrent = id;
        // Subscribed before the request so no early event can be missed.
        events = this.events
            .where((event) => event['type'] == 'llm' && event['id'] == id)
            .listen(
              (event) {
                if (finished) return;
                final error = event['error'];
                if (error != null) {
                  finish(PlatformException(code: '$error'));
                } else if (event['done'] == true) {
                  controller.add(
                    LocalLlmDone(
                      promptTokens:
                          (event['promptTokens'] as num?)?.toInt() ?? 0,
                      outputTokens:
                          (event['outputTokens'] as num?)?.toInt() ?? 0,
                    ),
                  );
                  finish();
                } else if (event['text'] is String) {
                  controller.add(LocalLlmText(event['text'] as String));
                } else if (event['reasoning'] is String) {
                  controller.add(
                    LocalLlmReasoning(event['reasoning'] as String),
                  );
                } else if (event['image'] is num && event['images'] is num) {
                  controller.add(
                    LocalLlmReadingImage(
                      index: (event['image'] as num).toInt(),
                      count: (event['images'] as num).toInt(),
                    ),
                  );
                }
              },
              onError: finish,
              onDone: () => finish(
                PlatformException(
                  code: 'model_stream_interrupted',
                  message:
                      'The engine event stream ended before the generation did',
                ),
              ),
            );
        _channel
            .invokeMethod<void>('llm.generate', {
              'id': id,
              'messages': [
                for (final message in messages)
                  {
                    'role': message['role'],
                    'content': message['content'],
                    'images': ?message['images'],
                  },
              ],
              'maxTokens': maxTokens,
              'thinking': thinking,
            })
            .catchError(finish);
      },
      onCancel: () {
        if (finished) return null;
        finish();
        return _channel
            .invokeMethod<void>('llm.cancel', {'id': id})
            .catchError((Object _) {});
      },
    );
    return controller.stream;
  }

  /// Cancels the generation this isolate started last, or whatever runs when none is known.
  Future<void> llmCancel() =>
      _channel.invokeMethod<void>('llm.cancel', {'id': _llmCurrent});

  Future<void> llmUnload() => _channel.invokeMethod<void>('llm.unload');

  /// Reasons (`background`, `memory`, `request`) each time the engine drops the model.
  Stream<String> get llmUnloaded => events
      .where((event) => event['type'] == 'llm_unloaded')
      .map((event) => '${event['reason']}');
}

sealed class LocalLlmEvent {
  const LocalLlmEvent();
}

class LocalLlmText extends LocalLlmEvent {
  const LocalLlmText(this.text);
  final String text;
}

class LocalLlmReasoning extends LocalLlmEvent {
  const LocalLlmReasoning(this.text);
  final String text;
}

/// The engine started reading picture [index] (1-based) of [count] before answering (Android).
class LocalLlmReadingImage extends LocalLlmEvent {
  const LocalLlmReadingImage({required this.index, required this.count});
  final int index, count;
}

class LocalLlmDone extends LocalLlmEvent {
  const LocalLlmDone({required this.promptTokens, required this.outputTokens});
  final int promptTokens, outputTokens;
}
