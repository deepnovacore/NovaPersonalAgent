import 'motion.dart';
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/chatgpt_accounts.dart';
import '../agent_core/model_client.dart';
import '../agent_core/model_presets.dart';
import '../agent_core/model_settings.dart';
import '../agent_core/openrouter_account.dart';
import '../agent_core/provider_credentials.dart';
import '../agent_core/subscription_accounts.dart';
import 'chatgpt_settings.dart';
import 'components.dart';
import 'model_settings_editor.dart'
    show AccountActivity, AccountRoute, showChoiceSheet;
import 'theme.dart';

/// [unreadable]: the account store did not answer; nothing is offered over
/// it but reading again.
enum LoginPhase { signedOut, signedIn, inUse, unreadable }

/// Where one service stands: signed in or not, and when its route is the one
/// the conversation runs on, the model it uses. A signed-out service may still
/// [remember] accounts (to sign in again under), which its details list.
class LoginStatus {
  const LoginStatus(this.phase, {this.model, this.remembers = false});
  final LoginPhase phase;
  final String? model;
  final bool remembers;
}

/// The models a signed-in service offers: a few [recommended] ones first,
/// then [all] (searchable). Ids with their display names.
class LoginModels {
  const LoginModels(this.all, {this.recommended = const [], this.current});
  final List<(String, String)> all, recommended;
  final String? current;
}

/// One service the "Account" segment can sign in to. A new service is a new
/// [LoginService]; the panel draws a card for each.
abstract class LoginService {
  AccountRoute get route;

  /// A letter tile stands in for the service's logo.
  String get badge;
  Color get badgeColor;
  String get title;

  /// What the person pays with, in their language.
  String tagline(String language);

  Future<LoginStatus> status();

  /// Signs in and switches the conversation to this service. [onCommit] is
  /// called once the sign-in can no longer be cancelled (it is being saved).
  Future<void> signIn({VoidCallback? onCommit});
  void cancelSignIn();

  /// Switches the conversation to this already signed-in service.
  Future<void> use();
  Future<LoginModels> models();
  Future<void> chooseModel(String id);

  /// The service's own page: accounts, model, signing out.
  Future<void> openDetails(BuildContext context, String language);

  /// Fires when something elsewhere may have changed [status].
  Stream<void> get changes;
}

/// A service whose sign-in leaves a key on this device; its details page
/// ([LoginDetailPage]) offers the model, switching to it and signing out.
abstract class KeyAccountLogin implements LoginService {
  /// Forgets the sign-in on this device.
  Future<void> signOut();

  /// What signing out does, said before it is confirmed.
  String signOutWarning(String language);
}

/// A sign-in the person approves by confirming a code on the provider's page;
/// the card shows the code while it waits.
abstract interface class DeviceCodeLogin {
  /// The code of the sign-in in progress, null outside one.
  ValueListenable<KimiDeviceCode?> get pendingCode;

  /// Opens the provider's page for [pendingCode] again.
  Future<void> reopen();
}

/// The "Account" segment: one card per [LoginService]. Signing in, choosing a
/// model and switching apply at once; there is nothing to save.
class AccountLoginPanel extends StatefulWidget {
  const AccountLoginPanel({
    super.key,
    required this.services,
    this.language = 'zh',
    this.onInUse,
  });
  final List<LoginService> services;
  final String language;
  final ValueChanged<AccountRoute?>? onInUse;

  @override
  State<AccountLoginPanel> createState() => _AccountLoginPanelState();
}

class _AccountLoginPanelState extends State<AccountLoginPanel> {
  final _status = <AccountRoute, LoginStatus>{};
  var _loaded = false;

  /// The card whose sign-in waits on the browser; the others step back.
  AccountRoute? _signingIn;

  /// The sign-in has its key and is being saved: cancelling is withdrawn.
  var _committing = false;

  /// Every card's state as last told to the page, so it hears only real
  /// changes (a new model, a key gone behind a ChatGPT account).
  String? _reported;

  /// The account-read notice is showing; a good read takes it away.
  var _readFailed = false;

  /// Any operation, sign-in included; holds every other action meanwhile.
  var _busy = false;
  String? _message;
  final _subscriptions = <StreamSubscription<void>>[];
  var _revision = 0;

  /// A details page is opening; a second tap must not push another.
  var _opening = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  String get _readNotice => t(
    '暂时无法读取账号信息，请稍后重试。',
    'Can’t read the accounts right now. Try again later.',
  );

  @override
  void initState() {
    super.initState();
    for (final service in widget.services) {
      _subscriptions.add(
        service.changes.listen((_) {
          if (mounted && !_busy) _reload();
        }),
      );
    }
    _reload();
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    // Nothing is left to finish a sign-in nobody is waiting for.
    if (_signingIn case final route?) _service(route).cancelSignIn();
    super.dispose();
  }

  LoginService _service(AccountRoute route) =>
      widget.services.firstWhere((s) => s.route == route);

  void _report() => context
      .getInheritedWidgetOfExactType<AccountActivity>()
      ?.report(busy: _busy, signingIn: _signingIn != null);

  Future<void> _reload() async {
    final revision = ++_revision;
    final next = <AccountRoute, LoginStatus>{};
    var unreadable = false;
    for (final service in widget.services) {
      try {
        next[service.route] = await service.status();
      } catch (_) {
        // The last good answer stands; with none, the card offers a retry,
        // never a fresh sign-in over accounts it could not read.
        next[service.route] =
            _status[service.route] ?? const LoginStatus(LoginPhase.unreadable);
        unreadable = true;
      }
    }
    if (!mounted || revision != _revision) return;
    setState(() {
      _status
        ..clear()
        ..addAll(next);
      _loaded = true;
      if (unreadable) {
        _readFailed = true;
        // An operation's own failure stays; the cards already say unreadable.
        _message ??= _readNotice;
      } else if (_readFailed) {
        _readFailed = false;
        // Only the read notice goes; a failure of an operation does not.
        if (_message == _readNotice) _message = null;
      }
    });
    // Nothing is told from a read that partly failed.
    if (unreadable) return;
    final report = [
      for (final e in next.entries)
        '${e.key.name}:${e.value.phase.name}:${e.value.model}',
    ].join('|');
    if (report == _reported) return;
    _reported = report;
    widget.onInUse?.call(
      next.entries
          .where((e) => e.value.phase == LoginPhase.inUse)
          .firstOrNull
          ?.key,
    );
  }

  Future<void> _run(
    Future<void> Function() operation, {
    AccountRoute? signIn,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _signingIn = signIn;
      _committing = false;
      _message = null;
    });
    _report();
    try {
      await operation();
    } catch (error) {
      if (mounted) setState(() => _message = _describe(error));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _signingIn = null;
          _committing = false;
        });
        _report();
        await _reload();
      }
    }
  }

  /// A cancelled sign-in is no failure; it says nothing.
  String? _describe(Object error) {
    final code = error is AgentFailure ? error.code : '';
    if (code.endsWith('_sign_in_cancelled')) return null;
    if (code.endsWith('_sign_in_timeout')) {
      return t('登录等太久没有完成，请重试。', 'Sign-in took too long. Try again.');
    }
    if (code.endsWith('_authorization_declined')) {
      return t('登录没有获得授权。', 'Sign-in wasn’t authorised.');
    }
    if (code.endsWith('_network_unavailable')) {
      return t(
        '连不上服务，检查网络后重试。',
        'Couldn’t reach the service. Check the network and try again.',
      );
    }
    if (code == 'account_sign_in_pending') {
      return t(
        '另一个登录还在进行，先完成或取消它。',
        'Another sign-in is still open. Finish or cancel it first.',
      );
    }
    if (code == 'account_browser_unavailable') {
      return t('打不开登录页面，请重试。', 'Couldn’t open the sign-in page. Try again.');
    }
    if (code.endsWith('_sign_in_expired') ||
        code.endsWith('_account_expired')) {
      return t('登录已过期，请重新登录。', 'The sign-in expired. Sign in again.');
    }
    if (code.endsWith('_unavailable') ||
        code.endsWith('_response_invalid') ||
        code.endsWith('_response_too_large')) {
      return t(
        '服务暂时不可用，请稍后再试。',
        'The service isn’t available right now. Try again later.',
      );
    }
    if (code.startsWith('openrouter_http_4')) {
      return t(
        'OpenRouter 没有确认这次登录，请重新登录。',
        'OpenRouter didn’t confirm this sign-in. Sign in again.',
      );
    }
    return t('操作没有完成，请重试。', 'That didn’t finish. Try again.');
  }

  Future<void> _pickModel(LoginService service) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    _report();
    LoginModels? models;
    try {
      models = await service.models();
    } catch (_) {
      if (mounted) {
        setState(
          () => _message = t(
            '暂时读不到模型列表，请重试。',
            'Couldn’t load the models. Try again.',
          ),
        );
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    _report();
    if (models == null) return;
    if (models.all.isEmpty && models.recommended.isEmpty) {
      setState(
        () => _message = t(
          '暂时读不到模型列表，请重试。',
          'Couldn’t load the models. Try again.',
        ),
      );
      return;
    }
    final picked = await showChoiceSheet<String>(
      context,
      title: t('全部模型', 'All models'),
      options: models.all,
      recommended: models.recommended,
      current: models.current ?? _status[service.route]?.model,
      language: widget.language,
    );
    if (picked == null || !mounted || picked == models.current) return;
    await _run(() => service.chooseModel(picked));
  }

  Future<void> _details(LoginService service) async {
    if (_opening) return;
    _opening = true;
    try {
      await service.openDetails(context, widget.language);
    } finally {
      _opening = false;
    }
    if (mounted) await _reload();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: CupertinoActivityIndicator(),
      );
    }
    // The card in use leads, as the design shows.
    final services = [...widget.services]
      ..sort(
        (a, b) => (_status[a.route]?.phase == LoginPhase.inUse ? 0 : 1)
            .compareTo(_status[b.route]?.phase == LoginPhase.inUse ? 0 : 1),
      );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final service in services)
          _LoginCard(
            key: ValueKey('account.${service.route.name}'),
            service: service,
            language: widget.language,
            status:
                _status[service.route] ??
                const LoginStatus(LoginPhase.signedOut),
            signingIn: _signingIn == service.route,
            committing: _signingIn == service.route && _committing,
            dimmed: _signingIn != null && _signingIn != service.route,
            enabled: !_busy,
            onSignIn: () => _run(
              () => service.signIn(
                onCommit: () {
                  if (mounted) setState(() => _committing = true);
                },
              ),
              signIn: service.route,
            ),
            onRetry: _reload,
            onCancel: service.cancelSignIn,
            onUse: () => _run(service.use),
            onModel: () => _pickModel(service),
            onDetails: () => _details(service),
          ),
        if (_message != null) NovaNotice(_message!),
      ],
    );
  }
}

class _LoginCard extends StatelessWidget {
  const _LoginCard({
    super.key,
    required this.service,
    required this.language,
    required this.status,
    required this.signingIn,
    this.committing = false,
    required this.dimmed,
    required this.enabled,
    required this.onSignIn,
    required this.onCancel,
    required this.onUse,
    required this.onModel,
    required this.onDetails,
    required this.onRetry,
  });
  final LoginService service;
  final String language;
  final LoginStatus status;
  final bool signingIn, committing, dimmed, enabled;
  final VoidCallback onSignIn, onCancel, onUse, onModel, onDetails, onRetry;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  Widget _pill(String label, VoidCallback? onPressed, Key key) => TextButton(
    key: key,
    onPressed: onPressed,
    style: TextButton.styleFrom(
      backgroundColor: Nova.wash,
      foregroundColor: Nova.accentInk,
      minimumSize: const Size(64, 34),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      shape: const StadiumBorder(),
      textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
    child: Text(label, maxLines: 1),
  );

  @override
  Widget build(BuildContext context) {
    final id = service.route.name;
    final phase = status.phase;
    final inUse = phase == LoginPhase.inUse && !signingIn;
    final (subtitle, subtitleColor) = committing
        ? (t('正在完成登录…', 'Finishing sign-in…'), Nova.secondary)
        : signingIn && service is DeviceCodeLogin
        ? (
            t('在打开的页面上确认这串代码…', 'Confirm this code on the page that opened…'),
            Nova.secondary,
          )
        : signingIn
        ? (t('在浏览器里完成登录…', 'Finish signing in in the browser…'), Nova.secondary)
        : phase == LoginPhase.unreadable
        ? (t('暂时读不到账号状态', 'Can’t read the account'), Nova.amber)
        : inUse
        ? (t('正在使用', 'In use'), Nova.ok)
        : phase == LoginPhase.signedIn
        ? (t('已登录', 'Signed in'), Nova.secondary)
        : (service.tagline(language), Nova.secondary);
    final Widget trailing = signingIn
        ? CupertinoActivityIndicator(
            key: const ValueKey(#signingIn),
            radius: 10,
            color: Nova.voice,
          )
        : inUse
        ? Icon(
            LucideIcons.check,
            key: const ValueKey(#inUse),
            size: 20,
            color: Nova.ok,
          )
        : phase == LoginPhase.signedIn
        ? _pill(
            t('使用', 'Use'),
            enabled ? onUse : null,
            ValueKey('account.$id.use'),
          )
        : phase == LoginPhase.unreadable
        ? _pill(
            t('重试', 'Retry'),
            enabled ? onRetry : null,
            ValueKey('account.$id.retry'),
          )
        : _pill(
            t('登录', 'Sign in'),
            enabled ? onSignIn : null,
            ValueKey('account.$id.signin'),
          );
    // A card with accounts opens its details (model, other accounts,
    // signing out); one with none signs in from anywhere on its header.
    final VoidCallback? onHeader = !enabled
        ? null
        : phase == LoginPhase.unreadable
        ? onRetry
        : phase == LoginPhase.signedOut && !status.remembers
        ? onSignIn
        : onDetails;
    final header = InkWell(
      key: ValueKey('account.$id.header'),
      onTap: onHeader,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: service.badgeColor,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  service.badge,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    service.title,
                    style: TextStyle(
                      color: Nova.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    key: ValueKey('account.$id.status'),
                    style: TextStyle(color: subtitleColor, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            NovaSwitcher(
              duration: NovaMotion.quick,
              alignment: Alignment.centerRight,
              sized: true,
              child: trailing,
            ),
          ],
        ),
      ),
    );
    final card = Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Nova.sheetCell,
        borderRadius: BorderRadius.circular(16),
        border: signingIn ? Border.all(color: Nova.voice, width: 2) : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: onHeader != null,
              hint: onHeader == onDetails ? t('查看详情', 'Show details') : null,
              child: header,
            ),
            if (signingIn && !committing && service is DeviceCodeLogin)
              _DeviceCode(
                login: service as DeviceCodeLogin,
                id: id,
                language: language,
              ),
            if (signingIn && !committing)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                child: TextButton(
                  key: ValueKey('account.$id.cancel'),
                  onPressed: onCancel,
                  style: TextButton.styleFrom(
                    backgroundColor: Nova.inset,
                    foregroundColor: Nova.text,
                    minimumSize: const Size.fromHeight(40),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(t('取消', 'Cancel')),
                ),
              ),
            if (inUse) ...[
              Divider(height: 1, thickness: 1, color: Nova.inset),
              InkWell(
                key: ValueKey('account.$id.model'),
                onTap: enabled ? onModel : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      Text(
                        t('模型', 'Model'),
                        style: TextStyle(color: Nova.text, fontSize: 15),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          status.model ?? t('选择模型', 'Choose a model'),
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Nova.secondary, fontSize: 14),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        LucideIcons.chevronRight,
                        size: 16,
                        color: Nova.tertiary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    // Another card's sign-in is waiting: this one steps back until it ends.
    return dimmed
        ? IgnorePointer(child: Opacity(opacity: .5, child: card))
        : card;
  }
}

/// The code of a device sign-in, to compare with the provider's page or type
/// on another device, with a way back to that page.
class _DeviceCode extends StatelessWidget {
  const _DeviceCode({
    required this.login,
    required this.id,
    required this.language,
  });
  final DeviceCodeLogin login;
  final String id, language;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: login.pendingCode,
    builder: (context, code, _) {
      if (code == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
              decoration: BoxDecoration(
                color: Nova.inset,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      code.userCode,
                      key: ValueKey('account.$id.code'),
                      maxLines: 1,
                      style: TextStyle(
                        color: Nova.text,
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 3,
                        fontFamily: 'Menlo',
                        fontFamilyFallback: const ['monospace'],
                      ),
                    ),
                  ),
                  TextButton(
                    key: ValueKey('account.$id.copy'),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: code.userCode)),
                    style: TextButton.styleFrom(
                      backgroundColor: Nova.wash,
                      foregroundColor: Nova.accentInk,
                      minimumSize: const Size(56, 30),
                      shape: const StadiumBorder(),
                    ),
                    child: Text(t('复制', 'Copy')),
                  ),
                ],
              ),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: ValueKey('account.$id.reopen'),
                onPressed: login.reopen,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  foregroundColor: Nova.accentInk,
                ),
                child: Text(
                  t('页面没打开？重新打开', 'Page didn’t open? Open it again'),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

// --- services --------------------------------------------------------------

/// The ChatGPT Plus / Pro subscription, through [ModelSettings.chatGpt]. Its
/// details page is the full account panel (several accounts, plan usage).
class ChatGptLogin implements LoginService {
  ChatGptLogin(this.settings);
  final ModelSettings settings;
  ChatGptAccounts get _accounts => settings.chatGpt;

  @override
  AccountRoute get route => AccountRoute.chatGpt;
  @override
  String get badge => 'GPT';
  @override
  Color get badgeColor => const Color(0xff1b2027);
  @override
  String get title => 'ChatGPT';
  @override
  String tagline(String language) =>
      language == 'zh' ? '用你的 Plus / Pro 订阅' : 'Uses your Plus / Pro plan';

  @override
  Stream<void> get changes => ChatGptAccounts.changes.stream;

  @override
  Future<LoginStatus> status() async {
    final data = await _accounts.metadata();
    final accounts = (data['accounts'] as List).cast<Map>();
    final active = accounts
        .where((a) => a['client_id'] == data['active'])
        .firstOrNull;
    if (active != null && active['signed_in'] == true) {
      return LoginStatus(LoginPhase.inUse, model: active['model'] as String?);
    }
    return LoginStatus(
      accounts.any((a) => a['signed_in'] == true)
          ? LoginPhase.signedIn
          : LoginPhase.signedOut,
      // Several accounts to sign in again under: the details page lists them.
      remembers: accounts.length > 1,
    );
  }

  /// Bumped by [cancelSignIn], so a cancel while the accounts are still being
  /// read stops the sign-in before any browser opens.
  var _generation = 0;

  /// The one account on this phone signs in again under its own
  /// registration; otherwise a new account is added.
  @override
  Future<void> signIn({VoidCallback? onCommit}) async {
    final generation = ++_generation;
    final accounts = ((await _accounts.metadata())['accounts'] as List)
        .cast<Map>();
    if (generation != _generation) {
      throw const AgentFailure('chatgpt_sign_in_cancelled');
    }
    final again = accounts.length == 1 && accounts.single['signed_in'] != true
        ? accounts.single['client_id'] as String
        : null;
    await _settle(() async {
      await _accounts.signIn(clientId: again);
      onCommit?.call();
      await settings.clearNativeChatGpt();
    });
  }

  @override
  void cancelSignIn() {
    _generation++;
    _accounts.cancelSignIn();
  }

  @override
  Future<void> use() async {
    final accounts = ((await _accounts.metadata())['accounts'] as List)
        .cast<Map>();
    final signedIn = accounts.where((a) => a['signed_in'] == true).firstOrNull;
    if (signedIn == null) throw const AgentFailure('chatgpt_sign_in_required');
    await _settle(() async {
      await settings.clearNativeChatGpt();
      await _accounts.select(signedIn['client_id'] as String);
    });
  }

  /// Runs [operation], then gives the account in use a model if it has none
  /// (a fresh sign-in), so the conversation can start right away.
  Future<void> _settle(Future<void> Function() operation) async {
    try {
      await operation();
      final active = await _accounts.active();
      if (active != null && active['model'] is! String) {
        final catalog = await _accounts.models();
        if (catalog.isNotEmpty) {
          await _accounts.select(
            active['client_id'] as String,
            model: catalog.first['slug'],
          );
          await settings.read();
        }
      }
    } finally {
      await settings.refreshApiKeyProjection();
    }
  }

  @override
  Future<LoginModels> models() async {
    final catalog = await _accounts.models();
    return LoginModels([
      for (final model in catalog) (model['slug']!, model['display_name']!),
    ], current: (await _accounts.active())?['model'] as String?);
  }

  @override
  Future<void> chooseModel(String id) async {
    final active = await _accounts.active();
    if (active == null) throw const AgentFailure('chatgpt_sign_in_required');
    await _accounts.select(active['client_id'] as String, model: id);
    await settings.read();
  }

  @override
  Future<void> openDetails(BuildContext context, String language) =>
      Navigator.of(context).push<void>(
        CupertinoPageRoute(
          builder: (_) => NovaPage(
            title: 'ChatGPT',
            body: SafeArea(
              top: false,
              child: ListView(
                padding: const EdgeInsets.only(top: 8, bottom: 32),
                children: [
                  ChatGptAccountPanel(settings: settings, language: language),
                ],
              ),
            ),
          ),
        ),
      );
}

/// One OpenRouter account for every vendor's models, paid as used. Signing
/// in yields an ordinary OpenRouter key.
class OpenRouterLogin implements KeyAccountLogin {
  OpenRouterLogin(this.account);
  final OpenRouterAccount account;

  @override
  AccountRoute get route => AccountRoute.openRouter;
  @override
  String get badge => 'OR';
  @override
  Color get badgeColor => const Color(0xff5a5fd6);
  @override
  String get title => 'OpenRouter';
  @override
  String tagline(String language) => language == 'zh'
      ? '一个账号用各家模型，按量付费'
      : 'One account for every vendor’s models, pay as you go';

  @override
  Stream<void> get changes => StreamGroupLite.merge([
    account.settings.changes,
    ProviderCredentials.changes,
  ]);

  @override
  Future<LoginStatus> status() async {
    final model = await account.modelInUse();
    if (model != null) return LoginStatus(LoginPhase.inUse, model: model);
    return LoginStatus(
      await account.credential() != null
          ? LoginPhase.signedIn
          : LoginPhase.signedOut,
    );
  }

  @override
  Future<void> signIn({VoidCallback? onCommit}) =>
      account.signIn(onCommit: onCommit);
  @override
  void cancelSignIn() => account.cancelSignIn();
  @override
  Future<void> use() => account.useDefault();

  @override
  Future<LoginModels> models() async {
    final listed = await account.models();
    return LoginModels(
      [for (final m in listed) (m.id, m.name)],
      recommended: [
        for (final m in recommendedOpenRouterModels(listed)) (m.id, m.name),
      ],
      current: await account.modelInUse(),
    );
  }

  @override
  Future<void> chooseModel(String id) => account.use(id);

  @override
  Future<void> openDetails(BuildContext context, String language) =>
      Navigator.of(context).push<void>(
        CupertinoPageRoute(
          builder: (_) => LoginDetailPage(service: this, language: language),
        ),
      );

  @override
  Future<void> signOut() => account.signOut();

  @override
  String signOutWarning(String language) => language == 'zh'
      ? '退出后，这台设备上保存的 OpenRouter 密钥会删除，用到它的设置（包括其他空间）随之停用；正在用它对话的话，会改回体验模型。要彻底作废这把密钥，可在 OpenRouter 网站的 Keys 页面删除。'
      : 'Signing out deletes the OpenRouter key saved on this device, and settings that use it (other Spaces too) stop working; a conversation using it goes back to the trial model. To revoke the key itself, delete it on OpenRouter’s Keys page.';
}

/// A coding plan or account balance reached by signing in: Kimi Code (the
/// membership's coding quota) or a DeepSeek Platform account (its balance).
/// Signing in leaves the token as the provider's key, so the rest is the
/// ordinary API-key route at [endpoint].
class PlanAccountLogin implements KeyAccountLogin {
  PlanAccountLogin._(this.accounts, this.route);

  /// Kimi signs in with a device code, which the card shows while it waits.
  factory PlanAccountLogin.kimi(SubscriptionAccounts accounts) =
      _KimiAccountLogin;

  /// DeepSeek signs in by a browser redirect: no code to show.
  PlanAccountLogin.deepSeek(this.accounts) : route = AccountRoute.deepSeek;
  final SubscriptionAccounts accounts;
  @override
  final AccountRoute route;
  ModelSettings get settings => accounts.settings;
  bool get _kimi => route == AccountRoute.kimiCode;

  String get endpoint =>
      _kimi ? kimiCodeEndpoint : deepSeekAccountPreset.endpoint;

  /// The kind of credential this sign-in stores; a key pasted for the same
  /// address is not this account.
  CredentialAuth get auth =>
      _kimi ? CredentialAuth.kimiAccount : CredentialAuth.deepSeekAccount;
  String get _defaultModel => _kimi
      ? ModelPreset.byId('kimi-coding')!.recommendedModels.first
      : deepSeekAccountPreset.recommendedModels.first;

  @override
  String get badge => _kimi ? 'K' : 'DS';
  @override
  Color get badgeColor =>
      _kimi ? const Color(0xff111827) : const Color(0xff4d6bfe);
  @override
  String get title => _kimi ? 'Kimi Code' : 'DeepSeek';
  @override
  String tagline(String language) => switch ((_kimi, language == 'zh')) {
    (true, true) => '用 Kimi 会员的编程额度',
    (true, false) => 'Uses your Kimi membership’s coding quota',
    (false, true) => '从账号余额扣费，不用 API Key',
    (false, false) => 'Billed to your account balance, no API key',
  };

  @override
  Stream<void> get changes =>
      StreamGroupLite.merge([settings.changes, ProviderCredentials.changes]);

  /// The model the conversation uses on this route now, or null when it is
  /// on something else.
  Future<String?> _modelInUse() async {
    if (await settings.chatGpt.active() != null) return null;
    final record = await settings.readConversationDraft();
    final address = record?['endpoint'];
    if (record == null ||
        address is! String ||
        record['protocol'] == ModelProtocol.local.name ||
        ProviderCredentials.scopeForEndpoint(address) !=
            ProviderCredentials.scopeForEndpoint(endpoint)) {
      return null;
    }
    final credential = await settings.credentials.resolve(
      address,
      credentialId: record['credentialId'] as String?,
    );
    return credential?.auth != auth ? null : record['model'] as String?;
  }

  @override
  Future<LoginStatus> status() async {
    final model = await _modelInUse();
    if (model != null) return LoginStatus(LoginPhase.inUse, model: model);
    return LoginStatus(
      await accounts.signedIn(endpoint, auth)
          ? LoginPhase.signedIn
          : LoginPhase.signedOut,
    );
  }

  @override
  Future<void> signIn({VoidCallback? onCommit}) =>
      accounts.signInDeepSeek(onCommit: onCommit);

  @override
  void cancelSignIn() => accounts.cancelSignIn();

  @override
  Future<void> use() => settings.save(
    endpoint: endpoint,
    model: _defaultModel,
    key: '',
    auth: auth,
  );

  @override
  Future<LoginModels> models() async {
    final ids = _kimi
        ? await accounts.kimiModels()
        : deepSeekAccountPreset.recommendedModels;
    return LoginModels([
      for (final id in ids) (id, id),
    ], current: await _modelInUse());
  }

  @override
  Future<void> chooseModel(String id) =>
      settings.save(endpoint: endpoint, model: id, key: '', auth: auth);

  @override
  Future<void> openDetails(BuildContext context, String language) =>
      Navigator.of(context).push<void>(
        CupertinoPageRoute(
          builder: (_) => LoginDetailPage(service: this, language: language),
        ),
      );

  @override
  Future<void> signOut() => accounts.signOut(endpoint, auth);

  @override
  String signOutWarning(String language) => language == 'zh'
      ? '退出后，这台设备上的 $title 登录会删除，用到它的设置（包括其他空间）随之停用；正在用它对话的话，会改回体验模型。'
      : 'Signing out removes the $title sign-in from this device, and settings that use it (other Spaces too) stop working; a conversation using it goes back to the trial model.';
}

class _KimiAccountLogin extends PlanAccountLogin implements DeviceCodeLogin {
  _KimiAccountLogin(SubscriptionAccounts accounts)
    : super._(accounts, AccountRoute.kimiCode);

  @override
  final ValueNotifier<KimiDeviceCode?> pendingCode = ValueNotifier(null);

  @override
  Future<void> signIn({VoidCallback? onCommit}) async {
    try {
      await accounts.signInKimi(
        onCode: (code) => pendingCode.value = code,
        onCommit: onCommit,
      );
    } finally {
      pendingCode.value = null;
    }
  }

  @override
  Future<void> reopen() async {
    final code = pendingCode.value;
    if (code != null) await accounts.openBrowser(code.verificationUri);
  }
}

/// The account cards in the order the reader's language puts first: the
/// China services lead for Chinese readers.
List<LoginService> orderedLoginServices(
  List<LoginService> services,
  String language,
) {
  const china = [
    AccountRoute.kimiCode,
    AccountRoute.deepSeek,
    AccountRoute.chatGpt,
    AccountRoute.openRouter,
  ];
  const global = [
    AccountRoute.chatGpt,
    AccountRoute.openRouter,
    AccountRoute.kimiCode,
    AccountRoute.deepSeek,
  ];
  final order = language.toLowerCase().startsWith('zh') ? china : global;
  return [...services]
    ..sort((a, b) => order.indexOf(a.route).compareTo(order.indexOf(b.route)));
}

/// Merges broadcast streams without a package dependency.
abstract final class StreamGroupLite {
  static Stream<void> merge(List<Stream<void>> streams) {
    late final StreamController<void> controller;
    final subscriptions = <StreamSubscription<void>>[];
    controller = StreamController<void>.broadcast(
      onListen: () {
        for (final stream in streams) {
          subscriptions.add(stream.listen(controller.add));
        }
      },
      onCancel: () {
        for (final subscription in subscriptions) {
          subscription.cancel();
        }
        subscriptions.clear();
      },
    );
    return controller.stream;
  }
}

/// A key-based account's details: its model and, a step away from the
/// everyday actions, signing out (confirmed first).
class LoginDetailPage extends StatefulWidget {
  const LoginDetailPage({
    super.key,
    required this.service,
    this.language = 'zh',
  });
  final KeyAccountLogin service;
  final String language;

  @override
  State<LoginDetailPage> createState() => _LoginDetailPageState();
}

class _LoginDetailPageState extends State<LoginDetailPage> {
  LoginStatus? _status;
  var _busy = false;
  var _revision = 0;
  String? _message;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  KeyAccountLogin get _service => widget.service;

  String get _readNotice => t(
    '暂时无法读取账号信息，请稍后重试。',
    'Can’t read the account right now. Try again later.',
  );

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    // Only the newest read counts: an older answer can't undo a newer one.
    final revision = ++_revision;
    LoginStatus? status;
    try {
      status = await _service.status();
    } catch (_) {}
    if (!mounted || revision != _revision) return;
    setState(() {
      // A failed read is not "signed out": the page offers reading again.
      _status = status ?? const LoginStatus(LoginPhase.unreadable);
      if (status == null) {
        _message ??= _readNotice;
      } else if (_message == _readNotice) {
        _message = null;
      }
    });
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await operation();
    } catch (_) {
      if (mounted) {
        setState(
          () => _message = t('操作没有完成，请重试。', 'That didn’t finish. Try again.'),
        );
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _reload();
  }

  Future<void> _pickModel() async {
    if (_busy) return;
    LoginModels models;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      models = await _service.models();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = t(
            '暂时读不到模型列表，请重试。',
            'Couldn’t load the models. Try again.',
          );
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (models.all.isEmpty && models.recommended.isEmpty) {
      setState(
        () => _message = t(
          '暂时读不到模型列表，请重试。',
          'Couldn’t load the models. Try again.',
        ),
      );
      return;
    }
    final picked = await showChoiceSheet<String>(
      context,
      title: t('全部模型', 'All models'),
      options: models.all,
      recommended: models.recommended,
      current: models.current,
      language: widget.language,
    );
    if (picked != null && mounted && picked != models.current) {
      await _run(() => _service.chooseModel(picked));
    }
  }

  Future<void> _signOut() async {
    final confirmed = await showNovaActions(
      context,
      language: widget.language,
      title: _service.signOutWarning(widget.language),
      actions: [
        (
          value: 'signout',
          label: t('退出 ${_service.title}', 'Sign out of ${_service.title}'),
          destructive: true,
        ),
      ],
    );
    if (confirmed != 'signout' || !mounted) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await _service.signOut();
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = t('没能退出，请重试。', 'Couldn’t sign out. Try again.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    // A switch still on its way must not land after the person has moved on.
    return PopScope(canPop: !_busy, child: _page(status));
  }

  Widget _page(LoginStatus? status) {
    return NovaPage(
      title: _service.title,
      body: SafeArea(
        top: false,
        child: status == null
            ? const Center(child: CupertinoActivityIndicator())
            : ListView(
                padding: const EdgeInsets.only(top: 8, bottom: 32),
                children: [
                  NovaSection(
                    surface: Nova.sheetCell,
                    footer: _service.tagline(widget.language),
                    children: [
                      if (status.phase == LoginPhase.unreadable)
                        NovaTile(
                          key: const ValueKey('account.detail.retry'),
                          surface: Nova.sheetCell,
                          leading: NovaIconTile(
                            LucideIcons.refreshCw,
                            color: Nova.amber,
                          ),
                          title: t('重试', 'Retry'),
                          subtitle: Text(
                            t('暂时读不到账号状态', 'Can’t read the account'),
                          ),
                          onTap: _busy ? null : _reload,
                        )
                      else if (status.phase == LoginPhase.inUse)
                        NovaTile(
                          key: const ValueKey('account.detail.model'),
                          surface: Nova.sheetCell,
                          leading: const NovaIconTile(LucideIcons.sparkles),
                          title: t('模型', 'Model'),
                          subtitle: Text(status.model ?? ''),
                          trailing: const CupertinoListTileChevron(),
                          onTap: _busy ? null : _pickModel,
                        )
                      else if (status.phase == LoginPhase.signedIn)
                        NovaTile(
                          key: const ValueKey('account.detail.use'),
                          surface: Nova.sheetCell,
                          leading: NovaIconTile(
                            LucideIcons.check,
                            color: Nova.accent,
                          ),
                          title: t(
                            '用 ${_service.title} 对话',
                            'Chat with ${_service.title}',
                          ),
                          onTap: _busy ? null : () => _run(_service.use),
                        ),
                    ],
                  ),
                  // Signing out waits for a state that could be read.
                  if (status.phase != LoginPhase.signedOut &&
                      status.phase != LoginPhase.unreadable)
                    NovaSection(
                      surface: Nova.sheetCell,
                      margin: const EdgeInsets.fromLTRB(16, 24, 16, 10),
                      children: [
                        NovaTile(
                          key: const ValueKey('account.detail.signout'),
                          surface: Nova.sheetCell,
                          leading: NovaIconTile(
                            LucideIcons.logOut,
                            color: Nova.red,
                          ),
                          title: t(
                            '退出 ${_service.title}',
                            'Sign out of ${_service.title}',
                          ),
                          onTap: _busy ? null : _signOut,
                        ),
                      ],
                    ),
                  if (_message != null) NovaNotice(_message!),
                ],
              ),
      ),
    );
  }
}
