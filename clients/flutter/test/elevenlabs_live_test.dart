// Live acceptance against the real ElevenLabs API. Opt in with
//   flutter test --run-skipped --tags live test/elevenlabs_live_test.dart
// Skipped without a key.
//
// Key source: ELEVENLABS_API_KEY in the environment, else the same name in
// ~/.config/npa-live/secrets.env (kept outside the repository).
// WAV evidence goes to NPA_LIVE_EVIDENCE_DIR, else a temp directory.
@Tags(['live'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/cascaded/speech_adapters.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

String? _key() {
  final env = Platform.environment['ELEVENLABS_API_KEY']?.trim();
  if (env != null && env.isNotEmpty) return env;
  final home = Platform.environment['HOME'];
  final file = File('$home/.config/npa-live/secrets.env');
  if (!file.existsSync()) return null;
  for (final line in file.readAsLinesSync()) {
    final match = RegExp(
      r'''^\s*(?:export\s+)?ELEVENLABS_API_KEY\s*=\s*['"]?([^'"\s]+)''',
    ).firstMatch(line);
    if (match != null) return match.group(1);
  }
  return null;
}

Directory _evidence() {
  final dir = Directory(
    Platform.environment['NPA_LIVE_EVIDENCE_DIR'] ??
        '${Directory.systemTemp.path}/npa-live-elevenlabs',
  )..createSync(recursive: true);
  return dir;
}

ElevenLabsTts _tts(String key, {String? voice, String? model}) => ElevenLabsTts(
  endpoint: ElevenLabsCatalog.endpoint,
  model: model ?? ElevenLabsCatalog.defaultModel,
  apiKey: key,
  voice: voice ?? ElevenLabsCatalog.defaultVoice,
);

Future<Uint8List> _synthesize(ElevenLabsTts tts, String text) async {
  final out = BytesBuilder(copy: false);
  await for (final chunk in tts.synthesize(text, CascadeCancellation())) {
    expect(chunk.sampleRate, 24000);
    expect(chunk.pcm.length, lessThanOrEqualTo(24000));
    out.add(chunk.pcm);
  }
  return out.takeBytes();
}

void main() {
  final key = _key();
  final skip = key == null ? 'ELEVENLABS_API_KEY not configured' : false;

  for (final (name, text) in [
    ('zh', '你好，我是 NearSide，很高兴为你朗读这条回复。'),
    ('en', 'Hello, I am NearSide. Happy to read this reply aloud for you.'),
  ]) {
    test(
      'synthesizes $name speech as 24 kHz PCM',
      skip: skip,
      () async {
        final pcm = await _synthesize(_tts(key!), text);
        expect(pcm, isNotEmpty);
        expect(pcm.length.isEven, isTrue);
        final seconds = pcm.length / 48000;
        expect(seconds, inInclusiveRange(0.5, 10));
        final file = File('${_evidence().path}/elevenlabs_$name.wav')
          ..writeAsBytesSync(pcmWav(pcm, 24000));
        // ignore: avoid_print
        print('evidence: ${file.path} (${seconds.toStringAsFixed(2)}s)');
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }

  test(
    'every built-in voice and model is accepted',
    skip: skip,
    () async {
      for (final (id, label, _) in ElevenLabsCatalog.voices) {
        final pcm = await _synthesize(_tts(key!, voice: id), 'Hi.');
        expect(pcm, isNotEmpty, reason: label);
      }
      for (final model in [
        ElevenLabsCatalog.defaultModel,
        'eleven_multilingual_v2',
      ]) {
        final pcm = await _synthesize(_tts(key!, model: model), '你好。');
        expect(pcm, isNotEmpty, reason: model);
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('a wrong key maps to tts_auth_failed', skip: skip, () async {
    await expectLater(
      _synthesize(_tts('sk_invalid_${'0' * 40}'), 'hello'),
      throwsA(
        isA<CascadeFailure>().having((e) => e.code, 'code', 'tts_auth_failed'),
      ),
    );
  });
}
