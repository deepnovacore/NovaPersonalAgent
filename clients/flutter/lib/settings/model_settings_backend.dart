import '../agent_core/model_catalog.dart';
import '../agent_core/model_client.dart' hide listModels, listModelsDetailed;
import '../agent_core/model_client.dart'
    as discovery
    show listModels, listModelsDetailed;
import '../agent_core/model_presets.dart';
import '../agent_core/model_probe.dart';
import '../agent_core/model_settings.dart';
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
  });
  final String? providerId;
  final String endpoint, model;
  final ModelProtocol protocol;
  final List<ModelPreset> providers;
  final bool customEndpoint, modelDiscovery, canFollow, following, readOnly;
  final bool allowKeyEntry;
  final String? notice, securityText, followLabel;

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
    this.variant,
    this.variantEn,
  });
  final String id, endpoint, label;

  /// Tells this key apart from others saved for the same endpoint: the
  /// record's own label suffix or the key's last four characters. Null when
  /// the endpoint has only this key, which keeps the plain provider name.
  final String? variant;

  /// [variant] for English readers, when it differs.
  final String? variantEn;

  /// The preset this endpoint belongs to, if any: its name can be shown in the
  /// reader's language, unlike [label].
  final String? presetId;

  /// The API the endpoint was saved with. Records without one read as the
  /// preset's protocol, or Chat Completions.
  final ModelProtocol protocol;

  /// [label], or the preset's name in [language] when there is a preset,
  /// followed by [variant] when another key shares the endpoint.
  String labelFor(String language) {
    final name = ModelPreset.byId(presetId ?? '')?.label(language) ?? label;
    final extra = language == 'zh' ? variant : variantEn ?? variant;
    return extra == null ? name : '$name · $extra';
  }
}

/// Saved keys as rows a person can tell apart. Several keys may share one
/// endpoint on purpose; those are named by the label suffix their record
/// already carries (a migrated "… · 语音识别"), else by the key's last four
/// characters and never more. A key too short to hint at safely, or whose
/// hint would still collide, is numbered instead.
List<SavedProvider> distinguishSavedProviders(
  List<ProviderCredential> entries,
) {
  String? suffix(ProviderCredential entry) {
    final at = entry.label.indexOf(' · ');
    final text = at < 0 ? '' : entry.label.substring(at + 3).trim();
    return text.isEmpty ? null : text;
  }

  String? tail(ProviderCredential entry) {
    final key = entry.key.trim();
    return key.length < 8 ? null : key.substring(key.length - 4);
  }

  final groups = <String, List<ProviderCredential>>{};
  for (final entry in entries) {
    groups.putIfAbsent(entry.endpoint, () => []).add(entry);
  }
  SavedProvider saved(ProviderCredential entry) {
    final preset = ModelPreset.forEndpoint(entry.endpoint);
    final group = groups[entry.endpoint]!;
    final own = suffix(entry);
    // The migration wrote its role in Chinese; that part is Nova's, so it is
    // translated and, on a custom record, split off the stored label. Any
    // other label is the person's own and stays as written.
    final migrated = migratedCredentialRoles[own];
    final label = preset != null
        ? preset.name
        : migrated != null
        ? entry.label.substring(0, entry.label.indexOf(' · '))
        : entry.label;
    String? zh, en;
    if (group.length > 1) {
      final hint = tail(entry);
      if (own != null && group.where((e) => suffix(e) == own).length == 1) {
        // A custom record's own label already ends with its suffix.
        if (preset != null || migrated != null) {
          zh = own;
          en = migrated;
        }
      } else if (hint != null &&
          group.where((e) => tail(e) == hint).length == 1) {
        zh = '尾号 $hint';
        en = '…$hint';
      } else {
        final n = group.indexOf(entry) + 1;
        zh = '密钥 $n';
        en = 'Key $n';
      }
    }
    return SavedProvider(
      id: entry.id,
      endpoint: entry.endpoint,
      label: label,
      presetId: preset?.id,
      protocol:
          entry.protocol ?? preset?.protocol ?? ModelProtocol.chatCompletions,
      variant: zh,
      variantEn: en,
    );
  }

  return [for (final entry in entries) saved(entry)];
}

/// The role suffixes [ProviderCredentials] wrote when it moved keys out of
/// older settings, with their English names.
const migratedCredentialRoles = {
  '对话': 'Chat',
  '端到端语音': 'End-to-end voice',
  '语音识别': 'Speech recognition',
  '语音合成': 'Speech synthesis',
  '前脑': 'Fast model',
};

/// A newly typed key is write-only and must never be copied into a view.
class ModelSettingsInput {
  const ModelSettingsInput({
    required this.providerId,
    required this.endpoint,
    required this.model,
    required this.protocol,
    this.newKey = '',
  });
  final String? providerId;
  final String endpoint, model, newKey;
  final ModelProtocol protocol;
}

/// One instance edits one model lane; transport and secure storage stay behind it.
abstract class ModelSettingsBackend {
  Future<ModelSettingsView> load();
  Future<bool> hasCredential(String? providerId, String endpoint);
  Future<void> save(ModelSettingsInput input);
  Future<void> follow() => throw UnsupportedError('follow');
  Future<List<String>> listModels(ModelSettingsInput input) =>
      throw UnsupportedError('modelDiscovery');

  /// Listing with capabilities and a typed failure; device-owned keys only.
  Future<ModelListResult> listModelsDetailed(ModelSettingsInput input) =>
      throw UnsupportedError('modelDiscovery');

  /// Asks [ModelSettingsInput.model] to call one tool with the resolved key.
  Future<ProbeResult> probe(ModelSettingsInput input) =>
      throw UnsupportedError('probe');

  Future<List<SavedProvider>> savedProviders() async => const [];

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
        'model':
            ModelPreset.forEndpoint(
              fallback.endpoint,
            )?.recommendedModels.firstOrNull ??
            '',
      };
      address = fallback.endpoint;
      selected = fallback;
    }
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
                  recommendedModels:
                      ModelPreset.forEndpoint(p.endpoint)?.recommendedModels ??
                      const [],
                  keyUrl: '',
                  sessionHeader: ModelPreset.forEndpoint(
                    p.endpoint,
                  )?.sessionHeader,
                ),
            ],
      customEndpoint: credentialsOnly,
      endpoint: address,
      // With no key saved yet there is no provider to name a model for.
      model:
          draft['model'] as String? ??
          (proposing && saved.isEmpty ? '' : 'openai/gpt-4.1-mini'),
      protocol: ModelProtocol.values.byName(
        draft['protocol'] as String? ?? 'chatCompletions',
      ),
      canFollow: support,
      following: support && _draft == null,
      allowKeyEntry: credentialsOnly,
    );
  }

  String? _credentialId(String endpoint, [String? providerId]) {
    if (providerId != null && ModelPreset.byId(providerId) == null) {
      return providerId;
    }
    final draft = _draft;
    if (draft == null || draft['endpoint'] != endpoint) return null;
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
    if (!support) {
      await settings.save(
        endpoint: input.endpoint,
        model: input.model,
        key: input.newKey,
        credentialId: _credentialId(input.endpoint, input.providerId),
        protocol: input.protocol,
      );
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

  Future<String> _key(ModelSettingsInput input) async => input.newKey.isNotEmpty
      ? input.newKey
      : (await settings.credentials.resolve(
              input.endpoint,
              credentialId: _credentialId(input.endpoint, input.providerId),
            ))?.key ??
            '';

  @override
  Future<List<String>> listModels(ModelSettingsInput input) async =>
      await discovery.listModels(
        endpoint: input.endpoint,
        key: await _key(input),
        kind: _kind(input),
      );

  @override
  Future<ModelListResult> listModelsDetailed(ModelSettingsInput input) async {
    final result = await discovery.listModelsDetailed(
      endpoint: input.endpoint,
      key: await _key(input),
      kind: _kind(input),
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
      config = ModelConfiguration(
        endpoint: input.endpoint.trim(),
        model: input.model.trim(),
        key: await _key(input),
        protocol: input.protocol,
      );
    } on AgentFailure catch (failure) {
      return ProbeFailed(failure);
    }
    return await probeModelTool(config);
  }

  @override
  Future<List<SavedProvider>> savedProviders() async =>
      distinguishSavedProviders([
        for (final entry in await settings.credentials.list())
          if (entry.endpoint.startsWith('http')) entry,
      ]);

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
