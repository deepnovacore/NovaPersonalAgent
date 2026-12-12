import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/widgets.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/phone_dictation.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'support/fake_audio.dart';

class DictationAudio extends FakeAudio {
  int? generation;
  Completer<void>? startGate, stopGate;
  bool failStop = false;

  /// Like a microphone, sends a first frame of silence once started; off to
  /// hold dictation in its starting phase.
  bool firstFrame = true;
  bool? echoCancellation;
  @override
  Future<void> startRelay({
    required int generation,
    required bool capture,
    required double threshold,
    bool recordingCompatible = false,
    bool echoCancellation = true,
  }) async {
    this.generation = generation;
    this.echoCancellation = echoCancellation;
    expect(capture, true);
    await super.startRelay(
      generation: generation,
      capture: capture,
      threshold: threshold,
    );
    if (startGate != null) await startGate!.future;
    if (firstFrame) pcm(Uint8List(320));
  }

  @override
  Future<void> stop() async {
    if (stopGate != null) await stopGate!.future;
    if (failStop) throw StateError('secret endpoint/token');
    await super.stop();
  }

  void pcm(Uint8List bytes, {int? epoch}) => controller.add({
    'kind': 'pcm',
    'generation': epoch ?? generation,
    'pcm': bytes,
  });
}

class DictationAsr implements CascadeAsr {
  final inputs = <Uint8List>[];
  final cancellations = <CascadeCancellation>[];
  final events = StreamController<CascadeTranscript>.broadcast(sync: true);
  @override
  Stream<CascadeTranscript> transcribe(
    Uint8List pcm16,
    CascadeCancellation cancel,
  ) {
    inputs.add(pcm16);
    cancellations.add(cancel);
    return events.stream;
  }

  void finalText([String text = '你好 NearSide']) =>
      events.add(CascadeTranscript(text, isFinal: true));
}

Future<void> until(bool Function() predicate) async {
  for (var i = 0; i < 100; i++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('condition not reached');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DictationAudio audio;
  late DictationAsr asr;
  late AudioOwner owner;
  late List<String> output;
  late PhoneDictation input;
  setUp(() {
    audio = DictationAudio();
    asr = DictationAsr();
    owner = AudioOwner();
    output = [];
    input = PhoneDictation(
      onText: output.add,
      audio: audio,
      audioOwner: owner,
      requestMicrophone: () async => true,
      readConfiguration: () async => const VoiceConfiguration(),
      createAsr: (_) => asr,
    );
  });
  tearDown(() async {
    input.dispose();
    // A zero-duration timer cannot advance during testWidgets teardown.
    await Future<void>.value();
    await asr.events.close();
    await audio.controller.close();
  });
  test(
    'PCM API ASR finishes only after capture stops and inserts a draft once',
    () async {
      audio.firstFrame = false;
      await input.begin('zh');
      // Not lit until the microphone delivers sound.
      expect(input.recording, false);
      expect(input.starting, true);
      audio.pcm(Uint8List.fromList([1, 0, 2, 0]));
      expect(input.recording, true);
      expect(audio.echoCancellation, false);
      audio.stopGate = Completer<void>();
      final ending = input.finish();
      await Future<void>.delayed(Duration.zero);
      expect(input.transcribing, true);
      expect(asr.inputs, isEmpty);
      expect(output, isEmpty);
      audio.stopGate!.complete();
      await until(() => asr.inputs.isNotEmpty);
      expect(audio.stopCount, 1);
      expect(asr.inputs.single, [1, 0, 2, 0]);
      asr.events.add(const CascadeTranscript('你好'));
      expect(input.partial, '你好');
      expect(output, isEmpty);
      asr.finalText();
      await ending;
      expect(output, ['你好 NearSide']);
      expect(input.busy, false);
      asr.finalText('late duplicate');
      expect(output, ['你好 NearSide']);
    },
  );
  for (final (code, notice) in [
    ('experience_quota_exhausted', 'experience_quota_exhausted'),
    ('experience_busy', 'experience_busy'),
    ('speech_http_failed', 'dictation_unavailable'),
  ]) {
    test('a $code refusal ends as $notice', () async {
      await input.begin('zh');
      audio.pcm(Uint8List.fromList([1, 0, 2, 0]));
      final ending = input.finish();
      await until(() => asr.inputs.isNotEmpty);
      asr.events.addError(CascadeFailure(code));
      await ending;
      expect(input.notice, notice);
      expect(output, isEmpty);
    });
  }
  test(
    'the meter follows captured audio and clears when capture ends',
    () async {
      Uint8List tone(int ms, int amplitude) {
        final samples = Int16List(ms * 16)..fillRange(0, ms * 16, amplitude);
        return samples.buffer.asUint8List();
      }

      var ticks = 0;
      input.meter.addListener(() => ticks++);
      audio.firstFrame = false;
      await input.begin('zh');
      expect(input.meter.levels, everyElement(0));
      // Four 20 ms chunks make one 80 ms bar.
      for (var i = 0; i < 3; i++) {
        audio.pcm(tone(20, 3000));
      }
      expect(ticks, 0);
      audio.pcm(tone(20, 3000));
      expect(ticks, 1);
      expect(input.meter.levels.last, closeTo(3000 / 32768 * 8, .01));
      expect(input.meter.captured, const Duration(milliseconds: 80));
      // One large chunk is as many bars as it lasts, and loud input is clamped.
      audio.pcm(tone(160, 30000));
      expect(input.meter.levels.last, 1);
      expect(input.meter.captured, const Duration(milliseconds: 240));
      expect(input.meter.levels.length, DictationMeter.bars);
      await input.cancel();
      expect(input.meter.levels, everyElement(0));
      expect(input.meter.captured, Duration.zero);
    },
  );
  test(
    'with a local readiness check, capture starts before a slow settings read',
    () async {
      input.dispose();
      final settings = Completer<VoiceConfiguration?>();
      input = PhoneDictation(
        onText: output.add,
        audio: audio,
        audioOwner: owner,
        requestMicrophone: () async => true,
        available: () async => true,
        readConfiguration: () => settings.future,
        createAsr: (_) => asr,
      );
      audio.firstFrame = false;
      await input.begin('zh');
      // The first words are captured while the trial token is still coming.
      audio.pcm(Uint8List.fromList([1, 0, 2, 0]));
      expect(input.recording, true);
      final ending = input.finish();
      await Future<void>.delayed(Duration.zero);
      expect(asr.inputs, isEmpty);
      settings.complete(const VoiceConfiguration());
      await until(() => asr.inputs.isNotEmpty);
      expect(asr.inputs.single, [1, 0, 2, 0]);
      asr.finalText();
      await ending;
      expect(output, ['你好 NearSide']);
    },
  );
  test(
    'with a local readiness check, nothing set up keeps no capture',
    () async {
      input.dispose();
      var permissions = 0;
      input = PhoneDictation(
        onText: output.add,
        audio: audio,
        audioOwner: owner,
        requestMicrophone: () async {
          permissions++;
          return true;
        },
        available: () async => false,
        readConfiguration: () async => null,
        createAsr: (_) => asr,
      );
      await input.begin('zh');
      // The check runs alongside the capture (the pad is offered only once
      // dictation was set up); a capture it finds unusable is stopped.
      expect(input.notice, 'dictation_settings_required');
      expect(permissions, 1);
      expect(input.busy, false);
      expect(audio.stopCount, 1);
    },
  );
  test(
    'a settings read that fails during capture ends it with its notice',
    () async {
      input.dispose();
      final settings = Completer<VoiceConfiguration?>();
      input = PhoneDictation(
        onText: output.add,
        audio: audio,
        audioOwner: owner,
        requestMicrophone: () async => true,
        available: () async => true,
        readConfiguration: () => settings.future,
        createAsr: (_) => asr,
      );
      await input.begin('zh');
      expect(input.recording, true);
      settings.completeError(const AgentFailure('experience_inactive'));
      await until(() => !input.busy);
      expect(input.notice, 'experience_inactive');
      expect(asr.inputs, isEmpty);
    },
  );
  test(
    'missing ASR settings never request microphone or use system recognition',
    () async {
      input.dispose();
      var permissions = 0;
      input = PhoneDictation(
        onText: output.add,
        audio: audio,
        audioOwner: owner,
        requestMicrophone: () async {
          permissions++;
          return true;
        },
        readConfiguration: () async => null,
        createAsr: (_) => asr,
      );
      await input.begin('zh');
      expect(input.notice, 'dictation_settings_required');
      expect(permissions, 0);
      expect(audio.startCount, 0);
      expect(asr.inputs, isEmpty);
    },
  );
  test(
    'ASR factory accepts integrated mode without requiring fast LLM or TTS',
    () async {
      input.dispose();
      VoiceConfiguration? received;
      input = PhoneDictation(
        onText: output.add,
        audio: audio,
        audioOwner: owner,
        requestMicrophone: () async => true,
        readConfiguration: () async => const VoiceConfiguration(
          pipeline: VoicePipeline.integrated,
          asrProvider: SpeechProvider.volcengine,
        ),
        createAsr: (config) {
          received = config;
          return asr;
        },
      );
      await input.begin('zh');
      expect(received!.pipeline, VoicePipeline.integrated);
      expect(received!.asrProvider, SpeechProvider.volcengine);
      expect(input.recording, true);
    },
  );
  test('microphone denial is explicit and does not start audio', () async {
    input.dispose();
    input = PhoneDictation(
      onText: output.add,
      audio: audio,
      audioOwner: owner,
      requestMicrophone: () async => false,
      readConfiguration: () async => const VoiceConfiguration(),
      createAsr: (_) => asr,
    );
    await input.begin('zh');
    expect(input.notice, 'microphone_denied');
    expect(audio.startCount, 0);
    expect(input.busy, false);
  });
  test(
    'quick release during permission cancels without late native start',
    () async {
      input.dispose();
      final permission = Completer<bool>();
      input = PhoneDictation(
        onText: output.add,
        audio: audio,
        audioOwner: owner,
        requestMicrophone: () => permission.future,
        readConfiguration: () async => const VoiceConfiguration(),
        createAsr: (_) => asr,
      );
      final beginning = input.begin('en');
      await Future<void>.delayed(Duration.zero);
      await input.finish();
      permission.complete(true);
      await beginning;
      expect(audio.startCount, 0);
      expect(input.busy, false);
      expect(output, isEmpty);
    },
  );
  test(
    'cancel during pending native start waits for cleanup and prevents ASR',
    () async {
      audio.startGate = Completer<void>();
      final beginning = input.begin('en');
      await until(() => audio.startCount == 1);
      final cancelling = input.cancel();
      expect(input.busy, false);
      audio.startGate!.complete();
      await beginning;
      await cancelling;
      expect(audio.stopCount, 1);
      expect(asr.inputs, isEmpty);
      expect(output, isEmpty);
    },
  );
  test(
    'new begin after cancel cannot overlap pending native teardown',
    () async {
      await input.begin('zh');
      audio.stopGate = Completer<void>();
      final cancelling = input.cancel();
      final restarting = input.begin('zh');
      await Future<void>.delayed(Duration.zero);
      expect(audio.startCount, 1);
      audio.stopGate!.complete();
      await cancelling;
      await restarting;
      expect(audio.stopCount, 1);
      expect(audio.startCount, 2);
      expect(input.recording, true);
    },
  );
  test('foreign audio owner is neither replaced nor stopped', () async {
    final foreign = OwnedAudioPort(audio, owner);
    await foreign.startRelay(generation: 4, capture: true, threshold: .03);
    await input.begin('zh');
    expect(input.notice, 'audio_in_use');
    expect(audio.startCount, 1);
    expect(audio.stopCount, 0);
    expect(owner.owns(foreign), true);
    await foreign.dispose();
  });
  test(
    'passing an owned audio port creates an independent dictation owner',
    () async {
      input.dispose();
      final sessionAudio = OwnedAudioPort(audio, owner);
      input = PhoneDictation(
        onText: output.add,
        audio: sessionAudio,
        audioOwner: owner,
        requestMicrophone: () async => true,
        readConfiguration: () async => const VoiceConfiguration(),
        createAsr: (_) => asr,
      );
      await input.begin('zh');
      await sessionAudio.stop();
      expect(audio.stopCount, 0);
      expect(input.recording, true);
      await input.cancel();
      expect(audio.stopCount, 1);
      await sessionAudio.dispose();
    },
  );
  test(
    'cancel while transcribing suppresses late final and cancels ASR',
    () async {
      await input.begin('zh');
      audio.pcm(Uint8List.fromList([1, 0]));
      final ending = input.finish();
      await until(() => asr.inputs.isNotEmpty);
      await input.cancel();
      await ending;
      expect(asr.cancellations.single.isCancelled, true);
      asr.finalText('late');
      expect(output, isEmpty);
      expect(input.busy, false);
    },
  );
  test('dispose while transcribing suppresses late output', () async {
    await input.begin('zh');
    audio.pcm(Uint8List.fromList([1, 0]));
    final ending = input.finish();
    await until(() => asr.inputs.isNotEmpty);
    input.dispose();
    await ending;
    asr.finalText('late');
    expect(output, isEmpty);
    expect(asr.cancellations.single.isCancelled, true);
  });
  test(
    'background cancels native capture but permission inactive does not',
    () async {
      await input.begin('zh');
      input.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(input.recording, true);
      input.didChangeAppLifecycleState(AppLifecycleState.paused);
      await until(() => audio.stopCount == 1);
      expect(input.busy, false);
      expect(asr.inputs, isEmpty);
      expect(output, isEmpty);
    },
  );
  test(
    'PCM memory is bounded to 45 seconds and excess input triggers finish',
    () async {
      await input.begin('zh');
      final frame = Uint8List(64000);
      for (var i = 0; i < 23; i++) {
        audio.pcm(frame);
      }
      await until(() => asr.inputs.isNotEmpty);
      expect(asr.inputs.single.length, 16000 * 2 * 45);
      expect(audio.stopCount, 1);
      asr.finalText();
      await until(() => !input.busy);
      expect(output, ['你好 NearSide']);
    },
  );
  test('45 second deadline stops capture and requests ASR', () {
    fakeAsync((clock) {
      final capture = DictationAudio();
      final recognition = DictationAsr();
      final drafts = <String>[];
      final controller = PhoneDictation(
        onText: drafts.add,
        audio: capture,
        audioOwner: AudioOwner(),
        requestMicrophone: () async => true,
        readConfiguration: () async => const VoiceConfiguration(),
        createAsr: (_) => recognition,
      );
      unawaited(controller.begin('zh'));
      clock.flushMicrotasks();
      expect(controller.recording, true);
      capture.pcm(Uint8List.fromList([1, 0]));
      clock.elapse(const Duration(seconds: 45));
      clock.flushMicrotasks();
      expect(capture.stopCount, 1);
      expect(recognition.inputs, hasLength(1));
      recognition.finalText();
      clock.flushMicrotasks();
      expect(drafts, ['你好 NearSide']);
      expect(controller.busy, false);
      controller.dispose();
      clock.flushMicrotasks();
      unawaited(recognition.events.close());
      unawaited(capture.controller.close());
      clock.flushMicrotasks();
      expect(clock.pendingTimers, isEmpty);
    });
  });
  test('sound that arrives while the microphone starts is kept', () async {
    audio.firstFrame = false;
    audio.startGate = Completer<void>();
    final beginning = input.begin('zh');
    await until(() => audio.generation != null);
    // The engine already delivers before the start call has returned.
    audio.pcm(Uint8List.fromList([5, 0, 6, 0]));
    expect(input.recording, false);
    audio.startGate!.complete();
    await beginning;
    expect(input.recording, true);
    audio.pcm(Uint8List.fromList([7, 0]));
    final ending = input.finish();
    await until(() => asr.inputs.isNotEmpty);
    expect(asr.inputs.single, [5, 0, 6, 0, 7, 0]);
    asr.finalText();
    await ending;
    expect(output, ['你好 NearSide']);
  });

  test('a slow setup check does not hold back the microphone', () async {
    input.dispose();
    final ready = Completer<bool>();
    input = PhoneDictation(
      onText: output.add,
      audio: audio,
      audioOwner: owner,
      requestMicrophone: () async => true,
      available: () => ready.future,
      readConfiguration: () async => const VoiceConfiguration(),
      createAsr: (_) => asr,
    );
    final beginning = input.begin('zh');
    await until(() => input.recording);
    expect(audio.startCount, 1);
    ready.complete(true);
    await beginning;
    expect(input.recording, true);
    expect(input.notice, '');
  });

  test('a microphone that never delivers sound gives up', () {
    fakeAsync((clock) {
      final capture = DictationAudio()..firstFrame = false;
      final controller = PhoneDictation(
        onText: (_) {},
        audio: capture,
        audioOwner: AudioOwner(),
        requestMicrophone: () async => true,
        readConfiguration: () async => const VoiceConfiguration(),
        createAsr: (_) => DictationAsr(),
      );
      unawaited(controller.begin('zh'));
      clock.flushMicrotasks();
      expect(controller.starting, true);
      clock.elapse(PhoneDictation.firstFrameLimit);
      clock.flushMicrotasks();
      expect(controller.busy, false);
      expect(controller.notice, 'dictation_unavailable');
      expect(capture.stopCount, 1);
      controller.dispose();
      clock.flushMicrotasks();
      unawaited(capture.controller.close());
      clock.flushMicrotasks();
    });
  });

  test(
    'stale generation is ignored and a silent capture does not call ASR',
    () async {
      audio.firstFrame = false;
      await input.begin('zh');
      audio.pcm(Uint8List.fromList([1, 0]), epoch: audio.generation! - 1);
      expect(input.recording, false);
      await input.finish();
      expect(asr.inputs, isEmpty);
      expect(input.busy, false);
      expect(output, isEmpty);
    },
  );
  test(
    'provider errors and missing final are sanitized without modifying draft',
    () async {
      await input.begin('zh');
      audio.pcm(Uint8List.fromList([1, 0]));
      final ending = input.finish();
      await until(() => asr.inputs.isNotEmpty);
      asr.events.addError(StateError('secret API key'));
      await ending;
      expect(input.notice, 'dictation_unavailable');
      expect(output, isEmpty);
      await input.begin('zh');
      audio.pcm(Uint8List.fromList([1, 0]));
      final retry = input.finish();
      await until(() => asr.inputs.length == 2);
      await asr.events.close();
      await retry;
      expect(input.notice, 'dictation_unavailable');
      expect(output, isEmpty);
    },
  );
  test('native stop failure never uploads captured audio', () async {
    await input.begin('zh');
    audio.pcm(Uint8List.fromList([1, 0]));
    audio.failStop = true;
    await input.finish();
    expect(asr.inputs, isEmpty);
    expect(input.notice, 'dictation_unavailable');
    expect(output, isEmpty);
    audio.failStop = false;
  });
  test('malformed PCM cancels capture with no upload', () async {
    await input.begin('zh');
    audio.pcm(Uint8List(3));
    await until(() => audio.stopCount == 1);
    expect(input.busy, false);
    expect(asr.inputs, isEmpty);
    expect(input.notice, 'dictation_unavailable');
  });
  test(
    'saved integrated-only configuration shows ASR settings notice on read failure',
    () async {
      input.dispose();
      var permissions = 0;
      input = PhoneDictation(
        onText: output.add,
        audio: audio,
        audioOwner: owner,
        requestMicrophone: () async {
          permissions++;
          return true;
        },
        readConfiguration: () async =>
            throw const AgentFailure('dictation_settings_required'),
        createAsr: (_) => asr,
      );
      await input.begin('zh');
      expect(input.notice, 'dictation_settings_required');
      expect(permissions, 0);
      expect(audio.startCount, 0);
      expect(asr.inputs, isEmpty);
    },
  );
}
