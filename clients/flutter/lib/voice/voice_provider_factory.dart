import 'voice_provider.dart';
import 'voice_settings.dart';
import 'providers/qwen_realtime_voice_provider.dart';
import 'providers/gemini_live_voice_provider.dart';
import 'cascaded/cascaded_voice_provider.dart';
import 'cascaded/speech_adapters.dart';
import 'cascaded/model_llm.dart';
import 'cascaded/volc_speech.dart';
import 'cascaded/ark_llm.dart';
import '../usage/usage_ledger.dart';
import '../usage/usage_meter.dart';
import '../agent_core/model_client.dart';
import '../local_models/local_model_client.dart';
import '../local_models/local_runtime.dart';
import 'dart:async';
import 'dart:typed_data';
import 'package:nova_local_ai/nova_local_ai.dart'
    show SileroVad, kokoroEnglishSpeakerId;
import '../local_models/local_speech.dart';

/// [language] is the app's (`zh` or `en`); it picks the offline voice's default speaker.
VoiceProvider createVoiceProvider(
  VoiceConfiguration config, {
  String language = 'zh',
}) {
  config.validate();
  if (config.pipeline == VoicePipeline.integrated) {
    final c = config.integrated;
    if (config.integratedProfile == IntegratedVoiceService.gemini) {
      return GeminiLiveVoiceProvider(
        endpoint: c.endpoint,
        model: c.model,
        apiKey: c.key,
        voice: c.voice,
      );
    }
    return QwenRealtimeVoiceProvider(
      endpoint: c.endpoint,
      model: c.model,
      apiKey: c.key,
      voice: c.voice,
      profile: switch (config.integratedProfile) {
        IntegratedVoiceService.qwen => IntegratedVoiceProfile.qwen,
        IntegratedVoiceService.stepfun => IntegratedVoiceProfile.stepfun,
        IntegratedVoiceService.openai => IntegratedVoiceProfile.openai,
        IntegratedVoiceService.gemini => throw StateError('unreachable'),
      },
    );
  }
  return CascadedVoiceProvider(
    asr: createVoiceAsr(config),
    llm: switch (config.fastLlmProtocol) {
      FastLlmProtocol.chatCompletions || FastLlmProtocol.responses =>
        ChatCompletionsCascadeLlm(configuration: config.fastLlmConfiguration),
      FastLlmProtocol.arkResponses => ArkResponsesCascadeLlm(
        configuration: config.fastLlmConfiguration,
      ),
      // On the phone: short spoken replies, no tools (none reach the engine).
      FastLlmProtocol.local => ChatCompletionsCascadeLlm(
        configuration: config.fastLlmConfiguration,
        clientFactory: LocalModelClient.wrap(
          () => ModelClient(
            maxOutputBytes: 32000,
            maxDuration: const Duration(minutes: 2),
            disableThinking: true,
          ),
          spoken: true,
          uiLanguage: () => language == 'zh' ? 'zh' : 'en',
        ),
      ),
    },
    tts: createVoiceTts(config, language: language),
    // On-device synthesis runs near real time: buffer enough to play through.
    paceSpeech: config.ttsProvider == SpeechProvider.local,
    // A voice model, not loudness, decides when someone speaks.
    endpointing: VadEndpointing(_SileroActivity.open()),
    // The on-device model runs only in front: behind Picture in Picture a turn waits for it.
    foregrounded: config.localFastLlm
        ? () => LocalRuntime.instance.foregrounded
        : null,
    inBackground: config.localFastLlm
        ? () => LocalRuntime.instance.inBackground
        : null,
  );
}

class _SileroActivity implements VoiceActivity {
  _SileroActivity(this._vad);
  static Future<VoiceActivity> open() async =>
      // A short minimum silence keeps the model's answer close to the voice itself; the pause
      // that ends a turn is timed by VadEndpointing, so quiet never counts as voice.
      _SileroActivity(
        await SileroVad.open(minSilence: const Duration(milliseconds: 160)),
      );
  final SileroVad _vad;
  @override
  bool accept(Float32List window) => _vad.accept(window);
  @override
  void reset() => _vad.reset();
  @override
  void dispose() => _vad.free();
}

/// Starts loading the on-device voice model as a call connects, so the first
/// reply does not also wait for the weights. Failures surface on that reply.
void prewarmVoiceModel(
  VoiceConfiguration config, {
  LocalRuntime? runtime,
  String language = 'zh',
}) {
  if (config.pipeline != VoicePipeline.cascaded) return;
  if (config.localFastLlm) {
    unawaited(
      (runtime ?? LocalRuntime.instance)
          .ensureLlm(config.fastLlm.model)
          .then((_) {}, onError: (Object _) {}),
    );
  }
  if (config.ttsProvider == SpeechProvider.local) {
    // The voice loads on its first sentence; saying one now keeps that off the first reply.
    unawaited(
      LocalTts(
            model: config.tts.model,
            voice: localTtsVoice(config.tts.voice, language),
            runtime: runtime,
          )
          .synthesize(language == 'zh' ? '好。' : 'OK.', CascadeCancellation())
          .drain<void>()
          .catchError((Object _) {}),
    );
  }
}

/// The offline voice's speaker: the one chosen in settings, else an English
/// speaker when the app speaks English. Empty keeps the engine's (Mandarin) default.
String localTtsVoice(String voice, String language) =>
    voice.isEmpty && language != 'zh' ? '$kokoroEnglishSpeakerId' : voice;

/// [feature] names the calls in the usage ledger.
CascadeTts createVoiceTts(
  VoiceConfiguration config, {
  String language = 'zh',
  UsageFeature feature = UsageFeature.call,
}) {
  final tts = _createVoiceTts(config, language: language);
  try {
    final t = config.tts;
    final metered = speechProvider(config.ttsProvider, t.endpoint);
    if (metered == null) return tts;
    return MeteredTts(
      tts,
      provider: metered.$1,
      billing: metered.$2,
      host: usageHost(t.endpoint),
      model: config.ttsProvider == SpeechProvider.volcengine
          ? t.resourceId
          : t.model,
      feature: feature,
    );
  } catch (_) {
    return tts;
  }
}

CascadeTts _createVoiceTts(
  VoiceConfiguration config, {
  String language = 'zh',
}) {
  config.validateTts();
  final t = config.tts;
  return switch (config.ttsProvider) {
    SpeechProvider.groq || SpeechProvider.mistral =>
      throw const FormatException('Selected preset supports ASR only'),
    SpeechProvider.stepfun ||
    SpeechProvider.together ||
    SpeechProvider.togetherKokoro ||
    SpeechProvider.openRouter ||
    SpeechProvider.zhipu ||
    SpeechProvider.openaiCompatible ||
    SpeechProvider.siliconFlow => OpenAiCompatibleTts(
      endpoint: t.endpoint,
      model: t.model,
      apiKey: t.key,
      voice: t.voice,
      requestSampleRate: config.ttsProvider == SpeechProvider.siliconFlow,
    ),
    SpeechProvider.gemini => GeminiBatchTts(
      endpoint: t.endpoint,
      model: t.model,
      apiKey: t.key,
      voice: t.voice,
    ),
    SpeechProvider.selfHosted => SelfHostedPcmTts(
      endpoint: t.endpoint,
      apiKey: t.key,
      instruction: t.voice,
    ),
    SpeechProvider.volcengine => VolcTts(
      endpoint: t.endpoint,
      apiKey: t.key,
      resourceId: t.resourceId,
      voice: t.voice,
    ),
    SpeechProvider.local => LocalTts(
      model: t.model,
      voice: localTtsVoice(t.voice, language),
    ),
    SpeechProvider.elevenLabs => ElevenLabsTts(
      endpoint: t.endpoint,
      model: t.model,
      apiKey: t.key,
      voice: t.voice,
    ),
  };
}

/// Cheap, offline check that [config] describes a usable speech service.
bool voiceTtsAvailable(VoiceConfiguration? config) {
  if (config == null) return false;
  try {
    createVoiceTts(config);
    return true;
  } catch (_) {
    return false;
  }
}

/// [dictation] is a finished recording transcribed at once (hold to talk):
/// Doubao then uses its more accurate flash model, with streaming as fallback.
CascadeAsr createVoiceAsr(VoiceConfiguration config, {bool dictation = false}) {
  final asr = _createVoiceAsr(config, dictation: dictation);
  try {
    final a = config.asr;
    final metered = speechProvider(config.asrProvider, a.endpoint);
    if (metered == null) return asr;
    return MeteredAsr(
      asr,
      provider: metered.$1,
      billing: metered.$2,
      host: usageHost(a.endpoint),
      model: asr is VolcFlashAsr
          ? VolcFlashAsr.resourceId
          : config.asrProvider == SpeechProvider.volcengine
          ? a.resourceId
          : a.model,
      feature: dictation ? UsageFeature.dictation : UsageFeature.call,
    );
  } catch (_) {
    return asr;
  }
}

/// The adapter inside [speech], without its usage metering.
Object unmetered(Object speech) => switch (speech) {
  MeteredAsr(:final inner) => inner,
  MeteredTts(:final inner) => inner,
  _ => speech,
};

CascadeAsr _createVoiceAsr(
  VoiceConfiguration config, {
  bool dictation = false,
}) {
  config.validateAsr();
  final a = config.asr;
  if (dictation &&
      config.asrProvider == SpeechProvider.volcengine &&
      Uri.tryParse(a.endpoint)?.host == 'openspeech.bytedance.com') {
    return VolcFlashAsr(
      apiKey: a.key,
      fallback: VolcAsr(
        endpoint: a.endpoint,
        apiKey: a.key,
        resourceId: a.resourceId,
      ),
    );
  }
  return switch (config.asrProvider) {
    SpeechProvider.zhipu ||
    SpeechProvider.stepfun ||
    SpeechProvider.together ||
    SpeechProvider.togetherKokoro ||
    SpeechProvider.mistral ||
    SpeechProvider.groq ||
    SpeechProvider.openRouter ||
    SpeechProvider.openaiCompatible ||
    SpeechProvider.siliconFlow => OpenAiCompatibleAsr(
      endpoint: a.endpoint,
      model: a.model,
      apiKey: a.key,
      sendResponseFormat:
          config.asrProvider != SpeechProvider.mistral &&
          config.asrProvider != SpeechProvider.zhipu,
    ),
    SpeechProvider.gemini => GeminiBatchAsr(
      endpoint: a.endpoint,
      model: a.model,
      apiKey: a.key,
    ),
    SpeechProvider.selfHosted => SelfHostedWsAsr(
      endpoint: a.endpoint,
      apiKey: a.key,
    ),
    SpeechProvider.volcengine => VolcAsr(
      endpoint: a.endpoint,
      apiKey: a.key,
      resourceId: a.resourceId,
    ),
    SpeechProvider.local => LocalAsr(model: a.model),
    SpeechProvider.elevenLabs => throw const FormatException(
      'Selected preset supports TTS only',
    ),
  };
}
