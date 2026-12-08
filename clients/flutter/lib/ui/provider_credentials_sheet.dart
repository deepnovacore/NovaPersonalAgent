import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/model_client.dart';
import 'components.dart';
import 'provider_logo.dart';
import 'credential_ui.dart';
import 'theme.dart';

import '../agent_core/model_presets.dart';
import '../agent_core/model_settings.dart';
import '../settings/model_settings_backend.dart';
import 'provider_setup_page.dart';
import '../agent_core/provider_credentials.dart';
import 'package:url_launcher/url_launcher.dart';
import 'nova_notice.dart';
import 'motion.dart';

List<(String, String)> _orderedSpeechServices(String language) {
  final isZh = language.toLowerCase().startsWith('zh');
  final volcengine = (
    isZh ? '火山语音' : 'Volcengine Speech',
    ProviderCredentials.volcengineAsrEndpoint,
  );
  const global = [
    ('Groq', 'https://api.groq.com/openai/v1'),
    ('Together', 'https://api.together.ai/v1'),
    ('Mistral', 'https://api.mistral.ai/v1'),
    ('ElevenLabs', ProviderCredentials.elevenLabsEndpoint),
  ];
  return isZh ? [volcengine, ...global] : [...global, volcengine];
}

/// The [ProviderLogo] id for a speech service or model provider's address.
String? _serviceLogoId(String endpoint) {
  String? scope;
  try {
    scope = ProviderCredentials.scopeForEndpoint(endpoint);
  } on AgentFailure {
    scope = null;
  }
  for (final address in [endpoint, ?scope]) {
    if (address == ProviderCredentials.volcengineAsrEndpoint ||
        address == ProviderCredentials.volcengineTtsEndpoint) {
      return 'volcengine';
    }
    if (address == ProviderCredentials.elevenLabsEndpoint) return 'elevenlabs';
    if (address == 'https://api.together.ai/v1') return 'together';
  }
  return ModelPreset.forEndpoint(scope ?? endpoint)?.id;
}

/// A readable name for a key's service: a known speech service or model
/// preset by name, anything else by its host, never a raw URL.
String _serviceName(String endpoint, String language, {String? label}) {
  String? scope;
  try {
    scope = ProviderCredentials.scopeForEndpoint(endpoint);
  } on AgentFailure {
    scope = null;
  }
  for (final (name, address) in [
    ..._orderedSpeechServices(language),
    (
      language.toLowerCase().startsWith('zh') ? '火山语音' : 'Volcengine Speech',
      ProviderCredentials.volcengineTtsEndpoint,
    ),
  ]) {
    if (address == endpoint || address == scope) return name;
  }
  final preset = ModelPreset.forEndpoint(scope ?? endpoint);
  if (preset != null) return preset.label(language);
  if (label != null &&
      label.isNotEmpty &&
      label != scope &&
      label != endpoint) {
    return label;
  }
  return Uri.tryParse(
        endpoint.trim(),
      )?.host.replaceFirst(RegExp(r'^api\.'), '') ??
      endpoint;
}

/// Editing credentials never changes the selected conversation model.
Future<String?> showProviderCredentials(
  BuildContext context,
  ProviderCredentials credentials, {
  String? endpoint,
  String? credentialId,
  ModelSettings? modelSettings,
  String language = 'en',
  Future<void> Function(String credentialId)? onChanged,
}) async {
  if (!context.mounted) return null;
  if (endpoint != null) {
    final existing = await credentials.resolve(
      endpoint,
      credentialId: credentialId,
    );
    if (!context.mounted) return null;
    return _editCredential(
      context,
      credentials,
      existing: existing,
      endpoint: endpoint,
      language: language,
      onChanged: onChanged,
    );
  }
  final backend = _CredentialBackend(
    modelSettings ?? ModelSettings(storage: credentials.storage),
    credentials,
    onChanged,
  );
  final view = await backend.load();
  if (!context.mounted) return null;
  await showProviderSetupPage(
    context,
    backend,
    view,
    language: language,
    onManageCredentials: (context) async {
      await _showSpeechCredentials(
        context,
        credentials,
        language: language,
        onChanged: onChanged,
      );
    },
  );
  return null;
}

/// Speech APIs need not expose a chat model or support tool calling.
Future<void> _showSpeechCredentials(
  BuildContext context,
  ProviderCredentials credentials, {
  required String language,
  Future<void> Function(String credentialId)? onChanged,
}) async {
  // Read before the push so the list is there on the first frame.
  List<ProviderCredential>? entries;
  try {
    entries = await _speechEntries(credentials, language);
  } catch (_) {
    // The page reads again and says so if it still fails.
  }
  if (!context.mounted) return;
  await Navigator.of(context).push<void>(
    novaRoute(
      (_) => _SpeechCredentialsPage(
        credentials: credentials,
        language: language,
        onChanged: onChanged,
        initial: entries,
      ),
    ),
  );
}

Future<List<ProviderCredential>> _speechEntries(
  ProviderCredentials credentials,
  String language,
) async {
  final services = _orderedSpeechServices(language);
  return (await credentials.list())
      .where(
        (entry) =>
            ProviderCredentials.isSpeechEndpoint(entry.endpoint) ||
            services.any((s) => s.$2 == entry.endpoint),
      )
      .toList();
}

class _SpeechCredentialsPage extends StatefulWidget {
  const _SpeechCredentialsPage({
    required this.credentials,
    required this.language,
    required this.onChanged,
    this.initial,
  });
  final ProviderCredentials credentials;
  final String language;
  final Future<void> Function(String credentialId)? onChanged;
  final List<ProviderCredential>? initial;
  @override
  State<_SpeechCredentialsPage> createState() => _SpeechCredentialsPageState();
}

class _SpeechCredentialsPageState extends State<_SpeechCredentialsPage> {
  late List<ProviderCredential>? _entries = widget.initial;
  String? _error;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    if (_entries == null) _reload();
  }

  Future<void> _reload() async {
    try {
      final entries = await _speechEntries(widget.credentials, widget.language);
      if (mounted) setState(() => _entries = entries);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = t('读不到已保存的 Key，请稍后再试', 'Could not read saved keys'),
        );
      }
    }
  }

  Future<void> _edit([ProviderCredential? entry]) async {
    final id = await _editCredential(
      context,
      widget.credentials,
      existing: entry,
      language: widget.language,
      onChanged: widget.onChanged,
    );
    if (id != null) await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return NovaPage(
      title: t('语音专用密钥', 'Speech-only keys'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [
            if (_error != null) NovaNotice(_error!),
            NovaSection(
              surface: Nova.sheetCell,
              footer: t(
                '对话模型的 Key 在上一页管理。',
                'Chat model keys live on the previous page.',
              ),
              children: [
                for (final entry in entries ?? const <ProviderCredential>[])
                  NovaTile(
                    surface: Nova.sheetCell,
                    key: ValueKey('speech.key.${entry.id}'),
                    leadingSize: 30,
                    leading: ProviderLogo(
                      _serviceLogoId(entry.endpoint),
                      name: _serviceName(
                        entry.endpoint,
                        widget.language,
                        label: entry.label,
                      ),
                    ),
                    title: _serviceName(
                      entry.endpoint,
                      widget.language,
                      label: entry.label,
                    ),
                    subtitle: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: CredentialStatusChip(
                        CredentialState.configured,
                        language: widget.language,
                      ),
                    ),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () => _edit(entry),
                  ),
                NovaTile(
                  surface: Nova.sheetCell,
                  key: const ValueKey('speech.add'),
                  leading: const NovaIconTile(LucideIcons.plus),
                  title: t('添加服务', 'Add a service'),
                  onTap: entries == null ? null : _edit,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One key for a speech or fixed service, in the shared key sheet.
Future<String?> _editCredential(
  BuildContext context,
  ProviderCredentials credentials, {
  ProviderCredential? existing,
  String? endpoint,
  required String language,
  Future<void> Function(String credentialId)? onChanged,
}) async {
  final copy = CredentialCopy(language);
  final fixed = endpoint != null || existing != null;
  final presets = _orderedSpeechServices(language);
  final url = TextEditingController(
    text: endpoint ?? existing?.endpoint ?? presets.first.$2,
  );
  var selection = fixed ? url.text : presets.first.$2;
  final picked = selection;
  Future<ProviderCredential?> resolve(String address) async {
    try {
      return await credentials.resolve(
        address,
        credentialId: address.trim() == url.text.trim() ? existing?.id : null,
      );
    } catch (_) {
      return null;
    }
  }

  var saved = await resolve(url.text);
  if (!context.mounted) {
    url.dispose();
    return null;
  }
  final state = ValueNotifier<CredentialState?>(
    saved == null ? CredentialState.missing : CredentialState.configured,
  );
  var lookup = 0;
  // Set once the sheet is done: its controllers are disposed by then.
  var closed = false;
  Future<void> refresh(TextEditingController key) async {
    final ticket = ++lookup;
    final previous = saved?.id;
    final next = await resolve(url.text);
    if (closed || ticket != lookup) return;
    saved = next;
    state.value = next == null
        ? CredentialState.missing
        : CredentialState.configured;
    // A typed key belongs to the credential resolved before the edit; keep it
    // unless the address moves to another saved one.
    if (previous != next?.id) key.clear();
  }

  final title = fixed
      ? _serviceName(url.text, language, label: existing?.label)
      : copy.t('添加语音服务', 'Add a speech service');
  var sheetOwns = false;
  try {
    sheetOwns = true;
    return await showCredentialKeySheet<String>(
      context,
      language: language,
      title: title,
      watch: state,
      // Disposed by the sheet once its exit animation is over.
      owned: [state, url],
      onDispose: () {
        closed = true;
        lookup++;
      },
      onGetKey: () {
        if (closed) return null;
        final keyPage = ModelPreset.forEndpoint(url.text)?.keyUrl;
        if (keyPage == null || keyPage.isEmpty) return null;
        return () =>
            launchUrl(Uri.parse(keyPage), mode: LaunchMode.externalApplication);
      },
      extraDirty: () => selection != picked,
      above: fixed
          ? null
          : (setState, busy, key) => [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (name, address) in [
                      ...presets,
                      (copy.t('自定义服务', 'Custom service'), 'custom'),
                    ])
                      ChoiceChip(
                        key: ValueKey('credential.provider.$address'),
                        avatar: address == 'custom'
                            ? null
                            : ProviderLogo(
                                _serviceLogoId(address),
                                name: name,
                                size: 18,
                              ),
                        label: Text(name),
                        selected: selection == address,
                        onSelected: busy
                            ? null
                            : (_) {
                                setState(() {
                                  selection = address;
                                  url.text = address == 'custom' ? '' : address;
                                });
                                key.clear();
                                refresh(key);
                              },
                      ),
                  ],
                ),
              ),
              if (selection == 'custom')
                Container(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: Nova.sheetCell,
                    borderRadius: BorderRadius.circular(NovaRadius.panel),
                  ),
                  child: TextField(
                    key: const ValueKey('credential.endpoint'),
                    controller: url,
                    enabled: !busy,
                    autocorrect: false,
                    keyboardType: TextInputType.url,
                    onChanged: (_) {
                      setState(() {});
                      refresh(key);
                    },
                    decoration: InputDecoration(
                      hintText: copy.t(
                        '服务地址 https://…',
                        'Service URL https://…',
                      ),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      filled: false,
                    ),
                  ),
                ),
            ],
      onSave: (key, _) async {
        final address = url.text.trim();
        try {
          ProviderCredentials.scopeForEndpoint(address);
        } on AgentFailure {
          return CredentialSaveOutcome.failed(copy.badAddress);
        }
        if (!ProviderCredentials.acceptsKey(key)) {
          return CredentialSaveOutcome.failed(copy.badKey);
        }
        final ProviderCredential result;
        try {
          // The cached record can predate an address change whose lookup is
          // still running, so resolve the current address again.
          final current = await resolve(address);
          result = await credentials.save(
            id: current?.id,
            endpoint: address,
            key: key,
            label: current == null ? _serviceName(address, language) : null,
          );
        } catch (_) {
          return CredentialSaveOutcome.failed(copy.storeFailed);
        }
        // The key is stored; applying it to this Space is a separate step,
        // retried once, and its failure must not read as a failed save.
        if (!await _apply(onChanged, result.id) && context.mounted) {
          NovaFloatingNotice.show(
            context,
            title: copy.notApplied,
            tone: NovaNoticeTone.warning,
          );
        }
        return CredentialSaveOutcome.done(result.id);
      },
    );
  } finally {
    closed = true;
    lookup++;
    if (!sheetOwns) {
      state.dispose();
      url.dispose();
    }
  }
}

Future<bool> _apply(
  Future<void> Function(String credentialId)? onChanged,
  String id,
) async {
  if (onChanged == null) return true;
  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      await onChanged(id);
      return true;
    } catch (_) {}
  }
  return false;
}

/// Uses the shared key store and the caller's Space projection callback. Saving a key
/// can never select an API model or disable a ChatGPT account.
class _CredentialBackend extends LocalModelSettingsBackend {
  _CredentialBackend(super.settings, this.credentials, this.onChanged)
    : super(credentialsOnly: true);
  final ProviderCredentials credentials;
  final Future<void> Function(String)? onChanged;

  @override
  Future<void> saveCredential(ModelSettingsInput input) async {
    final existing = await credentials.resolve(
      input.endpoint,
      credentialId: ModelPreset.byId(input.providerId ?? '') == null
          ? input.providerId
          : null,
    );
    final saved = await credentials.save(
      id: existing?.id,
      endpoint: input.endpoint,
      key: input.newKey,
      protocol: input.protocol,
    );
    // The key is stored; a failing projection must not read as a failed save.
    // It is retried once and otherwise left for the next launch.
    await _apply(onChanged, saved.id);
  }

  @override
  Future<void> deleteProvider(String id) async {
    await credentials.delete(id);
    await onChanged?.call(id);
  }
}
