import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/provider_credentials.dart';
import 'components.dart';
import 'local_dialog.dart';
import 'theme.dart';
import 'motion.dart';

/// One way to show whether a provider has a key, used by every key screen.
enum CredentialState { configured, missing, optional, repair }

/// Wording shared by the key sheet, lists and status chips.
class CredentialCopy {
  const CredentialCopy(this.language);
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  String get configured => t('已配置', 'Configured');
  String get missing => t('未配置', 'Not set');
  String get optional => t('可不填', 'Optional');
  String repair(String? reason) => reason == null || reason.isEmpty
      ? t('需修复', 'Needs fixing')
      : t('需修复：$reason', 'Needs fixing: $reason');
  String get paste => t('粘贴 API Key', 'Paste an API key');
  String get replace =>
      t('已保存 · 输入新 Key 替换', 'Saved · type a new key to replace it');
  String get replacing =>
      t('输入新 Key 会替换已保存的', 'A new key replaces the saved one');
  String get show => t('显示', 'Show');
  String get hide => t('隐藏', 'Hide');
  String get cancel => t('取消', 'Cancel');
  String get save => t('保存', 'Save');
  String get whereTitle => t('密钥存在哪', 'Where keys are kept');
  String get whereBody => ProviderCredentials.sharedByDefault
      ? t(
          '开发版：只存在这台手机的钥匙串里，所有空间共用，改一次处处生效。ChatGPT 登录不提供 API Key。',
          'Development build: only in this phone’s keychain, shared by every Space. ChatGPT sign-in does not provide an API key.',
        )
      : t(
          '只存在这台手机的钥匙串里，只用于当前空间，其他空间各自填写。ChatGPT 登录不提供 API Key。',
          'Only in this phone’s keychain, for this Space only; other Spaces keep their own. ChatGPT sign-in does not provide an API key.',
        );
  String get getKey => t('还没有 Key？去获取', 'No key yet? Get one');
  String get badKey => t(
    'Key 里有换行或控制字符，复制时可能多带了内容',
    'The key has a line break or control character; the copy may have picked up extra text',
  );
  String get badAddress => t(
    '服务地址不对，请检查后再保存',
    'The service address is not valid; check it, then save',
  );
  String get storeFailed =>
      t('没能存进钥匙串，再点一次保存', 'Could not write to the keychain; tap Save again');
  String get notApplied => t(
    'Key 已保存，但没能应用到当前空间，下次打开 App 会再试',
    'The key is saved but could not be applied to this Space; the app retries next launch',
  );
}

/// A small dot-and-label status, the same everywhere a key is shown.
class CredentialStatusChip extends StatelessWidget {
  const CredentialStatusChip(
    this.state, {
    super.key,
    required this.language,
    this.reason,
  });
  final CredentialState state;
  final String language;

  /// One short cause, shown only for [CredentialState.repair].
  final String? reason;

  @override
  Widget build(BuildContext context) {
    final copy = CredentialCopy(language);
    final (color, label) = switch (state) {
      CredentialState.configured => (Nova.accent, copy.configured),
      CredentialState.missing => (Nova.secondary, copy.missing),
      CredentialState.optional => (Nova.secondary, copy.optional),
      CredentialState.repair => (Nova.red, copy.repair(reason)),
    };
    final ink = state == CredentialState.configured ? Nova.accentInk : color;
    return DecoratedBox(
      key: ValueKey('credential.status.${state.name}'),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: ink,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What a save attempt from [showCredentialKeySheet] came to.
class CredentialSaveOutcome<T> {
  const CredentialSaveOutcome.done(T this.value)
    : error = null,
      needsModel = false;
  const CredentialSaveOutcome.failed(String this.error)
    : value = null,
      needsModel = false;

  /// The key works only once a model name to test with is given.
  const CredentialSaveOutcome.needsModel(String this.error)
    : value = null,
      needsModel = true;
  final T? value;
  final String? error;
  final bool needsModel;
}

/// The one key editor: Cancel · provider name · Save, one status, one field.
///
/// [onSave] receives the typed key (and a test model when one was asked
/// for); it closes the sheet with its value or keeps it open with an error
/// under the field. [above] holds provider pickers or an address field when
/// the provider is not fixed yet.
Future<T?> showCredentialKeySheet<T>(
  BuildContext context, {
  required String language,
  required String title,
  required Future<CredentialSaveOutcome<T>> Function(String key, String model)
  onSave,
  CredentialState? state,
  ValueListenable<CredentialState?>? watch,
  bool keyRequired = true,
  String? modelHint,
  VoidCallback? Function()? onGetKey,
  List<Widget> Function(
    StateSetter setState,
    bool busy,
    TextEditingController key,
  )?
  above,
  bool Function()? extraDirty,
  List<ChangeNotifier> owned = const [],
  VoidCallback? onDispose,
}) async {
  final key = TextEditingController();
  final model = TextEditingController();
  final edited = editedSince([key, model]);
  var busy = false;
  final result = await showNovaSheet<T>(
    context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    builder: (context) => UnsavedGuard(
      dirty: () => edited() || (extraDirty?.call() ?? false),
      blocked: () => busy,
      language: language,
      child: _CredentialKeySheet<T>(
        language: language,
        title: title,
        state: state,
        watch: watch,
        keyRequired: keyRequired,
        modelHint: modelHint,
        onGetKey: onGetKey,
        above: above,
        keyField: key,
        modelField: model,
        onBusy: (value) => busy = value,
        onSave: onSave,
        owned: owned,
        onDispose: onDispose,
      ),
    ),
  );
  // The sheet's state disposes the controllers once its exit animation ends.
  return result;
}

class _CredentialKeySheet<T> extends StatefulWidget {
  const _CredentialKeySheet({
    super.key,
    required this.language,
    required this.title,
    required this.state,
    required this.watch,
    required this.keyRequired,
    required this.modelHint,
    required this.onGetKey,
    required this.above,
    required this.keyField,
    required this.modelField,
    required this.onBusy,
    required this.onSave,
    required this.owned,
    required this.onDispose,
  });
  final String language, title;
  final CredentialState? state;
  final ValueListenable<CredentialState?>? watch;
  final bool keyRequired;
  final String? modelHint;
  final VoidCallback? Function()? onGetKey;
  final List<Widget> Function(
    StateSetter setState,
    bool busy,
    TextEditingController key,
  )?
  above;
  final TextEditingController keyField, modelField;
  final ValueChanged<bool> onBusy;
  final List<ChangeNotifier> owned;

  /// Called synchronously when the sheet leaves the tree, before its
  /// controllers are disposed, even if the route's future never completes.
  final VoidCallback? onDispose;
  final Future<CredentialSaveOutcome<T>> Function(String key, String model)
  onSave;

  @override
  State<_CredentialKeySheet<T>> createState() => _CredentialKeySheetState<T>();
}

class _CredentialKeySheetState<T> extends State<_CredentialKeySheet<T>> {
  var _busy = false, _shown = false, _askModel = false, _whereOpen = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.watch?.addListener(_restate);
    // A key cleared in code (the address moved to another saved credential)
    // must update Save and the hint too.
    widget.keyField.addListener(_restate);
  }

  void _restate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.onDispose?.call();
    widget.watch?.removeListener(_restate);
    widget.keyField.removeListener(_restate);
    widget.keyField.dispose();
    widget.modelField.dispose();
    for (final notifier in widget.owned) {
      notifier.dispose();
    }
    super.dispose();
  }

  CredentialCopy get _copy => CredentialCopy(widget.language);
  CredentialState? get _state =>
      widget.watch == null ? widget.state : widget.watch!.value;
  bool get _saved => _state == CredentialState.configured;

  bool get _canSave {
    if (_busy) return false;
    final typed = widget.keyField.text.trim().isNotEmpty;
    if (_askModel && widget.modelField.text.trim().isEmpty) return false;
    // Nothing typed over a saved key is nothing to do; a keyless service may
    // still save an empty key.
    return typed || (!_saved && !widget.keyRequired);
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    widget.onBusy(true);
    CredentialSaveOutcome<T> outcome;
    try {
      outcome = await widget.onSave(
        widget.keyField.text.trim(),
        widget.modelField.text.trim(),
      );
    } catch (_) {
      outcome = CredentialSaveOutcome.failed(_copy.storeFailed);
    } finally {
      widget.onBusy(false);
    }
    if (!mounted) return;
    if (outcome.error == null) {
      Navigator.of(context).pop(outcome.value);
      return;
    }
    setState(() {
      _busy = false;
      _error = outcome.error;
      _askModel = _askModel || outcome.needsModel;
    });
  }

  @override
  Widget build(BuildContext context) {
    final copy = _copy;
    final typing = widget.keyField.text.isNotEmpty;
    final getKey = _saved ? null : widget.onGetKey?.call();
    final line = _error != null
        ? _line(
            _error!,
            key: const ValueKey('credential.error'),
            color: Nova.red,
          )
        : _saved && typing
        ? _line(copy.replacing, key: const ValueKey('credential.replacing'))
        : null;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            title: widget.title,
            cancel: copy.cancel,
            done: copy.save,
            busy: _busy,
            onDone: _canSave ? _save : null,
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_state case final state?)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Center(
                        child: NovaSwitcher(
                          duration: NovaMotion.quick,
                          style: NovaSwitch.fade,
                          child: CredentialStatusChip(
                            key: ValueKey(state),
                            state,
                            language: widget.language,
                          ),
                        ),
                      ),
                    ),
                  ...?widget.above?.call(setState, _busy, widget.keyField),
                  _field(
                    key: const ValueKey('credential.secret'),
                    controller: widget.keyField,
                    hint: _saved ? copy.replace : copy.paste,
                    obscure: !_shown,
                    autofocus: !_saved && widget.above == null,
                    error: _error != null && !_askModel,
                    suffix: TextButton(
                      key: const ValueKey('credential.secret.toggle'),
                      onPressed: () => setState(() => _shown = !_shown),
                      child: Text(_shown ? copy.hide : copy.show),
                    ),
                  ),
                  if (widget.modelHint != null)
                    NovaPresence(
                      visible: _askModel,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _field(
                          key: const ValueKey('credential.model'),
                          controller: widget.modelField,
                          hint: widget.modelHint!,
                          error: _error != null,
                          url: true,
                        ),
                      ),
                    ),
                  // The error and the replace hint take the same place: one
                  // fades into the other, and the line opens and closes.
                  NovaPresence(
                    visible: line != null,
                    child: NovaSwitcher(
                      sized: true,
                      alignment: Alignment.topLeft,
                      child: line ?? const SizedBox.shrink(),
                    ),
                  ),
                  if (getKey != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 18, top: 4),
                        child: LinkAction(
                          copy.getKey,
                          key: const ValueKey('credential.keyLink'),
                          onPressed: getKey,
                        ),
                      ),
                    ),
                  _where(copy),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required Key key,
    required TextEditingController controller,
    required String hint,
    bool obscure = false,
    bool autofocus = false,
    bool error = false,
    bool url = false,
    Widget? suffix,
  }) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 16),
    padding: const EdgeInsets.only(left: 14),
    decoration: BoxDecoration(
      color: Nova.sheetCell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      border: error ? Border.all(color: Nova.red, width: 1.5) : null,
    ),
    child: Row(
      children: [
        Expanded(
          child: TextField(
            key: key,
            controller: controller,
            enabled: !_busy,
            obscureText: obscure,
            autofocus: autofocus,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            keyboardType: url
                ? TextInputType.url
                : TextInputType.visiblePassword,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(fontSize: 16),
            decoration: InputDecoration(
              hintText: hint,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              filled: false,
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ),
        ?suffix,
      ],
    ),
  );

  Widget _line(String text, {Key? key, Color? color}) => Padding(
    key: key,
    padding: const EdgeInsets.fromLTRB(30, 8, 30, 0),
    child: Text(
      text,
      style: TextStyle(
        color: color ?? Nova.secondary,
        fontSize: 13,
        height: 1.35,
      ),
    ),
  );

  Widget _where(CredentialCopy copy) => Padding(
    padding: const EdgeInsets.fromLTRB(30, 16, 30, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          key: const ValueKey('credential.where'),
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _whereOpen = !_whereOpen),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.info, size: 14, color: Nova.accent),
              const SizedBox(width: 6),
              Text(
                copy.whereTitle,
                style: TextStyle(color: Nova.accent, fontSize: 13),
              ),
            ],
          ),
        ),
        NovaPresence(
          visible: _whereOpen,
          child: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              copy.whereBody,
              key: const ValueKey('credential.where.body'),
              style: TextStyle(
                color: Nova.secondary,
                fontSize: 13,
                height: 1.35,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
