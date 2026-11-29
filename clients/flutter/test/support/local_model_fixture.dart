import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:nova_local_ai/nova_local_ai.dart'
    show LocalLlmDone, LocalLlmEvent, LocalLlmReasoning, LocalLlmText;
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';

class _NoTransport implements LocalModelTransport {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('transport');
}

/// A manager over the bundled catalog whose [installed] models are marked as installed on disk.
LocalModelManager installedManager(
  Directory root, {
  Iterable<String> installed = const [],
}) {
  final catalog = LocalModelCatalog.parse(
    File('assets/local_models/catalog.json').readAsStringSync(),
  );
  for (final id in installed) {
    final model = catalog.find(id)!;
    File('${root.path}/$id/$localModelMarker')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'id': id,
          'files': {for (final f in model.iosFiles) f.name: f.sha256},
        }),
      );
  }
  return LocalModelManager(
    root: root.path,
    catalog: catalog,
    transport: _NoTransport(),
    ramBytes: 8 << 30,
  );
}

class FakeLlm implements LocalLlmEngine {
  final loads = <(String, int)>[];

  /// The Android-only load options of each load, in order.
  final loadOptions = <({int? imageMaxTokens, bool visionGpu})>[];
  final generations =
      <({List<Map<String, Object>> messages, int maxTokens, bool thinking})>[];
  int cancels = 0, unloads = 0, cancelledStreams = 0;
  Object? loadError;
  Completer<void>? loadGate, cancelGate;

  /// Engine calls in order: `load`, `generate`, `cancel`, `unload`.
  final log = <String>[];
  StreamController<LocalLlmEvent>? current;
  final unloadedEvents = StreamController<String>.broadcast();

  @override
  Future<void> load({
    required String directory,
    required int contextTokens,
    int? imageMaxTokens,
    bool visionGpu = false,
  }) async {
    loads.add((directory, contextTokens));
    loadOptions.add((imageMaxTokens: imageMaxTokens, visionGpu: visionGpu));
    log.add('load');
    await loadGate?.future;
    if (loadError != null) throw loadError!;
  }

  @override
  Stream<LocalLlmEvent> generate(
    List<Map<String, Object>> messages, {
    int maxTokens = 1024,
    bool thinking = false,
  }) {
    log.add('generate');
    generations.add((
      messages: messages,
      maxTokens: maxTokens,
      thinking: thinking,
    ));
    final controller = current = StreamController<LocalLlmEvent>(
      onCancel: () => cancelledStreams++,
    );
    return controller.stream;
  }

  void text(String value) => current!.add(LocalLlmText(value));
  void reasoning(String value) => current!.add(LocalLlmReasoning(value));
  void done() {
    current!.add(const LocalLlmDone(promptTokens: 3, outputTokens: 2));
    unawaited(current!.close());
  }

  void fail(String code) {
    current!.addError(PlatformException(code: code));
    unawaited(current!.close());
  }

  @override
  Future<void> cancel() async {
    cancels++;
    log.add('cancel');
    await cancelGate?.future;
  }

  @override
  Future<void> unload() async {
    unloads++;
    log.add('unload');
  }

  @override
  Stream<String> get unloaded => unloadedEvents.stream;
}

class FakeSpeech implements LocalSpeechEngine {
  final transcribed =
      <({int bytes, int sampleRate, String directory, String kind})>[];
  final synthesized =
      <({String text, String directory, String kind, int? speakerId})>[];
  int unloads = 0;
  Completer<String>? transcript;
  StreamController<({Uint8List pcm16, int sampleRate})>? audio;
  bool audioCancelled = false;

  @override
  Future<String> transcribe(
    Uint8List pcm16, {
    required int sampleRate,
    required String directory,
    String kind = 'sense-voice',
  }) {
    transcribed.add((
      bytes: pcm16.length,
      sampleRate: sampleRate,
      directory: directory,
      kind: kind,
    ));
    return (transcript ??= Completer<String>()).future;
  }

  @override
  Stream<({Uint8List pcm16, int sampleRate})> synthesize(
    String text, {
    required String directory,
    String kind = 'kokoro',
    int? speakerId,
    double speed = 1.0,
  }) {
    synthesized.add((
      text: text,
      directory: directory,
      kind: kind,
      speakerId: speakerId,
    ));
    return (audio = StreamController(
      onCancel: () => audioCancelled = true,
    )).stream;
  }

  @override
  Future<void> unload() async => unloads++;
}

/// A supported runtime over [manager] and fake engines.
LocalRuntime fakeRuntime(
  LocalModelManager manager, {
  FakeLlm? llm,
  FakeSpeech? speech,
}) => LocalRuntime(
  supported: true,
  openManager: () async => manager,
  llm: llm ?? FakeLlm(),
  speech: speech ?? FakeSpeech(),
);
