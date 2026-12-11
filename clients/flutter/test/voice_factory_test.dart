import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_client.dart';
import 'package:nova_mobile/local_models/local_speech.dart';
import 'package:nova_mobile/voice/voice_provider_factory.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:nova_mobile/voice/cascaded/cascaded_voice_provider.dart';
import 'package:nova_mobile/voice/cascaded/volc_speech.dart';
import 'package:nova_mobile/voice/cascaded/ark_llm.dart';
import 'package:nova_mobile/voice/cascaded/speech_adapters.dart';
import 'package:nova_mobile/voice/cascaded/model_llm.dart';
import 'package:nova_mobile/voice/providers/gemini_live_voice_provider.dart';
import 'package:nova_mobile/voice/providers/qwen_realtime_voice_provider.dart';

void main() {
  test(
    'every configured integrated profile reaches its actual provider family',
    () async {
      for (final profile in IntegratedVoiceService.values) {
        final config = VoiceConfiguration(
          integratedProfile: profile,
          integrated: VoiceConfiguration.integratedDefaults(
            profile,
          ).copyWith(key: 'fixture-key'),
        );
        final provider = createVoiceProvider(config);
        if (profile == IntegratedVoiceService.gemini) {
          expect(provider, isA<GeminiLiveVoiceProvider>());
          expect(provider.capabilities.voiceTools, false);
        } else {
          expect(provider, isA<QwenRealtimeVoiceProvider>());
        }
        await provider.close();
      }
    },
  );
  test(
    'Volc binary and Ark Responses selections cannot silently fall through to generic adapters',
    () async {
      final provider =
          createVoiceProvider(
                const VoiceConfiguration(
                  pipeline: VoicePipeline.cascaded,
                  asrProvider: SpeechProvider.volcengine,
                  asr: VoiceServiceConfiguration(
                    endpoint: 'wss://example.com/asr',
                    key: 'fixture-key',
                    resourceId: 'asr-resource',
                  ),
                  ttsProvider: SpeechProvider.volcengine,
                  tts: VoiceServiceConfiguration(
                    endpoint: 'wss://example.com/tts',
                    key: 'fixture-key',
                    resourceId: 'tts-resource',
                    voice: 'public-test-voice',
                  ),
                  fastLlmProtocol: FastLlmProtocol.arkResponses,
                  fastLlm: VoiceServiceConfiguration(
                    endpoint: 'https://example.com/responses',
                    model: 'fixture-model',
                    key: 'fixture-key',
                  ),
                ),
              )
              as CascadedVoiceProvider;
      expect(unmetered(provider.asr), isA<VolcAsr>());
      expect(unmetered(provider.tts), isA<VolcTts>());
      expect(provider.llm, isA<ArkResponsesCascadeLlm>());
      await provider.close();
    },
  );
  test(
    'generic direct speech remains separate from compatible chat LLM',
    () async {
      final provider =
          createVoiceProvider(
                const VoiceConfiguration(
                  pipeline: VoicePipeline.cascaded,
                  asrProvider: SpeechProvider.selfHosted,
                  asr: VoiceServiceConfiguration(
                    endpoint: 'wss://example.com/asr',
                  ),
                  ttsProvider: SpeechProvider.selfHosted,
                  tts: VoiceServiceConfiguration(
                    endpoint: 'https://example.com/tts',
                  ),
                  fastLlm: VoiceServiceConfiguration(
                    endpoint: 'https://example.com/chat/completions',
                    model: 'fixture-model',
                    key: 'fixture-key',
                  ),
                ),
              )
              as CascadedVoiceProvider;
      expect(unmetered(provider.asr), isA<SelfHostedWsAsr>());
      expect(unmetered(provider.tts), isA<SelfHostedPcmTts>());
      expect(provider.llm, isA<ChatCompletionsCascadeLlm>());
      await provider.close();
    },
  );
  test('a fully on-device call thinks with the local model client', () async {
    final provider =
        createVoiceProvider(
              const VoiceConfiguration(
                pipeline: VoicePipeline.cascaded,
                asrProvider: SpeechProvider.local,
                asr: VoiceServiceConfiguration(model: iosDefaultAsrId),
                ttsProvider: SpeechProvider.local,
                tts: VoiceServiceConfiguration(model: iosDefaultTtsId),
                fastLlmProtocol: FastLlmProtocol.local,
                fastLlm: VoiceConfiguration.localFastLlmService,
              ),
            )
            as CascadedVoiceProvider;
    expect(provider.asr, isA<LocalAsr>());
    expect(provider.tts, isA<LocalTts>());
    final llm = provider.llm as ChatCompletionsCascadeLlm;
    expect(llm.configuration.isLocal, isTrue);
    final client = llm.clientFactory();
    expect(client, isA<LocalModelClient>());
    expect((client as LocalModelClient).spoken, isTrue);
    expect(client.disableThinking, isTrue);
    await provider.close();
  });

  test('Doubao dictation uses the flash model on the official host only', () {
    VoiceConfiguration volc(String endpoint) => VoiceConfiguration(
      asrProvider: SpeechProvider.volcengine,
      asr: VoiceServiceConfiguration(
        endpoint: endpoint,
        key: 'fixture-key',
        resourceId: 'volc.seedasr.sauc.duration',
      ),
    );
    const official = 'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel';
    final flash = createVoiceAsr(volc(official), dictation: true);
    expect(unmetered(flash), isA<VolcFlashAsr>());
    expect((unmetered(flash) as VolcFlashAsr).fallback, isA<VolcAsr>());
    expect(unmetered(createVoiceAsr(volc(official))), isA<VolcAsr>());
    expect(
      unmetered(
        createVoiceAsr(volc('wss://proxy.example/asr'), dictation: true),
      ),
      isA<VolcAsr>(),
    );
  });

  test('recognition defaults follow the app language', () {
    expect(VoiceConfiguration.recommendedAsr('zh'), SpeechProvider.volcengine);
    expect(VoiceConfiguration.recommendedAsr('en'), SpeechProvider.gemini);
    final zh = VoiceConfiguration.defaults('zh');
    expect(zh.asrProvider, SpeechProvider.volcengine);
    expect(zh.asr.endpoint, VoiceConfiguration.volcengineAsrEndpoint);
    expect(zh.asr.resourceId, 'volc.seedasr.sauc.duration');
    // Only recognition differs; speech output keeps its default.
    expect(zh.ttsProvider, const VoiceConfiguration().ttsProvider);
    expect(
      VoiceConfiguration.defaults('en').asrProvider,
      SpeechProvider.gemini,
    );
  });
}
