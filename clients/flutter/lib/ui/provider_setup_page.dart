// Derived from Mika (https://github.com/wangzan101/Mika, Apache-2.0, commit 5f630d9),
// Copyright 2026 wangzan101. Modified by Nova: layout and flow of ModelSetupScreen.kt /
// ModelsScreen.kt re-implemented in Flutter on Nova's backend, credentials and components.
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../agent_core/model_catalog.dart';
import '../agent_core/model_client.dart' show AgentFailure, ModelProtocol;
import '../agent_core/model_presets.dart';
import '../agent_core/model_probe.dart';
import '../agent_core/provider_credentials.dart';
import '../settings/model_settings_backend.dart';
import 'components.dart';
import 'provider_logo.dart';
import 'credential_ui.dart';
import 'local_dialog.dart';
import 'provider_setup_copy.dart';
import 'theme.dart';
import 'motion.dart';

/// Opens the provider setup page and completes when it is closed.
Future<void> showProviderSetupPage(
  BuildContext context,
  ModelSettingsBackend backend,
  ModelSettingsView view, {
  String language = 'en',
  String? title,
  Future<void> Function(BuildContext)? onManageCredentials,
  Future<bool> Function(BuildContext)? onChatGpt,
}) => Navigator.of(context).push<void>(
  novaRoute(
    (_) => ProviderSetupPage(
      backend: backend,
      view: view,
      language: language,
      title: title,
      onManageCredentials: onManageCredentials,
      onChatGpt: onChatGpt,
    ),
  ),
);

const customProviderId = 'custom';

/// The ChatGPT account route and the on-device model are not something a key
/// provider can speak; when one is in use, a key provider starts from Chat
/// Completions.
ModelProtocol _keyProtocol(ModelProtocol protocol) =>
    protocol == ModelProtocol.chatgptResponses ||
        protocol == ModelProtocol.local
    ? ModelProtocol.chatCompletions
    : protocol;

/// Connect a model provider: sign in with an account, or pick a provider, paste
/// a key and let Nova list its models and ask one to call a tool before saving.
/// Keys go only to the backend's secure storage; nothing key-like is kept here
/// beyond the text field.
class ProviderSetupPage extends StatefulWidget {
  const ProviderSetupPage({
    super.key,
    required this.backend,
    required this.view,
    this.language = 'en',
    this.title,
    this.onManageCredentials,
    this.onChatGpt,
  });
  final ModelSettingsBackend backend;
  final ModelSettingsView view;
  final String language;
  final String? title;
  final Future<void> Function(BuildContext)? onManageCredentials;
  final Future<bool> Function(BuildContext)? onChatGpt;

  @override
  State<ProviderSetupPage> createState() => _ProviderSetupPageState();
}

enum _Test { idle, running, failed }

class _StaleTest implements Exception {
  const _StaleTest();
}

class _ProviderSetupPageState extends State<ProviderSetupPage> {
  late ModelSettingsView _view = widget.view;
  late String _presetId = widget.view.endpoint.isEmpty
      ? (widget.view.providerId ??
            orderedModelPresets(widget.language).first.id)
      : (widget.view.providerId ??
            ModelPreset.forEndpoint(widget.view.endpoint)?.id ??
            customProviderId);
  late final _endpoint = TextEditingController(
    text: widget.view.endpoint.isNotEmpty
        ? widget.view.endpoint
        : (ModelPreset.byId(_presetId)?.endpoint ?? ''),
  );
  final _key = TextEditingController();
  final _model = TextEditingController();
  late ModelProtocol _protocol = widget.view.endpoint.isNotEmpty
      ? _keyProtocol(widget.view.protocol)
      : (ModelPreset.byId(_presetId)?.protocol ??
            _keyProtocol(widget.view.protocol));
  late String _customEndpoint =
      ModelPreset.forEndpoint(widget.view.endpoint) == null
      ? widget.view.endpoint
      : '';
  var _showKey = false, _manual = false, _noList = false;
  var _formOpen = true;
  var _test = _Test.idle;
  var _revision = 0;
  String? _failure, _note;
  var _saved = <SavedProvider>[];
  var _hasSavedKey = false;
  var _merged = false;

  ProviderSetupCopy get _copy => ProviderSetupCopy(widget.language);
  ModelPreset? get _preset => ModelPreset.byId(_presetId);

  List<ModelPreset> _orderedProviders() {
    final ordered = orderedModelPresets(widget.language);
    final rank = {for (var i = 0; i < ordered.length; i++) ordered[i].id: i};
    final index = {
      for (var i = 0; i < _view.providers.length; i++) _view.providers[i].id: i,
    };
    return [..._view.providers]..sort((a, b) {
      final cmp = (rank[a.id] ?? 999).compareTo(rank[b.id] ?? 999);
      return cmp != 0 ? cmp : index[a.id]!.compareTo(index[b.id]!);
    });
  }

  bool get _isCustom => _preset == null;
  bool get _urlEditable => _isCustom;
  bool get _showModel => _noList || _manual;

  /// A provider that lists no models still has a recommended one to try.
  void _seedRecommendedModel() {
    final recommended = _preset?.recommendedModels;
    if (_model.text.isEmpty && recommended != null && recommended.isNotEmpty) {
      _model.text = recommended.first;
    }
  }

  @override
  void initState() {
    super.initState();
    _refreshSaved(initial: true);
    _refreshKeyStatus();
    _showMergeNotice();
  }

  /// Said once, after older duplicate keys were folded into one per provider.
  Future<void> _showMergeNotice() async {
    try {
      final merged = await widget.backend.takeMergeNotice();
      if (merged && mounted) setState(() => _merged = true);
    } catch (_) {
      // Only a courtesy note.
    }
  }

  @override
  void dispose() {
    _endpoint.dispose();
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  Future<void> _refreshSaved({bool initial = false}) async {
    try {
      final saved = await widget.backend.savedProviders();
      final next = await widget.backend.load();
      if (!mounted) return;
      setState(() {
        _saved = saved;
        _view = next;
        if (initial) _formOpen = saved.isEmpty;
      });
    } catch (_) {
      // The list is a convenience; the form still works without it.
    }
  }

  Future<void> _refreshKeyStatus() async {
    final endpoint = _endpoint.text;
    bool saved;
    try {
      saved = await widget.backend.hasCredential(_preset?.id, endpoint);
    } catch (_) {
      saved = false;
    }
    if (mounted && endpoint == _endpoint.text) {
      setState(() => _hasSavedKey = saved);
    }
  }

  /// Anything the user changes makes an in-flight test obsolete.
  void _invalidate() {
    _revision++;
    _test = _Test.idle;
    _failure = null;
    _note = null;
  }

  void _choose(String id, {bool keepKey = false}) {
    setState(() {
      if (_presetId == customProviderId) _customEndpoint = _endpoint.text;
      _presetId = id;
      final preset = _preset;
      if (preset != null) {
        _endpoint.text = ModelPreset.forEndpoint(widget.view.endpoint)?.id == id
            ? widget.view.endpoint
            : preset.endpoint;
        _protocol = preset.protocol;
      } else {
        _endpoint.text = _customEndpoint;
        _protocol = _keyProtocol(widget.view.protocol);
      }
      if (!keepKey) _key.clear();
      _model.clear();
      _manual = false;
      _noList = false;
      _hasSavedKey = false;
      _invalidate();
    });
    _refreshKeyStatus();
  }

  String? get _urlProblem {
    if (!_urlEditable) return null;
    final text = _endpoint.text.trim();
    if (text.isEmpty) return _copy.urlNeed;
    if (!text.startsWith('http://') && !text.startsWith('https://')) {
      return _copy.urlScheme;
    }
    return null;
  }

  bool get _unencrypted {
    final uri = Uri.tryParse(_endpoint.text.trim());
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty) return false;
    return !_loopback(uri.host);
  }

  static bool _loopback(String host) {
    final h = host.replaceAll('[', '').replaceAll(']', '');
    return h == 'localhost' || InternetAddress.tryParse(h)?.isLoopback == true;
  }

  /// Local services run without a key; every other provider needs one.
  bool get _keyRequired {
    final uri = Uri.tryParse(_endpoint.text.trim());
    return !(_isCustom && uri != null && _loopback(uri.host));
  }

  ModelPreset? get _suggestion => _isCustom && _urlProblem == null
      ? ModelPreset.forHost(_endpoint.text)
      : null;

  bool get _canTest =>
      _urlProblem == null &&
      !_unencrypted &&
      _test != _Test.running &&
      (!_keyRequired || _key.text.trim().isNotEmpty || _hasSavedKey) &&
      (!_noList || _model.text.trim().isNotEmpty);

  ProviderKind get _exampleKind =>
      _suggestion?.providerKind ??
      _preset?.providerKind ??
      (_protocol == ModelProtocol.responses
          ? ProviderKind.openAiResponses
          : ProviderKind.openAiCompat);

  ModelSettingsInput _input(String model, String key) => ModelSettingsInput(
    providerId: _preset?.id,
    endpoint: _endpoint.text.trim(),
    model: model,
    protocol: _protocol,
    newKey: key,
  );

  Future<void> _testAndSave() async {
    if (!_canTest) return;
    // The keyboard would otherwise cover the result.
    FocusScope.of(context).unfocus();
    // A coding-plan key works only at its plan's address: move there rather
    // than fail on the pay-as-you-go one.
    final plan = ModelPreset.planFor(_preset?.id, _key.text);
    if (plan != null) _choose(plan.id, keepKey: true);
    if (!await _settlePlan()) return;
    final copy = _copy;
    final revision = ++_revision;
    void checkFresh() {
      if (!mounted || revision != _revision) throw const _StaleTest();
    }

    setState(() {
      _test = _Test.running;
      _failure = null;
      _note = null;
    });
    final typedKey = _key.text.trim();
    final key = typedKey.isNotEmpty
        ? typedKey
        : (!_hasSavedKey && !_keyRequired ? keylessServiceKey : '');
    final typed = _showModel ? _model.text.trim() : '';
    final backend = widget.backend;
    final preset = _preset;
    try {
      ModelListResult listed;
      try {
        listed = await backend.listModelsDetailed(_input('', key));
      } catch (_) {
        listed = const ModelListFailed(ListFailure.network);
      }
      checkFresh();
      final models = listed is ModelListOk ? listed.models : <ListedModel>[];
      if (listed is ModelListFailed &&
          listed.reason != ListFailure.notSupported &&
          typed.isEmpty) {
        setState(() {
          _test = _Test.failed;
          _failure = copy.failed(copy.listFailure(listed as ModelListFailed));
          _manual = true;
        });
        return;
      }
      if (models.isEmpty && typed.isEmpty) {
        setState(() {
          _test = _Test.idle;
          _noList = true;
          _seedRecommendedModel();
        });
        return;
      }
      String? selected;
      String? note;
      if (typed.isNotEmpty) {
        final result = await backend.probe(_input(typed, key));
        checkFresh();
        switch (result) {
          case ProbeFailed(:final error):
            setState(() {
              _test = _Test.failed;
              _failure = copy.failed(
                copy.probeFailed(
                  classifyProbeFailure(error, typed),
                  example: copy.exampleModel(_exampleKind),
                  listMissing: models.isEmpty && _isCustom,
                ),
              );
            });
            return;
          case ProbeNoToolCall():
            note = copy.noToolsKept(typed);
          case ProbeToolCalled():
            selected = typed;
        }
      } else {
        final done = await probeListedModels(
          models: models,
          base: preset?.capabilities ?? const ProviderCapabilities(),
          familyTokens: preset?.familyTokens ?? const [],
          recommended: preset?.recommendedModels ?? const [],
          protocol: _protocol == ModelProtocol.responses
              ? WireProtocol.responses
              : WireProtocol.chatCompletions,
          baseUrl: _endpoint.text.trim(),
          preferred: _isCurrent(_endpoint.text.trim()) ? _view.model : null,
          probe: (model) async {
            checkFresh();
            final result = await backend.probe(_input(model, key));
            checkFresh();
            return result;
          },
        );
        checkFresh();
        switch (done) {
          case ProviderTestBlocked(:final failure):
            setState(() {
              _test = _Test.failed;
              _failure = copy.failed(
                copy.probeFailed(
                  failure,
                  example: copy.exampleModel(_exampleKind),
                ),
              );
            });
            return;
          case ProviderTestDone(main: null, rejected: []):
            setState(() {
              _test = _Test.idle;
              _noList = true;
              _seedRecommendedModel();
            });
            return;
          case final ProviderTestDone result:
            if (!result.keyProven) {
              // No model got an answer from the provider, so nothing says the
              // key works: show why and store nothing.
              setState(() {
                _test = _Test.failed;
                _failure = copy.notProven(
                  result,
                  example: copy.exampleModel(_exampleKind),
                );
              });
              return;
            }
            selected = result.main;
            note = copy.probeNote(result);
        }
      }
      await backend.saveCredential(_input(selected ?? '', key));
      checkFresh();
      await _refreshSaved();
      if (!mounted) return;
      note ??= copy.t(
        '密钥已保存，当前模型未更改。请在模型设置中选择要使用的模型。',
        'Key saved. Your current model is unchanged. Choose a model in model settings.',
      );
      final billing = copy.billingNote(preset);
      if (billing != null) note = '$billing\n$note';
      setState(() {
        _test = _Test.idle;
        _note = note;
        _formOpen = false;
        _key.clear();
        _model.clear();
        _manual = false;
        _noList = false;
      });
    } on _StaleTest {
      return;
    } catch (_) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _test = _Test.failed;
        _failure = copy.failed(copy.saveFailed);
      });
    }
  }

  /// Where plan and pay-as-you-go share one key, asks the plan's address once,
  /// before saving, and keeps the key at whichever address serves it. The
  /// choice stays fixed afterwards: a plan that runs out later is reported,
  /// never quietly moved to the balance. False when the form changed meanwhile.
  Future<bool> _settlePlan() async {
    final check = ModelPreset.planCheckFor(_preset?.id);
    final key = _key.text.trim();
    if (check == null || key.isEmpty) return true;
    final revision = _revision;
    setState(() {
      _test = _Test.running;
      _failure = null;
      _note = null;
    });
    ProbeResult result;
    try {
      result = await widget.backend.probe(
        ModelSettingsInput(
          providerId: check.plan.id,
          endpoint: check.plan.endpoint,
          model: check.model,
          protocol: check.plan.protocol,
          newKey: key,
        ),
      );
    } catch (_) {
      result = const ProbeFailed(AgentFailure('model_request_failed'));
    }
    if (!mounted || revision != _revision) return false;
    switch (planAnswer(result)) {
      case PlanAnswer.hasPlan when _presetId != check.plan.id:
        _choose(check.plan.id, keepKey: true);
      case PlanAnswer.noPlan when _presetId != check.payAsYouGo.id:
        _choose(check.payAsYouGo.id, keepKey: true);
      case _:
    }
    return true;
  }

  Future<void> _openDetail(SavedProvider provider) async {
    await Navigator.of(context).push<void>(
      novaRoute(
        (_) => ProviderDetailPage(
          backend: widget.backend,
          provider: provider,
          view: _view,
          language: widget.language,
        ),
      ),
    );
    if (mounted) await _refreshSaved();
  }

  Future<void> _signInChatGpt() async {
    final close = await widget.onChatGpt!(context);
    if (mounted && close) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final copy = _copy;
    final preset = _preset;
    final suggestion = _suggestion;
    final note = preset == null
        ? null
        : (widget.language == 'zh' ? preset.noteZh : preset.noteEn);
    final urlProblem = _urlProblem;
    return NovaPage(
      title: widget.title ?? copy.setupTitle,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [
            if (_view.securityText case final security?)
              _text(security, pad: const EdgeInsets.fromLTRB(20, 4, 20, 14)),
            if (_merged)
              _text(
                copy.t(
                  '同一厂商的多把密钥已合并为一把。',
                  'Several keys for one provider were merged into one.',
                ),
                key: const ValueKey('provider.mergeNotice'),
              ),
            if (_saved.isNotEmpty)
              NovaSection(
                header: copy.providers,
                children: [
                  for (final p in _saved)
                    NovaTile(
                      key: ValueKey('provider.saved.${p.id}'),
                      leadingSize: 30,
                      leading: ProviderLogo(
                        p.presetId ?? ModelPreset.forEndpoint(p.endpoint)?.id,
                        name: p.labelFor(widget.language),
                      ),
                      title: p.labelFor(widget.language),
                      subtitle: Text(
                        _shortUrl(p.endpoint) +
                            switch (ModelPreset.billingOf(
                              p.presetId ??
                                  ModelPreset.forEndpoint(p.endpoint)?.id,
                            )) {
                              Billing.plan => ' · ${copy.planBilling}',
                              Billing.payAsYouGo =>
                                ' · ${copy.payAsYouGoBilling}',
                              null => '',
                            } +
                            (_isCurrentProvider(p)
                                ? ' · ${copy.inUse} ${_view.model}'
                                : ''),
                      ),
                      trailing: const CupertinoListTileChevron(),
                      onTap: () => _openDetail(p),
                    ),
                  if (!_formOpen)
                    NovaTile(
                      key: const ValueKey('provider.add'),
                      leading: const NovaIconTile(LucideIcons.plus),
                      title: copy.addProvider,
                      onTap: () => setState(() => _formOpen = true),
                    ),
                ],
              ),
            if (_note != null) NovaNotice(_note!, tone: NovaTone.warning),
            if (_formOpen) ...[
              if (widget.onChatGpt != null)
                NovaSection(
                  header: copy.accountGroup,
                  children: [
                    NovaTile(
                      key: const ValueKey('provider.chatgpt'),
                      leading: const NovaIconTile(LucideIcons.userRound),
                      title: 'ChatGPT',
                      subtitle: Text(copy.chatGptRowSubtitle),
                      trailing: const CupertinoListTileChevron(),
                      onTap: _signInChatGpt,
                    ),
                  ],
                ),
              _header(copy.keyGroup),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final p in _orderedProviders())
                      // Providers iOS cannot chat with stay hidden, unless it is
                      // the one already chosen.
                      if (p.availableOn(defaultTargetPlatform) ||
                          _presetId == p.id)
                        ChoiceChip(
                          key: ValueKey('provider.chip.${p.id}'),
                          avatar: ProviderLogo(
                            p.id,
                            name: p.label(widget.language),
                            size: 18,
                          ),
                          label: Text(p.label(widget.language)),
                          selected: _presetId == p.id,
                          onSelected: (_) => _choose(p.id),
                        ),
                    if (_view.customEndpoint)
                      ChoiceChip(
                        key: const ValueKey('provider.chip.custom'),
                        label: Text(copy.custom),
                        selected: _isCustom,
                        onSelected: (_) => _choose(customProviderId),
                      ),
                  ],
                ),
              ),
              if (_isCustom) _protocolRow(copy),
              if (_urlEditable)
                _field(
                  key: const ValueKey('provider.baseUrl'),
                  controller: _endpoint,
                  label: copy.baseUrl,
                  helper: copy.baseUrlHelp,
                  keyboardType: TextInputType.url,
                  onChanged: () {
                    _key.clear();
                    _invalidate();
                    _hasSavedKey = false;
                    _refreshKeyStatus();
                  },
                ),
              _field(
                key: const ValueKey('provider.key'),
                controller: _key,
                label: copy.apiKey,
                hint: _hasSavedKey
                    ? CredentialCopy(widget.language).replace
                    : _keyRequired
                    ? copy.keyHint
                    : copy.keyOptional,
                obscure: !_showKey,
                onChanged: _invalidate,
                suffix: _KeyToggle(
                  key: const ValueKey('provider.key.toggle'),
                  shown: _showKey,
                  copy: copy,
                  onPressed: () => setState(() => _showKey = !_showKey),
                ),
              ),
              if (_showModel)
                _field(
                  key: const ValueKey('provider.model'),
                  controller: _model,
                  label: copy.modelName,
                  hint: preset?.recommendedModels.isNotEmpty == true
                      ? preset!.recommendedModels.first
                      : copy.exampleModel(_exampleKind),
                  keyboardType: TextInputType.url,
                  onChanged: _invalidate,
                ),
              if (preset != null && preset.keyUrl.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: TextButton(
                      key: const ValueKey('provider.keyLink'),
                      onPressed: () => launchUrl(
                        Uri.parse(preset.keyUrl),
                        mode: LaunchMode.externalApplication,
                      ),
                      child: Text(copy.getKey),
                    ),
                  ),
                ),
              if (!_noList)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: TextButton(
                      key: const ValueKey('provider.manual'),
                      onPressed: () => setState(() {
                        _manual = !_manual;
                        _invalidate();
                      }),
                      child: Text(_manual ? copy.manualOff : copy.manualOn),
                    ),
                  ),
                ),
              if (_manual && !_noList)
                _text(
                  copy.manualNote,
                  key: const ValueKey('provider.manualNote'),
                ),
              if (note != null) _text(note),
              if (urlProblem != null && _endpoint.text.trim().isNotEmpty)
                _text(urlProblem, color: Nova.red),
              if (suggestion != null) ...[
                _text(
                  copy.presetMatch(suggestion.label(widget.language)),
                  key: const ValueKey('provider.suggestion'),
                  color: Nova.amber,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: TextButton(
                      key: const ValueKey('provider.usePreset'),
                      onPressed: () => _choose(suggestion.id, keepKey: true),
                      child: Text(
                        copy.usePreset(suggestion.label(widget.language)),
                      ),
                    ),
                  ),
                ),
              ],
              if (_noList)
                _text(
                  _isCustom ? copy.noListCustom : copy.noListPreset,
                  key: const ValueKey('provider.noList'),
                ),
              if (_unencrypted)
                _text(
                  copy.urlUnencrypted,
                  key: const ValueKey('provider.unencrypted'),
                  color: Nova.amber,
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: FilledButton(
                  key: const ValueKey('provider.test'),
                  onPressed: _canTest ? _testAndSave : null,
                  child: Text(
                    _test == _Test.running ? copy.testing : copy.testAndSave,
                  ),
                ),
              ),
              if (_test == _Test.failed && _failure != null)
                _text(
                  _failure!,
                  key: const ValueKey('provider.failed'),
                  color: Nova.red,
                  pad: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                ),
              _text(copy.testNote),
            ],
            if (widget.onManageCredentials != null)
              NovaSection(
                surface: Nova.sheetCell,
                footer: copy.keysStayHere,
                children: [
                  NovaTile(
                    surface: Nova.sheetCell,
                    key: const ValueKey('model.credentials'),
                    title: copy.t('语音专用密钥', 'Speech-only keys'),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () async {
                      await widget.onManageCredentials!(context);
                      if (mounted) {
                        await _refreshSaved();
                        await _refreshKeyStatus();
                      }
                    },
                  ),
                ],
              )
            else
              _text(copy.keysStayHere),
          ],
        ),
      ),
    );
  }

  /// The saved record the selection uses; by address only when the
  /// selection names none.
  bool _isCurrentProvider(SavedProvider provider) => _view.credentialId != null
      ? provider.id == _view.credentialId
      : _isCurrent(provider.endpoint);

  bool _isCurrent(String endpoint) {
    try {
      return ProviderCredentials.scopeForEndpoint(endpoint) ==
          ProviderCredentials.scopeForEndpoint(_view.endpoint);
    } on AgentFailure {
      return false;
    }
  }

  Widget _protocolRow(ProviderSetupCopy copy) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    child: Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(copy.protocol, style: const TextStyle(fontSize: 15)),
        for (final (protocol, label) in const [
          (ModelProtocol.chatCompletions, 'Chat Completions'),
          (ModelProtocol.responses, 'Responses'),
        ])
          ChoiceChip(
            label: Text(label),
            selected: _protocol == protocol,
            onSelected: (_) => setState(() {
              _protocol = protocol;
              _invalidate();
            }),
          ),
      ],
    ),
  );

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 6, 20, 8),
    child: Text(
      text,
      style: TextStyle(
        color: Nova.secondary,
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
    ),
  );

  Widget _text(
    String text, {
    Key? key,
    Color? color,
    EdgeInsets pad = const EdgeInsets.fromLTRB(20, 2, 20, 8),
  }) => Padding(
    key: key,
    padding: pad,
    child: Text(
      text,
      style: TextStyle(
        color: color ?? Nova.secondary,
        fontSize: 13,
        height: 1.45,
      ),
    ),
  );

  Widget _field({
    required Key key,
    required TextEditingController controller,
    required String label,
    required VoidCallback onChanged,
    String? hint,
    String? helper,
    bool obscure = false,
    Widget? suffix,
    TextInputType? keyboardType,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    child: TextField(
      key: key,
      controller: controller,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: keyboardType,
      onChanged: (_) => setState(onChanged),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        helperMaxLines: 3,
        suffixIcon: suffix,
        filled: true,
        fillColor: Nova.sheetCell,
      ),
    ),
  );
}

String _shortUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return url;
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return '${uri.host}${uri.hasPort ? ':${uri.port}' : ''}$path';
}

// ---------------------------------------------------------------------------

/// One connected provider: status, address, whether a key is stored, a few of
/// its models with capability tags, and removal.
class ProviderDetailPage extends StatefulWidget {
  const ProviderDetailPage({
    super.key,
    required this.backend,
    required this.provider,
    required this.view,
    this.language = 'en',
  });
  final ModelSettingsBackend backend;
  final SavedProvider provider;
  final ModelSettingsView view;
  final String language;

  /// Models shown before "view all".
  static const preview = 3;

  @override
  State<ProviderDetailPage> createState() => _ProviderDetailPageState();
}

class _ProviderDetailPageState extends State<ProviderDetailPage> {
  ModelListResult? _listing;
  String? _message;
  var _busy = false;
  late final ModelSettingsView _view = widget.view;

  ProviderSetupCopy get _copy => ProviderSetupCopy(widget.language);
  ModelPreset? get _preset => widget.provider.preset;
  ModelProtocol? _declared;
  ModelProtocol get _protocol => _declared ?? widget.provider.protocol;
  bool get _isCurrent {
    if (_view.credentialId case final id?) return widget.provider.id == id;
    try {
      return ProviderCredentials.scopeForEndpoint(widget.provider.endpoint) ==
          ProviderCredentials.scopeForEndpoint(_view.endpoint);
    } on AgentFailure {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  ModelSettingsInput _input(
    String model, {
    String key = '',
    ModelProtocol? protocol,
  }) => ModelSettingsInput(
    providerId: widget.provider.id,
    endpoint: widget.provider.endpoint,
    model: model,
    protocol: protocol ?? _protocol,
    newKey: key,
  );

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _listing = null);
    ModelListResult result;
    try {
      result = await widget.backend.listModelsDetailed(_input(''));
    } catch (_) {
      result = const ModelListFailed(ListFailure.network);
    }
    if (mounted) setState(() => _listing = result);
  }

  List<ModelOption> get _options {
    final listing = _listing;
    if (listing is! ModelListOk) return const [];
    final options = mergeModelOptions(
      listing.models,
      _preset?.capabilities ?? const ProviderCapabilities(),
    );
    if (!_isCurrent || options.any((o) => o.id == _view.model)) return options;
    // The model in use may be typed by hand and absent from the list.
    return [
      ModelOption(
        id: _view.model,
        capabilities: _preset?.capabilities ?? const ProviderCapabilities(),
        toolCallsKnown: false,
        visionKnown: false,
        contextKnown: false,
        typed: true,
      ),
      ...options,
    ];
  }

  /// Changes the stored provider declaration, never the selected model route.
  Future<void> _setProtocol(ModelProtocol protocol) async {
    if (_busy || protocol == _protocol) return;
    final copy = _copy;
    setState(() {
      _busy = true;
      _message = null;
    });
    String? message;
    try {
      await widget.backend.saveCredential(_input('', protocol: protocol));
      _declared = protocol;
    } catch (_) {
      message = copy.actionFailed;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = message;
    });
    if (message == null) await _load();
  }

  Future<void> _chooseModel(ModelOption option) async {
    if (_busy) return;
    final copy = _copy;
    await showNovaSheet<void>(
      context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(option.id, style: _modelIdStyle),
              const SizedBox(height: 8),
              _Tags(option: option, copy: copy),
              const SizedBox(height: 16),
              Text(
                copy.t(
                  '这里只查看模型能力；请在模型设置中选择使用。',
                  'Model capabilities only. Choose a model in model settings.',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Lists and probes with [key] before it replaces the stored one, so a
  /// mistyped key cannot overwrite a working key. `problem` is what to tell
  /// the user when the provider did not accept it; `needsModel` means there
  /// was no model to ask, so the user must type one ([typedModel]) before the
  /// key can be checked. Both clear: the provider accepted the key.
  Future<({String? problem, bool needsModel})> _checkKey(
    String key, {
    String typedModel = '',
  }) async {
    const accepted = (problem: null, needsModel: false);
    const needsModel = (problem: null, needsModel: true);
    final copy = _copy;
    final backend = widget.backend;
    final preset = _preset;
    final example = copy.exampleModel(
      preset?.providerKind ?? ProviderKind.openAiCompat,
    );
    Future<({String? problem, bool needsModel})> askOne(String model) async {
      final result = await backend.probe(_input(model, key: key));
      if (result is ProbeFailed) {
        final failure = classifyProbeFailure(result.error, model);
        if (!failure.keyAccepted) {
          return (
            problem: copy.failed(copy.probeFailed(failure, example: example)),
            needsModel: false,
          );
        }
      }
      return accepted;
    }

    if (typedModel.isNotEmpty) return askOne(typedModel);
    ModelListResult listed;
    try {
      listed = await backend.listModelsDetailed(_input('', key: key));
    } catch (_) {
      listed = const ModelListFailed(ListFailure.network);
    }
    if (listed is ModelListFailed &&
        listed.reason != ListFailure.notSupported) {
      return (
        problem: copy.failed(copy.listFailure(listed)),
        needsModel: false,
      );
    }
    final models = listed is ModelListOk ? listed.models : <ListedModel>[];
    final inUse = _isCurrent ? _view.model : null;
    if (models.isEmpty) {
      // No list to choose from: ask the model in use, or the preset's own.
      final model = inUse ?? preset?.recommendedModels.firstOrNull;
      return model == null ? needsModel : askOne(model);
    }
    final done = await probeListedModels(
      models: models,
      base: preset?.capabilities ?? const ProviderCapabilities(),
      familyTokens: preset?.familyTokens ?? const [],
      recommended: preset?.recommendedModels ?? const [],
      protocol: _protocol == ModelProtocol.responses
          ? WireProtocol.responses
          : WireProtocol.chatCompletions,
      baseUrl: widget.provider.endpoint,
      preferred: inUse,
      probe: (model) => backend.probe(_input(model, key: key)),
    );
    switch (done) {
      case ProviderTestBlocked(:final failure):
        return (
          problem: copy.failed(copy.probeFailed(failure, example: example)),
          needsModel: false,
        );
      case ProviderTestDone(main: null, rejected: []):
        // Nothing in the list could be tried.
        return needsModel;
      case final ProviderTestDone result when !result.keyProven:
        return (
          problem: copy.notProven(result, example: example),
          needsModel: false,
        );
      case ProviderTestDone():
        return accepted;
    }
  }

  Future<void> _changeKey() async {
    final copy = _copy;
    final saved = await showCredentialKeySheet<bool>(
      context,
      language: widget.language,
      title: widget.provider.labelFor(widget.language),
      state: CredentialState.configured,
      modelHint: copy.testModelHint,
      onSave: (value, typedModel) async {
        if (!ProviderCredentials.acceptsKey(value)) {
          return CredentialSaveOutcome.failed(
            CredentialCopy(widget.language).badKey,
          );
        }
        try {
          final check = await _checkKey(value, typedModel: typedModel);
          if (check.needsModel) {
            // The old key stays; ask for a model name to test with.
            return CredentialSaveOutcome.needsModel(copy.keyNeedsModel);
          }
          if (check.problem case final problem?) {
            return CredentialSaveOutcome.failed(problem);
          }
          await widget.backend.saveCredential(_input('', key: value));
          return const CredentialSaveOutcome.done(true);
        } catch (_) {
          return CredentialSaveOutcome.failed(copy.actionFailed);
        }
      },
    );
    if (saved == true && mounted) await _load();
  }

  Future<void> _delete() async {
    final copy = _copy;
    final confirmed = await showLocalDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          copy.deleteTitle(widget.provider.labelFor(widget.language)),
        ),
        content: Text(copy.deleteBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(copy.cancel),
          ),
          TextButton(
            key: const ValueKey('provider.delete.confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(copy.deleteConfirm, style: TextStyle(color: Nova.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.backend.deleteProvider(widget.provider.id);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) setState(() => _message = copy.actionFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = _copy;
    final listing = _listing;
    final options = _options;
    final preview = options.take(ProviderDetailPage.preview).toList();
    final failed = listing is ModelListFailed ? listing : null;
    final unlisted =
        (listing is ModelListOk && listing.models.isEmpty) ||
        failed?.reason == ListFailure.notSupported;
    final protocolLabel = switch (_protocol) {
      ModelProtocol.responses => 'OpenAI Responses',
      _ => copy.t('OpenAI 兼容', 'OpenAI-compatible'),
    };
    return NovaPage(
      title: widget.provider.labelFor(widget.language),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [
            NovaSection(
              header: copy.connection,
              children: [
                NovaTile(
                  title: copy.status,
                  subtitle: listing == null
                      ? Text(copy.listing)
                      : Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: NovaStatusChip(
                            failed != null && !unlisted
                                ? copy.listFailedShort
                                : copy.connected,
                            key: const ValueKey('provider.status'),
                            tone: failed != null && !unlisted
                                ? NovaTone.danger
                                : NovaTone.success,
                          ),
                        ),
                ),
                NovaTile(
                  title: copy.api,
                  subtitle: _preset == null
                      ? Wrap(
                          spacing: 8,
                          children: [
                            for (final (protocol, label) in const [
                              (
                                ModelProtocol.chatCompletions,
                                'Chat Completions',
                              ),
                              (ModelProtocol.responses, 'Responses'),
                            ])
                              ChoiceChip(
                                key: ValueKey(
                                  'provider.protocol.${protocol.name}',
                                ),
                                label: Text(label),
                                selected: _protocol == protocol,
                                onSelected: _busy
                                    ? null
                                    : (_) => _setProtocol(protocol),
                              ),
                          ],
                        )
                      : Text(protocolLabel),
                ),
                NovaTile(
                  title: copy.address,
                  subtitle: Text(_shortUrl(widget.provider.endpoint)),
                ),
                NovaTile(
                  key: const ValueKey('provider.key.row'),
                  title: copy.apiKey,
                  // Under the title, like the status row: a chip beside a
                  // long title has no room at large text sizes.
                  subtitle: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: CredentialStatusChip(
                      CredentialState.configured,
                      language: widget.language,
                    ),
                  ),
                  // An account's token comes from signing in, not typing.
                  trailing: widget.provider.account
                      ? null
                      : const CupertinoListTileChevron(),
                  onTap: _busy || widget.provider.account ? null : _changeKey,
                ),
              ],
            ),
            if (failed != null && !unlisted)
              NovaNotice(copy.failed(copy.listFailure(failed))),
            if (_message != null) NovaNotice(_message!),
            NovaSection(
              header: copy.models,
              trailing: CupertinoButton(
                padding: EdgeInsets.zero,
                minimumSize: Size.zero,
                onPressed: listing == null ? null : _load,
                child: Text(
                  copy.refresh,
                  style: TextStyle(fontSize: 13, color: Nova.accent),
                ),
              ),
              children: [
                for (final option in preview)
                  _ModelTile(
                    option: option,
                    copy: copy,
                    current: _isCurrent && option.id == _view.model,
                    onTap: _busy ? null : () => _chooseModel(option),
                  ),
                if (options.length > preview.length)
                  NovaTile(
                    key: const ValueKey('provider.viewAll'),
                    title: copy.viewAll(options.length),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () => Navigator.of(context).push<void>(
                      novaRoute(
                        (_) => _AllModelsPage(
                          title: copy.allModelsTitle(
                            widget.provider.labelFor(widget.language),
                          ),
                          options: options,
                          copy: copy,
                          currentId: _isCurrent ? _view.model : null,
                          onChoose: (option) {
                            Navigator.of(context).pop();
                            _chooseModel(option);
                          },
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (listing is ModelListOk && listing.truncated)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(
                  copy.truncatedNote(listing.models.length),
                  key: const ValueKey('provider.truncated'),
                  style: TextStyle(color: Nova.secondary, fontSize: 13),
                ),
              ),
            if (unlisted)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(
                  copy.noListNote,
                  key: const ValueKey('provider.noListNote'),
                  style: TextStyle(color: Nova.secondary, fontSize: 13),
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
            NovaSection(
              footer: _isCurrent ? copy.deleteInUse : null,
              children: [
                NovaTile(
                  key: const ValueKey('provider.delete'),
                  leading: NovaIconTile(
                    LucideIcons.trash2,
                    color: _isCurrent ? Nova.tertiary : Nova.red,
                  ),
                  title: copy.delete,
                  onTap: _isCurrent || _busy ? null : _delete,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The show/hide control of a key field. It reads as one toggle whose state is
/// announced, rather than a button whose label changes.
class _KeyToggle extends StatelessWidget {
  const _KeyToggle({
    super.key,
    required this.shown,
    required this.copy,
    required this.onPressed,
  });
  final bool shown;
  final ProviderSetupCopy copy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    toggled: shown,
    label: copy.showKey,
    onTap: onPressed,
    excludeSemantics: true,
    child: TextButton(
      onPressed: onPressed,
      child: Text(shown ? copy.hide : copy.show),
    ),
  );
}

TextStyle get _modelIdStyle => TextStyle(
  fontFamily: 'monospace',
  fontSize: 15,
  fontWeight: FontWeight.w500,
  color: Nova.text,
);

class _ModelTile extends StatelessWidget {
  const _ModelTile({
    required this.option,
    required this.copy,
    required this.current,
    this.onTap,
  });
  final ModelOption option;
  final ProviderSetupCopy copy;
  final bool current;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => NovaTile(
    key: ValueKey('provider.model.${option.id}'),
    title: option.id,
    subtitle: _Tags(option: option, copy: copy),
    trailing: current
        ? NovaStatusChip(copy.inUse, tone: NovaTone.success)
        : null,
    onTap: onTap,
  );
}

class _Tags extends StatelessWidget {
  const _Tags({required this.option, required this.copy});
  final ModelOption option;
  final ProviderSetupCopy copy;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 5,
    runSpacing: 4,
    children: [
      for (final (label, strong) in copy.tags(option))
        NovaStatusChip(
          label,
          tone: strong ? NovaTone.active : NovaTone.neutral,
        ),
    ],
  );
}

class _AllModelsPage extends StatelessWidget {
  const _AllModelsPage({
    required this.title,
    required this.options,
    required this.copy,
    required this.currentId,
    required this.onChoose,
  });
  final String title;
  final List<ModelOption> options;
  final ProviderSetupCopy copy;
  final String? currentId;
  final void Function(ModelOption) onChoose;

  @override
  Widget build(BuildContext context) => NovaPage(
    title: title,
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        children: [
          NovaSection(
            children: [
              for (final option in options)
                _ModelTile(
                  option: option,
                  copy: copy,
                  current: option.id == currentId,
                  onTap: () => onChoose(option),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
