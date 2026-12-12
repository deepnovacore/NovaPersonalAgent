/// One metered call to a cloud service paid with the user's own key.
///
/// Metering is a bystander: nothing here may change, slow or fail the call it
/// describes. A field the provider did not report is simply absent.
library;

enum UsageService { llm, asr, tts, realtime }

/// What the call was for; set where the client is made.
enum UsageFeature {
  chat,
  call,
  dictation,
  readAloud,
  profile,
  diary,
  news,
  probe,
  other;

  static UsageFeature parse(Object? name) =>
      values.where((v) => v.name == name).firstOrNull ?? other;
}

enum UsageOutcome {
  success,
  error,
  cancelled;

  static UsageOutcome parse(Object? name) =>
      values.where((v) => v.name == name).firstOrNull ?? error;
}

/// Where the counts came from.
enum UsageSource {
  /// The provider's response said so.
  reported,

  /// Measured on the phone (audio length, characters).
  measured,

  /// Nothing usable; the call is counted, its size is unknown.
  missing;

  static UsageSource parse(Object? name) =>
      values.where((v) => v.name == name).firstOrNull ?? missing;
}

/// How the account pays: [metered] calls have a price; plans and self-hosted
/// services do not.
enum UsageBilling {
  metered,
  plan,
  selfHosted;

  static UsageBilling parse(Object? name) =>
      values.where((v) => v.name == name).firstOrNull ?? metered;
}

class UsageRecord {
  UsageRecord({
    required this.at,
    required this.provider,
    required this.host,
    required this.service,
    required this.model,
    required this.feature,
    required this.outcome,
    required this.source,
    this.billing = UsageBilling.metered,
    this.inputTokens,
    this.outputTokens,
    this.cachedTokens,
    this.reasoningTokens,
    this.inputTextTokens,
    this.inputAudioTokens,
    this.outputTextTokens,
    this.outputAudioTokens,
    this.audioMs,
    this.characters,
    this.textBytes,
    this.reportedCostUsd,
    this.durationMs = 0,
    this.thinking = false,
  });

  final DateTime at;

  /// A model preset id, a speech provider name, or `custom`.
  final String provider;

  /// The service's host name only: it decides the pricing region and names
  /// custom services. Never a path, query or key.
  final String host;
  final UsageService service;
  final String model;
  final UsageFeature feature;
  final UsageOutcome outcome;
  final UsageSource source;
  final UsageBilling billing;
  final int? inputTokens, outputTokens, cachedTokens, reasoningTokens;
  final int? inputTextTokens, inputAudioTokens;
  final int? outputTextTokens, outputAudioTokens;
  final int? audioMs, characters;

  /// UTF-8 size of synthesized text, for vendors that bill by bytes.
  final int? textBytes;

  /// OpenRouter's own figure for the call.
  final double? reportedCostUsd;
  final int durationMs;

  /// The request asked for thinking; some vendors bill it apart even when
  /// the reply reports no reasoning tokens.
  final bool thinking;

  Map<String, Object?> toJson() => {
    'at': at.toUtc().toIso8601String(),
    'provider': provider,
    'host': host,
    'service': service.name,
    'model': model,
    'feature': feature.name,
    'outcome': outcome.name,
    'source': source.name,
    if (billing != UsageBilling.metered) 'billing': billing.name,
    'in': ?inputTokens,
    'out': ?outputTokens,
    'cached': ?cachedTokens,
    'reasoning': ?reasoningTokens,
    'inText': ?inputTextTokens,
    'inAudio': ?inputAudioTokens,
    'outText': ?outputTextTokens,
    'outAudio': ?outputAudioTokens,
    'audioMs': ?audioMs,
    'chars': ?characters,
    'bytes': ?textBytes,
    'costUsd': ?reportedCostUsd,
    'ms': durationMs,
    if (thinking) 'thinking': true,
  };

  /// Null for anything unreadable: one bad line never hides the rest.
  static UsageRecord? fromJson(Object? value) {
    if (value is! Map) return null;
    final at = DateTime.tryParse(value['at'] as String? ?? '');
    final provider = value['provider'], model = value['model'];
    final service = UsageService.values
        .where((s) => s.name == value['service'])
        .firstOrNull;
    if (at == null || provider is! String || model is! String) return null;
    if (service == null) return null;
    int? count(String key) {
      final v = value[key];
      return v is int && v >= 0 ? v : null;
    }

    final cost = value['costUsd'];
    return UsageRecord(
      at: at.toLocal(),
      provider: provider,
      host: value['host'] as String? ?? '',
      service: service,
      model: model,
      feature: UsageFeature.parse(value['feature']),
      outcome: UsageOutcome.parse(value['outcome']),
      source: UsageSource.parse(value['source']),
      billing: UsageBilling.parse(value['billing']),
      inputTokens: count('in'),
      outputTokens: count('out'),
      cachedTokens: count('cached'),
      reasoningTokens: count('reasoning'),
      inputTextTokens: count('inText'),
      inputAudioTokens: count('inAudio'),
      outputTextTokens: count('outText'),
      outputAudioTokens: count('outAudio'),
      audioMs: count('audioMs'),
      characters: count('chars'),
      textBytes: count('bytes'),
      reportedCostUsd: cost is num && cost >= 0 && cost.isFinite
          ? cost.toDouble()
          : null,
      durationMs: count('ms') ?? 0,
      thinking: value['thinking'] == true,
    );
  }
}
