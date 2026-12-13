import 'usage_record.dart';

/// The day the prices below were read from each vendor's own page.
const usagePriceDate = '2026-12-11';

/// An estimate in the vendor's own currency; never converted.
class UsagePrice {
  const UsagePrice({
    this.cny = 0,
    this.usd = 0,
    this.source,
    this.dollars = false,
  });
  final double cny, usd;

  /// Priced in dollars, even when it comes to nothing.
  final bool dollars;
  final String? source;
}

/// Whether a record has no price per call at all (plans, self-hosted).
bool usageUnbilled(UsageRecord r) => r.billing != UsageBilling.metered;

/// [record]'s estimated cost, or null when its model has no known price or
/// its size is unknown. Prices are list prices; discounts, packs and
/// free quotas are not modelled, so the vendor's bill is what counts.
UsagePrice? priceUsage(UsageRecord record) {
  if (usageUnbilled(record)) return null;
  if (record.provider == 'openrouter' && record.reportedCostUsd != null) {
    return UsagePrice(
      dollars: true,
      usd: record.reportedCostUsd!,
      source: 'https://openrouter.ai/docs/use-cases/usage-accounting',
    );
  }
  try {
    return switch (record.service) {
      UsageService.llm => _llm(record),
      UsageService.asr => _asr(record),
      UsageService.tts => _tts(record),
      UsageService.realtime => _realtime(record),
    };
  } catch (_) {
    return null;
  }
}

/// Input, cached input and output per million tokens.
typedef _Rates = (double input, double cached, double output);

UsagePrice? _tokens(
  UsageRecord r,
  _Rates rates, {
  required String source,
  bool usd = false,
}) {
  final input = r.inputTokens, output = r.outputTokens;
  if (input == null || output == null) return null;
  final cached = r.cachedTokens ?? 0;
  // More hits than input is a broken report: no price, as on the computer.
  if (cached > input) return null;
  final value =
      ((input - cached) * rates.$1 + cached * rates.$2 + output * rates.$3) /
      1e6;
  return usd
      ? UsagePrice(usd: value, source: source, dollars: true)
      : UsagePrice(cny: value, source: source);
}

String _region(String host) => switch (host) {
  'dashscope.aliyuncs.com' => 'cn',
  'dashscope-intl.aliyuncs.com' => 'intl',
  _ => host.endsWith('.cn-beijing.maas.aliyuncs.com') ? 'cn' : 'other',
};

/// DeepSeek's mainland peak hours: Beijing time, weekdays 9–12 and 14–18.
/// Public holidays are not modelled (they price as peak).
bool deepSeekPeak(DateTime at) {
  final beijing = at.toUtc().add(const Duration(hours: 8));
  if (beijing.weekday > DateTime.friday) return false;
  final h = beijing.hour;
  return (h >= 9 && h < 12) || (h >= 14 && h < 18);
}

UsagePrice? _llm(UsageRecord r) {
  final input = r.inputTokens;
  final model = r.model;
  switch (r.provider) {
    case 'deepseek' || 'deepseek-account':
      if (r.host != 'api.deepseek.com') return null;
      const source = 'https://api-docs.deepseek.com/zh-cn/quick_start/pricing';
      final half = deepSeekPeak(r.at) ? 1.0 : 0.5;
      final _Rates? rates = switch (model) {
        'deepseek-flash' => (2, .04, 8),
        'deepseek-v4-pro' => (9, .3, 27),
        _ => null,
      };
      if (rates == null) return null;
      return _tokens(r, (
        rates.$1 * half,
        rates.$2 * half,
        rates.$3 * half,
      ), source: source);
    case 'qwen':
      final region = _region(r.host);
      if (input == null || region == 'other') return null;
      final sg = region == 'intl';
      switch (model) {
        case 'qwen3.7-plus':
          if (sg || input > 1000000) return null;
          // No cache price is published: cached input is priced as input.
          final tier = input <= 256000 ? (2.0, 8.0) : (6.0, 24.0);
          return _tokens(r, (
            tier.$1,
            tier.$1,
            tier.$2,
          ), source: 'https://help.aliyun.com/zh/model-studio/model-pricing');
        case 'qwen-flash' || 'qwen-flash-2025-07-28':
          if (input > 1000000) return null;
          final _Rates tier = sg
              ? (input <= 256000 ? (.367, .073, 2.936) : (1.835, .367, 14.678))
              : input <= 128000
              ? (.15, .03, 1.5)
              : input <= 256000
              ? (.6, .12, 6)
              : (1.2, .24, 12);
          return _tokens(
            r,
            tier,
            source: 'https://help.aliyun.com/zh/model-studio/qwen-flash',
          );
        case 'qwen-plus' || 'qwen-plus-latest' || 'qwen-plus-2025-12-01':
          if (input > 1000000) return null;
          // Thinking output costs more; a call that reported reasoning
          // tokens is priced as thinking. Cache hits cost a fifth of input.
          final thinking = r.thinking || (r.reasoningTokens ?? 0) > 0;
          final _Rates tier = sg
              ? input <= 256000
                    ? (2.936, .587, thinking ? 29.357 : 8.807)
                    : (8.807, 1.761, thinking ? 88.071 : 26.421)
              : input <= 128000
              ? (.8, .16, thinking ? 8 : 2)
              : input <= 256000
              ? (2.4, .48, thinking ? 24 : 20)
              : (4.8, .96, thinking ? 64 : 48);
          return _tokens(
            r,
            tier,
            source: 'https://help.aliyun.com/zh/model-studio/qwen-plus',
          );
        case 'qwen3-vl-plus':
          if (input > 256000) return null;
          final _Rates tier = sg
              ? input <= 32000
                    ? (1.468, .294, 11.743)
                    : input <= 128000
                    ? (2.202, .44, 17.614)
                    : (4.404, .881, 35.228)
              : input <= 32000
              ? (1, .2, 10)
              : input <= 128000
              ? (1.5, .3, 15)
              : (3, .6, 30);
          return _tokens(
            r,
            tier,
            source: 'https://help.aliyun.com/zh/model-studio/qwen3-vl-plus',
          );
      }
      return null;
    case 'ark':
      if (model != 'doubao-seed-2-0-pro-260215' || input == null) return null;
      if (input > 256000) return null;
      final _Rates tier = input <= 32000
          ? (3.2, .64, 16)
          : input <= 128000
          ? (4.8, .96, 24)
          : (9.6, 1.92, 48);
      return _tokens(
        r,
        tier,
        source: 'https://docs.volcengine.com/docs/82379/1544106',
      );
    case 'zhipu':
      // Retired from BigModel's page; OpenRouter's list price.
      if (model == 'glm-4.5') {
        return _tokens(r, (.6, .11, 2.2), source: _openRouterSource, usd: true);
      }
      if (model != 'glm-4.5-air' || input == null) return null;
      if (input >= 128000) return null;
      final output = r.outputTokens ?? 0;
      final _Rates tier = input < 32000
          ? (.8, .16, output < 200 ? 2 : 6)
          : (1.2, .24, 8);
      return _tokens(
        r,
        tier,
        source: 'https://docs.bigmodel.cn/cn/guide/start/pricing',
      );
    // Same models on both sites: yuan in China, dollars abroad. K3 cache
    // writes cost the input price, so uncached input is billed at it.
    case 'moonshot-cn' || 'moonshot-global':
      final usd = r.provider == 'moonshot-global';
      final _Rates? rates = switch (model) {
        'kimi-k2.6' => usd ? (.95, .16, 4) : (6.5, 1.1, 27),
        'kimi-k2.7-code' => usd ? (.95, .19, 4) : (6.5, 1.3, 27),
        'kimi-k2.7-code-highspeed' => usd ? (1.9, .38, 8) : (13, 2.6, 54),
        'kimi-k3' => usd ? (3, .3, 15) : (20, 2, 100),
        'kimi-k3.1-pro' => usd ? (2, .2, 10) : (13, 1.3, 68),
        'kimi-k3.1-pro-highspeed' => usd ? (4, .2, 20) : (26, 1.3, 136),
        _ => null,
      };
      if (rates == null) return null;
      return _tokens(
        r,
        rates,
        source: usd
            ? 'https://platform.kimi.ai/docs/pricing/chat'
            : 'https://platform.kimi.com/docs/pricing/chat',
        usd: usd,
      );
    case 'anthropic':
      final _Rates? rates = switch (model) {
        'claude-sonnet-5-5' => (2, .1, 10),
        // Haiku's tier is set by the whole prompt, cache reads included.
        'claude-haiku-5-5' =>
          input != null && input > 100000 ? (.5, .05, 2.5) : (.1, .01, .5),
        _ => null,
      };
      if (rates == null) return null;
      return _tokens(
        r,
        rates,
        source: 'https://platform.claude.com/docs/en/about-claude/pricing',
        usd: true,
      );
    case 'gemini':
      final (_Rates, String)? rates = switch (model) {
        'gemini-3.5-flash-lite' => (
          (.3, .03, 2.5),
          'https://aistudio.google.com/docs/pricing',
        ),
        // No longer on Google's page; OpenRouter's list price.
        'gemini-3.5-flash' => ((1.5, .15, 9), _openRouterSource),
        // Flat to 1M tokens; thinking bills as output (checked 2026-12-13).
        'gemini-4-hydrogen' => (
          (1.5, .075, 7.5),
          'https://aistudio.google.com/docs/pricing',
        ),
        _ => null,
      };
      if (rates == null) return null;
      return _tokens(r, rates.$1, source: rates.$2, usd: true);
    case 'xai':
      // OpenRouter's list prices; grok-4 itself is no longer listed.
      final _Rates? rates = switch (model) {
        'grok-4.3' || 'grok-4.20' => (1.25, .2, 2.5),
        'grok-4.5' => (2, .3, 6),
        'grok-4.6' || 'grok-4.7' => (2, .5, 6),
        _ => null,
      };
      if (rates == null) return null;
      return _tokens(r, rates, source: _openRouterSource, usd: true);
    case 'mistral':
      if (model != 'mistral-small-latest' && model != 'mistral-small-2603') {
        return null;
      }
      // No cache price: cached input priced as input.
      return _tokens(
        r,
        (.15, .15, .6),
        source: 'https://docs.mistral.ai/inference/pricing',
        usd: true,
      );
    case 'minimax' || 'minimax-global':
      final usd = r.provider == 'minimax-global';
      final big = input != null && input > 512000;
      final _Rates? rates = switch (model.toLowerCase()) {
        'minimax-m4' => usd ? (.8, .05, 3.1) : (5, .3, 20),
        'minimax-m3.1-flash' => usd ? (.15, .015, .6) : (1, .1, 4),
        'minimax-m3' =>
          usd
              ? (.3, .06, 1.2)
              : big
              ? (4.2, .84, 16.8)
              : (2.1, .42, 8.4),
        _ => null,
      };
      if (rates == null) return null;
      return _tokens(
        r,
        rates,
        source: usd
            ? _openRouterSource
            : 'https://platform.minimax.cn/docs/guides/pricing',
        usd: usd,
      );
    case 'stepfun':
      final _Rates? rates = switch (model) {
        'step-3.5-flash' => (.7, .14, 2.1),
        'step-3.7-flash' => (1.35, .27, 8.1),
        'step-5' => (7, .7, 20),
        _ => null,
      };
      if (rates == null) return null;
      return _tokens(
        r,
        rates,
        source: 'https://platform.stepfun.com/docs/zh/pricing/details',
      );
    case 'siliconflow':
      // Delisted from SiliconFlow's page; OpenRouter's list price.
      if (model != 'Qwen/Qwen3-235B-A22B-Instruct-2507') return null;
      return _tokens(r, (.09, .09, .55), source: _openRouterSource, usd: true);
    case 'openai':
      final _Rates? rates = switch (model) {
        'gpt-4.1' => (2, .5, 8),
        'gpt-4.1-mini' => (.4, .1, 1.6),
        _ => null,
      };
      if (rates == null) return null;
      return _tokens(
        r,
        rates,
        source: 'https://developers.openai.com/api/docs/pricing',
        usd: true,
      );
  }
  return null;
}

/// For models a vendor's own page no longer lists.
const _openRouterSource = 'https://openrouter.ai/models';

const _volcSource = 'https://docs.volcengine.com/docs/6561/1359370';

/// Price per hour of audio, the currency, and where it was read.
typedef _PerHour = (double price, bool usd, String source);

UsagePrice? _asr(UsageRecord r) {
  final ms = r.audioMs;
  if (ms == null) return null;
  final _PerHour? rate = switch ((r.provider, r.model)) {
    ('volcengine', 'volc.seedasr.sauc.duration') => (1, false, _volcSource),
    ('volcengine', 'volc.bigasr.auc_turbo') => (4.5, false, _volcSource),
    ('stepfun', 'stepaudio-2.5-asr') => (.45, false, _stepSource),
    ('stepfun', 'stepaudio-2.5-asr-stream') => (4.2, false, _stepSource),
    ('stepfun', 'stepaudio-3-asr-max') => (7.5, false, _stepSource),
    ('zhipu', 'glm-asr-2512' || 'glm-asr') => (
      3.6,
      false,
      'https://docs.bigmodel.cn/cn/guide/models/sound-and-video/glm-asr',
    ),
    ('siliconflow', 'FunAudioLLM/SenseVoiceSmall') => (
      0,
      false,
      'https://siliconflow.cn/pricing',
    ),
    ('openai', 'whisper-1') => (
      .36,
      true,
      'https://developers.openai.com/api/docs/pricing',
    ),
    ('groq', 'whisper-large-v3-turbo') => (
      .04,
      true,
      'https://console.groq.com/docs/speech-to-text',
    ),
    ('together', 'openai/whisper-large-v3') => (
      .09,
      true,
      'https://www.together.ai/pricing',
    ),
    _ => null,
  };
  if (rate == null) return null;
  // Groq bills at least ten seconds a request.
  final billed = r.provider == 'groq' && ms < 10000 ? 10000 : ms;
  final value = billed / 3600000 * rate.$1;
  return rate.$2
      ? UsagePrice(usd: value, source: rate.$3, dollars: true)
      : UsagePrice(cny: value, source: rate.$3);
}

const _stepSource = 'https://platform.stepfun.com/docs/zh/pricing/details';

/// Price per million characters, the currency, and where it was read.
typedef _PerMillion = (double price, bool usd, String source);

UsagePrice? _tts(UsageRecord r) {
  // SiliconFlow bills by UTF-8 bytes: ¥0.05 per thousand.
  if (r.provider == 'siliconflow' && r.model == 'FunAudioLLM/CosyVoice2-0.5B') {
    final bytes = r.textBytes;
    if (bytes == null) return null;
    return UsagePrice(
      cny: bytes * .05 / 1000,
      source: 'https://siliconflow.cn/pricing',
    );
  }
  final chars = r.characters;
  if (chars == null) return null;
  final _PerMillion? rate = switch ((r.provider, r.model)) {
    ('volcengine', 'seed-tts-2.0') => (300, false, _volcSource),
    ('volcengine', 'seed-tts-1.0') => (500, false, _volcSource),
    ('zhipu', 'glm-tts') => (200, false, 'https://open.bigmodel.cn/pricing'),
    ('stepfun', 'stepaudio-3-tts') => (95, false, _stepSource),
    ('stepfun', 'stepaudio-2.5-tts') => (580, false, _stepSource),
    ('openai', 'tts-1') => (
      15,
      true,
      'https://developers.openai.com/api/docs/pricing',
    ),
    ('together', 'hexgrad/Kokoro-82M') => (
      4,
      true,
      'https://docs.together.ai/docs/text-to-speech',
    ),
    // Flash and Turbo models; v2 Multilingual and v3/v4 cost twice that.
    ('elevenlabs', 'eleven_flash_v2_5' || 'eleven_turbo_v2_5') => (
      40,
      true,
      'https://elevenlabs.io/pricing/api',
    ),
    ('elevenlabs', 'eleven_multilingual_v2' || 'eleven_v3' || 'eleven_v4') => (
      80,
      true,
      'https://elevenlabs.io/pricing/api',
    ),
    _ => null,
  };
  if (rate == null) return null;
  final value = chars * rate.$1 / 1e6;
  return rate.$2
      ? UsagePrice(usd: value, source: rate.$3, dollars: true)
      : UsagePrice(cny: value, source: rate.$3);
}

/// Input text, input audio, output text, output audio per million tokens.
typedef _Realtime = (double, double, double, double);

UsagePrice? _realtime(UsageRecord r) {
  final inText = r.inputTextTokens, inAudio = r.inputAudioTokens;
  final outText = r.outputTextTokens, outAudio = r.outputAudioTokens;
  if (inText == null || inAudio == null || outText == null) return null;
  if (outAudio == null) return null;
  if (r.provider == 'qwen') {
    // No cache price is published for these models: never invent one.
    if ((r.cachedTokens ?? 0) > 0) return null;
    final region = _region(r.host);
    final _Realtime? rates = switch ((region, r.model)) {
      (
        'cn',
        'qwen-audio-3.0-realtime-plus' || 'qwen-audio-3.1-realtime-plus',
      ) =>
        (5, 40, 40, 150),
      ('cn', 'qwen-audio-3.0-realtime-flash') => (3, 30, 30, 100),
      ('intl', 'qwen-audio-3.0-realtime-plus') => (
        5.995,
        47.963,
        47.963,
        179.861,
      ),
      ('intl', 'qwen-audio-3.0-realtime-flash') => (
        3.372,
        33.724,
        33.724,
        112.413,
      ),
      ('intl', 'qwen-audio-3.1-realtime-plus') => (
        5.833,
        46.667,
        46.667,
        175.002,
      ),
      _ => null,
    };
    if (rates == null) return null;
    // Audio output replaces text output in Qwen's bill.
    final out = outAudio > 0 ? outAudio * rates.$4 : outText * rates.$3;
    return UsagePrice(
      cny: (inText * rates.$1 + inAudio * rates.$2 + out) / 1e6,
      source:
          'https://help.aliyun.com/zh/model-studio/${r.model.replaceAll('.', '-')}',
    );
  }
  // Cached input is priced as fresh input: an overestimate.
  final (_Realtime, String)? usd = switch ((r.provider, r.model)) {
    ('openai', 'gpt-realtime-2.1-mini') => (
      (.6, 10, 2.4, 20),
      'https://developers.openai.com/api/docs/pricing',
    ),
    ('openai', 'gpt-realtime-2.1') => (
      (4, 32, 24, 64),
      'https://developers.openai.com/api/docs/pricing',
    ),
    ('gemini', 'gemini-3.8-live') => (
      (.75, 3, 4.5, 12),
      'https://aistudio.google.com/docs/pricing',
    ),
    _ => null,
  };
  if (usd == null) return null;
  final rates = usd.$1;
  return UsagePrice(
    dollars: true,
    usd:
        (inText * rates.$1 +
            inAudio * rates.$2 +
            outText * rates.$3 +
            outAudio * rates.$4) /
        1e6,
    source: usd.$2,
  );
}
