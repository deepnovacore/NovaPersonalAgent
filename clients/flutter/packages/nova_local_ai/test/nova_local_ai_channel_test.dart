import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_local_ai/nova_local_ai.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('nova/local_ai/v1');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  final ai = NovaLocalAi.instance;

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'receivedBytes' => 1234,
        'sha256' => 'ab' * 32,
        'extractTarBz2' => ['tokens.txt', 'test_wavs/0.wav'],
        'freeDiskBytes' => null,
        'physicalMemoryBytes' => 8 << 30,
        'cancelFetch' => throw PlatformException(code: 'cancelled'),
        _ => null,
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('method names and argument maps', () async {
    await ai.fetch(
      key: 'asr',
      url: Uri.parse('https://example.com/m.tar.bz2'),
      partPath: '/p/m.part',
      expectedBytes: 99,
    );
    expect(await ai.receivedBytes('/p/m.part'), 1234);
    expect(await ai.sha256('/p/m'), 'ab' * 32);
    expect(await ai.extractTarBz2('/p/a.tar.bz2', '/p/out', ['*', 'dir/']), [
      'tokens.txt',
      'test_wavs/0.wav',
    ]);
    expect(await ai.freeDiskBytes('/p'), isNull);
    expect(await ai.physicalMemoryBytes(), 8 << 30);
    await ai.excludeFromBackup('/p');
    expect(calls.map((c) => [c.method, c.arguments]).toList(), [
      [
        'fetch',
        {
          'key': 'asr',
          'url': 'https://example.com/m.tar.bz2',
          'partPath': '/p/m.part',
          'expectedBytes': 99,
          'allowExpensive': true,
        },
      ],
      [
        'receivedBytes',
        {'partPath': '/p/m.part'},
      ],
      [
        'sha256',
        {'path': '/p/m'},
      ],
      [
        'extractTarBz2',
        {
          'archive': '/p/a.tar.bz2',
          'directory': '/p/out',
          'rules': ['*', 'dir/'],
        },
      ],
      [
        'freeDiskBytes',
        {'path': '/p'},
      ],
      ['physicalMemoryBytes', null],
      [
        'excludeFromBackup',
        {'path': '/p'},
      ],
    ]);
  });

  test('errors surface as PlatformException codes', () async {
    await expectLater(
      ai.cancelFetch('asr'),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    expect(calls.single.arguments, {'key': 'asr'});
  });

  test('progress events are decoded and other types ignored', () async {
    const events = EventChannel('nova/local_ai/events');
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (arguments, sink) {
          sink.success({'type': 'llm', 'token': 'x'});
          sink.success({'type': 'download', 'key': 'asr', 'receivedBytes': 10});
          sink.success({'type': 'download', 'key': 'tts', 'receivedBytes': 20});
        },
      ),
    );
    // The shared broadcast stream outlives this test, so it is never ended here.
    final progress = await ai.downloadProgress.take(2).toList();
    expect(progress, [
      (key: 'asr', receivedBytes: 10),
      (key: 'tts', receivedBytes: 20),
    ]);
  });

  group('llm', () {
    const events = EventChannel('nova/local_ai/events');
    late MockStreamHandlerEventSink sink;

    setUp(() {
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
          onListen: (arguments, eventSink) => sink = eventSink,
        ),
      );
    });
    tearDown(() => messenger.setMockStreamHandler(events, null));

    String generateId() =>
        calls.lastWhere((c) => c.method == 'llm.generate').arguments['id']
            as String;

    test('load, unload and cancel method maps', () async {
      await ai.llmLoad(directory: '/m/qwen', contextTokens: 4096);
      await ai.llmUnload();
      await ai.llmCancel();
      expect(calls.map((c) => [c.method, c.arguments]).toList(), [
        [
          'llm.load',
          {'directory': '/m/qwen', 'contextTokens': 4096},
        ],
        ['llm.unload', null],
        [
          'llm.cancel',
          {'id': null},
        ],
      ]);
    });

    test('generation streams its own events and ignores others', () async {
      final received = <LocalLlmEvent>[];
      final done = Completer<void>();
      ai
          .llmGenerate(
            [
              {'role': 'system', 'content': 's'},
              {'role': 'user', 'content': 'hi'},
            ],
            maxTokens: 64,
            thinking: true,
          )
          .listen(received.add, onDone: done.complete);
      await pumpEventQueue();
      final call = calls.singleWhere((c) => c.method == 'llm.generate');
      final id = generateId();
      expect(call.arguments, {
        'id': id,
        'messages': [
          {'role': 'system', 'content': 's'},
          {'role': 'user', 'content': 'hi'},
        ],
        'maxTokens': 64,
        'thinking': true,
      });
      sink.success({'type': 'llm', 'id': 'older', 'text': 'stale'});
      sink.success({'type': 'download', 'key': 'x', 'receivedBytes': 1});
      sink.success({'type': 'llm', 'id': id, 'image': 1, 'images': 2});
      sink.success({'type': 'llm', 'id': id, 'reasoning': 'r'});
      sink.success({'type': 'llm', 'id': id, 'text': 'Hel'});
      sink.success({'type': 'llm', 'id': id, 'text': 'lo'});
      sink.success({
        'type': 'llm',
        'id': id,
        'done': true,
        'promptTokens': 7,
        'outputTokens': 2,
      });
      sink.success({'type': 'llm', 'id': id, 'text': 'after done'});
      await done.future;
      expect(
        received.map(
          (e) => switch (e) {
            LocalLlmText(:final text) => 't:$text',
            LocalLlmReasoning(:final text) => 'r:$text',
            LocalLlmDone(:final promptTokens, :final outputTokens) =>
              'd:$promptTokens/$outputTokens',
            LocalLlmReadingImage(:final index, :final count) =>
              'i:$index/$count',
          },
        ),
        ['i:1/2', 'r:r', 't:Hel', 't:lo', 'd:7/2'],
      );
      expect(calls.where((c) => c.method == 'llm.cancel'), isEmpty);
    });

    test('an error event fails the stream with its code', () async {
      final stream = ai.llmGenerate([
        {'role': 'user', 'content': 'hi'},
      ]);
      final result = expectLater(
        stream,
        emitsError(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'context_overflow',
          ),
        ),
      );
      await pumpEventQueue();
      expect(calls.last.arguments['maxTokens'], 1024);
      expect(calls.last.arguments['thinking'], false);
      sink.success({
        'type': 'llm',
        'id': generateId(),
        'error': 'context_overflow',
      });
      await result;
    });

    test('cancelling the subscription sends llm.cancel for its id', () async {
      final subscription = ai
          .llmGenerate([
            {'role': 'user', 'content': 'hi'},
          ])
          .listen((_) {});
      await pumpEventQueue();
      final id = generateId();
      await subscription.cancel();
      expect(calls.last.method, 'llm.cancel');
      expect(calls.last.arguments, {'id': id});
    });

    test('a refused request fails the stream', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'llm.generate') {
          throw PlatformException(code: 'not_loaded');
        }
        return null;
      });
      await expectLater(
        ai.llmGenerate([
          {'role': 'user', 'content': 'hi'},
        ]),
        emitsError(
          isA<PlatformException>().having((e) => e.code, 'code', 'not_loaded'),
        ),
      );
    });

    test('a background refusal surfaces with its code', () async {
      final stream = ai.llmGenerate([
        {'role': 'user', 'content': 'hi'},
      ]);
      final result = expectLater(
        stream,
        emitsError(
          isA<PlatformException>().having((e) => e.code, 'code', 'background'),
        ),
      );
      await pumpEventQueue();
      sink.success({'type': 'llm', 'id': generateId(), 'error': 'background'});
      await result;
    });

    test(
      'the event channel is listened to before llm.generate, even on first use',
      () async {
        final order = <String>[];
        messenger.setMockMethodCallHandler(
          const MethodChannel('nova/local_ai/events'),
          (call) async {
            order.add('events.${call.method}');
            return null;
          },
        );
        messenger.setMockMethodCallHandler(channel, (call) async {
          order.add(call.method);
          return null;
        });
        final subscription = ai
            .llmGenerate([
              {'role': 'user', 'content': 'hi'},
            ])
            .listen((_) {}, onError: (_) {});
        await pumpEventQueue();
        expect(order, ['events.listen', 'llm.generate']);
        await subscription.cancel();
      },
    );

    test('unloaded reasons', () async {
      final reasons = <String>[];
      final subscription = ai.llmUnloaded.listen(reasons.add);
      await pumpEventQueue();
      sink.success({'type': 'llm', 'id': 'x', 'text': 't'});
      sink.success({'type': 'llm_unloaded', 'reason': 'memory'});
      sink.success({'type': 'llm_unloaded', 'reason': 'background'});
      await pumpEventQueue();
      expect(reasons, ['memory', 'background']);
      await subscription.cancel();
    });

    // Last: ending the shared event stream ends it for the rest of this file.
    test(
      'a channel that closes mid-generation fails it as interrupted',
      () async {
        final stream = ai.llmGenerate([
          {'role': 'user', 'content': 'hi'},
        ]);
        final result = expectLater(
          stream,
          emitsInOrder([
            isA<LocalLlmText>(),
            emitsError(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'model_stream_interrupted',
              ),
            ),
            emitsDone,
          ]),
        );
        await pumpEventQueue();
        sink.success({'type': 'llm', 'id': generateId(), 'text': 'par'});
        sink.endOfStream();
        await result.timeout(const Duration(seconds: 5));
      },
    );
  });
}
