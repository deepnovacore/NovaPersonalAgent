import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_local_ai/src/speech.dart';

/// Stands in for sherpa-onnx inside the worker isolate. It blocks the isolate
/// with `sleep` the way synchronous FFI does.
class FakeEngine implements SpeechEngine {
  final int token = Random().nextInt(1 << 31);
  int lastChunks = 0;

  @override
  String transcribe(
    Float32List samples,
    int sampleRate,
    String directory,
    String kind,
  ) {
    if (directory.startsWith('mark:')) {
      File(directory.substring(5)).writeAsStringSync('ran');
    }
    switch (directory) {
      case 'throw':
        throw StateError('model missing');
      case 'crash':
        Isolate.exit();
      case 'token':
        return '$token';
      case 'chunks':
        return '$lastChunks';
      case 'slow':
        sleep(const Duration(milliseconds: 300));
    }
    return '$kind ${samples.length}@$sampleRate '
        '${samples.map((s) => s.toStringAsFixed(2)).join(',')}';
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
    if (directory == 'throw') throw const FileSystemException('no voices');
    if (directory.startsWith('mark:')) {
      File(directory.substring(5)).writeAsStringSync('ran');
    }
    lastChunks = 0;
    final sentences = text == 'endless' ? 1000 : text.split('.').length;
    for (var i = 0; i < sentences; i++) {
      if (text == 'endless') sleep(const Duration(milliseconds: 20));
      lastChunks++;
      final more = onChunk(
        Float32List.fromList([i / 10, speakerId / 1000, speed / 10]),
        24000,
      );
      if (!more) return;
    }
  }

  @override
  void dispose() {}
}

SpeechEngine fakeFactory() => FakeEngine();

SpeechEngine throwingFactory() => throw StateError('no bindings');

Uint8List pcm(List<int> samples) {
  final data = ByteData(samples.length * 2);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(i * 2, samples[i], Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  group('PCM conversion', () {
    test('pcm16 to float32 is little-endian and scaled by 32768', () {
      final f = pcm16ToFloat32(pcm([0, 16384, -32768, 32767, -1]));
      expect(f, [0, 0.5, -1, closeTo(0.99997, 1e-5), closeTo(-3.05e-5, 1e-6)]);
    });

    test('pcm16 to float32 honours views', () {
      final bytes = Uint8List.fromList([
        9,
        ...pcm([16384]),
        9,
      ]);
      expect(pcm16ToFloat32(Uint8List.sublistView(bytes, 1, 3)), [0.5]);
    });

    test('odd byte count is rejected', () {
      expect(() => pcm16ToFloat32(Uint8List(3)), throwsArgumentError);
    });

    test('float32 to pcm16 clamps and rounds', () {
      final bytes = float32ToPcm16(
        Float32List.fromList([0, 0.5, 1, -1, 2, -2, double.nan]),
      );
      final data = ByteData.sublistView(bytes);
      expect(
        [for (var i = 0; i < 7; i++) data.getInt16(i * 2, Endian.little)],
        [0, 16384, 32767, -32767, 32767, -32767, 0],
      );
    });

    test('round trip stays within one step', () {
      final input = [for (var i = -32767; i <= 32767; i += 97) i];
      final back = ByteData.sublistView(
        float32ToPcm16(pcm16ToFloat32(pcm(input))),
      );
      for (var i = 0; i < input.length; i++) {
        expect(
          (back.getInt16(i * 2, Endian.little) - input[i]).abs(),
          lessThanOrEqualTo(1),
        );
      }
    });
  });

  group('LocalSpeech worker', () {
    late LocalSpeech speech;
    setUp(() => speech = LocalSpeech.withEngine(fakeFactory));
    tearDown(() => speech.unload());

    test(
      'transcribe converts PCM in the worker and returns the text',
      () async {
        final text = await speech.transcribe(
          pcm([0, 16384]),
          sampleRate: 16000,
          directory: '/models/sv',
        );
        expect(text, 'sense-voice 2@16000 0.00,0.50');
      },
    );

    test('synthesize streams PCM16 chunks with the sample rate', () async {
      final chunks = await speech
          .synthesize(
            'one. two. three',
            directory: '/models/ko',
            speakerId: 500,
            speed: 1,
          )
          .toList();
      expect(chunks, hasLength(3));
      expect(chunks.every((c) => c.sampleRate == 24000), isTrue);
      final last = pcm16ToFloat32(chunks.last.pcm16);
      expect(last, [
        closeTo(0.2, 1e-4),
        closeTo(0.5, 1e-4),
        closeTo(0.1, 1e-4),
      ]);
    });

    test('default speaker is used when none is given', () async {
      final chunk = await speech
          .synthesize('hi', directory: '/models/ko')
          .first;
      expect(
        pcm16ToFloat32(chunk.pcm16)[1],
        closeTo(kokoroDefaultSpeakerId / 1000, 1e-4),
      );
    });

    test('unsupported kinds raise UnsupportedError', () async {
      await expectLater(
        speech.transcribe(
          Uint8List(2),
          sampleRate: 16000,
          directory: '/m',
          kind: 'whisper',
        ),
        throwsUnsupportedError,
      );
      await expectLater(
        speech.synthesize('hi', directory: '/m', kind: 'vits').toList(),
        throwsUnsupportedError,
      );
    });

    test('engine errors surface on the future and stream', () async {
      await expectLater(
        speech.transcribe(Uint8List(2), sampleRate: 16000, directory: 'throw'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'model missing',
          ),
        ),
      );
      await expectLater(
        speech.synthesize('hi', directory: 'throw').toList(),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        speech.transcribe(Uint8List(3), sampleRate: 16000, directory: '/m'),
        throwsArgumentError,
      );
      // The worker survives errors and keeps its engine.
      final token = await speech.transcribe(
        Uint8List(0),
        sampleRate: 16000,
        directory: 'token',
      );
      expect(
        await speech.transcribe(
          Uint8List(0),
          sampleRate: 16000,
          directory: 'token',
        ),
        token,
      );
    });

    test('engine construction failure surfaces and is retried', () async {
      final broken = LocalSpeech.withEngine(throwingFactory);
      await expectLater(
        broken.transcribe(Uint8List(0), sampleRate: 16000, directory: '/m'),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        broken.synthesize('hi', directory: '/m').toList(),
        throwsA(isA<StateError>()),
      );
      await broken.unload();
    });

    test('a worker that dies fails pending calls and is respawned', () async {
      final before = await speech.transcribe(
        Uint8List(0),
        sampleRate: 16000,
        directory: 'token',
      );
      await expectLater(
        speech.transcribe(Uint8List(0), sampleRate: 16000, directory: 'crash'),
        throwsA(isA<StateError>()),
      );
      await Future<void>.delayed(Duration.zero);
      final after = await speech.transcribe(
        Uint8List(0),
        sampleRate: 16000,
        directory: 'token',
      );
      expect(after, isNot(before));
    });

    test('cancelling the subscription stops generation promptly', () async {
      final sw = Stopwatch()..start();
      final first = await speech.synthesize('endless', directory: '/m').first;
      expect(first.sampleRate, 24000);
      // `.first` cancels the subscription. The worker must be free again
      // long before the 20 s an uncancelled run would take.
      final produced = int.parse(
        await speech.transcribe(
          Uint8List(0),
          sampleRate: 16000,
          directory: 'chunks',
        ),
      );
      expect(produced, lessThan(10));
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('cancel before the worker starts sends nothing', () async {
      final sub = speech.synthesize('endless', directory: '/m').listen(null);
      await sub.cancel();
      final produced = int.parse(
        await speech.transcribe(
          Uint8List(0),
          sampleRate: 16000,
          directory: 'chunks',
        ),
      );
      expect(produced, 0);
    });

    test('unload stops in-flight synthesis and frees the engine', () async {
      final before = await speech.transcribe(
        Uint8List(0),
        sampleRate: 16000,
        directory: 'token',
      );
      final done = Completer<void>();
      var chunks = 0;
      Object? failure;
      speech
          .synthesize('endless', directory: '/m')
          .listen(
            (_) => chunks++,
            onError: (Object error) => failure = error,
            onDone: done.complete,
          );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final sw = Stopwatch()..start();
      await speech.unload();
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      await done.future;
      expect(chunks, lessThan(100));
      expect(failure, isA<SpeechUnloadedException>());
      final after = await speech.transcribe(
        Uint8List(0),
        sampleRate: 16000,
        directory: 'token',
      );
      expect(after, isNot(before), reason: 'a fresh engine after unload');
    });

    test('calls are queued and never block the calling isolate', () async {
      var ticks = 0;
      final timer = Timer.periodic(
        const Duration(milliseconds: 10),
        (_) => ticks++,
      );
      final results = await Future.wait([
        for (var i = 0; i < 3; i++)
          speech.transcribe(pcm([i]), sampleRate: 8000, directory: 'slow'),
      ]);
      timer.cancel();
      expect(results, hasLength(3));
      expect(ticks, greaterThan(30));
    });

    group('nothing submitted before an unload runs after it', () {
      late Directory marks;
      setUp(() => marks = Directory.systemTemp.createTempSync('speech-marks'));
      tearDown(() => marks.deleteSync(recursive: true));

      test('an unload while the worker starts withdraws the request', () async {
        final asr = '${marks.path}/asr', tts = '${marks.path}/tts';
        final text = speech.transcribe(
          Uint8List(0),
          sampleRate: 16000,
          directory: 'mark:$asr',
        );
        final audio = speech.synthesize('hi', directory: 'mark:$tts').toList();
        final withdrawn = [
          for (final request in [text, audio])
            expectLater(request, throwsA(isA<SpeechUnloadedException>())),
        ];
        await speech.unload();
        await Future.wait(withdrawn);
        expect(File(asr).existsSync(), isFalse);
        expect(File(tts).existsSync(), isFalse);
      });

      test(
        'queued requests never run and the running one is dropped',
        () async {
          await speech.transcribe(
            Uint8List(0),
            sampleRate: 16000,
            directory: '/m',
          );
          final slow = speech.transcribe(
            Uint8List(0),
            sampleRate: 16000,
            directory: 'slow',
          );
          final asr = '${marks.path}/asr', tts = '${marks.path}/tts';
          final queued = speech.transcribe(
            Uint8List(0),
            sampleRate: 16000,
            directory: 'mark:$asr',
          );
          final audio = speech
              .synthesize('hi', directory: 'mark:$tts')
              .toList();
          final withdrawn = [
            for (final request in [slow, queued, audio])
              expectLater(request, throwsA(isA<SpeechUnloadedException>())),
          ];
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await speech.unload();
          await Future.wait(withdrawn);
          expect(File(asr).existsSync(), isFalse);
          expect(File(tts).existsSync(), isFalse);
          // The next request gets a fresh worker.
          expect(
            await speech.transcribe(
              Uint8List(0),
              sampleRate: 16000,
              directory: 'mark:$asr',
            ),
            isNotEmpty,
          );
          expect(File(asr).existsSync(), isTrue);
        },
      );
    });

    test('unload without a worker is a no-op', () async {
      await LocalSpeech.withEngine(fakeFactory).unload();
    });
  });
}
