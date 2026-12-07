// Derived from Mika (https://github.com/wangzan101/Mika, Apache-2.0, commit 5f630d9),
// Copyright 2026 wangzan101. Modified by Nova: ModelSetupCopy / ModelsCopy
// wording reused with Nova's name and bilingual (zh/en) lookups.
import '../agent_core/model_catalog.dart';
import '../agent_core/model_presets.dart';
import '../agent_core/model_probe.dart';

/// Wording for the provider setup and provider detail pages, in one place.
class ProviderSetupCopy {
  const ProviderSetupCopy(this.language);
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  // Pages and groups.
  String get setupTitle => t('配置密钥', 'Configure keys');
  String get providers => t('服务商', 'Providers');
  String get addProvider => t('添加服务商', 'Add a provider');
  String get accountGroup => t('用账号登录 · 不用填 Key', 'Sign in · no key needed');
  String get keyGroup => t('填 API Key', 'Use an API key');
  String get chatGptRowSubtitle =>
      t('用 Plus / Pro 套餐的额度', 'Use your Plus / Pro plan allowance');
  String get inUse => t('正在使用', 'In use');
  String get planBilling => t('套餐', 'Plan');
  String get payAsYouGoBilling => t('按量', 'Pay as you go');

  /// Says how the saved key will be paid for, where the provider sells both.
  String? billingNote(ModelPreset? preset) =>
      switch (ModelPreset.billingOf(preset?.id)) {
        Billing.plan => t(
          '按${preset!.label('zh')}的套餐额度用，不从余额扣费。',
          'Uses your ${preset.label('en')} quota, not your balance.',
        ),
        Billing.payAsYouGo => t(
          '按量付费，用量从账户余额扣。',
          'Pay as you go: usage comes out of your account balance.',
        ),
        null => null,
      };
  // Billing row under the key field, for providers that sell a plan.
  String get billingIdle => t(
    '贴 Key 后自动判断扣套餐还是扣余额',
    'Paste a key to see whether it uses a plan or your balance',
  );
  String billingChecking(String plan) =>
      t('正在确认这把 Key 有没有开 $plan…', 'Checking whether this key has $plan…');
  String billingPlan(String plan) =>
      t('$plan · 扣套餐额度', '$plan · uses your plan quota');
  String get billingPayTitle =>
      t('按量付费 · 扣账户余额', 'Pay as you go · uses your balance');
  String get billingPlanNoBalance => t('不扣余额', 'Not your balance');
  String get billingPlanSwitch =>
      t('不扣余额，点这里改成按量', 'Not your balance. Tap to use pay as you go');
  String billingPayDetected(String plan) =>
      t('这把 Key 没开 $plan，点这里改', 'This key has no $plan. Tap to change');
  String billingUnknown(String plan) => t(
    '没能确认这把 Key 有没有开 $plan，点这里手动选',
    'Could not tell whether this key has $plan. Tap to choose',
  );
  String billingPayChoose(String plan) =>
      t('开了 $plan 的点这里切换', 'Tap if you have $plan');
  String get planBadge => t('套餐', 'Plan');
  String get planTipsTitle => t('开始前', 'Before you start');

  /// Up to three things that trip people up with a plan, by preset id.
  List<String> planTips(String? presetId) => switch (presetId) {
    'zhipu-coding' => [
      t(
        '额度每 5 小时刷新一次，另有每周上限',
        'Quota refreshes every 5 hours, with a weekly cap',
      ),
      t('只能用套餐里的 GLM 模型', 'Only the GLM models in the plan'),
    ],
    'zai-coding' => [
      t(
        '额度每 5 小时刷新一次，另有每周上限',
        'Quota refreshes every 5 hours, with a weekly cap',
      ),
      t('Key 和国内站智谱不通用', 'Keys do not work on the China site'),
    ],
    'bailian-coding' => [
      t('用 sk-sp- 开头的套餐专用 Key', 'Use the plan key that starts with sk-sp-'),
      t('模型名要和套餐页上写的完全一致', 'Model names must match the plan page exactly'),
    ],
    'ark-coding' => [
      t(
        '一份套餐能用豆包、GLM、Kimi、MiniMax 等',
        'One plan covers Doubao, GLM, Kimi, MiniMax and more',
      ),
      t('Agent Plan 是另一个地址，不能混用', 'The Agent Plan uses a different address'),
    ],
    'kimi-coding' => [
      t(
        '也可以直接用 Kimi 账号登录，不用填 Key',
        'You can also sign in with your Kimi account',
      ),
    ],
    'opencode-go' => [
      t(
        '在控制台 Account → API keys 里新建 Key',
        'Create a key under Account → API keys in the console',
      ),
      t(
        '不含 Opus、Sonnet；免费模型在这里调不了',
        'No Opus or Sonnet; free models only work inside OpenCode',
      ),
      t(
        '5 小时最多用掉月额度的 20%，每周 50%',
        'Up to 20% of the monthly quota per 5 hours, 50% per week',
      ),
    ],
    'commandcode' => [
      t(
        '要 GOAT 及以上套餐或另买的额度，\$1 的 Go 套餐不能用 API',
        'Needs GOAT or higher, or purchased credits; the \$1 Go plan has no API access',
      ),
      t('Claude 系模型暂不可用', 'Claude models are not available yet'),
    ],
    _ => const [],
  };

  String get manageCredentials => t('管理服务密钥', 'Manage provider credentials');

  // Form.
  String get apiKey => t('API 密钥', 'API key');
  String get keyHint => t('粘贴服务商给的 Key', 'Paste the key from the provider');
  String get keyOptional => t('本地服务可不填', 'Optional for local services');
  String get keysStayHere => t(
    'Key 只存在这台手机，所有空间共用。',
    'Keys stay on this phone, shared by every Space.',
  );
  String get show => t('显示', 'Show');
  String get showKey => t('显示密钥', 'Show key');
  String get hide => t('隐藏', 'Hide');
  String get baseUrl => t('接口地址', 'API URL');
  String get baseUrlHelp =>
      t('支持 Base URL 或完整接口地址', 'Base URL or full endpoint URL');
  String get protocol => t('接口', 'API');
  String get modelName => t('模型名', 'Model name');
  String get custom => t('自定义（OpenAI 兼容）', 'Custom (OpenAI-compatible)');
  String get getKey => t('去获取 API 密钥', 'Get an API key');
  String get testAndSave => t('测试并保存', 'Test and save');
  String get testing => t('正在测试…', 'Testing…');
  String get testNote => t(
    '会让一个模型试着调用工具来验证 Key，不会切换你正在用的模型。没有模型回应就不保存。',
    'One model is asked to call a tool to check the key. Your current model stays the same. Nothing is saved if no model answers.',
  );
  String get manualOn => t('手动填写模型名', 'Enter a model name');
  String get manualOff => t('不填模型名', 'Don’t enter a model name');
  String get manualNote => t(
    '只用这个模型试调用，通了才保存。',
    'Only this model is tried; it is saved if the call works.',
  );
  String get noListCustom => t(
    '这个地址列不出模型：可能这家不提供模型列表，也可能地址填错了。填一个模型名再点「测试并保存」，用它试调用一次就知道。',
    'This address lists no models: the provider may not offer a list, or the URL may be wrong. Enter a model name and tap Test and save to try it.',
  );
  String get noListPreset => t(
    '这家没有列出模型。填一个模型名再点「测试并保存」，用它试调用一次，通了才保存。',
    'This provider listed no models. Enter a model name and tap Test and save; it is saved only if the call works.',
  );
  String get urlNeed => t('请填写接口地址', 'Enter the API URL');
  String get urlScheme => t(
    '接口地址要以 http:// 或 https:// 开头',
    'The API URL must start with http:// or https://',
  );
  String get urlUnencrypted => t(
    '这个地址不加密，API Key 和对话内容可能被同一网络里的人看到。Nova 只连接 https 地址或这台手机自己。',
    'This address is not encrypted, so the key and chat could be seen by others on the network. Nova only connects over https or to this phone itself.',
  );
  String presetMatch(String name) => t(
    '这是「$name」的官方地址，用它的预设更省事：地址和接口类型都已填好。',
    'This is the official address of “$name”. Using its preset is easier: the URL and API type are filled in.',
  );
  String usePreset(String name) => t('改用「$name」预设', 'Use the “$name” preset');
  String failed(String reason) => t('连接失败：$reason', 'Failed: $reason');
  String get allWrongProtocol => t(
    '这家的模型都要用 Nova 还不支持的接口，所以什么都没有保存。',
    'All of this provider’s models use an API Nova does not support yet, so nothing was saved.',
  );
  String get saveFailed => t(
    '未能保存，请检查模型名称和密钥后重试。',
    'Could not save. Check the model name and key, then retry.',
  );

  /// An example model id; for a provider with a preset it is the preset's own
  /// recommended model, so the hint and the seeded model never disagree.
  String exampleModel(ProviderKind kind) {
    final preset = switch (kind) {
      ProviderKind.gemini => ModelPreset.byId('gemini'),
      ProviderKind.anthropic => ModelPreset.byId('anthropic'),
      ProviderKind.openAiResponses => ModelPreset.byId('openai'),
      ProviderKind.openAiCompat => null,
    };
    final model = preset?.recommendedModels.firstOrNull ?? 'deepseek-chat';
    return t('例如 $model', 'e.g. $model');
  }

  // Probe results.
  String listFailure(ModelListFailed failure) => failure.message(language);

  /// Why a failure is not about one model; also the tail of [probeFailed].
  String _providerReason(ProbeFailure f) => switch (f.problem) {
    ProbeProblem.auth => ListFailure.auth.text(language),
    ProbeProblem.quota => ListFailure.quota.text(language),
    ProbeProblem.rateLimited => ListFailure.rateLimited.text(language),
    ProbeProblem.network => ListFailure.network.text(language),
    ProbeProblem.server => t(
      '服务暂时出错，请稍后再试（HTTP ${f.status ?? ''}）',
      'The service is having trouble. Try again later (HTTP ${f.status ?? ''}).',
    ),
    ProbeProblem.badAddress => t(
      '接口地址好像不对（HTTP 404）：这个地址上没有对话接口。检查地址是否写全，例如要不要带 /v1。',
      'The API URL looks wrong (HTTP 404): there is no chat endpoint at this address. Check it is complete, for example whether it needs /v1.',
    ),
    _ => f.detail,
  };

  /// Why nothing was saved although the models were listed: none of them
  /// answered. [done] has no model that passed and no answered rejection.
  String notProven(ProviderTestDone done, {required String example}) =>
      done.rejected.every((r) => r.skipped)
      ? allWrongProtocol
      : failed(probeFailed(done.rejected.first.failure, example: example));

  String _providerSaid(ProbeFailure f) => f.detail.isNotEmpty
      ? t('服务商说：${f.detail}', 'provider said: ${f.detail}')
      : 'HTTP ${f.status ?? ''}';

  /// A probe failure as one sentence for the user. [example] names a typical
  /// model id; [listMissing] means the list was empty too.
  String probeFailed(
    ProbeFailure f, {
    required String example,
    bool listMissing = false,
  }) => switch (f.problem) {
    ProbeProblem.timeout => t(
      '试着让 ${f.model} 调用一个工具，${probeTimeout.inSeconds} 秒没有回应',
      '${f.model} did not respond for ${probeTimeout.inSeconds} s when asked to call a tool',
    ),
    ProbeProblem.notFound =>
      listMissing
          ? t(
              '列不出模型，用「${f.model}」试调用也说找不到：地址可能填错了，也可能没有这个模型（模型名$example）。',
              'No model list, and “${f.model}” was not found either: the URL may be wrong or the model missing (model name $example).',
            )
          : t(
              '模型「${f.model}」不存在。要填服务商文档里完整的模型 ID（$example）。',
              'Model “${f.model}” does not exist. Enter the full model ID from the provider’s docs ($example).',
            ),
    ProbeProblem.notAvailable => t(
      '这个账号没开通「${f.model}」或没权限用（服务商说：${f.detail}）。换一个模型，或到服务商后台开通。',
      'This account has no access to “${f.model}” (provider said: ${f.detail}). Try another model or enable it in the provider console.',
    ),
    ProbeProblem.noTools => t(
      '${f.model} 没有调用工具，Nova 干活需要会调用工具的模型，换一个当主模型。',
      '${f.model} did not call a tool. Nova needs a model that can; pick another one.',
    ),
    ProbeProblem.wrongProtocol => t(
      '${f.model} 不走你选的接口类型，请求到不了它',
      '${f.model} does not use the selected API type',
    ),
    ProbeProblem.modelRejected => t(
      '「${f.model}」不接受这次测试请求（${_providerSaid(f)}）。换一个模型试试。',
      '“${f.model}” did not accept the test request (${_providerSaid(f)}). Try another model.',
    ),
    _ => t(
      '试着让 ${f.model} 调用一个工具没成功：${_providerReason(f)}',
      'Asking ${f.model} to call a tool failed: ${_providerReason(f)}',
    ),
  };

  /// Short reason a rejected model did not pass.
  String rejectionReason(ProbeRejection r) => switch (r.failure.problem) {
    ProbeProblem.noTools => t(
      '它不会调用工具，Nova 干活需要会调用工具的模型',
      'it cannot call tools, which Nova needs',
    ),
    ProbeProblem.notAvailable => t(
      '这个账号没开通或没权限用这个模型（服务商说：${r.failure.detail}）',
      'this account has no access to the model (provider said: ${r.failure.detail})',
    ),
    ProbeProblem.notFound => t('服务商那里没有这个模型', 'the provider has no such model'),
    ProbeProblem.server => t(
      '服务端出错（HTTP ${r.failure.status ?? ''}）',
      'server error (HTTP ${r.failure.status ?? ''})',
    ),
    ProbeProblem.wrongProtocol => t(
      '它不走你选的接口类型，请求到不了它',
      'it does not use the selected API type',
    ),
    ProbeProblem.modelRejected => t(
      '它不接受这次测试请求（${_providerSaid(r.failure)}）',
      'it did not accept the test request (${_providerSaid(r.failure)})',
    ),
    _ => _providerReason(r.failure),
  };

  /// What to tell the user after a provider was saved although some models
  /// did not pass; null when everything went smoothly.
  String? probeNote(ProviderTestDone done) {
    if (done.rejected.isEmpty) return null;
    final names = done.rejected.map((r) => r.model).join(t('、', ', '));
    final first = done.rejected.first;
    if (done.main != null) {
      return t(
        '先试的 $names 没测试通过：${rejectionReason(first)}。「${done.main}」测试通过，密钥已保存，当前模型未更改。',
        '$names did not pass first: ${rejectionReason(first)}. “${done.main}” passed. The key is saved; the current model is unchanged.',
      );
    }
    final head = t(
      '服务商已连上，但「${first.model}」没测试通过：${rejectionReason(first)}。从列表里选一个你开通了的模型。',
      'The provider is connected, but “${first.model}” did not pass: ${rejectionReason(first)}. Pick a model you have access to from the list.',
    );
    if (done.rejected.length == 1 || done.rejected.every((r) => r.skipped)) {
      return head;
    }
    final tried = done.rejected.every((r) => r.notAvailable)
        ? t('试了 $names，都没开通。', 'Tried $names; none is enabled.')
        : t('试了 $names，都没测试通过。', 'Tried $names; none passed.');
    return '$head\n$tried';
  }

  String noToolsKept(String model) => t(
    '$model 没有调用工具，Nova 干活需要会调用工具的模型。服务商已保存，但没有拿这个模型当主模型。',
    '$model did not call a tool, which Nova needs. The provider is saved, but this model is not used as the main model.',
  );

  // Provider detail.
  String get connection => t('连接', 'Connection');
  String get status => t('状态', 'Status');
  String get listing => t('正在列出模型…', 'Listing models…');
  String get connected => t('已连接', 'Connected');
  String get listFailedShort => t('列模型失败', 'Listing failed');
  String get api => t('接口', 'API');
  String get address => t('地址', 'Address');
  String get keyNeedsModel => t(
    '这家没有列出模型，填一个模型名来验证新 Key',
    'This provider lists no models; enter one to check the new key',
  );
  String get testModelHint => t('用来测试的模型名', 'Model to test with');
  String get save => t('保存', 'Save');
  String get cancel => t('取消', 'Cancel');
  String get models => t('模型', 'Models');
  String get refresh => t('刷新', 'Refresh');
  String viewAll(int n) => t('查看全部 $n 个', 'View all $n');
  String allModelsTitle(String name) => t('$name · 全部模型', '$name · all models');
  String truncatedNote(int n) => t(
    '只显示了前 $n 个模型，这家列出的比这更多。',
    'Only the first $n models are shown; this provider lists more.',
  );
  String get noListNote => t(
    '这家不提供模型列表。请在模型设置中手填模型名。',
    'This provider offers no model list. Enter a model name in model settings.',
  );
  String get useForChat => t('用作对话模型', 'Use as chat model');
  String get delete => t('删除这个服务商', 'Delete this provider');
  String get deleteInUse => t(
    '正在用它作对话模型，先换成别的服务商再删除。',
    'It is the chat provider in use. Switch to another provider before deleting it.',
  );
  String deleteTitle(String name) => t('删除「$name」？', 'Delete “$name”?');
  String get deleteBody => t(
    '这家的 API Key 会从这个空间删掉；这个空间里用它的对话、语音等功能都会失效。',
    'This provider’s API key is removed from this Space; conversations, voice and other features using it here stop working.',
  );
  String get deleteConfirm => t('删除', 'Delete');
  String get actionFailed =>
      t('操作没有完成，请重试。', 'That did not complete. Try again.');

  // Capability tags.
  String get capTyped => t('手填', 'Typed');
  String get capTools => t('工具调用', 'Tools');
  String get capToolsUnconfirmed => t('工具调用 · 未确认', 'Tools · unconfirmed');
  String get capNoTools => t('不支持工具调用', 'No tool calls');
  String get capVision => t('看图', 'Vision');
  String get capReasoning => t('推理', 'Reasoning');

  /// Capability tags for a model: (label, strong). Capabilities the listing did
  /// not state are marked unconfirmed. Reference only; never blocks a choice.
  List<(String, bool)> tags(ModelOption o) => [
    if (o.typed) (capTyped, false),
    if (!o.capabilities.toolCalls)
      (capNoTools, false)
    else if (o.toolCallsKnown)
      (capTools, true)
    else
      (capToolsUnconfirmed, false),
    if (o.capabilities.vision && o.visionKnown) (capVision, false),
    if (o.capabilities.reasoning) (capReasoning, false),
    if (o.contextKnown) (contextLabel(o.capabilities.contextTokens), false),
  ];

  /// Context length in short form: 64K, 1M.
  static String contextLabel(int tokens) {
    if (tokens >= 1000000 && tokens % 1000000 < 50000) {
      return '${tokens ~/ 1000000}M';
    }
    if (tokens >= 1000000) return '${(tokens / 1000000).toStringAsFixed(1)}M';
    if (tokens >= 1000) {
      return tokens % 1024 == 0
          ? '${tokens ~/ 1024}K'
          : '${(tokens + 500) ~/ 1000}K';
    }
    return '$tokens';
  }
}
