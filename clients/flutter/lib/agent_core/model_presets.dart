// Derived from Mika (https://github.com/wangzan101/Mika, Apache-2.0, commit 5f630d9),
// Copyright 2026 wangzan101. Modified by NearSide: preset catalogue and capability
// defaults ported from ProviderPresets.kt; NearSide keeps its own ids, endpoints and
// OpenAI-compatible routes for Anthropic and Gemini.
import 'package:flutter/foundation.dart' show TargetPlatform;

import 'model_catalog.dart';
import 'model_client.dart';

/// What a preset assumes about its models until a listing says otherwise.
class ProviderCapabilities {
  const ProviderCapabilities({
    this.toolCalls = true,
    this.vision = false,
    this.contextTokens = 64000,
    this.reasoning = false,
  });
  final bool toolCalls, vision, reasoning;
  final int contextTokens;
}

/// Placeholder bearer for services that need no key (a custom loopback
/// address): NearSide's client and credential store require a value.
const keylessServiceKey = 'not-needed';

/// A provider with a fixed endpoint: the user only pastes a key.
/// `recommendedModels` are offline fallbacks; `/models` is the source of truth.
///
/// [providerKind] is the provider's own API family. [protocol] is what NearSide's
/// model client speaks to [endpoint]; Anthropic and Gemini stay on their
/// OpenAI-compatible routes because the client has no Messages or
/// generateContent adapter, and OpenAI stays on Chat Completions so saved
/// settings keep working.
class ModelPreset {
  const ModelPreset({
    required this.id,
    required this.name,
    required this.endpoint,
    required this.recommendedModels,
    required this.keyUrl,
    this.nameEn,
    this.protocol = ModelProtocol.chatCompletions,
    this.noteZh,
    this.noteEn,
    this.providerKind = ProviderKind.openAiCompat,
    this.capabilities = const ProviderCapabilities(),
    this.sessionHeader,
    this.familyTokens = const [],
  });
  final String id, name, endpoint, keyUrl;

  /// [name] for English readers, when [name] is written in Chinese.
  final String? nameEn;
  final List<String> recommendedModels;
  final ModelProtocol protocol;
  final String? noteZh, noteEn;
  final ProviderKind providerKind;
  final ProviderCapabilities capabilities;

  /// Request header the provider requires for the conversation session id.
  final String? sessionHeader;

  /// Lower-case words found in this provider's own model names; its own models
  /// are tried first when a key lists other vendors' models too.
  final List<String> familyTokens;

  /// The name in the reader's language (`zh` or `en`).
  String label(String language) => language == 'zh' ? name : nameEn ?? name;

  /// The brand alone, for tight places such as the provider chips: 「Qwen」
  /// for 阿里云百炼 (Qwen). [international] says which of a brand's two
  /// sites this is; a plan says so through its own badge.
  String shortLabel(String language) {
    final short = _shortNames[id];
    if (short == null) return label(language);
    return language == 'zh' ? short.$1 : short.$2;
  }

  /// The overseas site of a brand that also has a mainland one.
  bool get international => _international.contains(id);

  /// Whether NearSide's chat on [platform] can use this provider. The session id
  /// header is sent only by the Dart model client; iOS chats through the native
  /// transfer (`IosModelClient`), which does not send it, so every request to a
  /// provider that requires one would be refused there.
  bool availableOn(TargetPlatform platform) =>
      sessionHeader == null || platform != TargetPlatform.iOS;

  /// Matches a saved endpoint whether it is a Base URL or a complete route.
  static ModelPreset? forEndpoint(String endpoint) {
    final wanted = _normalize(endpoint);
    for (final preset in modelPresets) {
      if (_normalize(preset.endpoint) == wanted) return preset;
    }
    final moved = _movedEndpoints[wanted];
    return moved == null ? null : byId(moved);
  }

  /// Addresses a provider has moved away from but still serves, by preset:
  /// settings saved with them keep their preset (and its session header).
  static const _movedEndpoints = {
    'https://opencode.ai/zen/go/v1': 'opencode-go',
  };

  /// A preset whose host equals the host of [url], whatever the path: someone
  /// who typed a vendor's official address is offered that preset.
  static ModelPreset? forHost(String url) {
    final host = Uri.tryParse(url.trim())?.host.toLowerCase();
    if (host == null || host.isEmpty) return null;
    for (final preset in modelPresets) {
      if (preset.endpoint.isEmpty) continue;
      if (Uri.parse(preset.endpoint).host.toLowerCase() == host) return preset;
    }
    return null;
  }

  /// The coding-plan preset to use instead of [presetId] when [key] is
  /// recognisably that plan's own key: a plan key only works at the plan's
  /// address, so pasting it on the pay-as-you-go preset would only fail.
  static ModelPreset? planFor(String? presetId, String key) {
    final plan = _planPrefixes[presetId];
    if (plan == null || !key.trim().startsWith(plan.$1)) return null;
    return byId(plan.$2);
  }

  static const _planPrefixes = {'qwen': ('sk-sp-', 'bailian-coding')};

  /// Pay-as-you-go presets whose provider also sells a coding plan at another
  /// address, by the plan's preset.
  static const _planSiblings = {
    'qwen': 'bailian-coding',
    'zhipu': 'zhipu-coding',
    'ark': 'ark-coding',
  };
  // Command Code is left out: it draws on plan credits, then bought ones,
  // so no single answer fits.
  static const _planOnly = {'zai-coding', 'kimi-coding', 'opencode-go'};

  /// The pay-as-you-go preset whose chip [id] is folded into: a plan sold
  /// beside pay-as-you-go is one choice, and the key decides which address it
  /// goes to. Null for a preset that has its own chip.
  static String? chipOf(String id) {
    for (final MapEntry(key: pay, value: plan) in _planSiblings.entries) {
      if (plan == id) return pay;
    }
    return null;
  }

  /// The other half of a folded pay-as-you-go and plan pair.
  static ModelPreset? billingSibling(String? id) {
    if (id == null) return null;
    final plan = _planSiblings[id];
    if (plan != null) return byId(plan);
    final pay = chipOf(id);
    return pay == null ? null : byId(pay);
  }

  /// Whether the app can tell from the key alone, or with one small request,
  /// which half of the pair [id] belongs to a key.
  static bool detectsBilling(String id) {
    final pay = chipOf(id) ?? id;
    return _planPrefixes.containsKey(pay) || planCheckFor(pay) != null;
  }

  /// The pay-as-you-go preset a plan key typed on the plan's preset belongs
  /// to instead: a plan known by its key prefix whose key lacks the prefix.
  static ModelPreset? payFor(String? presetId, String key) {
    for (final MapEntry(key: pay, value: (prefix, plan))
        in _planPrefixes.entries) {
      if (plan != presetId) continue;
      final k = key.trim();
      return k.isEmpty || k.startsWith(prefix) ? null : byId(pay);
    }
    return null;
  }

  /// How a key at one address is paid for, where that address takes both
  /// plan and pay-as-you-go keys and only the key tells them apart.
  static Billing? billingOfKey(String? presetId, String key) {
    final prefix = _sharedAddressPlanPrefixes[presetId];
    final k = key.trim();
    if (prefix == null || k.isEmpty) return null;
    return k.startsWith(prefix) ? Billing.plan : Billing.payAsYouGo;
  }

  static const _sharedAddressPlanPrefixes = {
    'minimax': 'sk-cp-',
    'minimax-global': 'sk-cp-',
  };

  /// How a preset is paid for, where its provider sells both a plan and
  /// pay-as-you-go; null where that question does not arise.
  static Billing? billingOf(String? presetId) {
    if (presetId == null) return null;
    if (_planOnly.contains(presetId) || _planSiblings.containsValue(presetId)) {
      return Billing.plan;
    }
    return _planSiblings.containsKey(presetId) ? Billing.payAsYouGo : null;
  }

  /// Providers whose plan and pay-as-you-go accept the same key: only a small
  /// request to the plan's address tells them apart. [model] is one the plan
  /// serves.
  static ({ModelPreset plan, ModelPreset payAsYouGo, String model})?
  planCheckFor(String? presetId) {
    const checks = {'zhipu': ('zhipu-coding', 'glm-4.5-air')};
    for (final MapEntry(key: payId, value: (planId, model)) in checks.entries) {
      if (presetId != payId && presetId != planId) continue;
      final plan = byId(planId), pay = byId(payId);
      if (plan == null || pay == null) return null;
      return (plan: plan, payAsYouGo: pay, model: model);
    }
    return null;
  }

  static ModelPreset? byId(String id) {
    for (final preset in [...modelPresets, deepSeekAccountPreset]) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  /// The preset an account sign-in of kind [auth] belongs to: its name,
  /// models and fixed API. Looked up from the recorded kind, never from an
  /// address; null for a pasted key.
  static ModelPreset? forAccount(CredentialAuth auth) => switch (auth) {
    CredentialAuth.deepSeekAccount => deepSeekAccountPreset,
    CredentialAuth.kimiAccount => byId('kimi-coding'),
    CredentialAuth.bearer => null,
  };

  static String _normalize(String endpoint) => endpoint
      .trim()
      .replaceFirst(RegExp(r'/(chat/completions|responses)/?$'), '')
      .replaceFirst(RegExp(r'/$'), '');
}

/// Presets ordered for the active interface language: China-first when
/// `language` starts with `zh`, Global-first otherwise.
List<ModelPreset> orderedModelPresets(String language) {
  const globalOrder = [
    'openai',
    'gemini',
    'anthropic',
    'openrouter',
    'xai',
    'groq',
    'mistral',
    'deepseek',
    'qwen',
    'moonshot-global',
    'agnes-global',
    'zai-coding',
    'kimi-coding',
    'minimax-global',
    'opencode-go',
    'commandcode',
    'stepfun',
    'zhipu',
    'zhipu-coding',
    'ark',
    'ark-coding',
    'moonshot-cn',
    'agnes-cn',
    'minimax',
    'bailian-coding',
    'hunyuan',
    'qianfan',
    'siliconflow',
  ];
  const chinaOrder = [
    'qwen',
    'deepseek',
    'moonshot-cn',
    'ark',
    'zhipu',
    'bailian-coding',
    'zhipu-coding',
    'kimi-coding',
    'ark-coding',
    'stepfun',
    'minimax',
    'agnes-cn',
    'hunyuan',
    'qianfan',
    'siliconflow',
    'openai',
    'gemini',
    'anthropic',
    'openrouter',
    'xai',
    'groq',
    'mistral',
    'moonshot-global',
    'agnes-global',
    'zai-coding',
    'minimax-global',
    'opencode-go',
    'commandcode',
  ];
  final order = language.toLowerCase().startsWith('zh')
      ? chinaOrder
      : globalOrder;
  final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
  final index = {
    for (var i = 0; i < modelPresets.length; i++) modelPresets[i].id: i,
  };
  return [...modelPresets]..sort((a, b) {
    final cmp = (rank[a.id] ?? 999).compareTo(rank[b.id] ?? 999);
    return cmp != 0 ? cmp : index[a.id]!.compareTo(index[b.id]!);
  });
}

/// A DeepSeek Platform account: the token from signing in is sent in its own
/// header ([CredentialAuth.deepSeekAccount], recorded with the credential) and
/// the requests are paid from the account balance. Not in [modelPresets]: it
/// is never offered for a pasted key, and its address names no preset.
const deepSeekAccountPreset = ModelPreset(
  id: 'deepseek-account',
  name: 'DeepSeek 账号',
  nameEn: 'DeepSeek account',
  endpoint: 'https://api.deepseek.com/v1',
  recommendedModels: ['deepseek-flash', 'deepseek-v4-pro'],
  keyUrl: 'https://platform.deepseek.com/',
  noteZh: '用 DeepSeek 开放平台账号登录，从账号余额扣费，不用 API Key。',
  noteEn:
      'Sign in with a DeepSeek Platform account; billed to its balance, no API key.',
  capabilities: ProviderCapabilities(contextTokens: 128000),
  familyTokens: ['deepseek'],
);

const modelPresets = <ModelPreset>[
  ModelPreset(
    id: 'openai',
    name: 'OpenAI',
    endpoint: 'https://api.openai.com/v1',
    recommendedModels: ['gpt-4.1-mini', 'gpt-4.1'],
    keyUrl: 'https://platform.openai.com/api-keys',
    providerKind: ProviderKind.openAiResponses,
    capabilities: ProviderCapabilities(vision: true, contextTokens: 400000),
    familyTokens: ['gpt'],
  ),
  ModelPreset(
    id: 'openrouter',
    name: 'OpenRouter',
    endpoint: 'https://openrouter.ai/api/v1',
    recommendedModels: ['openai/gpt-4.1-mini'],
    keyUrl: 'https://openrouter.ai/settings/keys',
  ),
  ModelPreset(
    id: 'anthropic',
    name: 'Anthropic (Claude)',
    endpoint: 'https://api.anthropic.com/v1',
    recommendedModels: ['claude-sonnet-5-5', 'claude-haiku-5-5'],
    keyUrl: 'https://console.anthropic.com/settings/keys',
    noteZh: '使用 Anthropic 的 OpenAI 兼容接口，部分高级功能不可用。',
    noteEn:
        'Uses Anthropic\'s OpenAI-compatible endpoint; some advanced features are unavailable.',
    providerKind: ProviderKind.anthropic,
    capabilities: ProviderCapabilities(vision: true, contextTokens: 200000),
    familyTokens: ['claude'],
  ),
  ModelPreset(
    id: 'gemini',
    name: 'Google Gemini',
    endpoint: 'https://generativelanguage.googleapis.com/v1beta/openai',
    recommendedModels: [
      'gemini-4-hydrogen',
      'gemini-3.5-flash',
      'gemini-3.5-flash-lite',
    ],
    keyUrl: 'https://aistudio.google.com/apikey',
    providerKind: ProviderKind.gemini,
    capabilities: ProviderCapabilities(vision: true, contextTokens: 128000),
    familyTokens: ['gemini'],
  ),
  ModelPreset(
    id: 'xai',
    name: 'xAI (Grok)',
    endpoint: 'https://api.x.ai/v1',
    recommendedModels: ['grok-4'],
    keyUrl: 'https://console.x.ai',
    capabilities: ProviderCapabilities(vision: true, contextTokens: 256000),
    familyTokens: ['grok'],
  ),
  ModelPreset(
    id: 'deepseek',
    name: 'DeepSeek',
    endpoint: 'https://api.deepseek.com',
    recommendedModels: ['deepseek-flash'],
    keyUrl: 'https://platform.deepseek.com/api_keys',
    familyTokens: ['deepseek'],
  ),
  ModelPreset(
    id: 'qwen',
    name: '阿里云百炼 (Qwen)',
    nameEn: 'Alibaba Bailian (Qwen)',
    endpoint: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    recommendedModels: ['qwen3.7-plus', 'qwen-plus', 'qwen-flash'],
    keyUrl: 'https://bailian.console.aliyun.com/?apiKey=1',
    familyTokens: ['qwen'],
  ),
  ModelPreset(
    id: 'moonshot-cn',
    name: 'Moonshot Kimi (国内站)',
    nameEn: 'Moonshot Kimi (China)',
    endpoint: 'https://api.moonshot.cn/v1',
    recommendedModels: ['kimi-k2.6'],
    keyUrl: 'https://platform.moonshot.cn/console/api-keys',
    noteZh: '国内站与国际站的密钥互不通用。',
    noteEn:
        'Keys from the China and international sites are not interchangeable.',
    familyTokens: ['kimi', 'moonshot'],
  ),
  ModelPreset(
    id: 'moonshot-global',
    name: 'Moonshot Kimi (International)',
    endpoint: 'https://api.moonshot.ai/v1',
    recommendedModels: ['kimi-k2.6'],
    keyUrl: 'https://platform.moonshot.ai/console/api-keys',
    noteZh: '国内站与国际站的密钥互不通用。',
    noteEn:
        'Keys from the China and international sites are not interchangeable.',
    familyTokens: ['kimi', 'moonshot'],
  ),
  // Agnes: the same models on two sites with separate accounts; the China
  // site requires real-name verification. Thinking is off unless asked for.
  ModelPreset(
    id: 'agnes-cn',
    name: 'Agnes AI (国内站)',
    nameEn: 'Agnes AI (China)',
    endpoint: 'https://api.agnes-ai.cn/v1',
    recommendedModels: ['agnes-3.0-flash'],
    keyUrl: 'https://platform.agnes-ai.cn/settings/apiKeys',
    noteZh: '国内站账号需实名认证；国内站与国际站的密钥互不通用。',
    noteEn:
        'China-site accounts need real-name verification; keys from the China and international sites are not interchangeable.',
    capabilities: ProviderCapabilities(contextTokens: 512000, reasoning: true),
    familyTokens: ['agnes'],
  ),
  ModelPreset(
    id: 'agnes-global',
    name: 'Agnes AI (International)',
    endpoint: 'https://apihub.agnes-ai.com/v1',
    recommendedModels: ['agnes-3.0-flash'],
    keyUrl: 'https://platform.agnes-ai.com',
    noteZh: '国内站与国际站的密钥互不通用。',
    noteEn:
        'Keys from the China and international sites are not interchangeable.',
    capabilities: ProviderCapabilities(contextTokens: 512000, reasoning: true),
    familyTokens: ['agnes'],
  ),
  ModelPreset(
    id: 'zhipu',
    name: '智谱 GLM',
    nameEn: 'Zhipu GLM',
    endpoint: 'https://open.bigmodel.cn/api/paas/v4',
    recommendedModels: ['glm-4.5-air', 'glm-4.5'],
    keyUrl: 'https://open.bigmodel.cn/usercenter/proj-mgmt/apikeys',
    familyTokens: ['glm'],
  ),
  ModelPreset(
    id: 'ark',
    name: '火山方舟 (豆包)',
    nameEn: 'Volcano Ark (Doubao)',
    endpoint: 'https://ark.cn-beijing.volces.com/api/v3',
    recommendedModels: [],
    keyUrl: 'https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey',
    noteZh: '模型名填写方舟控制台里的模型 ID 或推理接入点 ID（ep-…）。',
    noteEn:
        'Enter the model ID or inference endpoint ID (ep-…) from the Ark console.',
    capabilities: ProviderCapabilities(vision: true, contextTokens: 128000),
    familyTokens: ['doubao'],
  ),
  ModelPreset(
    id: 'siliconflow',
    name: 'SiliconFlow',
    endpoint: 'https://api.siliconflow.cn/v1',
    recommendedModels: ['Qwen/Qwen3-235B-A22B-Instruct-2507'],
    keyUrl: 'https://cloud.siliconflow.cn/account/ak',
  ),
  ModelPreset(
    id: 'stepfun',
    name: 'StepFun 阶跃星辰',
    nameEn: 'StepFun',
    endpoint: 'https://api.stepfun.com/v1',
    recommendedModels: ['step-2-mini'],
    keyUrl: 'https://platform.stepfun.com/interface-key',
    familyTokens: ['step'],
  ),
  ModelPreset(
    id: 'minimax',
    name: 'MiniMax',
    endpoint: 'https://api.minimax.cn/v1',
    recommendedModels: [],
    // TODO: link the API-key page once its address is confirmed; the console
    // home stays until then rather than a guessed path.
    keyUrl: 'https://platform.minimaxi.com/',
    noteZh: '国内站；Token Plan 的 sk-cp- 套餐 Key 也填这里。思考内容默认写在回复正文的 <think> 里。',
    noteEn:
        'China site; a Token Plan key (sk-cp-…) works here too. Reasoning is written inside <think> tags in the reply by default.',
    capabilities: ProviderCapabilities(vision: true, contextTokens: 200000),
    familyTokens: ['minimax'],
  ),
  ModelPreset(
    id: 'minimax-global',
    name: 'MiniMax (International)',
    endpoint: 'https://api.minimax.io/v1',
    recommendedModels: [],
    // TODO: link the API-key page once its address is confirmed.
    keyUrl: 'https://platform.minimax.io/',
    noteZh: '国际站；Token Plan 的 sk-cp- 套餐 Key 也填这里，按套餐额度扣。',
    noteEn:
        'International site; a Token Plan key (sk-cp-…) works here too and draws on the plan.',
    capabilities: ProviderCapabilities(vision: true, contextTokens: 200000),
    familyTokens: ['minimax'],
  ),
  // Coding plans: a monthly plan whose own key works only at its own address.
  // A pay-as-you-go key is refused there, and a plan key sent to the ordinary
  // address is billed separately instead of drawing on the plan.
  ModelPreset(
    id: 'zhipu-coding',
    name: '智谱 GLM Coding Plan',
    nameEn: 'Zhipu GLM Coding Plan',
    endpoint: 'https://open.bigmodel.cn/api/coding/paas/v4',
    recommendedModels: [],
    keyUrl: 'https://open.bigmodel.cn/usercenter/proj-mgmt/apikeys',
    noteZh: '国内站编程套餐，按套餐额度扣，不走余额。',
    noteEn: 'China-site coding plan; draws on the plan quota, not the balance.',
    familyTokens: ['glm'],
  ),
  ModelPreset(
    id: 'zai-coding',
    name: 'Z.ai GLM Coding Plan',
    endpoint: 'https://api.z.ai/api/coding/paas/v4',
    recommendedModels: [],
    // TODO: link the API-key page once its address is confirmed.
    keyUrl: 'https://z.ai/',
    noteZh: '国际站编程套餐，Key 与国内站互不通用。',
    noteEn:
        'International coding plan; keys are not interchangeable with the China site.',
    familyTokens: ['glm'],
  ),
  ModelPreset(
    id: 'bailian-coding',
    name: '阿里云百炼 Coding Plan',
    nameEn: 'Alibaba Bailian Coding Plan',
    endpoint: 'https://coding.dashscope.aliyuncs.com/v1',
    recommendedModels: [],
    // TODO: link the Coding Plan page once its address is confirmed.
    keyUrl: 'https://bailian.console.aliyun.com/',
    noteZh: '套餐专用 Key（sk-sp- 开头），模型名要和套餐页列出的完全一致。',
    noteEn:
        'Plan-only key (starts with sk-sp-); model names must match the plan page exactly.',
  ),
  ModelPreset(
    id: 'ark-coding',
    name: '火山方舟 Coding Plan',
    nameEn: 'Volcano Ark Coding Plan',
    endpoint: 'https://ark.cn-beijing.volces.com/api/coding/v3',
    recommendedModels: ['ark-code-latest'],
    keyUrl: 'https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey',
    noteZh: '一份套餐可用豆包、GLM、Kimi、MiniMax 等；Agent Plan 是另一套地址，不能混用。',
    noteEn:
        'One plan covers Doubao, GLM, Kimi, MiniMax and more; the Agent Plan uses a different address.',
  ),
  ModelPreset(
    id: 'kimi-coding',
    name: 'Kimi Code 会员',
    nameEn: 'Kimi Code membership',
    endpoint: 'https://api.kimi.com/coding/v1',
    recommendedModels: ['kimi-for-coding'],
    // TODO: link the membership key console once its address is confirmed.
    keyUrl: 'https://www.kimi.com/code',
    noteZh: '可以用 Kimi 账号登录，也可以贴会员控制台生成的 Key。',
    noteEn:
        'Sign in with your Kimi account, or paste a key from the membership console.',
    familyTokens: ['kimi'],
  ),
  ModelPreset(
    id: 'hunyuan',
    name: '腾讯混元',
    nameEn: 'Tencent Hunyuan',
    endpoint: 'https://tokenhub.tencentmaas.com/v1',
    recommendedModels: [],
    // TODO: link the TokenHub API-key page once its address is confirmed; the
    // console home stays until then rather than a guessed path.
    keyUrl: 'https://console.cloud.tencent.com/',
    noteZh: '混元的新模型在 TokenHub 上，旧的 api.hunyuan.cloud.tencent.com 不再上新模型。',
    noteEn:
        'New Hunyuan models are served from TokenHub; the older api.hunyuan.cloud.tencent.com no longer gets new models.',
    capabilities: ProviderCapabilities(contextTokens: 256000),
    familyTokens: ['hunyuan'],
  ),
  ModelPreset(
    id: 'qianfan',
    name: '百度千帆',
    nameEn: 'Baidu Qianfan',
    endpoint: 'https://qianfan.baidubce.com/v2',
    recommendedModels: [],
    keyUrl: 'https://console.bce.baidu.com/qianfan/ais/console/apiKey',
    noteZh: 'Key 是控制台生成的 bce-v3/… 那一串，按 Bearer 发送。',
    noteEn:
        'The key is the bce-v3/… string generated in the console, sent as a Bearer token.',
    familyTokens: ['ernie'],
  ),
  ModelPreset(
    id: 'opencode-go',
    name: 'OpenCode Go',
    endpoint: 'https://opencode.ai/inference/go/v1',
    recommendedModels: [],
    keyUrl: 'https://opencode.ai/auth',
    noteZh:
        '订阅制，一个 Key 用多家模型；每个请求都要带对话的会话号。Go 不含 Opus、Sonnet，免费模型只能在 OpenCode 里用。',
    noteEn:
        'Subscription: one key for models from several vendors; every request carries a session id. Go has no Opus or Sonnet, and its free models work only inside OpenCode.',
    sessionHeader: 'x-opencode-session',
  ),
  ModelPreset(
    id: 'commandcode',
    name: 'Command Code',
    endpoint: 'https://api.commandcode.ai/provider/v1',
    recommendedModels: ['deepseek/deepseek-v4.1-flash'],
    keyUrl: 'https://commandcode.ai/settings/keys',
    noteZh:
        '要 GOAT 及以上套餐或另买的额度，\$1 的 Go 套餐不能用 API；Claude 系模型只走 Messages 接口，暂时用不了。',
    noteEn:
        'Needs GOAT or higher, or purchased credits; the \$1 Go plan has no API access. Claude models are served only over the Messages API and are not available yet.',
  ),
  ModelPreset(
    id: 'mistral',
    name: 'Mistral',
    endpoint: 'https://api.mistral.ai/v1',
    recommendedModels: ['mistral-small-latest'],
    keyUrl: 'https://console.mistral.ai/api-keys',
    capabilities: ProviderCapabilities(vision: true, contextTokens: 128000),
    familyTokens: ['mistral'],
  ),
  ModelPreset(
    id: 'groq',
    name: 'Groq',
    endpoint: 'https://api.groq.com/openai/v1',
    recommendedModels: [],
    keyUrl: 'https://console.groq.com/keys',
    capabilities: ProviderCapabilities(contextTokens: 128000),
  ),
];

enum Billing { plan, payAsYouGo }

/// What a request to a coding plan's address said about the account: it has
/// the plan, it has none (Zhipu's 429 with code 1113), or nothing certain.
enum PlanAnswer { hasPlan, noPlan, unknown }

/// Brand names short enough for a chip, by preset id: (中文, English).
const _shortNames = <String, (String, String)>{
  'openai': ('OpenAI', 'OpenAI'),
  'openrouter': ('OpenRouter', 'OpenRouter'),
  'anthropic': ('Claude', 'Claude'),
  'gemini': ('Gemini', 'Gemini'),
  'xai': ('Grok', 'Grok'),
  'deepseek': ('DeepSeek', 'DeepSeek'),
  'qwen': ('Qwen', 'Qwen'),
  'bailian-coding': ('Qwen', 'Qwen'),
  'moonshot-cn': ('Kimi', 'Kimi'),
  'moonshot-global': ('Kimi', 'Kimi'),
  'agnes-cn': ('Agnes', 'Agnes'),
  'agnes-global': ('Agnes', 'Agnes'),
  'kimi-coding': ('Kimi Code', 'Kimi Code'),
  'zhipu': ('GLM', 'GLM'),
  'zhipu-coding': ('GLM', 'GLM'),
  'zai-coding': ('GLM', 'GLM'),
  'ark': ('豆包', 'Doubao'),
  'ark-coding': ('豆包', 'Doubao'),
  'siliconflow': ('SiliconFlow', 'SiliconFlow'),
  'stepfun': ('阶跃', 'StepFun'),
  'minimax': ('MiniMax', 'MiniMax'),
  'minimax-global': ('MiniMax', 'MiniMax'),
  'hunyuan': ('混元', 'Hunyuan'),
  'qianfan': ('千帆', 'Qianfan'),
  'opencode-go': ('OpenCode Go', 'OpenCode Go'),
  'commandcode': ('Command Code', 'Command Code'),
  'mistral': ('Mistral', 'Mistral'),
  'groq': ('Groq', 'Groq'),
};

const _international = {
  'moonshot-global',
  'agnes-global',
  'minimax-global',
  'zai-coding',
};
