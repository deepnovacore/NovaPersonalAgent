import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../agent_core/chatgpt_accounts.dart';
import '../agent_core/model_client.dart';
import '../agent_core/model_settings.dart';
import 'components.dart';
import 'nova_menu.dart';
import 'model_settings_editor.dart' show AccountActivity, showChoiceSheet;
import 'theme.dart';

enum _AccountNotice {
  operationFailed,
  settingsUnavailable,
  revocationUnconfirmed,
}

/// The ChatGPT subscription half of the conversation model page: sign in, the
/// accounts on this device and, for the one in use, its models. Every action
/// applies at once; there is nothing to save. Account metadata is displayed
/// here; credentials never enter widget state.
class ChatGptAccountPanel extends StatefulWidget {
  const ChatGptAccountPanel({
    super.key,
    required this.settings,
    this.language = 'zh',
    this.onActiveChanged,
  });
  final ModelSettings settings;
  final String language;

  /// Whether a ChatGPT account is the one in use, after each change.
  final ValueChanged<bool>? onActiveChanged;

  @override
  State<ChatGptAccountPanel> createState() => _ChatGptAccountPanelState();
}

class _ChatGptAccountPanelState extends State<ChatGptAccountPanel> {
  Map<String, dynamic>? _data;

  /// Models of the account [_catalogFor]; rows are shown only while that is
  /// still the account in use, and only the newest request may fill them.
  var _catalog = <Map<String, String>>[];
  String? _catalogFor;
  var _catalogRevision = 0;
  var _catalogFailed = false, _busy = false, _signingIn = false;
  _AccountNotice? _message;
  StreamSubscription<void>? _changes;

  /// The thinking level saved for the model in use.
  var _thinking = ThinkingLevel.auto;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  ModelSettings get _settings => widget.settings;

  @override
  void initState() {
    super.initState();
    _reload();
    // Kept mounted while hidden: account changes made elsewhere (the local
    // model picked, a token dropped) must show. [_run] reloads its own.
    _changes = ChatGptAccounts.changes.stream.listen((_) {
      if (mounted && !_busy) _reload(catalogIfChanged: true);
    });
  }

  @override
  void dispose() {
    _changes?.cancel();
    // Nothing is left to finish a sign-in nobody is waiting for.
    if (_signingIn) _settings.chatGpt.cancelSignIn();
    super.dispose();
  }

  /// Tells the page what may not happen alongside an account operation.
  void _report() => context
      .getInheritedWidgetOfExactType<AccountActivity>()
      ?.report(busy: _busy, signingIn: _signingIn);

  Future<void> _reload({bool catalogIfChanged = false}) async {
    final before = _data?['active'];
    try {
      _data = await _settings.chatGpt.metadata();
    } catch (_) {
      _message = _AccountNotice.settingsUnavailable;
    }
    final thinking = await _settings.thinkingFor(
      chatGptResource,
      _activeModel ?? '',
    );
    if (!mounted) return;
    setState(() {
      _data ??= {'accounts': <dynamic>[]};
      _thinking = thinking;
    });
    widget.onActiveChanged?.call(_data!['active'] != null);
    // The account in use offers its models without being asked.
    if (catalogIfChanged && before == _data!['active']) return;
    await _loadCatalog();
  }

  /// The model of the account in use, if any.
  String? get _activeModel {
    final data = _data;
    if (data == null) return null;
    final active = data['active'];
    return (data['accounts'] as List? ?? const [])
            .where((a) => a['client_id'] == active)
            .firstOrNull?['model']
        as String?;
  }

  String _thinkingLabel(ThinkingLevel level) => switch (level) {
    ThinkingLevel.auto => t('自动', 'Auto'),
    ThinkingLevel.off => t('关', 'Off'),
    ThinkingLevel.low => t('低', 'Low'),
    ThinkingLevel.medium => t('中', 'Medium'),
    ThinkingLevel.high => t('高', 'High'),
  };

  Future<void> _pickThinking(String model) async {
    final picked = await showChoiceSheet(
      context,
      title: t('思考', 'Thinking'),
      language: widget.language,
      options: [
        for (final level in ThinkingLevel.values)
          (level, _thinkingLabel(level)),
      ],
      current: _thinking,
    );
    if (picked == null || !mounted || picked == _thinking) return;
    await _run(() => _settings.setThinking(chatGptResource, model, picked));
  }

  void _forgetCatalog() {
    _catalogRevision++;
    _catalog = [];
    _catalogFor = null;
    _catalogFailed = false;
  }

  /// Lists the models of the account in use now, if it is signed in.
  Future<void> _loadCatalog() async {
    final active = _data?['active'] as String?;
    final signedIn = (_data?['accounts'] as List? ?? const []).any(
      (a) => a['client_id'] == active && a['signed_in'] == true,
    );
    setState(_forgetCatalog);
    if (active == null || !signedIn) return;
    final revision = _catalogRevision;
    try {
      final catalog = await _settings.chatGpt.models();
      if (!mounted || revision != _catalogRevision) return;
      setState(() {
        _catalog = catalog;
        _catalogFor = active;
      });
    } catch (_) {
      if (mounted && revision == _catalogRevision) {
        setState(() => _catalogFailed = true);
      }
    }
  }

  Future<void> _run(
    Future<void> Function() operation, {
    bool signIn = false,
    bool reloadCatalog = false,
  }) async {
    setState(() {
      _busy = true;
      _signingIn = signIn;
      _message = null;
      if (reloadCatalog) _forgetCatalog();
    });
    _report();
    try {
      await operation();
    } catch (error) {
      _message = switch (error) {
        AgentFailure(code: 'chatgpt_sign_in_cancelled') => null,
        AgentFailure(code: 'chatgpt_settings_unavailable') =>
          _AccountNotice.settingsUnavailable,
        _ => _AccountNotice.operationFailed,
      };
    } finally {
      try {
        await _settings.refreshApiKeyProjection();
      } catch (_) {
        _message = _AccountNotice.settingsUnavailable;
      }
      try {
        _data = await _settings.chatGpt.metadata();
      } catch (_) {
        _message = _AccountNotice.settingsUnavailable;
      }
      // A new model shows its own saved level.
      final thinking = await _settings.thinkingFor(
        chatGptResource,
        _activeModel ?? '',
      );
      if (mounted) {
        setState(() {
          _busy = false;
          _signingIn = false;
          _thinking = thinking;
        });
        _report();
        widget.onActiveChanged?.call(_data?['active'] != null);
        if (reloadCatalog) await _loadCatalog();
      }
    }
  }

  Future<void> _signIn({String? clientId, bool enablePlan = false}) => _run(
    () async {
      await _settings.chatGpt.signIn(
        clientId: clientId,
        enablePlan: enablePlan,
      );
      await _settings.clearNativeChatGpt();
    },
    signIn: true,
    reloadCatalog: true,
  );

  Future<void> _use(String id) => _run(() async {
    await _settings.clearNativeChatGpt();
    await _settings.chatGpt.select(id);
  }, reloadCatalog: true);

  /// Signing out drops the account's tokens on this phone; asked first.
  Future<void> _confirmSignOut(String id) async {
    final confirmed = await showNovaActions(
      context,
      language: widget.language,
      title: t(
        '退出后要重新登录才能用这个账号对话。',
        'You’ll need to sign in again to chat with this account.',
      ),
      actions: [
        (value: 'logout', label: t('退出此账号', 'Sign out'), destructive: true),
      ],
    );
    if (confirmed == 'logout' && mounted) await _signOut(id);
  }

  Future<void> _signOut(String id) => _run(() async {
    final revoked = await _settings.chatGpt.signOut(id);
    if (_data?['active'] == id) await _settings.clearNativeChatGpt();
    if (!revoked) _message = _AccountNotice.revocationUnconfirmed;
  }, reloadCatalog: true);

  Widget _caption(String text, {Color? color, EdgeInsets? padding}) => Padding(
    padding: padding ?? const EdgeInsets.fromLTRB(32, 0, 32, 12),
    child: Text(
      text,
      style: NovaText.caption.copyWith(color: color, height: 1.45),
    ),
  );

  Widget _account(Map account, Object? active) {
    final id = account['client_id'] as String;
    final signedIn = account['signed_in'] == true, current = active == id;
    return NovaTile(
      key: ValueKey('chatgpt.account.$id'),
      surface: Nova.sheetCell,
      leading: const NovaIconTile(LucideIcons.userRound),
      title: account['email'] as String? ?? t('ChatGPT 账号', 'ChatGPT account'),
      subtitle: current && account['model'] is String
          ? Text(account['model'] as String)
          : null,
      // Tapping does the obvious thing; everything else is in the menu.
      onTap: _busy || current
          ? null
          : signedIn
          ? () => _use(id)
          : () => _signIn(clientId: id),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          NovaStatusChip(
            !signedIn
                ? t('需要重新登录', 'Sign in again')
                : current
                ? t('当前账号', 'In use')
                : t('已保存', 'Saved'),
            tone: !signedIn
                ? NovaTone.warning
                : current
                ? NovaTone.success
                : NovaTone.neutral,
          ),
          Builder(
            builder: (anchor) => IconButton(
              key: ValueKey('chatgpt.account.more.$id'),
              tooltip: t('更多', 'More'),
              icon: Icon(LucideIcons.ellipsis, size: 20, color: Nova.secondary),
              onPressed: _busy
                  ? null
                  : () async {
                      final value = await showNovaMenu<String>(
                        anchor,
                        alignEnd: true,
                        keyPrefix: 'chatgpt.account.more',
                        items: [
                          if (signedIn && !current)
                            NovaMenuItem(
                              value: 'select',
                              title: t('使用此账号', 'Use'),
                            ),
                          NovaMenuItem(
                            value: 'signin',
                            title: t('重新登录', 'Sign in again'),
                          ),
                          NovaMenuItem(
                            value: 'enable',
                            title: t(
                              '启用 ChatGPT 方案用量',
                              'Use ChatGPT plan usage',
                            ),
                          ),
                          if (signedIn)
                            NovaMenuItem(
                              value: 'logout',
                              title: t('退出此账号', 'Sign out'),
                              destructive: true,
                            ),
                        ],
                      );
                      if (!mounted) return;
                      switch (value) {
                        case 'logout':
                          _confirmSignOut(id);
                        case 'signin':
                          _signIn(clientId: id);
                        case 'enable':
                          _signIn(clientId: id, enablePlan: true);
                        case 'select':
                          _use(id);
                      }
                    },
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (data == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: CupertinoActivityIndicator(),
      );
    }
    final accounts = data['accounts'] as List;
    final active = data['active'];
    final current = accounts.where((a) => a['client_id'] == active).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _caption(
          t(
            '用 ChatGPT Plus / Pro 订阅对话，不需要 API 密钥。账号只保存在这台手机上。',
            'Chat on your ChatGPT Plus or Pro plan, no API key needed. The account stays on this phone.',
          ),
        ),
        if (accounts.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: FilledButton(
              key: const ValueKey('chatgpt.signin'),
              onPressed: _busy ? null : () => _signIn(),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              child: Text(t('使用 ChatGPT 登录', 'Sign in with ChatGPT')),
            ),
          )
        else
          NovaSection(
            header: t('账号', 'Accounts'),
            surface: Nova.sheetCell,
            children: [
              for (final account in accounts) _account(account as Map, active),
              NovaTile(
                key: const ValueKey('chatgpt.signin'),
                surface: Nova.sheetCell,
                leading: const NovaIconTile(LucideIcons.plus),
                title: t('登录其他账号', 'Sign in to another account'),
                onTap: _busy ? null : () => _signIn(),
              ),
            ],
          ),
        if (_signingIn)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 2, 20, 10),
            child: Row(
              children: [
                const CupertinoActivityIndicator(radius: 8),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    t('正在等待浏览器中的登录…', 'Waiting for sign-in in the browser…'),
                    style: NovaText.caption,
                  ),
                ),
                LinkAction(
                  t('取消', 'Cancel'),
                  onPressed: _settings.chatGpt.cancelSignIn,
                ),
              ],
            ),
          ),
        if (current != null && current['signed_in'] == true) ...[
          if (_catalog.isNotEmpty && _catalogFor == active)
            NovaSection(
              key: const ValueKey('chatgpt.models'),
              header: t('模型', 'Model'),
              surface: Nova.sheetCell,
              children: [
                for (final model in _catalog)
                  Semantics(
                    container: true,
                    selected: current['model'] == model['slug'],
                    inMutuallyExclusiveGroup: true,
                    child: NovaTile(
                      surface: Nova.sheetCell,
                      title: model['display_name']!,
                      subtitle: Text(model['slug']!),
                      trailing: current['model'] == model['slug']
                          ? Icon(
                              LucideIcons.check,
                              size: 18,
                              color: Nova.accent,
                            )
                          : null,
                      onTap: _busy
                          ? null
                          : () => _run(() async {
                              await _settings.chatGpt.select(
                                active as String,
                                model: model['slug'],
                              );
                              await _settings.read();
                            }),
                    ),
                  ),
              ],
            )
          else if (_catalogFailed)
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 0, 20, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      t('暂时读不到可用模型。', 'Couldn’t load the models.'),
                      style: NovaText.caption,
                    ),
                  ),
                  LinkAction(
                    t('重试', 'Retry'),
                    key: const ValueKey('chatgpt.models.retry'),
                    onPressed: _busy ? null : _loadCatalog,
                  ),
                ],
              ),
            ),
          if (current['model'] case final String model)
            NovaSection(
              key: const ValueKey('chatgpt.thinking'),
              surface: Nova.sheetCell,
              children: [
                NovaTile(
                  surface: Nova.sheetCell,
                  title: t('思考', 'Thinking'),
                  trailing: Text(
                    _thinkingLabel(_thinking),
                    style: TextStyle(color: Nova.secondary, fontSize: 16),
                  ),
                  onTap: _busy ? null : () => _pickThinking(model),
                ),
              ],
            ),
        ],
        if (_message != null)
          NovaNotice(
            switch (_message!) {
              _AccountNotice.revocationUnconfirmed => t(
                '已在本机退出，远程撤销未确认。可在 ChatGPT 设置中断开应用。',
                'Signed out on this phone; remote revocation is unconfirmed. You can disconnect the app in ChatGPT settings.',
              ),
              _AccountNotice.settingsUnavailable => t(
                '暂时无法读取账号信息，请稍后重试。',
                'Can’t read the account right now. Try again later.',
              ),
              _AccountNotice.operationFailed => t(
                '操作没有完成，请重试。',
                'That didn’t finish. Try again.',
              ),
            },
            tone: _message == _AccountNotice.revocationUnconfirmed
                ? NovaTone.warning
                : NovaTone.danger,
          ),
      ],
    );
  }
}
