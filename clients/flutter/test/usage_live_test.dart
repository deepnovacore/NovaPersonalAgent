// Live acceptance of usage metering against real providers, with the keys in
// the environment (the repository's .env names). Each case is skipped when
// its key is missing. No key or reply text is printed.
//
//   set -a; source ../../.env; set +a
//   flutter test --run-skipped --tags live test/usage_live_test.dart
@Tags(['live'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/usage/usage_ledger.dart';
import 'package:nova_mobile/usage/usage_pricing.dart';
import 'package:nova_mobile/usage/usage_record.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/voice_provider_factory.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

String? _key(String name) {
  final v = Platform.environment[name]?.trim();
  return v == null || v.isEmpty ? null : v;
}

void main() {
  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('usage_live');
    await UsageLedger.instance.open(dir);
  });
  tearDownAll(() => dir.delete(recursive: true));

  Future<UsageRecord> last() async {
    await UsageLedger.instance.settle();
    return (await UsageLedger.instance.month(DateTime.now())).last;
  }

  String describe(UsageRecord r) {
    final p = priceUsage(r);
    return '${r.provider}/${r.model} ${r.service.name} ${r.outcome.name} '
        '${r.source.name} in=${r.inputTokens} out=${r.outputTokens} '
        'cached=${r.cachedTokens} audioMs=${r.audioMs} chars=${r.characters} '
        'costUsd=${r.reportedCostUsd} price=${p == null ? '-' : '¥${p.cny.toStringAsFixed(6)} \$${p.usd.toStringAsFixed(6)}'}';
  }

  Future<UsageRecord> chat(String endpoint, String model, String key) async {
    final config = ModelConfiguration(
      endpoint: endpoint,
      model: model,
      key: key,
    );
    final text =
        await ModelClient(
              usageFeature: UsageFeature.probe,
              disableThinking: true,
              maxOutputTokens: 40,
            )
            .stream(config, [
              {'role': 'user', 'content': '用一个词回答：天空是什么颜色？'},
            ])
            .map((d) => d['content'] as String? ?? '')
            .join();
    expect(text, isNotEmpty, reason: 'the reply itself must be unaffected');
    final r = await last();
    // ignore: avoid_print
    print('LIVE ${describe(r)}');
    expect(r.outcome, UsageOutcome.success);
    return r;
  }

  void llm(
    String name,
    String env,
    String endpoint,
    String model, {
    bool reported = true,
    bool priced = false,
  }) => test(name, () async {
    final r = await chat(endpoint, model, _key(env)!);
    if (reported) {
      expect(r.source, UsageSource.reported);
      expect(r.inputTokens, greaterThan(0));
      expect(r.outputTokens, greaterThan(0));
    }
    if (priced) expect(priceUsage(r), isNotNull);
  }, skip: _key(env) == null ? '$env not set' : false);

  group('LLM', () {
    llm(
      'DeepSeek reports usage and is priced',
      'DEEPSEEK_API_KEY',
      'https://api.deepseek.com',
      'deepseek-flash',
      priced: true,
    );
    llm(
      'Bailian reports usage and is priced',
      'DASHSCOPE_API_KEY',
      'https://dashscope.aliyuncs.com/compatible-mode/v1',
      'qwen-flash',
      priced: true,
    );
    llm(
      'OpenRouter reports its own cost',
      'OPENROUTER_API_KEY',
      'https://openrouter.ai/api/v1',
      'openai/gpt-4.1-mini',
    );
    llm(
      'Ark accepts the usage option',
      'ARK_API_KEY',
      'https://ark.cn-beijing.volces.com/api/v3',
      'doubao-seed-2-0-pro-260215',
      priced: true,
    );
    llm(
      'Kimi accepts the usage option',
      'KIMI_API_KEY',
      'https://api.moonshot.cn/v1',
      'kimi-k2.6',
    );
    llm(
      'OpenAI accepts the usage option',
      'OPENAI_API_KEY',
      'https://api.openai.com/v1',
      'gpt-4.1-mini',
      priced: true,
    );
    llm(
      'Gemini reports usage and is priced',
      'GEMINI_API_KEY',
      'https://generativelanguage.googleapis.com/v1beta/openai',
      'gemini-3.5-flash-lite',
      priced: true,
    );
    llm(
      'MiniMax reports usage when asked and is priced',
      'MINIMAX_API_KEY',
      'https://api.minimax.cn/v1',
      'MiniMax-M3.1-Flash',
      priced: true,
    );
    llm(
      'Zhipu glm-4.5 is priced from OpenRouter',
      'GLM_API_KEY',
      'https://open.bigmodel.cn/api/paas/v4',
      'glm-4.5',
      reported: false,
    );
    // Not asked for usage: the reply must work exactly as before.
    llm(
      'Zhipu is left as it was',
      'GLM_API_KEY',
      'https://open.bigmodel.cn/api/paas/v4',
      'glm-4.5-air',
      reported: false,
    );
  });

  group('speech', () {
    // Synthesizes a sentence, then recognizes it (resampled to 16 kHz);
    // both calls must be recorded and priced.
    void roundTrip(String name, String env, SpeechProvider provider) {
      final key = _key(env);
      test(
        name,
        () async {
          final config = const VoiceConfiguration().copyWith(
            pipeline: VoicePipeline.cascaded,
            asrProvider: provider,
            asr: VoiceConfiguration.speechDefaults(
              provider,
              asr: true,
            ).copyWith(key: key),
            ttsProvider: provider,
            tts: VoiceConfiguration.speechDefaults(
              provider,
              asr: false,
            ).copyWith(key: key),
          );
          final audio = BytesBuilder();
          var rate = 0;
          await for (final chunk in createVoiceTts(
            config,
          ).synthesize('今天天气很好，我们去公园散步吧。', CascadeCancellation())) {
            audio.add(chunk.pcm);
            rate = chunk.sampleRate;
          }
          final tts = await last();
          // ignore: avoid_print
          print('LIVE ${describe(tts)}');
          expect(audio.length, greaterThan(0));
          expect(tts.service, UsageService.tts);
          expect(tts.characters, 16);
          expect(priceUsage(tts), isNotNull);

          final bytes = audio.takeBytes();
          final pcm = bytes.buffer.asInt16List(
            bytes.offsetInBytes,
            bytes.lengthInBytes ~/ 2,
          );
          final out = Int16List((pcm.length * 16000 / rate).floor());
          for (var i = 0; i < out.length; i++) {
            out[i] = pcm[(i * rate / 16000).floor()];
          }
          final words = await createVoiceAsr(config)
              .transcribe(out.buffer.asUint8List(), CascadeCancellation())
              .map((t) => t.text)
              .toList();
          final asr = await last();
          // ignore: avoid_print
          print('LIVE ${describe(asr)} transcripts=${words.length}');
          expect(words, isNotEmpty);
          expect(asr.service, UsageService.asr);
          expect(asr.audioMs, closeTo(out.length / 16, 2));
          expect(priceUsage(asr), isNotNull);
        },
        skip: key == null ? '$env not set' : false,
        timeout: const Timeout(Duration(minutes: 2)),
      );
    }

    roundTrip(
      'Doubao synthesis and recognition are measured',
      'DOUBAO_BIGMODEL_API_KEY',
      SpeechProvider.volcengine,
    );
    roundTrip(
      'SiliconFlow speech is priced by bytes and free recognition',
      'SILICONFLOW_API_KEY',
      SpeechProvider.siliconFlow,
    );
    roundTrip(
      'OpenAI speech is priced',
      'OPENAI_API_KEY',
      SpeechProvider.openaiCompatible,
    );
    roundTrip('Zhipu speech is priced', 'GLM_API_KEY', SpeechProvider.zhipu);
  });
}
