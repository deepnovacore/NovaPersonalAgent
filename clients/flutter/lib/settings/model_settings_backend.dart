import '../agent_core/model_catalog.dart';
import '../agent_core/model_client.dart' hide listModels, listModelsDetailed;
import '../agent_core/model_client.dart'
    as discovery
    show listModels, listModelsDetailed;
import '../agent_core/model_presets.dart';
import '../agent_core/model_probe.dart';
import '../agent_core/model_settings.dart';
import '../agent_core/subscription_accounts.dart';
import '../agent_core/provider_credentials.dart';
import '../agent_core/vision_support.dart';

/// Editable selection and capabilities only. Credentials never enter this view.
class ModelSettingsView {
  const ModelSettingsView({
    required this.providerId,
    required this.endpoint,
    required this.model,
    this.protocol = ModelProtocol.chatCompletions,
    this.providers = modelPresets,
    this.customEndpoint = true,
    this.modelDiscovery = true,
    this.canFollow = false,
    this.following = false,
    this.readOnly = false,
    this.allowKeyEntry = true,
    this.notice,
    this.followLabel,
    this.securityText,
    this.localModel,
    this.credentialId,
    this.offersThinking = false,
    this.thinking = ThinkingLevel.auto,
  });
  final String? providerId;

  /// Whether this lane offers the thinking row (the conversation model only).
  final bool offersThinking;

  /// The thinking level saved for [endpoint] and [model].
  final ThinkingLevel thinking;

  /// The saved credential the selection uses, if any: two records may share
  /// an address (a pasted key beside an account sign-in).
  final String? credentialId;
  final String endpoint, model;
  final ModelProtocol protocol;
  final List<ModelPreset> providers;
  final bool customEndpoint, modelDiscovery, canFollow, following, readOnly;
  final bool allowKeyEntry;
  final String? notice, securityText, followLabel;

  /// The on-device model (a catalog id) the conversation uses now, if any.
  final String? localModel;

  /// Whether this view supports provider setup in the credential manager.
  /// Model editors do not route here automatically.
  bool get supportsProviderSetup =>
      allowKeyEntry &&
      customEndpoint &&
      modelDiscovery &&
      !canFollow &&
      !readOnly;
}

/// A provider with a key on this device; the key itself never leaves storage.
class SavedProvider {
  const SavedProvider({
    required this.id,
    required this.endpoint,
    required this.label,
    this.presetId,
    this.protocol = ModelProtocol.chatCompletions,
    this.account = false,
  });
  final String id, endpoint, label;

  /// An account sign-in: its token comes from signing in, never typed.
  final bool account;

  /// The preset this endpoint belongs to, if any: its name can be shown in the
  /// reader's language, unlike [label].
  final String? presetId;

  /// The API the endpoint was saved with. Records without one read as the
  /// preset's protocol, or Chat Completions.
  final ModelProtocol protocol;

  /// The preset this record belongs to: by [presetId], else (a pasted key
  /// only) by its address.
  ModelPreset? get preset =>
      ModelPreset.byId(presetId ?? '') ??
      (account ? null : ModelPreset.forEndpoint(endpoint));

  /// [label], or the preset's name in [language] when there is a preset.
  String labelFor(String language) =>
      ModelPreset.byId(presetId ?? '')?.label(language) ?? label;
}

/// The role names [ProviderCredentials] appended (" · 语音识别") when it moved
/// keys out of older settings. They are NearSide's words, not the person's, and a
/// provider has one key now, so they are dropped from the name.
const _migratedRoles = {'对话', '端到端语音', '语音识别', '语音合成', '前脑'};

SavedProvider _savedProvider(ProviderCredential entry) {
  // An account sign-in is named by its own kind, never by the key preset at
  // its address.
  final preset = entry.auth.isAccount
      ? ModelPreset.forAccount(entry.auth)
      : ModelPreset.forEndpoint(entry.endpoint);
  final at = entry.label.lastIndexOf(' · ');
  final migrated =
      at >= 0 && _migratedRoles.contains(entry.label.substring(at + 3).trim());
  return SavedProvider(
    id: entry.id,
    endpoint: entry.endpoint,
    label:
        preset?.name ?? (migrated ? entry.label.substring(0, at) : entry.label),
    presetId: preset?.id,
    protocol:
        entry.protocol ?? preset?.protocol ?? ModelProtocol.chatCompletions,
    account: entry.auth.isAccount,
  );
}

/// A newly typed key is write-only and must never be copied into a view.
class ModelSettingsInput {
  const ModelSettingsInput({
    required this.providerId,
    required this.endpoint,
    required this.model,
    required this.protocol,
    this.newKey = '',
    this.thinking,
  });
  final String? providerId;
  final String endpoint, model, newKey;
  final ModelProtocol protocol;

  /// The level to store for [model]; null leaves the saved one as it is
  /// (a form that never read it must not reset it).
  final ThinkingLevel? thinking;
}

/// One instance edits one model lane; transport and secure storage stay behind it.
abstract class ModelSettingsBackend {
  Future<ModelSettingsView> load();
  Future<bool> hasCredential(String? providerId, String endpoint);
  Future<void> save(ModelSettingsInput input);
  Future<void> follow() => throw UnsupportedError('follow');

  /// The thinking level saved for [model] at [endpoint].
  Future<ThinkingLevel> thinkingFor(String endpoint, String model) async =>
      ThinkingLevel.auto;

  /// Makes the on-device model [modelId] the conversation model.
  Future<void> useLocal(String modelId) => throw UnsupportedError('local');
  Future<List<String>> listModels(ModelSettingsInput input) =>
      throw UnsupportedError('modelDiscovery');

  /// Listing with capabilities and a typed failure; device-owned keys only.
  Future<ModelListResult> listModelsDetailed(ModelSettingsInput input) =>
      throw UnsupportedError('modelDiscovery');

  /// Asks [ModelSettingsInput.model] to call one tool with the resolved key.
  Future<ProbeResult> probe(ModelSettingsInput input) =>
      throw UnsupportedError('probe');

  Future<List<SavedProvider>> savedProviders() async => const [];

  /// True once after several keys for one provider were merged into one.
  Future<bool> takeMergeNotice() async => false;

  /// Stores or replaces a provider's key without choosing a model.
  Future<void> saveCredential(ModelSettingsInput input) =>
      throw UnsupportedError('credentials');
  Future<void> deleteProvider(String id) =>
      throw UnsupportedError('credentials');
}

class LocalModelSettingsBackend extends ModelSettingsBackend {
  LocalModelSettingsBackend(
    this.settings, {
    this.support = false,
    this.credentialsOnly = false,
  });
  final ModelSettings settings;
  final bool support, credentialsOnly;
  Map<String, dynamic>? _draft;

  @override
  Future<ModelSettingsView> load() async {
    _draft = support
        ? await settings.readSupportDraft()
        : await settings.readConversationDraft();
    // The on-device model is no provider selection: the editor starts as if
    // nothing were chosen and saving replaces it with a cloud model.
    final local = _draft?['protocol'] == ModelProtocol.local.name;
    final localModel = local ? _draft!['model'] as String? : null;
    if (local) _draft = null;
    var draft = _draft ?? const <String, dynamic>{};
    final saved = await savedProviders();
    SavedProvider? match(Map<String, dynamic> draft, String address) => saved
        .where(
          (p) => draft['credentialId'] != null
              ? p.id == draft['credentialId']
              : ProviderCredentials.scopeForEndpoint(p.endpoint) ==
                    ProviderCredentials.scopeForEndpoint(address),
        )
        .firstOrNull;
    var address =
        draft['endpoint'] as String? ??
        ModelPreset.byId('openrouter')!.endpoint;
    final proposing = !support && !credentialsOnly;
    var selected = proposing && _draft == null ? null : match(draft, address);
    // Coming back from adding a key should not leave the conversation model
    // unselected: with nothing usable chosen, propose the first saved key and
    // its recommended model (blank when the provider has none to suggest).
    // Saving still happens only on the user's confirm.
    final fallback = saved.firstOrNull;
    if (proposing && selected == null && fallback != null) {
      draft = {
        'endpoint': fallback.endpoint,
        'credentialId': fallback.id,
        'protocol': fallback.protocol.name,
        'model': fallback.preset?.recommendedModels.firstOrNull ?? '',
      };
      address = fallback.endpoint;
      selected = fallback;
    }
    final model =
        draft['model'] as String? ??
        (proposing && saved.isEmpty ? '' : 'openai/gpt-4.1-mini');
    return ModelSettingsView(
      providerId: credentialsOnly
          ? ModelPreset.forEndpoint(address)?.id
          : selected?.id,
      providers: credentialsOnly
          ? modelPresets
          : [
              for (final p in saved)
                ModelPreset(
                  id: p.id,
                  name: p.labelFor('zh'),
                  nameEn: p.labelFor('en'),
                  endpoint: p.endpoint,
                  protocol: p.protocol,
                  recommendedModels: p.preset?.recommendedModels ?? const [],
                  keyUrl: '',
                  sessionHeader: p.preset?.sessionHeader,
                ),
            ],
      customEndpoint: credentialsOnly,
      endpoint: address,
      // With no key saved yet there is no provider to name a model for.
      model: model,
      protocol: ModelProtocol.values.byName(
        draft['protocol'] as String? ?? 'chatCompletions',
      ),
      canFollow: support,
      following: support && _draft == null,
      allowKeyEntry: credentialsOnly,
      localModel: support ? null : localModel,
      credentialId: _draft?['credentialId'] as String?,
      offersThinking: proposing,
      thinking: proposing
          ? await settings.thinkingFor(address, model)
          : ThinkingLevel.auto,
    );
  }

  String? _credentialId(String endpoint, [String? providerId]) {
    if (providerId != null && ModelPreset.byId(providerId) == null) {
      return providerId;
    }
    // The credential manager adds and tests pasted keys: the selection's
    // credential at the same address may be an account sign-in.
    final draft = _draft;
    if (credentialsOnly || draft == null || draft['endpoint'] != endpoint) {
      return null;
    }
    return draft['credentialId'] as String?;
  }

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) async =>
      await settings.credentials.resolve(
        endpoint,
        credentialId: _credentialId(endpoint, providerId),
      ) !=
      null;

  @override
  Future<void> save(ModelSettingsInput input) async {
    if (credentialsOnly) throw UnsupportedError('model selection');
    if (input.protocol == ModelProtocol.local) {
      throw const AgentFailure('invalid_model_settings');
    }
    if (!support) {
      await settings.save(
        endpoint: input.endpoint,
        model: input.model,
        key: input.newKey,
        credentialId: _credentialId(input.endpoint, input.providerId),
        protocol: input.protocol,
      );
      if (input.thinking case final thinking?) {
        await settings.setThinking(input.endpoint, input.model, thinking);
      }
      return;
    }
    final credential = await settings.credentials.resolve(
      input.endpoint,
      credentialId: _credentialId(input.endpoint, input.providerId),
    );
    if (credential == null) throw const AgentFailure('invalid_model_settings');
    await settings.saveSupport(
      endpoint: input.endpoint,
      model: input.model,
      credentialId: credential.id,
      protocol: input.protocol,
    );
  }

  @override
  Future<void> follow() => settings.resetSupport();

  @override
  Future<ThinkingLevel> thinkingFor(String endpoint, String model) =>
      settings.thinkingFor(endpoint, model);

  @override
  Future<void> useLocal(String modelId) {
    if (support || credentialsOnly) throw UnsupportedError('local');
    return settings.useLocal(modelId);
  }

  /// The key to try for [input] and how it is sent: a newly typed key is a
  /// pasted key, a saved one goes as its credential says.
  Future<(String, CredentialAuth)> _secret(ModelSettingsInput input) async {
    if (input.newKey.isNotEmpty) return (input.newKey, CredentialAuth.bearer);
    final saved = await settings.credentials.resolve(
      input.endpoint,
      credentialId: _credentialId(input.endpoint, input.providerId),
    );
    if (saved == null) return ('', CredentialAuth.bearer);
    // A Kimi sign-in's token is renewed first, as a conversation would.
    return (await SubscriptionAccounts(settings).freshKey(saved), saved.auth);
  }

  @override
  Future<List<String>> listModels(ModelSettingsInput input) async {
    final (key, auth) = await _secret(input);
    return await discovery.listModels(
      endpoint: input.endpoint,
      key: key,
      kind: _kind(input),
      auth: auth,
    );
  }

  @override
  Future<ModelListResult> listModelsDetailed(ModelSettingsInput input) async {
    final (key, auth) = await _secret(input);
    final result = await discovery.listModelsDetailed(
      endpoint: input.endpoint,
      key: key,
      kind: _kind(input),
      auth: auth,
    );
    // The chat composer asks before it offers photos; remember the answer.
    if (result is ModelListOk) {
      await VisionCapabilityCache.record(input.endpoint, result.models);
    }
    return result;
  }

  /// The preset's own API family decides how its models are listed.
  ProviderKind _kind(ModelSettingsInput input) =>
      ModelPreset.byId(input.providerId ?? '')?.providerKind ??
      ModelPreset.forEndpoint(input.endpoint)?.providerKind ??
      ProviderKind.openAiCompat;

  @override
  Future<ProbeResult> probe(ModelSettingsInput input) async {
    final ModelConfiguration config;
    try {
      final (key, auth) = await _secret(input);
      config = ModelConfiguration(
        endpoint: input.endpoint.trim(),
        model: input.model.trim(),
        key: key,
        protocol: input.protocol,
        auth: auth,
      );
    } on AgentFailure catch (failure) {
      return ProbeFailed(failure);
    }
    return await probeModelTool(config);
  }

  @override
  Future<List<SavedProvider>> savedProviders() async => [
    for (final entry in await settings.credentials.list())
      if (entry.endpoint.startsWith('http') &&
          !ProviderCredentials.isSpeechEndpoint(entry.endpoint))
        _savedProvider(entry),
  ];

  @override
  Future<bool> takeMergeNotice() => settings.credentials.takeMergeNotice();

  @override
  Future<void> saveCredential(ModelSettingsInput input) async {
    final existing = await settings.credentials.resolve(
      input.endpoint,
      credentialId: _credentialId(input.endpoint, input.providerId),
    );
    final saved = await settings.credentials.save(
      id: existing?.id,
      endpoint: input.endpoint.trim(),
      key: input.newKey,
      protocol: input.protocol,
    );
    await settings.refreshApiKeyProjection(saved.id);
  }

  @override
  Future<void> deleteProvider(String id) async {
    await settings.credentials.delete(id);
    await settings.refreshApiKeyProjection(id);
  }
}
