import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/cascaded/speech_adapters.dart';
import 'package:nova_mobile/voice/voice_provider_factory.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

Future<HttpServer> _serve(Future<void> Function(HttpRequest) handle) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen(handle);
  return server;
}

ElevenLabsTts _tts(HttpServer server, {String voice = 'abcXYZ123'}) =>
    ElevenLabsTts(
      endpoint: 'http://127.0.0.1:${server.port}/v1',
      model: 'eleven_flash_v2_5',
      apiKey: 'test-key',
      voice: voice,
    );

Matcher _fails(String code) =>
    throwsA(isA<CascadeFailure>().having((e) => e.code, 'code', code));

void main() {
  test('posts text and model to the voice route with 24k PCM output', () async {
    late HttpRequest seen;
    late Map body;
    final server = await _serve((r) async {
      seen = r;
      body = jsonDecode(await utf8.decoder.bind(r).join()) as Map;
      r.response.headers.contentType = ContentType('audio', 'pcm');
      r.response.add([1, 0, 2, 0]);
      await r.response.close();
    });
    final audio = await _tts(
      server,
    ).synthesize('你好，NearSide', CascadeCancellation()).toList();
    expect(seen.method, 'POST');
    expect(seen.uri.path, '/v1/text-to-speech/abcXYZ123');
    expect(seen.uri.queryParameters, {'output_format': 'pcm_24000'});
    expect(seen.headers.value('xi-api-key'), 'test-key');
    expect(seen.headers.value('authorization'), isNull);
    expect(seen.headers.contentType?.mimeType, 'application/json');
    expect(body, {'text': '你好，NearSide', 'model_id': 'eleven_flash_v2_5'});
    expect(audio.single.pcm, [1, 0, 2, 0]);
    expect(audio.single.sampleRate, 24000);
  });

  test('splits raw PCM into 24000-byte chunks', () async {
    final pcm = Uint8List.fromList(List.generate(50000, (i) => i % 251));
    final server = await _serve((r) async {
      await r.drain<void>();
      r.response.headers.contentType = ContentType.binary;
      r.response.add(pcm);
      await r.response.close();
    });
    final audio = await _tts(
      server,
    ).synthesize('hello', CascadeCancellation()).toList();
    expect(audio.map((a) => a.pcm.length), [24000, 24000, 2000]);
    expect(audio.expand((a) => a.pcm).toList(), pcm);
  });

  for (final (status, body, code) in [
    (401, '{"detail":{"status":"invalid_api_key"}}', 'tts_auth_failed'),
    (
      401,
      '{"detail":{"status":"quota_exceeded","message":"x"}}',
      'tts_quota_exceeded',
    ),
    (403, '', 'tts_auth_failed'),
    (
      403,
      '{"detail":{"type":"authorization_error","code":"model_access_denied"}}',
      'tts_model_unavailable',
    ),
    (
      400,
      '{"detail":{"status":"model_not_found","message":"x"}}',
      'tts_model_unavailable',
    ),
    (402, '{"detail":{"code":"insufficient_credits"}}', 'tts_quota_exceeded'),
    (404, '{"detail":{"status":"voice_not_found"}}', 'tts_voice_not_found'),
    (422, '{"detail":[{"loc":["body","text"]}]}', 'tts_request_rejected'),
    (
      429,
      '{"detail":{"status":"too_many_concurrent_requests"}}',
      'tts_rate_limited',
    ),
    (500, 'oops', 'speech_http_failed'),
  ]) {
    test('maps HTTP $status ($code)', () async {
      final server = await _serve((r) async {
        await r.drain<void>();
        r.response.statusCode = status;
        r.response.headers.contentType = ContentType.json;
        r.response.write(body);
        await r.response.close();
      });
      await expectLater(
        _tts(server).synthesize('hello', CascadeCancellation()).toList(),
        _fails(code),
      );
    });
  }

  test('rejects compressed or odd-length audio', () async {
    for (final (mime, bytes) in [
      (ContentType('audio', 'mpeg'), [1, 2, 3, 4]),
      (ContentType('audio', 'pcm'), [1, 2, 3]),
    ]) {
      final server = await _serve((r) async {
        await r.drain<void>();
        r.response.headers.contentType = mime;
        r.response.add(bytes);
        await r.response.close();
      });
      await expectLater(
        _tts(server).synthesize('hello', CascadeCancellation()).toList(),
        _fails('invalid_tts_audio_format'),
      );
    }
  });

  test('rejects unsafe voice ids before any request', () async {
    var hit = false;
    final server = await _serve((r) async {
      hit = true;
      await r.response.close();
    });
    for (final voice in ['', '../x', 'a b', 'x?y=1']) {
      await expectLater(
        _tts(
          server,
          voice: voice,
        ).synthesize('hello', CascadeCancellation()).toList(),
        _fails('invalid_tts_settings'),
      );
    }
    expect(hit, isFalse);
  });

  test('ElevenLabs defaults validate for TTS and are refused for ASR', () {
    final defaults = VoiceConfiguration.speechDefaults(
      SpeechProvider.elevenLabs,
      asr: false,
    );
    expect(defaults.endpoint, 'https://api.elevenlabs.io/v1');
    expect(defaults.model, 'eleven_flash_v2_5');
    expect(ElevenLabsCatalog.voices.map((v) => v.$1), contains(defaults.voice));
    final config = const VoiceConfiguration().copyWith(
      pipeline: VoicePipeline.cascaded,
      ttsProvider: SpeechProvider.elevenLabs,
      tts: defaults.copyWith(key: 'k'),
    );
    expect(unmetered(createVoiceTts(config)), isA<ElevenLabsTts>());
    expect(
      () => config
          .copyWith(
            asrProvider: SpeechProvider.elevenLabs,
            asr: defaults.copyWith(key: 'k'),
          )
          .validateAsr(),
      throwsA(isA<AgentFailure>()),
    );
  });

  test('settings refuse voice ids the synthesizer would reject', () {
    final config = const VoiceConfiguration().copyWith(
      pipeline: VoicePipeline.cascaded,
      ttsProvider: SpeechProvider.elevenLabs,
      tts: VoiceConfiguration.speechDefaults(
        SpeechProvider.elevenLabs,
        asr: false,
      ).copyWith(key: 'k', voice: 'my-voice'),
      fastLlm: const VoiceServiceConfiguration(
        endpoint: 'https://example.com/v1',
        model: 'm',
        key: 'k',
      ),
      asr: const VoiceConfiguration().asr.copyWith(key: 'k'),
    );
    expect(config.validate, throwsA(isA<AgentFailure>()));
    expect(
      config.copyWith(tts: config.tts.copyWith(voice: 'myVoice42')).validate,
      returnsNormally,
    );
  });

  test('cancelling while an error body is read reports cancelled', () async {
    final cancel = CascadeCancellation();
    final server = await _serve((r) async {
      await r.drain<void>();
      r.response.statusCode = 401;
      r.response.write('{"detail":');
      await r.response.flush();
      cancel.cancel();
      await Future<void>.delayed(const Duration(seconds: 1));
      await r.response.close();
    });
    await expectLater(
      _tts(server).synthesize('hello', cancel).toList(),
      _fails('cancelled'),
    );
  });
}
