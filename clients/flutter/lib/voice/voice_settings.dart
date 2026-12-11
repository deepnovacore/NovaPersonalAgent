import 'dart:async';
import '../space/space_storage.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show PlatformDispatcher, ValueNotifier;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../agent_core/model_client.dart';
import '../agent_core/model_presets.dart';
import '../agent_core/model_settings.dart';
import '../agent_core/provider_credentials.dart';
import '../local_models/local_model_catalog.dart';
import '../local_models/local_runtime.dart';
import '../ui/appearance.dart' show NovaAppearance;

enum VoicePipeline { integrated, cascaded }

enum IntegratedVoiceService { qwen, stepfun, openai, gemini }

enum SpeechProvider {
  gemini,
  selfHosted,
  volcengine,
  openaiCompatible,
  siliconFlow,
  groq,
  openRouter,
  zhipu,
  stepfun,
  together,
  togetherKokoro,
  mistral,

  /// On-device sherpa-onnx: no endpoint or key; `model` is the catalog id and a TTS `voice`, if
  /// any, is the speaker id.
  local,

  /// Text-to-speech only; never offered for speech recognition.
  elevenLabs,
}

enum FastLlmProtocol {
  chatCompletions,
  arkResponses,
  responses,

  /// The on-device model answers in calls: `fastLlm.model` is its catalog id,
  /// with no endpoint or key.
  local,
}

/// Official realtime endpoints and built-in model/voice catalog for the
/// integrated (realtime) voice service. The phone app only connects to these
/// official endpoints, so historical custom endpoints are replaced on load and
/// the settings sheet never exposes an endpoint field. Keys remain user supplied
/// and are stored in the device secure storage.
class IntegratedVoiceCatalog {
  const IntegratedVoiceCatalog._();

  static const qwenEndpoint = 'wss://dashscope.aliyuncs.com/api-ws/v1/realtime';
  static const stepfunEndpoint = 'wss://api.stepfun.com/v1/realtime';
  static const openaiEndpoint = 'wss://api.openai.com/v1/realtime';
  static const geminiEndpoint =
      'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent';

  static const qwenDefaultModel = 'qwen-audio-3.0-realtime-plus';
  static const qwenDefaultVoice = 'longanqian';
  static const qwenV31Model = 'qwen-audio-3.1-realtime-plus';
  static const qwenV31Voice = 'longanqian_v3.1';
  static const qwenOmniVoice = 'Ethan';
  static const stepfunDefaultModel = 'stepaudio-3-realtime-preview';
  static const stepfunDefaultVoice = 'default';
  static const openaiDefaultModel = 'gpt-realtime-2.1-mini';
  static const openaiDefaultVoice = 'marin';
  static const geminiDefaultModel = 'gemini-3.8-live';
  static const geminiDefaultVoice = 'Kore';

  static const _qwenModels = <String>[
    qwenV31Model,
    qwenDefaultModel,
    'qwen-audio-3.0-realtime-flash',
    'qwen3.5-omni-flash-realtime',
    'qwen3.5-omni-plus-realtime',
  ];
  static const _qwenStandardVoices = <String>[
    qwenDefaultVoice,
    'longanlingxin',
    'longanlingxi',
    'longanxiaoxin',
    'longanlufeng',
  ];
  static const _stepfunModels = <String>[stepfunDefaultModel];
  static const _stepfunVoices = <String>[stepfunDefaultVoice];
  static const _openaiModels = <String>[openaiDefaultModel, 'gpt-realtime-2.1'];
  static const _openaiVoices = <String>[
    openaiDefaultVoice,
    'cedar',
    'alloy',
    'coral',
  ];
  static const _geminiModels = <String>[geminiDefaultModel];
  static const _geminiVoices = <String>[
    geminiDefaultVoice,
    'Puck',
    'Aoede',
    'Charon',
    'Fenrir',
  ];

  static String officialEndpoint(IntegratedVoiceService provider) =>
      switch (provider) {
        IntegratedVoiceService.qwen => qwenEndpoint,
        IntegratedVoiceService.stepfun => stepfunEndpoint,
        IntegratedVoiceService.openai => openaiEndpoint,
        IntegratedVoiceService.gemini => geminiEndpoint,
      };

  static List<String> models(IntegratedVoiceService provider) =>
      switch (provider) {
        IntegratedVoiceService.qwen => _qwenModels,
        IntegratedVoiceService.stepfun => _stepfunModels,
        IntegratedVoiceService.openai => _openaiModels,
        IntegratedVoiceService.gemini => _geminiModels,
      };

  /// The default model is a product decision per provider, not the first entry
  /// of the dropdown catalog (newest Qwen models are listed first).
  static String defaultModel(IntegratedVoiceService provider) =>
      switch (provider) {
        IntegratedVoiceService.qwen => qwenDefaultModel,
        IntegratedVoiceService.stepfun => stepfunDefaultModel,
        IntegratedVoiceService.openai => openaiDefaultModel,
        IntegratedVoiceService.gemini => geminiDefaultModel,
      };

  /// Model-specific voices. Unknown saved models keep the general Qwen voice
  /// list so historical values remain selectable.
  static List<String> voices(IntegratedVoiceService provider, String model) =>
      switch (provider) {
        IntegratedVoiceService.qwen =>
          model == qwenV31Model
              ? const [qwenV31Voice]
              : model.startsWith('qwen3.5-omni-')
              ? const [qwenOmniVoice]
              : _qwenStandardVoices,
        IntegratedVoiceService.stepfun => _stepfunVoices,
        IntegratedVoiceService.openai => _openaiVoices,
        IntegratedVoiceService.gemini => _geminiVoices,
      };

  static String defaultVoice(IntegratedVoiceService provider, String model) =>
      switch (provider) {
        IntegratedVoiceService.qwen =>
          model == qwenV31Model
              ? qwenV31Voice
              : model.startsWith('qwen3.5-omni-')
              ? qwenOmniVoice
              : qwenDefaultVoice,
        IntegratedVoiceService.stepfun => stepfunDefaultVoice,
        IntegratedVoiceService.openai => openaiDefaultVoice,
        IntegratedVoiceService.gemini => geminiDefaultVoice,
      };
}

/// Official ElevenLabs text-to-speech defaults.
class ElevenLabsCatalog {
  const ElevenLabsCatalog._();

  static const endpoint = ProviderCredentials.elevenLabsEndpoint;
  static const defaultModel = 'eleven_flash_v2_5';

  /// Infinity voices (id, Chinese label, English label), available to every
  /// account; the older default voices are missing from accounts made since
  /// March 2026 and retire on 2026-12-31. Verified live with a
  /// Text-to-Speech-only key on 2026-11-27; the live acceptance test
  /// synthesizes with every id here. Any other voice id stays editable.
  static const voices = [
    ('OZ0L6eISlOejga3XjDFt', 'Talia · 女声 · 温柔', 'Talia · female, warm'),
    ('6WwXjDDEMyNmFG95zycZ', 'Eldrin · 男声 · 沉稳', 'Eldrin · male, baritone'),
    ('BFd5oBc2DDna33pSi4Gf', 'Alicia · 女声 · 播报', 'Alicia · female, anchor'),
    ('ktkP7Nsj67dw2zcplQYt', 'Lawrence · 男声 · 明亮', 'Lawrence · male, bright'),
    ('WQP7cQUF5aAS6Axh5yaa', 'Elara · 女声 · 清晰', 'Elara · female, crisp'),
    ('jSuBIjxMKhqIfb0wCK1F', 'Baxter · 男声 · 轻松', 'Baxter · male, calm'),
  ];
  static String get defaultVoice => voices.first.$1;

  /// Voice ids are URL path segments; only these are accepted.
  static bool isValidVoiceId(String id) =>
      RegExp(r'^[A-Za-z0-9]{1,64}$').hasMatch(id);
}

/// Drafts may have empty credentials. Validate the selected pipeline before use.
class VoiceServiceConfiguration {
  const VoiceServiceConfiguration({
    this.endpoint = '',
    this.model = '',
    this.key = '',
    this.voice = '',
    this.resourceId = '',
    this.credentialId,
    this.auth = CredentialAuth.bearer,
  });
  final String endpoint, model, key, voice, resourceId;
  final String? credentialId;

  /// How [key] is sent, from the credential it was resolved from; never
  /// stored, since the credential records it.
  final CredentialAuth auth;

  VoiceServiceConfiguration copyWith({
    String? endpoint,
    String? model,
    String? key,
    String? voice,
    String? resourceId,
    String? credentialId,
    CredentialAuth? auth,
  }) => VoiceServiceConfiguration(
    endpoint: endpoint ?? this.endpoint,
    model: model ?? this.model,
    key: key ?? this.key,
    voice: voice ?? this.voice,
    resourceId: resourceId ?? this.resourceId,
    credentialId:
        credentialId ??
        (endpoint == null || endpoint.trim() == this.endpoint.trim()
            ? this.credentialId
            : null),
    // A typed key is a pasted key; otherwise the resolved credential decides.
    auth: auth ?? (key != null ? CredentialAuth.bearer : this.auth),
  );

  Map<String, dynamic> toJson() => {
    'endpoint': endpoint,
    'model': model,
    'key': key,
    'voice': voice,
    'resourceId': resourceId,
    if (credentialId != null) 'credentialId': credentialId,
  };
  factory VoiceServiceConfiguration.fromJson(Map<String, dynamic> value) =>
      VoiceServiceConfiguration(
        endpoint: value['endpoint'] as String,
        model: value['model'] as String,
        key: value['key'] as String? ?? '',
        voice: value['voice'] as String,
        resourceId: value['resourceId'] as String? ?? '',
        credentialId: value['credentialId'] as String?,
      );

  void validateLocal() {
    if (endpoint.isNotEmpty ||
        key.isNotEmpty ||
        resourceId.isNotEmpty ||
        model.trim().isEmpty ||
        model.length > 200 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch('$model$voice') ||
        (voice.isNotEmpty && int.tryParse(voice) == null)) {
      throw const AgentFailure('invalid_voice_settings');
    }
  }

  void validate({
    required bool websocket,
    bool requireKey = true,
    bool requireModel = true,
    bool requireVoice = false,
    bool requireResourceId = false,
  }) {
    final uri = Uri.tryParse(endpoint);
    final host = uri?.host.replaceAll('[', '').replaceAll(']', '');
    final loopback =
        host == 'localhost' ||
        (host != null && InternetAddress.tryParse(host)?.isLoopback == true);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        endpoint.length > 4096 ||
        RegExp(r'\s').hasMatch(endpoint) ||
        !(uri.scheme == (websocket ? 'wss' : 'https') ||
            (loopback && uri.scheme == (websocket ? 'ws' : 'http'))) ||
        (requireModel && model.trim().isEmpty) ||
        model.length > 200 ||
        (requireKey && key.trim().isEmpty) ||
        key.length > 8192 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch('$model$key$voice$resourceId') ||
        (requireVoice && voice.trim().isEmpty) ||
        voice.length > 200 ||
        resourceId.length > 256 ||
        (requireResourceId && resourceId.trim().isEmpty)) {
      throw const AgentFailure('invalid_voice_settings');
    }
  }
}

class VoiceConfiguration {
  const VoiceConfiguration({
    this.recordingCompatible = false,
    this.pipeline = VoicePipeline.integrated,
    this.integratedProfile = IntegratedVoiceService.qwen,
    this.integrated = const VoiceServiceConfiguration(
      endpoint: IntegratedVoiceCatalog.qwenEndpoint,
      model: IntegratedVoiceCatalog.qwenDefaultModel,
      voice: IntegratedVoiceCatalog.qwenDefaultVoice,
    ),
    this.asrProvider = SpeechProvider.gemini,
    this.asr = const VoiceServiceConfiguration(
      endpoint: 'https://generativelanguage.googleapis.com/v1beta',
      model: 'gemini-3.5-flash',
    ),
    this.ttsProvider = SpeechProvider.gemini,
    this.tts = const VoiceServiceConfiguration(
      endpoint: 'https://generativelanguage.googleapis.com/v1beta',
      model: 'gemini-3.8-flash-tts',
      voice: 'Kore',
    ),
    this.fastLlm = const VoiceServiceConfiguration(),
    this.fastLlmProtocol = FastLlmProtocol.chatCompletions,
  });
  final bool recordingCompatible;
  final VoicePipeline pipeline;
  final FastLlmProtocol fastLlmProtocol;
  final IntegratedVoiceService integratedProfile;
  final SpeechProvider asrProvider, ttsProvider;
  final VoiceServiceConfiguration integrated, asr, tts, fastLlm;

  /// The recognition service recommended (and set up by default) for the
  /// app's [language]: Doubao recognises Chinese best, Gemini English.
  static SpeechProvider recommendedAsr(String language) =>
      language == 'zh' ? SpeechProvider.volcengine : SpeechProvider.gemini;

  /// A fresh configuration for [language]; only recognition differs.
  static VoiceConfiguration defaults(String language) {
    final provider = recommendedAsr(language);
    return provider == SpeechProvider.gemini
        ? const VoiceConfiguration()
        : const VoiceConfiguration().copyWith(
            asrProvider: provider,
            asr: speechDefaults(provider, asr: true),
          );
  }

  // Public service defaults mirror runtime/src/config/config.ts. No private
  // service, preset or credential is bundled with the phone application.
  static VoiceServiceConfiguration integratedDefaults(
    IntegratedVoiceService p,
  ) {
    final model = IntegratedVoiceCatalog.defaultModel(p);
    return VoiceServiceConfiguration(
      endpoint: IntegratedVoiceCatalog.officialEndpoint(p),
      model: model,
      voice: IntegratedVoiceCatalog.defaultVoice(p, model),
    );
  }

  static VoiceServiceConfiguration speechDefaults(
    SpeechProvider provider, {
    required bool asr,
  }) => switch (provider) {
    SpeechProvider.groq => const VoiceServiceConfiguration(
      endpoint: 'https://api.groq.com/openai/v1',
      model: 'whisper-large-v3-turbo',
    ),
    SpeechProvider.openRouter => VoiceServiceConfiguration(
      endpoint: 'https://openrouter.ai/api/v1',
      model: asr
          ? 'openai/whisper-large-v3'
          : 'openai/gpt-4o-mini-tts-2025-12-15',
      voice: asr ? '' : 'alloy',
    ),
    SpeechProvider.stepfun => VoiceServiceConfiguration(
      endpoint: 'https://api.stepfun.com/v1',
      model: asr ? 'stepaudio-2.5-asr' : 'stepaudio-3-tts',
      voice: asr ? '' : 'cixingnansheng',
    ),
    SpeechProvider.together ||
    SpeechProvider.togetherKokoro => VoiceServiceConfiguration(
      endpoint: 'https://api.together.ai/v1',
      model: asr
          ? 'openai/whisper-large-v3'
          : provider == SpeechProvider.togetherKokoro
          ? 'hexgrad/Kokoro-82M'
          : 'canopylabs/orpheus-3b-0.1-ft',
      voice: asr
          ? ''
          : provider == SpeechProvider.togetherKokoro
          ? 'af_alloy'
          : 'tara',
    ),
    SpeechProvider.mistral => const VoiceServiceConfiguration(
      endpoint: 'https://api.mistral.ai/v1',
      model: 'voxtral-mini-latest',
    ),
    SpeechProvider.zhipu => VoiceServiceConfiguration(
      endpoint: 'https://open.bigmodel.cn/api/paas/v4',
      model: asr ? 'glm-asr-2512' : 'glm-tts',
      voice: asr ? '' : 'tongtong',
    ),
    SpeechProvider.openaiCompatible => VoiceServiceConfiguration(
      endpoint: 'https://api.openai.com/v1',
      model: asr ? 'whisper-1' : 'tts-1',
      voice: asr ? '' : 'alloy',
    ),
    SpeechProvider.siliconFlow => VoiceServiceConfiguration(
      endpoint: 'https://api.siliconflow.cn/v1',
      model: asr
          ? 'FunAudioLLM/SenseVoiceSmall'
          : 'FunAudioLLM/CosyVoice2-0.5B',
      voice: asr ? '' : 'FunAudioLLM/CosyVoice2-0.5B:alex',
    ),
    SpeechProvider.gemini =>
      asr ? const VoiceConfiguration().asr : const VoiceConfiguration().tts,
    // Doubao big-model speech: one key for recognition and synthesis.
    SpeechProvider.volcengine =>
      asr
          ? const VoiceServiceConfiguration(
              endpoint: volcengineAsrEndpoint,
              resourceId: 'volc.seedasr.sauc.duration',
            )
          : const VoiceServiceConfiguration(
              endpoint: volcengineTtsEndpoint,
              resourceId: 'seed-tts-2.0',
              voice: 'zh_female_vv_uranus_bigtts',
            ),
    SpeechProvider.local => VoiceServiceConfiguration(
      model: asr ? iosDefaultAsrId : iosDefaultTtsId,
    ),
    SpeechProvider.elevenLabs when !asr => VoiceServiceConfiguration(
      endpoint: ElevenLabsCatalog.endpoint,
      model: ElevenLabsCatalog.defaultModel,
      voice: ElevenLabsCatalog.defaultVoice,
    ),
    _ => const VoiceServiceConfiguration(),
  };

  /// Stock synthesis resources: Doubao 2.0 (`*_uranus_*` voices) and 1.0.
  static const volcengineTtsResources = {'seed-tts-2.0', 'seed-tts-1.0'};

  /// The stock resource a Doubao voice id needs, by its generation suffix
  /// (the same rule as the runtime): 2.0 for `*_uranus_bigtts` and
  /// `saturn_*`, 1.0 for `*_mars_bigtts` and `*_moon_bigtts`, otherwise null
  /// (cloned or unknown voices keep their configured resource).
  static String? volcengineVoiceResource(String voice) {
    final name = voice.trim();
    if (name.endsWith('_uranus_bigtts') || name.startsWith('saturn_')) {
      return 'seed-tts-2.0';
    }
    if (name.endsWith('_mars_bigtts') || name.endsWith('_moon_bigtts')) {
      return 'seed-tts-1.0';
    }
    return null;
  }

  /// Doubao voices offered on desktop too; any other id stays editable.
  static const volcengineVoices = [
    ('zh_female_vv_uranus_bigtts', 'Vivi 2.0（默认）', 'Vivi 2.0 (default)'),
    ('zh_female_tianmeitaozi_mars_bigtts', '甜美桃子', 'Tianmei Taozi'),
    ('zh_male_wenrouxiaoge_mars_bigtts', '温柔小哥', 'Wenrou Xiaoge'),
    ('en_female_amanda_mars_bigtts', 'Amanda（英语）', 'Amanda (English)'),
    ('en_male_jackson_mars_bigtts', 'Jackson（英语）', 'Jackson (English)'),
  ];

  static const volcengineAsrEndpoint =
      'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel';
  static const volcengineTtsEndpoint =
      'wss://openspeech.bytedance.com/api/v3/tts/bidirection';

  ModelConfiguration get fastLlmConfiguration =>
      fastLlmProtocol == FastLlmProtocol.local
      ? ModelConfiguration(
          endpoint: localModelEndpoint,
          model: fastLlm.model,
          key: '',
          protocol: ModelProtocol.local,
        )
      : ModelConfiguration(
          endpoint: fastLlm.endpoint,
          model: fastLlm.model,
          key: fastLlm.key,
          protocol: fastLlmProtocol == FastLlmProtocol.responses
              ? ModelProtocol.responses
              : ModelProtocol.chatCompletions,
          auth: fastLlm.auth,
        );

  /// Whether calls are answered by the on-device model.
  bool get localFastLlm => fastLlmProtocol == FastLlmProtocol.local;

  /// The record saved for answering on the phone. Its model id only marks the
  /// choice: [VoiceSettings.read] names the model that answers.
  static const localFastLlmService = VoiceServiceConfiguration(
    model: iosLocalLlmId,
  );

  /// An on-device voice model carries nothing but its catalog id.
  void validateFastLlmLocal() {
    if (fastLlm.voice.isNotEmpty) {
      throw const AgentFailure('invalid_voice_settings');
    }
    fastLlm.validateLocal();
  }

  void validateAsr() => asrProvider == SpeechProvider.elevenLabs
      ? throw const AgentFailure('invalid_voice_settings')
      : asrProvider == SpeechProvider.local
      ? asr.validateLocal()
      : asr.validate(
          websocket:
              asrProvider == SpeechProvider.selfHosted ||
              asrProvider == SpeechProvider.volcengine,
          requireKey: asrProvider != SpeechProvider.selfHosted,
          requireResourceId: asrProvider == SpeechProvider.volcengine,
          requireModel:
              asrProvider != SpeechProvider.selfHosted &&
              asrProvider != SpeechProvider.volcengine,
        );

  void validateTts() {
    if (ttsProvider == SpeechProvider.elevenLabs &&
        !ElevenLabsCatalog.isValidVoiceId(tts.voice)) {
      throw const AgentFailure('invalid_voice_settings');
    }
    ttsProvider == SpeechProvider.local
        ? tts.validateLocal()
        : tts.validate(
            websocket: ttsProvider == SpeechProvider.volcengine,
            requireKey: ttsProvider != SpeechProvider.selfHosted,
            requireResourceId: ttsProvider == SpeechProvider.volcengine,
            requireModel:
                ttsProvider != SpeechProvider.selfHosted &&
                ttsProvider != SpeechProvider.volcengine,
            requireVoice: ttsProvider != SpeechProvider.selfHosted,
          );
  }

  void validate() {
    if (pipeline == VoicePipeline.integrated) {
      integrated.validate(
        websocket: true,
        requireVoice: integratedProfile != IntegratedVoiceService.stepfun,
      );
    } else {
      validateAsr();
      validateTts();
      if (localFastLlm) {
        validateFastLlmLocal();
      } else {
        fastLlm.validate(websocket: false);
      }
      fastLlmConfiguration;
    }
  }

  VoiceConfiguration copyWith({
    bool? recordingCompatible,
    VoicePipeline? pipeline,
    FastLlmProtocol? fastLlmProtocol,
    IntegratedVoiceService? integratedProfile,
    VoiceServiceConfiguration? integrated,
    SpeechProvider? asrProvider,
    VoiceServiceConfiguration? asr,
    SpeechProvider? ttsProvider,
    VoiceServiceConfiguration? tts,
    VoiceServiceConfiguration? fastLlm,
  }) => VoiceConfiguration(
    recordingCompatible: recordingCompatible ?? this.recordingCompatible,
    pipeline: pipeline ?? this.pipeline,
    fastLlmProtocol: fastLlmProtocol ?? this.fastLlmProtocol,
    integratedProfile: integratedProfile ?? this.integratedProfile,
    integrated: integrated ?? this.integrated,
    asrProvider: asrProvider ?? this.asrProvider,
    asr: asr ?? this.asr,
    ttsProvider: ttsProvider ?? this.ttsProvider,
    tts: tts ?? this.tts,
    fastLlm: fastLlm ?? this.fastLlm,
  );

  Map<String, dynamic> toJson() => {
    'version': 1,
    'recordingCompatible': recordingCompatible,
    'pipeline': pipeline.name,
    'fastLlmProtocol': fastLlmProtocol.name,
    'integratedProfile': integratedProfile.name,
    'integrated': integrated.toJson(),
    'asrProvider': asrProvider.name,
    'asr': asr.toJson(),
    'ttsProvider': ttsProvider.name,
    'tts': tts.toJson(),
    'fastLlm': fastLlm.toJson(),
  };
  factory VoiceConfiguration.fromJson(Map<String, dynamic> value) {
    if (value['version'] != 1) {
      throw const AgentFailure('invalid_voice_settings');
    }
    return VoiceConfiguration(
      recordingCompatible: value['recordingCompatible'] as bool? ?? false,
      pipeline: VoicePipeline.values.byName(value['pipeline'] as String),
      fastLlmProtocol: FastLlmProtocol.values.byName(
        value['fastLlmProtocol'] as String? ?? 'chatCompletions',
      ),
      integratedProfile: IntegratedVoiceService.values.byName(
        value['integratedProfile'] as String,
      ),
      integrated: VoiceServiceConfiguration.fromJson(
        value['integrated'] as Map<String, dynamic>,
      ),
      asrProvider: SpeechProvider.values.byName(value['asrProvider'] as String),
      asr: VoiceServiceConfiguration.fromJson(
        value['asr'] as Map<String, dynamic>,
      ),
      ttsProvider: SpeechProvider.values.byName(value['ttsProvider'] as String),
      tts: VoiceServiceConfiguration.fromJson(
        value['tts'] as Map<String, dynamic>,
      ),
      fastLlm: VoiceServiceConfiguration.fromJson(
        value['fastLlm'] as Map<String, dynamic>,
      ),
    );
  }
}

enum LocalVoiceAdoptionOutcome {
  /// Recognition and synthesis now run on the phone (and, when that model is
  /// installed and no cloud voice model works, so does the call's thinking).
  adopted,

  /// A cloud voice the user set up works; it was left as it is.
  ownCloud,

  /// Already on the phone, or the settings could not be read.
  unchanged,
}

/// What [VoiceSettings.adoptLocalVoice] did, and what undoing it puts back.
class LocalVoiceAdoption {
  const LocalVoiceAdoption._(this.outcome, {this.previous, this.adopted});
  final LocalVoiceAdoptionOutcome outcome;

  /// The saved record before; null when nothing had been saved.
  final VoiceConfiguration? previous;

  /// The record written, so an undo can tell whether it is still in place.
  final VoiceConfiguration? adopted;
}

/// What a voice configuration is wanted for.
enum VoiceSlot { call, dictation, speech }

/// A stand-in voice service for [VoiceSlot], or null when there is none. Its
/// key is short-lived and only ever returned to the caller, never stored.
typedef ExperienceVoice = Future<VoiceConfiguration?> Function(VoiceSlot slot);

/// Independent of text settings and never projected to a other Spaces.
class VoiceSettings {
  /// [localInstalled] tells whether an offline model is on the phone (tests
  /// replace it); by default the shared local runtime answers.
  VoiceSettings({
    this.storage = const FlutterSecureStorage(),
    Future<bool> Function(String id)? localInstalled,
    this.experience,
    this.experienceHeld,
  }) : modelSettings = ModelSettings(storage: storage),
       _localInstalled =
           localInstalled ?? ((id) => LocalRuntime.instance.installed(id));
  final FlutterSecureStorage storage;

  /// Consulted when nothing the user set up (or, for dictation and speech,
  /// installed) can serve.
  final ExperienceVoice? experience;

  /// Whether a trial code is held on this phone, read locally: lets
  /// [dictationReady] answer without asking the gateway for a token.
  final Future<bool> Function()? experienceHeld;
  final Future<bool> Function(String id) _localInstalled;
  final ModelSettings modelSettings;

  /// What a first save starts from: recognition as the app language suggests.
  static VoiceConfiguration get _fresh => VoiceConfiguration.defaults(
    NovaAppearance.locale.value?.languageCode ??
        PlatformDispatcher.instance.locale.languageCode,
  );
  ProviderCredentials get credentials => modelSettings.credentials;
  final String _scopedKey = SpaceStorage.secureKey(storageKey);
  static const storageKey = 'nova.voice.v1';

  /// Bumped after every save, so composers re-check whether they can dictate.
  static final saved = ValueNotifier<int>(0);

  /// Every write of the record for one Space, through any instance, runs
  /// one at a time: a read-check-write never loses a save made meanwhile.
  static final _writers = <String, Future<void>>{};

  Future<T> _exclusive<T>(Future<T> Function() body) {
    final key = _scopedKey;
    final result = (_writers[key] ?? Future<void>.value()).then((_) => body());
    final done = result.then<void>((_) {}, onError: (Object _) {});
    _writers[key] = done;
    unawaited(
      done.whenComplete(() {
        if (identical(_writers[key], done)) _writers.remove(key);
      }),
    );
    return result;
  }

  /// The call's settings: the user's own when they work, else [experience].
  /// [allowExperience] is off where other people's audio would be heard.
  Future<VoiceConfiguration?> read({bool allowExperience = true}) async {
    final VoiceConfiguration? draft;
    try {
      draft = await readDraft();
    } catch (_) {
      throw const AgentFailure('voice_settings_unavailable');
    }
    if (draft != null) {
      try {
        var config = await _resolve(draft);
        config.validate();
        if (config.localFastLlm) {
          // With none installed the saved id stands, and the reply says so.
          final model = await callLlm();
          if (model != null) {
            config = config.copyWith(
              fastLlm: VoiceServiceConfiguration(model: model),
            );
          }
        }
        return config;
      } catch (_) {
        // Unusable as saved.
      }
    }
    // An offline call was chosen (recognition and voice on the phone): it is
    // never put through the trial gateway instead, even when it cannot start.
    final offline =
        draft?.asrProvider == SpeechProvider.local &&
        draft?.ttsProvider == SpeechProvider.local;
    if (allowExperience && !offline) {
      VoiceConfiguration? config;
      try {
        config = await experience?.call(VoiceSlot.call);
      } on AgentFailure {
        // A call falls back to its settings either way.
      }
      if (config != null) {
        return config.copyWith(recordingCompatible: draft?.recordingCompatible);
      }
    }
    if (draft == null) return null;
    throw const AgentFailure('voice_settings_unavailable');
  }

  /// The on-device model conversations run on now; null for a cloud one,
  /// including a ChatGPT account in front of a stored on-device record.
  Future<String?> chatLocalLlm() async {
    try {
      final record = await modelSettings.readConversationDraft();
      final id = record?['model'];
      return record?['protocol'] == ModelProtocol.local.name &&
              iosLocalLlmIds.contains(id) &&
              await modelSettings.chatGpt.active() == null
          ? id as String
          : null;
    } catch (_) {
      return null;
    }
  }

  /// The on-device model a call answers with, as things are now (see
  /// [callLlmOrder]); null when none outside [without] is installed.
  Future<String?> callLlm({Set<String> without = const {}}) async {
    for (final id in callLlmOrder(await chatLocalLlm())) {
      if (!without.contains(id) && await _localInstalled(id)) return id;
    }
    return null;
  }

  /// Whether deleting [ids] leaves offline calls no on-device model.
  Future<bool> deletingEndsLocalCalls(Set<String> ids) async =>
      ids.any(iosLocalLlmIds.contains) && await callLlm(without: ids) == null;

  /// Whether dictation could start, from what is on the phone alone: no
  /// trial token is asked for, so it is cheap to check on every resume.
  Future<bool> dictationReady() async {
    try {
      return await _readForDictation(borrow: false) != null;
    } catch (_) {
      return false;
    }
  }

  /// Dictation needs only ASR, independent of conversation/LLM/TTS settings.
  Future<VoiceConfiguration?> readForDictation() =>
      _readForDictation(borrow: true);

  /// Without [borrow], a held trial code answers with a placeholder (only
  /// its presence counts) instead of leasing the gateway's recognizer.
  Future<VoiceConfiguration?> _readForDictation({required bool borrow}) async {
    final VoiceConfiguration? draft;
    try {
      draft = await readDraft();
    } catch (_) {
      throw const AgentFailure('dictation_settings_required');
    }
    if (draft != null) {
      try {
        final config = draft.copyWith(
          asr: await _resolveService(
            draft.asr,
            useDefault: draft.asrProvider != SpeechProvider.selfHosted,
          ),
        );
        config.validateAsr();
        // A saved offline recognizer whose files are gone cannot listen.
        if (config.asrProvider != SpeechProvider.local ||
            await _localInstalled(config.asr.model)) {
          return config;
        }
      } catch (_) {
        // Falls through to the offline recognizer, if there is one.
      }
    }
    // Like speech: the installed offline pack is enough, nothing to save.
    if (await _localInstalled(iosDefaultAsrId)) {
      return (draft ?? const VoiceConfiguration()).copyWith(
        asrProvider: SpeechProvider.local,
        asr: VoiceConfiguration.speechDefaults(SpeechProvider.local, asr: true),
      );
    }
    // Offline was chosen: its recordings never go to the trial gateway
    // instead, even while the pack is missing.
    final borrowed = draft?.asrProvider == SpeechProvider.local
        ? null
        : borrow
        ? await experience?.call(VoiceSlot.dictation)
        : experience != null && await (experienceHeld?.call() ?? false)
        ? const VoiceConfiguration()
        : null;
    if (borrowed != null) return borrowed;
    if (draft == null) return null;
    throw const AgentFailure('dictation_settings_required');
  }

  /// Speech output needs only TTS, whatever the call pipeline is. When the
  /// saved cloud voice cannot speak (no key, or it fails validation) and the
  /// offline voice is on the phone, that speaks instead: nobody has to find a
  /// setting for what the system can decide. Null when nothing is saved and
  /// nothing offline exists; throws `speech_settings_required` when the saved
  /// voice is unusable and there is no offline one.
  Future<VoiceConfiguration?> readForSpeech() async {
    final VoiceConfiguration? draft;
    try {
      draft = await readDraft();
    } catch (_) {
      throw const AgentFailure('speech_settings_required');
    }
    if (draft != null) {
      try {
        final config = draft.copyWith(
          tts: await _resolveService(
            draft.tts,
            useDefault: draft.ttsProvider != SpeechProvider.selfHosted,
          ),
        );
        config.validateTts();
        // A saved offline voice whose files are gone cannot speak either.
        if (config.ttsProvider != SpeechProvider.local ||
            await _localInstalled(config.tts.model)) {
          return config;
        }
      } catch (_) {
        // Falls through to the offline voice, if there is one.
      }
    }
    if (await _localInstalled(iosDefaultTtsId)) {
      return (draft ?? const VoiceConfiguration()).copyWith(
        ttsProvider: SpeechProvider.local,
        tts: VoiceConfiguration.speechDefaults(
          SpeechProvider.local,
          asr: false,
        ),
      );
    }
    // Offline was chosen: replies are never read out through the trial
    // gateway instead, even while the pack is missing.
    final borrowed = draft?.ttsProvider == SpeechProvider.local
        ? null
        : await experience?.call(VoiceSlot.speech);
    if (borrowed != null) return borrowed;
    if (draft == null) return null;
    throw const AgentFailure('speech_settings_required');
  }

  /// A form draft made speakable without saving it. Its key comes only from the
  /// credential saved for the draft's own address (or the one the draft picked,
  /// if that covers the address); a key saved for another address is never used.
  Future<VoiceConfiguration> resolveSpeechDraft(
    VoiceConfiguration draft,
  ) async {
    final saved = await readDraft();
    // Merged exactly as saving would, so the preview speaks what gets saved.
    final tts = _withDefaultResource(
      _mergeService(
        draft.tts,
        saved?.tts,
        draft.ttsProvider == saved?.ttsProvider,
      ),
      draft.ttsProvider,
      asr: false,
    );
    final config = draft.copyWith(
      tts: await _resolveService(
        tts,
        useDefault: draft.ttsProvider != SpeechProvider.selfHosted,
      ),
    );
    config.validateTts();
    return config;
  }

  Future<VoiceConfiguration?> readDraft() async {
    try {
      await credentials.ensureMigrated();
      final raw = await storage.read(key: _scopedKey);
      if (raw == null) return null;
      final value = VoiceConfiguration.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      if ([
        value.integrated,
        value.asr,
        value.tts,
        value.fastLlm,
      ].any((s) => s.key.isNotEmpty)) {
        throw const AgentFailure('voice_settings_unavailable');
      }
      return value;
    } catch (_) {
      throw const AgentFailure('voice_settings_unavailable');
    }
  }

  /// On-device stages are checked before any credential is saved or resolved: a local stage
  /// carrying a leftover endpoint or key from a cloud draft is refused without side effects.
  static void _validateLocalStages(
    VoiceConfiguration value, {
    bool asr = true,
    bool tts = true,
  }) {
    if (asr && value.asrProvider == SpeechProvider.local) {
      value.asr.validateLocal();
    }
    if (tts && value.ttsProvider == SpeechProvider.local) {
      value.tts.validateLocal();
    }
    if (asr && tts && value.localFastLlm) value.validateFastLlmLocal();
  }

  Future<VoiceConfiguration> save(VoiceConfiguration draft) =>
      _exclusive(() => _save(draft));

  Future<VoiceConfiguration> _save(VoiceConfiguration draft) async {
    final merged = _mergeDraft(draft, await readDraft());
    _validateLocalStages(merged);
    return _stage((tx) async {
      final value = _prepare(tx, merged);
      final resolved = await _resolve(value, tx);
      resolved.validate();
      return (value, resolved);
    });
  }

  /// Keys are device-wide, so a save stages every key it types, validates the
  /// draft against the staged keys, and only then stores the keys (one write)
  /// and the voice record. If the record cannot be written, the keys are put
  /// back as they were.
  Future<VoiceConfiguration> _stage(
    Future<(VoiceConfiguration, VoiceConfiguration)> Function(
      CredentialTransaction tx,
    )
    prepare,
  ) => credentials.transaction((tx) async {
    final (value, resolved) = await prepare(tx);
    await tx.commit();
    await _write(value);
    return resolved;
  });

  Future<VoiceServiceConfiguration> _resolveService(
    VoiceServiceConfiguration service, {
    bool useDefault = true,
    CredentialTransaction? tx,
  }) async {
    if (service.endpoint.isEmpty ||
        service.key.isNotEmpty ||
        (!useDefault && service.credentialId == null)) {
      return service;
    }
    final credential = tx != null
        ? tx.resolve(service.endpoint, credentialId: service.credentialId)
        : await credentials.resolve(
            service.endpoint,
            credentialId: service.credentialId,
          );
    // Unresolved keeps the original choice (copyWith would anyway), so the
    // empty key fails closed instead of falling to another credential.
    return service.copyWith(
      key: credential?.key ?? '',
      credentialId: credential?.id ?? service.credentialId,
      auth: credential?.auth ?? CredentialAuth.bearer,
    );
  }

  Future<VoiceConfiguration> _resolve(
    VoiceConfiguration value, [
    CredentialTransaction? tx,
  ]) async {
    if (value.pipeline == VoicePipeline.integrated) {
      return value.copyWith(
        integrated: await _resolveService(value.integrated, tx: tx),
      );
    }
    return value.copyWith(
      asr: await _resolveService(
        value.asr,
        useDefault: value.asrProvider != SpeechProvider.selfHosted,
        tx: tx,
      ),
      tts: await _resolveService(
        value.tts,
        useDefault: value.ttsProvider != SpeechProvider.selfHosted,
        tx: tx,
      ),
      fastLlm: await _resolveService(value.fastLlm, tx: tx),
    );
  }

  Future<VoiceConfiguration> saveAsr({
    required SpeechProvider provider,
    required VoiceServiceConfiguration asr,
  }) => _exclusive(() => _saveAsr(provider: provider, asr: asr));

  Future<VoiceConfiguration> _saveAsr({
    required SpeechProvider provider,
    required VoiceServiceConfiguration asr,
  }) async {
    final old = await readDraft();
    final draft = (old ?? const VoiceConfiguration()).copyWith(
      asrProvider: provider,
      asr: asr,
    );
    final merged = _mergeDraft(draft, old, asrOnly: true);
    _validateLocalStages(merged, tts: false);
    return _stage((tx) async {
      final value = _prepare(tx, merged, asrOnly: true);
      final resolved = value.copyWith(
        asr: await _resolveService(
          value.asr,
          useDefault: provider != SpeechProvider.selfHosted,
          tx: tx,
        ),
      );
      resolved.validateAsr();
      return (value, resolved);
    });
  }

  /// Saves speech output alone; calls and dictation keep their own setup.
  Future<VoiceConfiguration> saveTts({
    required SpeechProvider provider,
    required VoiceServiceConfiguration tts,
  }) => _exclusive(() => _saveTts(provider: provider, tts: tts));

  Future<VoiceConfiguration> _saveTts({
    required SpeechProvider provider,
    required VoiceServiceConfiguration tts,
  }) async {
    final old = await readDraft();
    final merged = _mergeDraft(
      (old ?? _fresh).copyWith(ttsProvider: provider, tts: tts),
      old,
    );
    _validateLocalStages(merged, asr: false);
    return _stage((tx) async {
      final value = (old ?? _fresh).copyWith(
        ttsProvider: provider,
        tts: _prepareService(
          tx,
          merged.tts,
          provider != SpeechProvider.selfHosted,
          true,
        ),
      );
      final resolved = value.copyWith(
        tts: await _resolveService(
          value.tts,
          useDefault: provider != SpeechProvider.selfHosted,
          tx: tx,
        ),
      );
      resolved.validateTts();
      return (value, resolved);
    });
  }

  /// Puts every on-device stage that runs one of [ids] (the call's voice model
  /// once no on-device model is left for it) back to the stock cloud default, the same as a slot never saved: it works again only once a
  /// key for that service is saved. Other stages are left as they are.
  Future<void> forgetLocalModels(Set<String> ids) =>
      _exclusive(() => _forgetLocalModels(ids));

  Future<void> _forgetLocalModels(Set<String> ids) async {
    final old = await readDraft();
    if (old == null) return;
    const stock = VoiceConfiguration();
    // Without a key for the stock cloud voice the offline choice stays, so
    // dictation and read-aloud ask for voice settings instead of quietly
    // going through the trial gateway (as the delete confirmation says).
    var cloudReady = false;
    try {
      cloudReady = await credentials.resolve(stock.asr.endpoint) != null;
    } catch (_) {}
    var next = old;
    if (cloudReady &&
        old.asrProvider == SpeechProvider.local &&
        ids.contains(old.asr.model)) {
      next = next.copyWith(asrProvider: stock.asrProvider, asr: stock.asr);
    }
    if (cloudReady &&
        old.ttsProvider == SpeechProvider.local &&
        ids.contains(old.tts.model)) {
      next = next.copyWith(ttsProvider: stock.ttsProvider, tts: stock.tts);
    }
    if (old.localFastLlm && await deletingEndsLocalCalls(ids)) {
      next = next.copyWith(
        fastLlmProtocol: stock.fastLlmProtocol,
        fastLlm: stock.fastLlm,
      );
    }
    if (!identical(next, old)) await _write(next);
  }

  /// The offline voice pack has just been installed: when no cloud voice the
  /// user set up works, recognition and synthesis both move to it (and the
  /// call pipeline to cascaded, the one that runs them). With the on-device
  /// model installed and no working cloud voice model, calls think on the
  /// phone as well (also when the model arrives after the pack). Every other
  /// field is kept. A cloud voice that works is never touched. Never throws; anything
  /// it cannot read leaves the settings as they are.
  Future<LocalVoiceAdoption> adoptLocalVoice() => _exclusive(_adoptLocalVoice);

  Future<LocalVoiceAdoption> _adoptLocalVoice() async {
    try {
      final old = await readDraft();
      // A stage already on the phone keeps its own settings (a chosen speaker, say).
      var next = (old ?? const VoiceConfiguration()).copyWith(
        pipeline: VoicePipeline.cascaded,
        asrProvider: SpeechProvider.local,
        asr: old?.asrProvider == SpeechProvider.local
            ? old!.asr
            : VoiceConfiguration.speechDefaults(
                SpeechProvider.local,
                asr: true,
              ),
        ttsProvider: SpeechProvider.local,
        tts: old?.ttsProvider == SpeechProvider.local
            ? old!.tts
            : VoiceConfiguration.speechDefaults(
                SpeechProvider.local,
                asr: false,
              ),
      );
      if (old != null && await _ownCloudVoice(old)) {
        return const LocalVoiceAdoption._(LocalVoiceAdoptionOutcome.ownCloud);
      }
      // The on-device model answers calls too once it is on the phone, unless
      // a cloud voice model the user set up works.
      final thinkLocally =
          old?.localFastLlm != true &&
          await callLlm() != null &&
          !(old != null && await cloudFastLlmWorks(old));
      if (thinkLocally) {
        next = next.copyWith(
          fastLlmProtocol: FastLlmProtocol.local,
          fastLlm: VoiceConfiguration.localFastLlmService,
        );
      }
      // Both stages may already be on the phone, set one at a time, with the
      // call pipeline left on a realtime service that has no key: calls
      // still move to cascaded then.
      if (old != null &&
          !thinkLocally &&
          old.pipeline == VoicePipeline.cascaded &&
          old.asrProvider == SpeechProvider.local &&
          old.ttsProvider == SpeechProvider.local) {
        return const LocalVoiceAdoption._(LocalVoiceAdoptionOutcome.unchanged);
      }
      await _write(next);
      return LocalVoiceAdoption._(
        LocalVoiceAdoptionOutcome.adopted,
        previous: old,
        adopted: next,
      );
    } catch (_) {
      return const LocalVoiceAdoption._(LocalVoiceAdoptionOutcome.unchanged);
    }
  }

  /// Puts back what [adoption] replaced, unless the settings were changed
  /// since: a later choice of the user's is never overwritten. True when the
  /// earlier settings are back.
  Future<bool> undoLocalVoice(LocalVoiceAdoption adoption) =>
      _exclusive(() => _undoLocalVoice(adoption));

  Future<bool> _undoLocalVoice(LocalVoiceAdoption adoption) async {
    final adopted = adoption.adopted;
    if (adoption.outcome != LocalVoiceAdoptionOutcome.adopted ||
        adopted == null) {
      return false;
    }
    try {
      final current = await readDraft();
      if (current == null ||
          jsonEncode(current.toJson()) != jsonEncode(adopted.toJson())) {
        return false;
      }
      final previous = adoption.previous;
      if (previous != null) {
        await _write(previous);
      } else {
        await storage.delete(key: _scopedKey);
        saved.value++;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The cloud model a call thinks with when none was chosen for it, so a
  /// key the user already saved is used without asking again: the chat's own
  /// cloud model, else the cloud model the chat used before switching to the
  /// phone, else the first saved key of a known provider with its
  /// recommended model. Null when no saved key fits.
  Future<(FastLlmProtocol, VoiceServiceConfiguration)?>
  suggestedFastLlm() async {
    FastLlmProtocol? protocolOf(Object? name) => switch (name) {
      'responses' => FastLlmProtocol.responses,
      'chatCompletions' || null => FastLlmProtocol.chatCompletions,
      _ => null,
    };
    Future<(FastLlmProtocol, VoiceServiceConfiguration)?> fromRecord(
      Map<String, dynamic>? record,
    ) async {
      if (record == null) return null;
      final protocol = protocolOf(record['protocol']);
      final endpoint = '${record['endpoint'] ?? ''}'.trim();
      final model = '${record['model'] ?? ''}'.trim();
      if (protocol == null || endpoint.isEmpty || model.isEmpty) return null;
      final credentialId = record['credentialId'] as String?;
      final credential = await credentials.resolve(
        endpoint,
        credentialId: credentialId,
      );
      if (credential == null || credential.key.isEmpty) return null;
      return (
        protocol,
        VoiceServiceConfiguration(
          endpoint: endpoint,
          model: model,
          credentialId: credentialId,
        ),
      );
    }

    try {
      // With a ChatGPT account in use the stored API record is dormant, so
      // it is not the chat model to follow.
      final account = await modelSettings.chatGpt.active() != null;
      final chat =
          (account
              ? null
              : await fromRecord(
                  await modelSettings.readConversationDraft(),
                )) ??
          (account
              ? null
              : await fromRecord(await modelSettings.readLastCloudRecord()));
      if (chat != null) return chat;
      for (final credential in await credentials.list()) {
        // An account's models come with its kind; a pasted key's with its
        // address.
        final preset = credential.auth.isAccount
            ? ModelPreset.forAccount(credential.auth)
            : ModelPreset.forEndpoint(credential.endpoint);
        final model = preset?.recommendedModels.firstOrNull;
        final protocol = protocolOf(preset?.protocol.name);
        if (credential.key.isEmpty || model == null || protocol == null) {
          continue;
        }
        return (
          protocol,
          VoiceServiceConfiguration(
            endpoint: credential.endpoint,
            model: model,
            credentialId: credential.id,
          ),
        );
      }
    } catch (_) {
      // Keys that cannot be read suggest nothing; the fields stay empty.
    }
    return null;
  }

  /// Whether the call's cloud voice model works as saved: its key resolves
  /// and the settings are valid. Throws when the keys cannot be read.
  Future<bool> cloudFastLlmWorks(VoiceConfiguration draft) async {
    if (draft.localFastLlm) return false;
    final value = draft.copyWith(fastLlm: await _resolveService(draft.fastLlm));
    try {
      value.fastLlm.validate(websocket: false);
      value.fastLlmConfiguration;
      return true;
    } on AgentFailure {
      return false;
    }
  }

  /// Whether a cloud stage the user set up works as saved: the realtime
  /// service of the integrated pipeline, or a cloud recogniser or synthesiser
  /// whose key resolves. Throws when the keys cannot be read.
  Future<bool> _ownCloudVoice(VoiceConfiguration draft) async {
    bool valid(void Function() check) {
      try {
        check();
        return true;
      } on AgentFailure {
        return false;
      }
    }

    if (draft.pipeline == VoicePipeline.integrated) {
      final value = draft.copyWith(
        integrated: await _resolveService(draft.integrated),
      );
      if (valid(value.validate)) return true;
    }
    if (draft.asrProvider != SpeechProvider.local) {
      final value = draft.copyWith(
        asr: await _resolveService(
          draft.asr,
          useDefault: draft.asrProvider != SpeechProvider.selfHosted,
        ),
      );
      if (valid(value.validateAsr)) return true;
    }
    if (draft.ttsProvider != SpeechProvider.local) {
      final value = draft.copyWith(
        tts: await _resolveService(
          draft.tts,
          useDefault: draft.ttsProvider != SpeechProvider.selfHosted,
        ),
      );
      if (valid(value.validateTts)) return true;
    }
    return false;
  }

  /// Stages [service]'s typed key in [tx] and replaces it with a reference.
  static VoiceServiceConfiguration _prepareService(
    CredentialTransaction tx,
    VoiceServiceConfiguration service,
    bool useDefault,
    bool active, {
    String? kept,
  }) {
    if (service.endpoint.isEmpty) return service;
    ProviderCredential? credential;
    if (service.key.isNotEmpty) {
      final referenced = service.credentialId == null
          ? null
          : tx.resolve(service.endpoint, credentialId: service.credentialId);
      // A key read back from its credential (a resolved configuration saved
      // again) is that credential, not a new pasted key: saving it would copy
      // an account token into the key record at the same address.
      // An account's token whose credential is gone (signed out since) is
      // never kept as a pasted key: the reference stays and fails closed.
      credential = service.auth.isAccount || referenced?.key == service.key
          ? referenced
          : tx.save(
              id: referenced?.id,
              endpoint: service.endpoint,
              key: service.key,
            );
    } else if (active && (service.credentialId != null || useDefault)) {
      credential = tx.resolve(
        service.endpoint,
        credentialId: service.credentialId,
      );
    }
    return service.copyWith(
      key: '',
      // Unresolved keeps the original choice; see _resolveService.
      credentialId:
          credential?.id ?? (active ? null : kept) ?? service.credentialId,
    );
  }

  static VoiceConfiguration _prepare(
    CredentialTransaction tx,
    VoiceConfiguration value, {
    bool asrOnly = false,
  }) {
    return value.copyWith(
      integrated: _prepareService(
        tx,
        value.integrated,
        true,
        !asrOnly && value.pipeline == VoicePipeline.integrated,
      ),
      asr: _prepareService(
        tx,
        value.asr,
        value.asrProvider != SpeechProvider.selfHosted,
        asrOnly || value.pipeline == VoicePipeline.cascaded,
      ),
      tts: _prepareService(
        tx,
        value.tts,
        value.ttsProvider != SpeechProvider.selfHosted,
        !asrOnly && value.pipeline == VoicePipeline.cascaded,
        // Voice messages speak in either pipeline; the key is still matched to
        // this address when it is used.
        kept: value.tts.credentialId,
      ),
      fastLlm: _prepareService(
        tx,
        value.fastLlm,
        true,
        !asrOnly && value.pipeline == VoicePipeline.cascaded,
      ),
    );
  }

  static VoiceServiceConfiguration _mergeService(
    VoiceServiceConfiguration next,
    VoiceServiceConfiguration? previous,
    bool sameProvider,
  ) {
    final sameEndpoint = next.endpoint.trim() == previous?.endpoint;
    return VoiceServiceConfiguration(
      endpoint: next.endpoint.trim(),
      model: next.model.trim(),
      voice: next.voice.trim(),
      resourceId: next.resourceId.isEmpty && sameProvider && sameEndpoint
          ? previous!.resourceId
          : next.resourceId.trim(),
      key: next.key,
      auth: next.auth,
      credentialId: sameProvider && sameEndpoint
          ? next.credentialId ?? previous?.credentialId
          : next.credentialId == previous?.credentialId
          ? null
          : next.credentialId,
    );
  }

  VoiceConfiguration _mergeDraft(
    VoiceConfiguration draft,
    VoiceConfiguration? old, {
    bool asrOnly = false,
  }) {
    const merge = _mergeService;
    if (old != null &&
        draft.integratedProfile != old.integratedProfile &&
        draft.integrated.endpoint.trim() == old.integrated.endpoint &&
        draft.integrated.key.isEmpty) {
      throw const AgentFailure('invalid_voice_settings');
    }
    return draft.copyWith(
      integrated: merge(
        draft.integrated,
        old?.integrated,
        draft.integratedProfile == old?.integratedProfile,
      ),
      asr: _withDefaultResource(
        merge(draft.asr, old?.asr, draft.asrProvider == old?.asrProvider),
        draft.asrProvider,
        asr: true,
      ),
      // Saving dictation alone leaves the stored synthesis setup untouched.
      tts: asrOnly
          ? merge(draft.tts, old?.tts, true)
          : _withDefaultResource(
              merge(draft.tts, old?.tts, draft.ttsProvider == old?.ttsProvider),
              draft.ttsProvider,
              asr: false,
            ),
      fastLlm: merge(draft.fastLlm, old?.fastLlm, true),
    );
  }

  /// A blank Resource ID on the official Volcengine endpoint means the
  /// public default, as on desktop; custom endpoints still need their own.
  /// A preset synthesis voice also needs the model generation it belongs to,
  /// so a stock Resource ID follows the chosen preset; any other ID is kept.
  static VoiceServiceConfiguration _withDefaultResource(
    VoiceServiceConfiguration value,
    SpeechProvider provider, {
    required bool asr,
  }) {
    if (provider != SpeechProvider.volcengine) return value;
    final defaults = VoiceConfiguration.speechDefaults(provider, asr: asr);
    if (value.endpoint != defaults.endpoint) return value;
    final preset = asr
        ? null
        : VoiceConfiguration.volcengineVoiceResource(value.voice);
    if (preset != null &&
        (value.resourceId.isEmpty ||
            VoiceConfiguration.volcengineTtsResources.contains(
              value.resourceId,
            ))) {
      return value.copyWith(resourceId: preset);
    }
    return value.resourceId.isEmpty
        ? value.copyWith(resourceId: defaults.resourceId)
        : value;
  }

  Future<void> _write(VoiceConfiguration value) async {
    try {
      final record = value.toJson();
      for (final slot in ['integrated', 'asr', 'tts', 'fastLlm']) {
        (record[slot] as Map).remove('key');
      }
      await storage.write(key: _scopedKey, value: jsonEncode(record));
    } catch (_) {
      throw const AgentFailure('voice_settings_save_failed');
    }
    saved.value++;
  }
}
