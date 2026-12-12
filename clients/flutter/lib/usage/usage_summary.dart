import '../agent_core/model_presets.dart';
import 'usage_pricing.dart';
import 'usage_record.dart';

/// Totals of a set of records; money is kept per currency.
class UsageTotals {
  double cny = 0, usd = 0;
  int calls = 0;

  /// Paid calls with no price (unknown model, or size not reported).
  int unpriced = 0;

  /// Calls on a plan or a self-hosted service.
  int unbilled = 0;
  int inputTokens = 0, outputTokens = 0, characters = 0;

  /// Audio sent for recognition.
  int audioMs = 0;
  final services = <UsageService>{};
  String? source;

  /// Calls with a known price, even a price of nothing.
  int pricedCalls = 0;

  /// Of [pricedCalls], those priced in dollars.
  int dollarCalls = 0;

  bool get priced => pricedCalls > 0;

  /// Every call is on a plan or self-hosted.
  bool get allUnbilled => calls > 0 && unbilled == calls;

  /// Some calls carry no price.
  bool get partial => unpriced > 0;

  void add(UsageRecord r) {
    calls++;
    services.add(r.service);
    inputTokens += r.inputTokens ?? 0;
    outputTokens += r.outputTokens ?? 0;
    // Audio heard: a synthesizer's output is not recognition time.
    if (r.service == UsageService.asr) audioMs += r.audioMs ?? 0;
    characters += r.characters ?? 0;
    if (usageUnbilled(r)) {
      unbilled++;
      return;
    }
    final price = priceUsage(r);
    if (price == null) {
      unpriced++;
      return;
    }
    pricedCalls++;
    if (price.dollars) dollarCalls++;
    cny += price.cny;
    usd += price.usd;
    source ??= price.source;
  }
}

/// Which brand a record's provider belongs to: plans and regional sites
/// fold into one row.
String usageVendor(UsageRecord r) => switch (r.provider) {
  'deepseek' || 'deepseek-account' => 'deepseek',
  'qwen' || 'bailian-coding' => 'qwen',
  'ark' || 'ark-coding' || 'volcengine' => 'volcengine',
  'moonshot-cn' || 'moonshot-global' || 'kimi-coding' => 'moonshot',
  'zhipu' || 'zhipu-coding' || 'zai-coding' => 'zhipu',
  'minimax' || 'minimax-global' => 'minimax',
  'agnes-cn' || 'agnes-global' => 'agnes',
  'togetherKokoro' => 'together',
  'custom' => 'custom:${r.host}',
  final other => other,
};

/// A vendor's name for people.
String usageVendorLabel(String vendor, String language) {
  final zh = language == 'zh';
  if (vendor.startsWith('custom:')) {
    final host = vendor.substring(7);
    return host.isEmpty ? (zh ? '自定义服务' : 'Custom service') : host;
  }
  return switch (vendor) {
    'deepseek' => 'DeepSeek',
    'qwen' => zh ? '通义千问' : 'Qwen',
    'volcengine' => zh ? '火山引擎' : 'Volcengine',
    'moonshot' => 'Kimi',
    'zhipu' => zh ? '智谱' : 'Zhipu',
    'minimax' => 'MiniMax',
    'agnes' => 'Agnes',
    'stepfun' => zh ? '阶跃星辰' : 'StepFun',
    'gemini' => 'Gemini',
    'openai' => 'OpenAI',
    'openrouter' => 'OpenRouter',
    'siliconflow' => 'SiliconFlow',
    'groq' => 'Groq',
    'together' => 'Together',
    'mistral' => 'Mistral',
    'elevenlabs' => 'ElevenLabs',
    'chatgpt' => 'ChatGPT',
    'self_hosted' => zh ? '自建语音' : 'Self-hosted speech',
    _ => ModelPreset.byId(vendor)?.shortLabel(language) ?? vendor,
  };
}

String usageServiceLabel(UsageService s, String language) {
  final zh = language == 'zh';
  return switch (s) {
    UsageService.llm => zh ? '大模型' : 'Model',
    UsageService.asr => zh ? '识别' : 'Recognition',
    UsageService.tts => zh ? '合成' : 'Speech',
    UsageService.realtime => zh ? '实时语音' : 'Realtime voice',
  };
}

String usageFeatureLabel(UsageFeature f, String language) {
  final zh = language == 'zh';
  return switch (f) {
    UsageFeature.chat => zh ? '对话' : 'Chat',
    UsageFeature.call => zh ? '通话' : 'Calls',
    UsageFeature.dictation => zh ? '听写' : 'Dictation',
    UsageFeature.readAloud => zh ? '朗读' : 'Read aloud',
    UsageFeature.profile => zh ? '画像整理' : 'Profile',
    UsageFeature.diary => zh ? '每日日记' : 'Daily diary',
    UsageFeature.news => zh ? '资讯打分' : 'News ranking',
    UsageFeature.probe => zh ? '连接测试' : 'Connection tests',
    UsageFeature.other => zh ? '其他' : 'Other',
  };
}

/// Work the person did not start themselves.
bool usageFeatureBackground(UsageFeature f) =>
    f == UsageFeature.profile ||
    f == UsageFeature.diary ||
    f == UsageFeature.news;

/// One month of records, grouped every way the page shows them.
class UsageMonth {
  UsageMonth(this.records) {
    for (final r in records) {
      total.add(r);
      (vendors[usageVendor(r)] ??= UsageTotals()).add(r);
      (features[r.feature] ??= UsageTotals()).add(r);
    }
  }
  final List<UsageRecord> records;
  final total = UsageTotals();
  final vendors = <String, UsageTotals>{};
  final features = <UsageFeature, UsageTotals>{};

  /// Vendors by money (yuan first, then dollars), then by calls; vendors
  /// without a price last.
  List<MapEntry<String, UsageTotals>> get vendorsByCost =>
      vendors.entries.toList()..sort((a, b) => _byCost(a.value, b.value));

  List<MapEntry<UsageFeature, UsageTotals>> get featuresByCost =>
      features.entries.toList()..sort((a, b) => _byCost(a.value, b.value));

  static int _byCost(UsageTotals a, UsageTotals b) {
    if (a.priced != b.priced) return a.priced ? -1 : 1;
    final cny = b.cny.compareTo(a.cny);
    if (cny != 0) return cny;
    final usd = b.usd.compareTo(a.usd);
    return usd != 0 ? usd : b.calls.compareTo(a.calls);
  }

  /// [vendor]'s records by service, then model.
  Map<UsageService, Map<String, UsageTotals>> models(String vendor) {
    final out = <UsageService, Map<String, UsageTotals>>{};
    for (final r in records.where((r) => usageVendor(r) == vendor)) {
      ((out[r.service] ??= {})[r.model] ??= UsageTotals()).add(r);
    }
    return out;
  }
}
