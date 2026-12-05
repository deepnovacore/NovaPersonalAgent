import '../ui/motion.dart';
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, setEquals;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';
import '../agent_core/provider_credentials.dart';
import '../agent_core/model_client.dart';
import '../agent_core/model_presets.dart';
import '../local_models/local_model_catalog.dart';
import '../local_models/local_model_manager.dart';
import '../settings/model_settings_backend.dart';
import 'components.dart';
import 'local_dialog.dart';
import 'local_model_row.dart';
import 'theme.dart';
import 'nova_notice.dart';

/// An account route the conversation can run on: signed in from the
/// "Account" segment rather than set up with a pasted key.
enum AccountRoute { chatGpt, openRouter, kimiCode, deepSeek }

/// Builds the "Account" segment of the page. The panel calls [onInUse] with
/// the account route in use after each change, or null when none is.
typedef AccountPanelBuilder =
    Widget Function(BuildContext context, ValueChanged<AccountRoute?> onInUse);

/// One page for local secure storage and paired Host model settings.
///
/// With [accounts], the page offers account sign-in (ChatGPT, OpenRouter)
/// beside the API key form and opens on whichever is in use
/// ([accountInUse]). With
/// [localModels], it also offers the on-device chat model, where this device
/// can run it.
Future<void> showModelSettingsEditor(
  BuildContext context,
  ModelSettingsBackend backend, {
  String language = 'en',
  String? title,
  String? description,
  ClearSelection? onClearSelection,
  Future<void> Function(BuildContext)? onManageCredentials,
  AccountPanelBuilder? accounts,
  AccountRoute? accountInUse,
  LocalModelManager? localModels,
}) async {
  final view = await backend.load();
  if (!context.mounted) return;
  await Navigator.of(context).push<void>(
    CupertinoPageRoute(
      builder: (_) => ModelSettingsPage(
        backend: backend,
        view: view,
        language: language,
        title: title,
        description: description,
        onClearSelection: onClearSelection,
        onManageCredentials: onManageCredentials,
        accounts: accounts,
        accountInUse: accountInUse,
        localModels: localModels,
      ),
    ),
  );
}

/// Puts the conversation back on the trial model. The owner of the stored
/// selection snapshots it first and returns what writes that exact selection
/// back (the ChatGPT account route included), or null when there was nothing
/// to restore.
typedef ClearSelection = Future<Future<void> Function()?> Function();

enum _Plan { account, api, local }

/// A key that could not be read is not a missing key: no new one is offered
/// over it, and the read can be retried.
enum _KeyState { checking, saved, missing, unreadable }

/// Lets the embedded account panel tell the page when an account operation
/// is running, so the page holds back what would race it.
class AccountActivity extends InheritedWidget {
  const AccountActivity({
    super.key,
    required this.report,
    required super.child,
  });
  final void Function({required bool busy, required bool signingIn}) report;

  @override
  bool updateShouldNotify(AccountActivity oldWidget) => false;
}

const _customId = 'custom';

/// How long typing settles before the model list is asked for again.
const modelListDebounce = Duration(milliseconds: 400);

class ModelSettingsPage extends StatefulWidget {
  const ModelSettingsPage({
    super.key,
    required this.backend,
    required this.view,
    this.language = 'en',
    this.title,
    this.description,
    this.onClearSelection,
    this.onManageCredentials,
    this.accounts,
    this.accountInUse,
    this.localModels,
  });
  final ModelSettingsBackend backend;
  final ModelSettingsView view;
  final String language;
  final String? title, description;
  final ClearSelection? onClearSelection;
  final Future<void> Function(BuildContext)? onManageCredentials;
  final AccountPanelBuilder? accounts;
  final AccountRoute? accountInUse;

  /// Offers the on-device chat model when this device can run it.
  final LocalModelManager? localModels;

  @override
  State<ModelSettingsPage> createState() => _ModelSettingsPageState();
}

class _ModelSettingsPageState extends State<ModelSettingsPage> {
  late ModelSettingsView _view = widget.view;
  late final _endpoint = TextEditingController(text: widget.view.endpoint);
  late final _model = TextEditingController(text: widget.view.model);
  final _key = TextEditingController();
  late var _protocol = widget.view.protocol;
  late String? _providerId = widget.view.providerId;
  late var _following = widget.view.canFollow && widget.view.following;
  // Opens on the provider in effect, in the order ModelSettings.read() uses:
  // an active ChatGPT account wins over the stored record, local or API; an
  // OpenRouter sign-in is the stored record.
  late var _plan = _offersAccounts && widget.accountInUse != null
      ? _Plan.account
      : _offersLocal && _localStored
      ? _Plan.local
      : _Plan.api;
  late var _accountInUse = _offersAccounts ? widget.accountInUse : null;
  bool get _offersAccounts => widget.accounts != null;
  bool get _chatGptActive => _accountInUse == AccountRoute.chatGpt;

  /// The on-device model the stored record names. It is dormant while a
  /// ChatGPT account is active.
  late var _localModel = widget.view.localModel;
  late var _localStored = _phoneLlmIds.contains(_localModel);

  /// This phone's chat models; iOS's when no manager says which phone.
  List<String> get _phoneLlmIds =>
      widget.localModels?.target.llmIds ?? iosLocalLlmIds;

  /// Whether conversations run on the on-device model now.
  bool get _localActive => _localStored && _accountInUse == null;

  /// Only the conversation lane, and only the models this device can run: a
  /// device that can run none gets no segment at all, not a disabled one.
  late final List<String> _localOffered = () {
    final manager = widget.localModels;
    if (manager == null || widget.view.canFollow) return const <String>[];
    return [
      for (final id in manager.target.llmIds)
        if (manager.catalog.find(id) case final model?
            when manager.runsHere(model) &&
                manager.fit(model) != LocalModelFit.unsupported)
          id,
    ];
  }();
  bool get _offersLocal => _localOffered.isNotEmpty;
  late var _localInstalled = _localInstalledNow();
  StreamSubscription<LocalModelEvent>? _localEvents;

  Set<String> _localInstalledNow() => {
    for (final id in _localOffered)
      if (_localIsInstalled(id)) id,
  };

  bool _localIsInstalled(String id) {
    try {
      return widget.localModels!.installed(id);
    } catch (_) {
      return false;
    }
  }

  /// What the person has changed. An automatic suggestion moves this
  /// baseline along with it, so it never counts as an unsaved edit.
  late bool Function() _dirty = _snapshot();
  bool Function() _snapshot() => editedSince([
    _endpoint,
    _model,
    _key,
  ], () => (_protocol, _providerId, _following));

  /// An account operation is running in the panel; a sign-in may still make
  /// that account the one in use, so nothing that competes with it may happen
  /// meanwhile.
  var _accountBusy = false;

  /// Whether the chosen provider has a saved key.
  var _keyState = _KeyState.checking;
  var _credentialRevision = 0;

  var _models = <String>[];
  var _loadingModels = false, _listed = false;
  String? _listProblem;
  var _listRevision = 0;
  Timer? _debounce;

  var _saving = false;
  String? _error;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  ModelPreset? _find(String? id) {
    for (final provider in _view.providers) {
      if (provider.id == id) return provider;
    }
    return null;
  }

  ModelPreset? get _preset => _find(_providerId);
  bool get _custom => _view.customEndpoint && _providerId == null;
  bool get _chosen => _preset != null || _custom || _providerId != null;
  bool get _hasChoices => _view.providers.isNotEmpty || _view.customEndpoint;
  bool get _formShown => !(_view.canFollow && _following) && _plan == _Plan.api;
  bool get _locked => _saving || _view.readOnly;

  /// Saving, or an account operation that must finish (or be cancelled)
  /// first.
  bool get _held => _saving || _accountBusy;

  ModelSettingsInput get _input => ModelSettingsInput(
    providerId: _providerId,
    endpoint: _endpoint.text,
    model: _model.text,
    protocol: _protocol,
    newKey: _key.text,
  );

  @override
  void initState() {
    super.initState();
    _dirty(); // Snapshot the opening state before anything changes it.
    _refreshCredential(initial: true);
    if (_offersLocal) {
      // A download finishing (here or elsewhere) makes the model selectable
      // without leaving the page.
      _localEvents = widget.localModels!.events.listen((event) {
        if (event is! LocalModelStateEvent ||
            !_localOffered.contains(event.id) ||
            !mounted) {
          return;
        }
        final installed = _localInstalledNow();
        if (!setEquals(installed, _localInstalled)) {
          setState(() => _localInstalled = installed);
        }
      });
    }
  }

  @override
  void dispose() {
    unawaited(_localEvents?.cancel());
    _debounce?.cancel();
    _endpoint.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  /// Reads whether the chosen provider has a key, then lists its models; while
  /// an address is being [typing], only once it settles.
  Future<void> _refreshCredential({
    bool initial = false,
    bool typing = false,
  }) async {
    final revision = ++_credentialRevision;
    // The old provider's list, pending or not, ends here, before any wait:
    // its answer must never reach the new provider's model field.
    void reset() {
      _keyState = _KeyState.checking;
      _forgetModels();
    }

    if (initial) {
      reset();
    } else {
      setState(reset);
    }
    _KeyState state;
    try {
      state = _chosen
          ? await widget.backend.hasCredential(_providerId, _endpoint.text)
                ? _KeyState.saved
                : _KeyState.missing
          : _KeyState.missing;
    } catch (_) {
      state = _KeyState.unreadable;
    }
    if (!mounted || revision != _credentialRevision) return;
    setState(() => _keyState = state);
    _scheduleModels(now: !typing);
  }

  bool get _canList =>
      _view.modelDiscovery &&
      !_view.readOnly &&
      _formShown &&
      _chosen &&
      _endpoint.text.trim().isNotEmpty &&
      (_keyState == _KeyState.saved ||
          (_keyState == _KeyState.missing && _key.text.trim().isNotEmpty));

  /// Drops the list and any request for it; call inside setState.
  void _forgetModels() {
    _debounce?.cancel();
    _listRevision++;
    _models = [];
    _listed = false;
    _listProblem = null;
    _loadingModels = false;
  }

  /// Forgets the current list and, when there is a key to ask with, asks for
  /// a new one after typing settles. Answers to older requests are dropped.
  void _scheduleModels({bool now = false}) {
    final can = _canList;
    setState(() {
      _forgetModels();
      _loadingModels = can;
    });
    final revision = _listRevision;
    if (!can) return;
    _debounce = Timer(
      now ? Duration.zero : modelListDebounce,
      () => _listModels(revision),
    );
  }

  Future<void> _listModels(int revision) async {
    var ids = <String>[];
    String? problem;
    try {
      ids = await widget.backend.listModels(_input);
    } on AgentFailure catch (failure) {
      problem = switch (failure.code) {
        // No usable listing is not a failure: the name is typed instead.
        'model_http_404' ||
        'model_http_405' ||
        'invalid_model_response' => null,
        'model_http_401' || 'model_http_403' => t(
          '密钥被拒绝，请检查它是否正确、是否属于该厂商。',
          'The key was rejected. Check that it is correct and belongs to this provider.',
        ),
        'model_http_429' => t('请求被限流或额度不足。', 'Rate limited or out of quota.'),
        'invalid_model_settings' => t(
          '请先填写有效的接口地址和密钥。',
          'Enter a valid API URL and key first.',
        ),
        _ => t('没能获取模型列表。', 'Couldn’t load the model list.'),
      };
    } catch (_) {
      problem = t('没能获取模型列表。', 'Couldn’t load the model list.');
    }
    if (!mounted || revision != _listRevision) return;
    setState(() {
      _loadingModels = false;
      _listed = problem == null;
      _listProblem = problem;
      _models = ids;
      if (_model.text.trim().isEmpty && ids.isNotEmpty) {
        // A suggestion, not an edit: leaving right away should not ask.
        final edited = _dirty();
        _model.text = _preferred(ids);
        if (!edited) _dirty = _snapshot();
      }
    });
  }

  /// The provider's recommendation when it is listed, else the first model.
  String _preferred(List<String> ids) {
    for (final id in _preset?.recommendedModels ?? const <String>[]) {
      if (ids.contains(id)) return id;
    }
    return ids.first;
  }

  void _chooseProvider(String id) {
    final next = _find(id);
    setState(() {
      _providerId = id == _customId ? null : id;
      _key.clear();
      _error = null;
      if (next != null) {
        _endpoint.text = next.endpoint;
        _protocol = next.protocol;
        _model.text = next.recommendedModels.firstOrNull ?? '';
      }
    });
    _refreshCredential();
  }

  /// The account panel says which account route is in use now, after any
  /// account change (a new model, a key signed out). Such a change may
  /// rewrite the stored record, so the API form is read again unless it holds
  /// edits of the person's own: saving it must never put back an older choice.
  void _onAccountInUse(AccountRoute? route) {
    if (!mounted) return;
    if (route != null && route != _accountInUse) _dropUndo();
    setState(() {
      _accountInUse = route;
      // A key-based account route replaced whatever record was stored.
      if (route != null && route != AccountRoute.chatGpt) {
        _localStored = false;
      }
    });
    // The panel's first word only confirms what the page opened with.
    final confirming = !_heardFromAccounts && route == widget.accountInUse;
    _heardFromAccounts = true;
    if (!confirming && !_dirty() && !_saving) unawaited(_reloadView());
  }

  var _heardFromAccounts = false;

  /// Only the newest reread may fill the form.
  var _viewRevision = 0;

  Future<void> _reloadView() async {
    final revision = ++_viewRevision;
    final ModelSettingsView next;
    try {
      next = await widget.backend.load();
    } catch (_) {
      return; // The form keeps what it shows; saving still works from it.
    }
    if (!mounted || revision != _viewRevision || _dirty() || _saving) return;
    setState(() {
      _view = next;
      _providerId = next.providerId;
      _endpoint.text = next.endpoint;
      _model.text = next.model;
      _protocol = next.protocol;
      _key.clear();
      _localModel = next.localModel;
      _localStored = _phoneLlmIds.contains(_localModel);
      _error = null;
    });
    _dirty = _snapshot();
    _refreshCredential();
  }

  Future<void> _manageCredentials() async {
    try {
      await widget.onManageCredentials!(context);
      if (!mounted) return;
      final next = await widget.backend.load();
      if (!mounted) return;
      setState(() {
        _view = next;
        if (_preset == null && !_view.customEndpoint) {
          _providerId = _view.providerId;
          _endpoint.text = _view.endpoint;
          _model.text = _view.model;
          _protocol = _view.protocol;
        }
        _error = null;
      });
      _refreshCredential();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = t(
            '无法读取服务配置，请重试。',
            'Could not read provider settings. Try again.',
          ),
        );
      }
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_view.canFollow && _following) {
        await widget.backend.follow();
      } else {
        await widget.backend.save(_input);
      }
      if (!mounted) return;
      _dropUndo();
      Navigator.of(context).pop();
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error =
            failure is AgentFailure &&
                failure.code == 'model_settings_projection_failed'
            ? t('设置未能生效，请重试。', 'Could not apply these settings. Please retry.')
            : _custom
            ? t(
                '未能保存，请检查接口地址、模型名称和密钥后重试。',
                'Could not save. Check the API URL, model name and key, then retry.',
              )
            : t(
                '未能保存，请检查模型厂商、模型名称和密钥后重试。',
                'Could not save. Check the provider, model name and key, then retry.',
              );
      });
    }
  }

  Future<void> _selectLocal(String id) async {
    if (_held || (_localActive && _localModel == id)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.backend.useLocal(id);
      if (!mounted) return;
      _dropUndo();
      // useLocal also leaves ChatGPT account mode, as saving an API key does.
      setState(() {
        _saving = false;
        _localModel = id;
        _localStored = true;
        _accountInUse = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = t(
          '没能换成本地模型，请重试。',
          'Could not switch to the on-device model. Try again.',
        );
      });
    }
  }

  Widget _localRow(String id) {
    final manager = widget.localModels!;
    if (!_localInstalled.contains(id)) {
      return LocalModelRow.chat(manager, id: id, language: widget.language);
    }
    final model = manager.model(id);
    final active = _localActive && _localModel == id;
    return Semantics(
      container: true,
      selected: active,
      inMutuallyExclusiveGroup: true,
      child: NovaTile(
        key: ValueKey(
          id == manager.target.defaultLlmId
              ? 'model.local.select'
              : 'model.local.select.$id',
        ),
        surface: Nova.sheetCell,
        leading: NovaIconTile(LucideIcons.cpu),
        title: model.name,
        subtitle: Text(
          localChatModelSummary(manager, model, language: widget.language),
        ),
        trailing: NovaCheck(
          on: active,
          icon: Icon(LucideIcons.check, size: 18, color: Nova.accent),
        ),
        onTap: _held || active ? null : () => _selectLocal(id),
      ),
    );
  }

  List<Widget> _localPanel() {
    return [
      NovaSection(
        surface: Nova.sheetCell,
        footer: t(
          '只能聊天，办事请用云端模型。',
          'Chat only. For things to get done, use a cloud model.',
        ),
        children: [for (final id in _localOffered) _localRow(id)],
      ),
    ];
  }

  /// A new pick retires a pending "back on the trial model" Undo.
  void _dropUndo() => NovaFloatingNotice.dismiss();

  /// Set from the first tap on, so a second tap before the row rebuilds
  /// disabled cannot clear twice.
  var _clearing = false;

  Future<void> _clearSelection() async {
    if (_clearing || _held) return;
    _clearing = true;
    // Everything the snack bars need is taken now: once the page has popped,
    // this State may be gone before Undo is tapped.
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final done = t('已改回体验模型', 'Back on the trial model');
    final undoLabel = t('撤销', 'Undo');
    final undoFailed = t(
      '没能恢复，请重新选择模型。',
      'Could not restore it. Choose the model again.',
    );
    final undoStale = t(
      '你已选了其他模型，没有撤销。',
      'You already picked another model, so nothing was undone.',
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    final Future<void> Function()? restore;
    try {
      restore = await widget.onClearSelection!();
    } catch (_) {
      if (mounted) {
        setState(() {
          _clearing = false;
          _saving = false;
          _error = t('没能改回，请重试。', 'Could not switch back. Try again.');
        });
      }
      return;
    }
    if (mounted) Navigator.of(context).pop();
    if (overlay == null || !overlay.mounted) return;
    var undone = false;
    NovaFloatingNotice.showIn(
      overlay,
      title: done,
      tone: NovaNoticeTone.success,
      duration: const Duration(seconds: 6),
      actionLabel: restore == null ? null : undoLabel,
      onAction: restore == null
          ? null
          : () async {
              if (undone) return;
              undone = true;
              try {
                await restore!();
              } catch (e) {
                final stale =
                    e is StateError &&
                    e.message == 'conversation_selection_changed';
                if (overlay.mounted) {
                  NovaFloatingNotice.showIn(
                    overlay,
                    title: stale ? undoStale : undoFailed,
                    tone: stale ? NovaNoticeTone.warning : NovaNoticeTone.error,
                  );
                }
              }
            },
    );
  }

  // --- pickers -------------------------------------------------------------

  Future<T?> _choose<T>(String title, List<(T, String)> options, T? current) =>
      showChoiceSheet<T>(
        context,
        title: title,
        options: options,
        current: current,
        language: widget.language,
      );

  Future<void> _pickProvider() async {
    final ordered = orderedModelPresets(widget.language);
    final rank = {for (var i = 0; i < ordered.length; i++) ordered[i].id: i};
    final index = {
      for (var i = 0; i < _view.providers.length; i++) _view.providers[i].id: i,
    };
    final providers = [..._view.providers]
      ..sort((a, b) {
        final cmp = (rank[a.id] ?? 999).compareTo(rank[b.id] ?? 999);
        return cmp != 0 ? cmp : index[a.id]!.compareTo(index[b.id]!);
      });
    final options = <(String, String)>[
      for (final p in providers)
        // Providers iOS cannot chat with stay hidden, unless already chosen.
        if (p.availableOn(defaultTargetPlatform) || p.id == _providerId)
          (p.id, p.label(widget.language)),
      if (_providerId != null && _preset == null) (_providerId!, _providerId!),
      if (_view.customEndpoint)
        (_customId, t('自定义（OpenAI 兼容）', 'Custom (OpenAI-compatible)')),
    ];
    final picked = await _choose(
      t('模型厂商', 'Provider'),
      options,
      _providerId ?? (_custom ? _customId : null),
    );
    if (picked != null &&
        mounted &&
        picked != (_providerId ?? (_custom ? _customId : null))) {
      _chooseProvider(picked);
    }
  }

  Future<void> _pickProtocol() async {
    final picked = await _choose(t('API 协议', 'API protocol'), const [
      (ModelProtocol.chatCompletions, 'Chat Completions'),
      (ModelProtocol.responses, 'Responses'),
    ], _protocol);
    if (picked == null || !mounted || picked == _protocol) return;
    setState(() => _protocol = picked);
    _scheduleModels(now: true);
  }

  List<String> get _modelOptions =>
      _models.isNotEmpty ? _models : (_preset?.recommendedModels ?? const []);

  Future<void> _pickModel() async {
    final picked = await _choose(t('模型', 'Model'), [
      for (final id in _modelOptions) (id, id),
    ], _model.text);
    if (picked != null && mounted) setState(() => _model.text = picked);
  }

  // --- rows ----------------------------------------------------------------

  /// Label on the left, its value on the right: the grouped-row form of iOS
  /// Settings, at Nova's row metrics.
  Widget _row({
    Key? key,
    required String label,
    required Widget value,
    Widget? trailing,
    VoidCallback? onTap,
  }) => CupertinoListTile(
    key: key,
    backgroundColor: Nova.sheetCell,
    backgroundColorActivated: Nova.cellPressed,
    padding: const EdgeInsetsDirectional.fromSTEB(16, 11, 14, 11),
    title: LayoutBuilder(
      builder: (context, box) => Row(
        children: [
          // At large text the label wraps rather than pushing the value out.
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: box.maxWidth * .45),
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: NovaText.body.copyWith(height: 1.3),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: DefaultTextStyle.merge(
              textAlign: TextAlign.end,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Nova.secondary,
                fontSize: 16,
                height: 1.3,
              ),
              child: Align(alignment: Alignment.centerRight, child: value),
            ),
          ),
        ],
      ),
    ),
    trailing:
        trailing ?? (onTap == null ? null : const CupertinoListTileChevron()),
    onTap: onTap,
  );

  Widget _field({
    required Key key,
    required String label,
    required TextEditingController controller,
    required String hint,
    required ValueChanged<String> onChanged,
    bool obscure = false,
    TextInputType? keyboardType,
    Widget? trailing,
  }) => _row(
    label: label,
    trailing: trailing,
    value: TextField(
      key: key,
      controller: controller,
      enabled: !_locked,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: keyboardType,
      textAlign: TextAlign.end,
      onChanged: onChanged,
      style: TextStyle(color: Nova.text, fontSize: 16, height: 1.3),
      decoration: InputDecoration(
        hintText: hint,
        isCollapsed: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
      ),
    ),
  );

  Widget _caption(String text, {Key? key, Color? color, Widget? action}) =>
      Padding(
        key: key,
        padding: const EdgeInsets.fromLTRB(32, 0, 20, 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: NovaText.caption.copyWith(color: color, height: 1.45),
              ),
            ),
            ?action,
          ],
        ),
      );

  String get _providerLabel {
    if (_preset case final preset?) return preset.label(widget.language);
    if (_custom) return t('自定义（OpenAI 兼容）', 'Custom (OpenAI-compatible)');
    return _providerId ?? t('未选择', 'Not chosen');
  }

  Widget _keyStatus() => Text(
    switch (_keyState) {
      _KeyState.checking => t('正在读取…', 'Checking…'),
      _KeyState.saved => t('已配置', 'Configured'),
      _KeyState.missing => t('未配置', 'Not set'),
      _KeyState.unreadable => t('无法读取', 'Can’t read'),
    },
    style: TextStyle(
      color: switch (_keyState) {
        _KeyState.missing => Nova.amber,
        _KeyState.unreadable => Nova.red,
        _ => Nova.secondary,
      },
    ),
  );

  List<Widget> _apiForm() {
    final preset = _preset;
    final note = preset == null
        ? null
        : (widget.language == 'zh' ? preset.noteZh : preset.noteEn);
    final canManage = widget.onManageCredentials != null && !_locked;
    final options = _modelOptions;
    return [
      NovaSection(
        surface: Nova.sheetCell,
        footer: note,
        children: [
          if (_hasChoices || _providerId != null)
            _row(
              key: const ValueKey('model.provider'),
              label: t('模型厂商', 'Provider'),
              value: Text(_providerLabel),
              onTap: _locked ? null : _pickProvider,
            ),
          if (_custom) ...[
            _row(
              key: const ValueKey('model.protocol'),
              label: t('API 协议', 'API protocol'),
              value: Text(
                _protocol == ModelProtocol.responses
                    ? 'Responses'
                    : 'Chat Completions',
              ),
              onTap: _locked ? null : _pickProtocol,
            ),
            _field(
              key: const ValueKey('model.endpoint'),
              label: t('接口地址', 'API URL'),
              controller: _endpoint,
              hint: 'https://…/v1',
              keyboardType: TextInputType.url,
              onChanged: (_) {
                _key.clear();
                _refreshCredential(typing: true);
              },
            ),
          ],
          if ((_chosen || !_hasChoices) && _keyState == _KeyState.unreadable)
            // Storage failed to answer; asking again is the useful step.
            _row(
              key: const ValueKey('model.credentials.retry'),
              label: t('密钥', 'Key'),
              value: _keyStatus(),
              trailing: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(
                  t('重试', 'Retry'),
                  style: TextStyle(color: Nova.accent, fontSize: 16),
                ),
              ),
              onTap: _locked ? null : () => _refreshCredential(),
            )
          else if (_chosen || !_hasChoices)
            _row(
              key: canManage ? const ValueKey('model.credentials') : null,
              label: t('密钥', 'Key'),
              value: _keyStatus(),
              onTap: canManage ? _manageCredentials : null,
            ),
          // A key that merely failed to read is not replaced by a new one.
          if (_view.allowKeyEntry &&
              _chosen &&
              _keyState != _KeyState.unreadable)
            _field(
              key: const ValueKey('model.key'),
              label: t('新密钥', 'New key'),
              controller: _key,
              obscure: true,
              hint: _keyState == _KeyState.saved
                  ? t('留空则沿用已保存的', 'Blank keeps the saved one')
                  : t('粘贴 API 密钥', 'Paste an API key'),
              onChanged: (_) => _scheduleModels(),
            ),
          if (_view.allowKeyEntry &&
              _keyState == _KeyState.missing &&
              (preset?.keyUrl.isNotEmpty ?? false))
            _row(
              label: t('还没有密钥', 'No key yet'),
              value: Text(
                t('去获取', 'Get one'),
                style: TextStyle(color: Nova.accent),
              ),
              trailing: Icon(
                LucideIcons.externalLink,
                size: 16,
                color: Nova.tertiary,
              ),
              onTap: () => launchUrl(
                Uri.parse(preset!.keyUrl),
                mode: LaunchMode.externalApplication,
              ),
            ),
          if (_chosen)
            _field(
              key: const ValueKey('model.name'),
              label: t('模型', 'Model'),
              controller: _model,
              hint: t('输入模型名称', 'Model name'),
              onChanged: (_) => setState(() {}),
              trailing: _loadingModels
                  ? const Padding(
                      padding: EdgeInsets.only(left: 10),
                      child: CupertinoActivityIndicator(radius: 8),
                    )
                  : options.isEmpty
                  ? null
                  : IconButton(
                      key: const ValueKey('model.pick'),
                      tooltip: t('从列表选择', 'Choose from list'),
                      visualDensity: VisualDensity.compact,
                      onPressed: _locked ? null : _pickModel,
                      icon: Icon(
                        LucideIcons.chevronsUpDown,
                        size: 18,
                        color: Nova.tertiary,
                      ),
                    ),
            ),
        ],
      ),
      if (_listProblem != null)
        _caption(
          _listProblem!,
          key: const ValueKey('model.list.problem'),
          color: Nova.red,
          action: LinkAction(
            t('重试', 'Retry'),
            key: const ValueKey('model.retry'),
            onPressed: _locked ? null : () => _scheduleModels(now: true),
          ),
        )
      else if (_listed && _models.isEmpty)
        _caption(
          t(
            '该厂商没有提供模型列表，请直接填写模型名称。',
            'This provider doesn’t list its models; type the name.',
          ),
        ),
      if (_localActive && _offersLocal)
        _caption(
          t(
            '现在使用的是本地模型；保存后改用这里的 API 密钥。',
            'The on-device model is in use now; saving switches to this API key.',
          ),
        )
      else if (_chatGptActive)
        _caption(
          t(
            '现在使用的是 ChatGPT 订阅；保存后改用这里的 API 密钥。',
            'ChatGPT is in use now; saving switches to this API key.',
          ),
        ),
      _caption(
        _view.securityText ??
            (ProviderCredentials.sharedByDefault
                ? t(
                    'Key 只存在这台手机，所有空间共用（开发版）。',
                    'Keys stay on this phone, shared by every Space (development build).',
                  )
                : t(
                    'Key 只存在这台手机，只用于当前空间。',
                    'Keys stay on this phone, for this Space only.',
                  )),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    final following = view.canFollow && _following;
    final showSave = following || _plan == _Plan.api;
    return UnsavedGuard(
      dirty: () => _dirty(),
      // A pending sign-in is cancelled from the panel before leaving.
      blocked: () => _held,
      language: widget.language,
      child: NovaPage(
        title:
            widget.title ??
            (view.canFollow
                ? t('记忆生成', 'Memory writing')
                : t('对话模型', 'Conversation model')),
        actions: [
          if (showSave)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: FilledButton(
                key: const ValueKey('model.save'),
                onPressed: _locked || _accountBusy ? null : _save,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(64, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.3,
                  child: Text(
                    _saving ? t('正在保存…', 'Saving…') : t('保存', 'Save'),
                    maxLines: 1,
                    softWrap: false,
                  ),
                ),
              ),
            ),
        ],
        body: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 32),
            children: [
              if (view.canFollow)
                NovaSection(
                  surface: Nova.sheetCell,
                  footer:
                      widget.description ??
                      t(
                        '用于飞书整理和个人近况生成。',
                        'Used for Feishu processing and profile updates.',
                      ),
                  children: [
                    NovaSwitchRow(
                      key: const ValueKey('support.follow'),
                      surface: Nova.sheetCell,
                      title:
                          view.followLabel ?? t('跟随对话模型', 'Follow chat model'),
                      value: _following,
                      onChanged: _locked
                          ? null
                          : (value) {
                              setState(() => _following = value);
                              if (!value) _scheduleModels(now: true);
                            },
                    ),
                  ],
                ),
              if (view.notice != null) _caption(view.notice!),
              if (_error != null) NovaNotice(_error!),
              if (!following) ...[
                if (_offersAccounts || _offersLocal)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    child: SizedBox(
                      width: double.infinity,
                      child: CupertinoSlidingSegmentedControl<_Plan>(
                        key: const ValueKey('model.segments'),
                        groupValue: _plan,
                        backgroundColor: Nova.inset,
                        // Dark sheetCell is too close to the track to show.
                        thumbColor: Nova.dark ? Nova.separator : Nova.sheetCell,
                        onValueChanged: _held
                            ? (_) {}
                            : (plan) {
                                if (plan == null || plan == _plan) return;
                                setState(() => _plan = plan);
                                if (plan == _Plan.api && !_listed) {
                                  _scheduleModels(now: true);
                                }
                              },
                        children: {
                          if (_offersAccounts)
                            _Plan.account: _segment(t('账号登录', 'Account')),
                          _Plan.api: _segment(t('API 密钥', 'API key')),
                          if (_offersLocal)
                            _Plan.local: _segment(t('本地', 'On-device')),
                        },
                      ),
                    ),
                  ),
                // The panel stays mounted on the API segment, so an account
                // operation it started is never orphaned.
                if (_offersAccounts)
                  Visibility(
                    visible: _plan == _Plan.account,
                    maintainState: true,
                    child: AccountActivity(
                      report: ({required busy, required signingIn}) {
                        if (!mounted) return;
                        setState(() => _accountBusy = busy);
                      },
                      child: Builder(
                        builder: (context) =>
                            widget.accounts!(context, _onAccountInUse),
                      ),
                    ),
                  ),
                if (_plan == _Plan.api) ..._apiForm(),
                if (_plan == _Plan.local) ..._localPanel(),
              ],
              if (widget.onClearSelection != null)
                NovaSection(
                  surface: Nova.sheetCell,
                  margin: const EdgeInsets.fromLTRB(16, 24, 16, 10),
                  footer: t(
                    '不再用自己的密钥，继续用体验额度。已保存的密钥不会删除。',
                    'Stops using your own key and continues on the trial quota. Saved keys are kept.',
                  ),
                  children: [
                    NovaTile(
                      key: const ValueKey('model.clear'),
                      surface: Nova.sheetCell,
                      leading: NovaIconTile(
                        LucideIcons.undo2,
                        color: Nova.accent,
                      ),
                      title: t('改回体验模型', 'Go back to the trial model'),
                      onTap: _held ? null : _clearSelection,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _segment(String label) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.4,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: Nova.text,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
      ),
    ),
  );
}

/// A bottom-sheet list with a check on the current choice. Long lists (a
/// provider's full model catalogue) get a search field; [recommended] options
/// come first in a section of their own until a search is typed.
Future<T?> showChoiceSheet<T>(
  BuildContext context, {
  required String title,
  required List<(T, String)> options,
  required T? current,
  String language = 'en',
  List<(T, String)> recommended = const [],
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return showModalBottomSheet<T>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    backgroundColor: Nova.sheet,
    builder: (context) => _ChoiceSheet<T>(
      title: title,
      options: options,
      recommended: recommended,
      recommendedTitle: t('推荐', 'Suggested'),
      current: current,
      filterHint: t('搜索', 'Search'),
      emptyText: t('没有匹配的项', 'Nothing matches'),
    ),
  );
}

class _ChoiceSheet<T> extends StatefulWidget {
  const _ChoiceSheet({
    required this.title,
    required this.options,
    required this.current,
    required this.filterHint,
    required this.emptyText,
    this.recommended = const [],
    this.recommendedTitle = '',
  });
  final String title, filterHint, emptyText, recommendedTitle;
  final List<(T, String)> options, recommended;
  final T? current;

  @override
  State<_ChoiceSheet<T>> createState() => _ChoiceSheetState<T>();
}

class _ChoiceSheetState<T> extends State<_ChoiceSheet<T>> {
  var _query = '';

  // The check is drawn; a screen reader hears it too.
  Widget _option(T value, String label) => Semantics(
    container: true,
    selected: value == widget.current,
    inMutuallyExclusiveGroup: true,
    child: NovaTile(
      surface: Nova.sheetCell,
      title: label,
      trailing: value == widget.current
          ? Icon(LucideIcons.check, size: 18, color: Nova.accent)
          : null,
      onTap: () => Navigator.pop(context, value),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final searchable = widget.options.length > 12;
    final query = _query.trim().toLowerCase();
    // Suggestions stand on their own only until a search narrows the list.
    final pinned = query.isEmpty ? widget.recommended : <(T, String)>[];
    final shown = [
      for (final option in widget.options)
        if (query.isEmpty ||
            option.$2.toLowerCase().contains(query) ||
            (option.$1 is String &&
                (option.$1 as String).toLowerCase().contains(query)))
          option,
    ];
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .75,
      ),
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (searchable)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: CupertinoSearchTextField(
                  placeholder: widget.filterHint,
                  backgroundColor: Nova.inset,
                  style: TextStyle(color: Nova.text),
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
            if (shown.isEmpty && pinned.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  widget.emptyText,
                  style: NovaText.caption,
                  textAlign: TextAlign.center,
                ),
              )
            else
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (pinned.isNotEmpty)
                        NovaSection(
                          surface: Nova.sheetCell,
                          margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                          header: widget.recommendedTitle,
                          children: [
                            for (final (value, label) in pinned)
                              _option(value, label),
                          ],
                        ),
                      if (shown.isNotEmpty)
                        NovaSection(
                          surface: Nova.sheetCell,
                          margin: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                          header: widget.title,
                          children: [
                            for (final (value, label) in shown)
                              _option(value, label),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
