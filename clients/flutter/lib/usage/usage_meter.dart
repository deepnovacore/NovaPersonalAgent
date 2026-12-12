import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../agent_core/model_client.dart';
import '../agent_core/model_presets.dart';
import '../voice/cascaded/ports.dart';
import '../voice/voice_settings.dart';
import 'usage_ledger.dart';
import 'usage_record.dart';

/// Coding plans: a monthly fee, not a price per call.
const _planPresets = {
  'zhipu-coding',
  'zai-coding',
  'bailian-coding',
  'ark-coding',
  'kimi-coding',
  'opencode-go',
};

/// Presets known to accept `stream_options.include_usage`. Anything else is
/// sent exactly as before and its usage stays unknown: asking an endpoint
/// that rejects the option would fail the reply itself.
const usageReportingPresets = {
  'openai',
  'openrouter',
  'deepseek',
  'deepseek-account',
  'qwen',
  'moonshot-cn',
  'moonshot-global',
  'ark',
  // Both stream usage only when asked; checked 12-11.
  'gemini',
  'minimax',
};

bool _loopback(String host) {
  final bare = host.replaceAll('[', '').replaceAll(']', '');
  return bare == 'localhost' ||
      InternetAddress.tryParse(bare)?.isLoopback == true;
}

/// (provider, billing) of a conversation model, or null when it is not
/// recorded at all (on-device, the trial service).
(String, UsageBilling)? llmProvider(ModelConfiguration configuration) {
  if (configuration.isLocal || configuration.isExperienceGateway) return null;
  if (configuration.protocol == ModelProtocol.chatgptResponses) {
    return ('chatgpt', UsageBilling.plan);
  }
  if (usageExcluded(configuration.endpoint)) return null;
  final host = usageHost(configuration.endpoint);
  final preset =
      ModelPreset.forEndpoint(configuration.endpoint) ??
      (configuration.endpoint.contains('/coding')
          ? null
          : ModelPreset.forHost(configuration.endpoint));
  if (preset != null) {
    return (
      preset.id,
      _planPresets.contains(preset.id)
          ? UsageBilling.plan
          : UsageBilling.metered,
    );
  }
  if (_loopback(host)) return ('custom', UsageBilling.selfHosted);
  return ('custom', UsageBilling.metered);
}

/// Whether a request to [configuration] asks for usage on its own account.
bool requestsUsage(ModelConfiguration configuration) =>
    configuration.protocol == ModelProtocol.chatCompletions &&
    !configuration.isLocal &&
    !configuration.isExperienceGateway &&
    usageReportingPresets.contains(
      ModelPreset.forEndpoint(configuration.endpoint)?.id,
    );

/// (provider, billing) of a speech service, or null when not recorded.
(String, UsageBilling)? speechProvider(
  SpeechProvider provider,
  String endpoint,
) {
  if (provider == SpeechProvider.local) return null;
  if (usageExcluded(endpoint)) return null;
  if (provider == SpeechProvider.selfHosted) {
    return ('self_hosted', UsageBilling.selfHosted);
  }
  if (provider == SpeechProvider.openaiCompatible) {
    final host = usageHost(endpoint);
    if (_loopback(host)) return ('custom', UsageBilling.selfHosted);
    return (
      ModelPreset.forHost(endpoint)?.id ?? 'custom',
      UsageBilling.metered,
    );
  }
  return (
    switch (provider) {
      SpeechProvider.togetherKokoro => 'together',
      SpeechProvider.siliconFlow => 'siliconflow',
      SpeechProvider.openRouter => 'openrouter',
      SpeechProvider.elevenLabs => 'elevenlabs',
      _ => provider.name,
    },
    UsageBilling.metered,
  );
}

int? _count(Object? value) => value is int && value >= 0
    ? value
    : (value is double &&
              value >= 0 &&
              value.isFinite &&
              value == value.roundToDouble()
          ? value.toInt()
          : null);

/// Reads whatever usage a streamed reply carries: Chat Completions `usage`
/// frames (cumulative; the last wins) and the Responses API's
/// `response.completed`. Lenient by design and never throws.
class LlmUsageMeter {
  Map? _usage;

  void add(Map<String, dynamic> event) => usageSafely(() {
    final usage = event['usage'];
    if (usage is Map) _usage = usage;
    if (event['type'] == 'response.completed') {
      final response = event['response'];
      if (response is Map && response['usage'] is Map) {
        _usage = response['usage'] as Map;
      }
    }
  });

  /// A whole (non-streamed) response.
  void addResponse(Map response) => usageSafely(() {
    final usage = response['usage'];
    if (usage is Map) _usage = usage;
  });

  bool get hasUsage => _usage != null;

  UsageRecord record({
    required DateTime at,
    required String provider,
    required UsageBilling billing,
    required String host,
    required String model,
    required UsageFeature feature,
    required UsageOutcome outcome,
    required int durationMs,
    bool thinking = false,
  }) {
    final usage = _usage ?? const {};
    final inputDetails = usage['prompt_tokens_details'] is Map
        ? usage['prompt_tokens_details'] as Map
        : usage['input_tokens_details'] is Map
        ? usage['input_tokens_details'] as Map
        : const {};
    final outputDetails = usage['completion_tokens_details'] is Map
        ? usage['completion_tokens_details'] as Map
        : usage['output_tokens_details'] is Map
        ? usage['output_tokens_details'] as Map
        : const {};
    final input = _count(usage['prompt_tokens'] ?? usage['input_tokens']);
    final output = _count(usage['completion_tokens'] ?? usage['output_tokens']);
    final cached = _count(
      inputDetails['cached_tokens'] ?? usage['prompt_cache_hit_tokens'],
    );
    final cost = usage['cost'];
    return UsageRecord(
      at: at,
      provider: provider,
      host: host,
      service: UsageService.llm,
      model: model,
      feature: feature,
      outcome: outcome,
      source: input != null && output != null
          ? UsageSource.reported
          : UsageSource.missing,
      billing: billing,
      inputTokens: input,
      outputTokens: output,
      cachedTokens: cached,
      reasoningTokens: _count(outputDetails['reasoning_tokens']),
      reportedCostUsd: provider == 'openrouter' && cost is num && cost >= 0
          ? cost.toDouble()
          : null,
      durationMs: durationMs,
      thinking: thinking,
    );
  }
}

/// [source] unchanged, with [onEnd] told once how it ended: every event,
/// pause, resume and cancel goes straight through to the original
/// subscription. The outcome is `cancelled` when the listener stops early.
Stream<T> meteredStream<T>(
  Stream<T> source, {
  void Function(T event)? onData,
  required void Function(UsageOutcome outcome) onEnd,
}) {
  StreamSubscription<T>? subscription;
  Object? failure;
  var ended = false;
  void end(UsageOutcome outcome) {
    if (ended) return;
    ended = true;
    usageSafely(() => onEnd(outcome));
  }

  UsageOutcome outcome(UsageOutcome otherwise) {
    final f = failure;
    if (f == null) return otherwise;
    return f is CascadeFailure && f.code == 'cancelled'
        ? UsageOutcome.cancelled
        : UsageOutcome.error;
  }

  late final StreamController<T> controller;
  controller = StreamController<T>(
    sync: true,
    onListen: () {
      subscription = source.listen(
        (event) {
          if (onData != null) usageSafely(() => onData(event));
          controller.add(event);
        },
        onError: (Object error, StackTrace stack) {
          failure ??= error;
          controller.addError(error, stack);
        },
        onDone: () {
          end(outcome(UsageOutcome.success));
          controller.close();
        },
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    // A listener that stops on the first error cancels right after it.
    onCancel: () {
      end(outcome(UsageOutcome.cancelled));
      return subscription?.cancel();
    },
  );
  return controller.stream;
}

/// A recognizer whose calls are recorded by audio length (16 kHz, 16-bit mono).
class MeteredAsr implements CascadeAsr {
  MeteredAsr(
    this.inner, {
    required this.provider,
    required this.billing,
    required this.host,
    required this.model,
    required this.feature,
    UsageLedger? ledger,
  }) : _ledger = ledger ?? UsageLedger.instance;
  final CascadeAsr inner;
  final String provider, host, model;
  final UsageBilling billing;
  final UsageFeature feature;
  final UsageLedger _ledger;

  @override
  Stream<CascadeTranscript> transcribe(
    Uint8List pcm16,
    CascadeCancellation cancel,
  ) {
    final at = DateTime.now(), watch = Stopwatch()..start();
    final audioMs = pcm16.length ~/ 32;
    return meteredStream(
      inner.transcribe(pcm16, cancel),
      onEnd: (outcome) => _ledger.record(
        UsageRecord(
          at: at,
          provider: provider,
          host: host,
          service: UsageService.asr,
          model: model,
          feature: feature,
          outcome: outcome,
          source: UsageSource.measured,
          billing: billing,
          audioMs: audioMs,
          durationMs: watch.elapsedMilliseconds,
        ),
      ),
    );
  }
}

/// A synthesizer whose calls are recorded by characters sent.
class MeteredTts implements CascadeTts {
  MeteredTts(
    this.inner, {
    required this.provider,
    required this.billing,
    required this.host,
    required this.model,
    required this.feature,
    UsageLedger? ledger,
  }) : _ledger = ledger ?? UsageLedger.instance;
  final CascadeTts inner;
  final String provider, host, model;
  final UsageBilling billing;
  final UsageFeature feature;
  final UsageLedger _ledger;

  @override
  Stream<CascadeAudio> synthesize(String text, CascadeCancellation cancel) {
    final at = DateTime.now(), watch = Stopwatch()..start();
    final characters = text.runes.length;
    // Only SiliconFlow bills by bytes; skip the encoding for everyone else.
    final bytes = provider == 'siliconflow' ? utf8.encode(text).length : null;
    var audioMs = 0;
    return meteredStream(
      inner.synthesize(text, cancel),
      onData: (audio) {
        if (audio.sampleRate > 0) {
          audioMs += audio.pcm.length * 1000 ~/ (2 * audio.sampleRate);
        }
      },
      onEnd: (outcome) => _ledger.record(
        UsageRecord(
          at: at,
          provider: provider,
          host: host,
          service: UsageService.tts,
          model: model,
          feature: feature,
          outcome: outcome,
          source: UsageSource.measured,
          billing: billing,
          characters: characters,
          textBytes: bytes,
          audioMs: audioMs,
          durationMs: watch.elapsedMilliseconds,
        ),
      ),
    );
  }
}

/// Records one model call; never throws.
void recordLlmUsage(
  LlmUsageMeter meter, {
  required String provider,
  required UsageBilling billing,
  required ModelConfiguration configuration,
  required UsageFeature feature,
  required DateTime at,
  required Stopwatch watch,
  required UsageOutcome outcome,
  bool thinking = false,
  UsageLedger? ledger,
}) => usageSafely(
  () => (ledger ?? UsageLedger.instance).record(
    meter.record(
      thinking: thinking,
      at: at,
      provider: provider,
      billing: billing,
      host: usageHost(configuration.endpoint),
      model: configuration.model,
      feature: feature,
      outcome: outcome,
      durationMs: watch.elapsedMilliseconds,
    ),
  ),
);

/// The vendor of a realtime voice endpoint, or null when not recorded.
String? realtimeProvider(String endpoint) {
  if (usageExcluded(endpoint)) return null;
  final host = usageHost(endpoint);
  if (host.startsWith('dashscope')) return 'qwen';
  if (host == 'api.stepfun.com') return 'stepfun';
  if (host == 'api.openai.com') return 'openai';
  if (host == 'generativelanguage.googleapis.com') return 'gemini';
  return 'custom';
}

/// Records one realtime response from its `usage` object (OpenAI-style
/// `response.done`, or Gemini's `usageMetadata`); never throws.
void recordRealtimeUsage({
  required String endpoint,
  required String model,
  required Object? usage,
  required UsageOutcome outcome,
  UsageLedger? ledger,
}) => usageSafely(() {
  final provider = realtimeProvider(endpoint);
  if (provider == null) return;
  final u = usage is Map ? usage : const {};
  Map details(String a, String b) => u[a] is Map
      ? u[a] as Map
      : u[b] is Map
      ? u[b] as Map
      : const {};
  final input = details('input_token_details', 'input_tokens_details');
  final output = details('output_token_details', 'output_tokens_details');
  // Gemini: [{modality: AUDIO, tokenCount: n}, …] per direction.
  int? modality(String key, String kind) {
    final list = u[key];
    if (list is! List) return null;
    var sum = 0;
    for (final d in list) {
      if (d is Map && d['modality'] == kind) {
        sum += _count(d['tokenCount']) ?? 0;
      }
    }
    return sum;
  }

  final inTokens = _count(u['input_tokens'] ?? u['promptTokenCount']);
  final outTokens = _count(
    u['output_tokens'] ?? u['responseTokenCount'] ?? u['candidatesTokenCount'],
  );
  (ledger ?? UsageLedger.instance).record(
    UsageRecord(
      at: DateTime.now(),
      provider: provider,
      host: usageHost(endpoint),
      service: UsageService.realtime,
      model: model,
      feature: UsageFeature.call,
      outcome: outcome,
      source: inTokens != null && outTokens != null
          ? UsageSource.reported
          : UsageSource.missing,
      inputTokens: inTokens,
      outputTokens: outTokens,
      cachedTokens: _count(input['cached_tokens']),
      inputTextTokens:
          _count(input['text_tokens']) ??
          modality('promptTokensDetails', 'TEXT'),
      inputAudioTokens:
          _count(input['audio_tokens']) ??
          modality('promptTokensDetails', 'AUDIO'),
      outputTextTokens:
          _count(output['text_tokens']) ??
          modality('responseTokensDetails', 'TEXT'),
      outputAudioTokens:
          _count(output['audio_tokens']) ??
          modality('responseTokensDetails', 'AUDIO'),
    ),
  );
});
