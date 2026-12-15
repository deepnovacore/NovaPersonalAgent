import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'home_header.dart' show novaPageBar, novaPageBody;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../connectors/feishu/browser.dart';
import '../connectors/feishu/host.dart';
import '../sync/feishu_sync.dart';
import '../connectors/feishu/auth.dart';
import '../connectors/feishu/api.dart';
import '../agent_core/model_settings.dart';
import '../agent_core/model_client.dart';
import '../context/local_publication.dart';
import '../context/profile_agent.dart';
import 'components.dart';
import 'date_wheel.dart';
import 'disclosure.dart';
import 'local_profile_results.dart';
import 'theme.dart';
import 'profile_generation_status.dart';
import '../context/profile_generation_coordinator.dart';
import 'motion.dart';
import 'nova_menu.dart';

/// Short display copy only; detailed agent diagnostics never become progress UI.
String profileProgressLabel(String status, {String language = 'en'}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final checked = RegExp(
    r'^已核对 (\d+) / (\d+) 条消息；本轮新处理 (\d+) 条，复用 (\d+) 条',
  ).firstMatch(status);
  if (checked != null) {
    return t(
      '已核对 ${checked[1]} / ${checked[2]} 条消息（复用 ${checked[4]} 条）',
      'Verified ${checked[1]} / ${checked[2]} messages (${checked[4]} reused)',
    );
  }
  final read = RegExp(r'^已整理 (\d+) / (\d+) 条文本').firstMatch(status);
  if (read != null) {
    return t(
      '已处理 ${read[1]} / ${read[2]} 条消息',
      'Processed ${read[1]} / ${read[2]} messages',
    );
  }
  if (status.startsWith('正在读取') || status.startsWith('正在分批归纳')) {
    return t('正在阅读聊天记录…', 'Reading chat history…');
  }
  if (status.startsWith('正在核对第') || status.startsWith('正在修正引用')) {
    return t('正在核对原文…', 'Checking source messages…');
  }
  if (status.startsWith('正在独立核对')) {
    return t('正在核对近况内容…', 'Reviewing updates…');
  }
  if (status.startsWith('正在修订')) {
    return t('正在完善近况…', 'Refining updates…');
  }
  return t('正在生成近况…', 'Generating updates…');
}

class FeishuDirectPage extends StatefulWidget {
  const FeishuDirectPage({
    super.key,
    required this.host,
    required this.models,
    required this.publication,
    this.adoptTodo,
    this.profileAgent,
    this.generation,
    this.language = 'en',
    this.profilePage,
    this.syncStore,
  });

  /// The Space's Feishu switch; the app's own unless a test gives one.
  final FeishuSyncStore? syncStore;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>, String)?
  adoptTodo;
  final String language;

  /// The app's own 「关于你」 page; results open there when it is given.
  final Widget Function()? profilePage;
  final ProfileAgent? profileAgent;
  final ProfileGenerationCoordinator? generation;
  final FeishuHost host;
  final ModelSettings models;
  final LocalPublicationContext publication;
  @override
  State<FeishuDirectPage> createState() => _FeishuDirectPageState();
}

class _FeishuDirectPageState extends State<FeishuDirectPage>
    with WidgetsBindingObserver {
  final app = TextEditingController(), secret = TextEditingController();
  String brand = 'feishu';
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  String get providerLabel =>
      provider?.split('|').reversed.join('\n') ??
      t('尚未选择模型', 'No model selected');
  String? error, processingError, chatPage;
  String? provider;
  StreamSubscription<void>? _modelChanges;
  int _providerRead = 0;
  FeishuAuthorizationSession? session;
  bool _busy = false, polling = false, hasMoreChats = false;
  bool get busy => _busy || host.collection.running;

  /// Page-owned connection actions (browser registration and manual binding)
  /// must stay usable while a long sync is running; only the page's own
  /// in-flight work and an open browser session block them.
  bool get bindBusy => _busy || session != null;
  bool manualBind = false, _scopeExpanded = false;
  String? bindError;
  bool registering = false;
  List<Map<String, dynamic>> get chats => host.collection.chats;
  Timer? timer;
  late final profile =
      widget.profileAgent ??
      ProfileAgent(
        host,
        widget.publication,
        widget.models,
        onProgress: _changed,
      );
  FeishuHost get host => widget.host;
  FeishuSyncStore get sync => widget.syncStore ?? host.syncStore;
  bool _later = false;
  int? _widen;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    host.addListener(_changed);
    sync.addListener(_changed);
    profile.addListener(_changed);
    widget.generation?.addListener(_changed);
    _modelChanges = widget.models.changes.listen((_) => _loadProvider());
    _loadProvider();
    unawaited(profile.repository.open().then((_) => _changed()));
  }

  Future<void> _loadProvider() async {
    final read = ++_providerRead;
    try {
      final model = await widget.models.readForPurpose(ModelPurpose.support);
      if (mounted && read == _providerRead) {
        setState(
          () => provider = model == null
              ? null
              : '${model.endpoint}|${model.model}',
        );
      }
    } catch (_) {
      if (mounted && read == _providerRead) setState(() => provider = null);
    }
  }

  Future<void> _requireProvider(String expected) async {
    final model = await widget.models.readForPurpose(ModelPurpose.support);
    if (model == null || '${model.endpoint}|${model.model}' != expected) {
      throw StateError('provider_changed');
    }
  }

  Future<void> _showResults() async {
    final page = widget.profilePage;
    if (page != null) {
      // The same page as 「关于你」: details, forgetting with undo, export.
      await Navigator.push<void>(
        context,
        novaRoute(
          // The page brings its own title bar and back key.
          (_) => page(),
        ),
      );
      _changed();
      return;
    }
    await Navigator.push<void>(
      context,
      novaRoute(
        (routeContext) => Scaffold(
          backgroundColor: Nova.page,
          appBar: novaPageBar(
            language: widget.language,
            AppBar(title: Text(t('近况与个人信息', 'Updates and personal info'))),
          ),
          body: novaPageBody(
            ListView(
              padding: const EdgeInsets.all(20),
              children: [
                LocalProfileResults(
                  host: host,
                  publication: widget.publication,
                  repository: profile.repository,
                  generation: widget.generation,
                  kind: 'all',
                  language: widget.language,
                  adoptTodo: widget.adoptTodo,
                  revision: profile.repository.value?['revision'] as int? ?? 0,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    _changed();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      _busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _message(Object error) => switch (error) {
    ProfileRunFailure(code: 'profile_deadline') => t(
      '本轮整理已到时，已暂停。点击“继续生成”，可在资料和授权不变时接着已保存的进度整理。',
      'This processing session reached its time limit and paused. Choose Resume generation to reuse saved progress while sources and permissions are unchanged.',
    ),
    ProfileRunFailure(code: 'profile_cancelled') ||
    AgentFailure(code: 'cancelled') => t(
      '已暂停生成，消息仍保存在手机。资料和授权未变化时，可继续使用已保存的进度。',
      'Generation paused. Messages remain on this phone. Saved progress can be reused while sources and permissions are unchanged.',
    ),
    AgentFailure(code: 'model_required') ||
    StateError(message: 'model_required') => t(
      '请先在设置中选择模型，再生成近况。',
      'Choose a model in Settings before generating updates.',
    ),
    AgentFailure(code: 'source_expired') => t(
      '部分消息已超过保存期限。请重新同步消息，再生成近况。',
      'Some saved messages have expired. Sync them again before generating updates.',
    ),
    AgentFailure(code: 'model_request_failed') =>
      '模型请求失败，请检查当前模型服务与网络。消息仍保存在手机。',
    AgentFailure(code: 'tool_round_limit') => t(
      '本次未能生成完整近况，消息仍保存在手机。',
      'Could not generate complete updates. Messages remain on this phone.',
    ),
    AgentFailure(code: 'profile_budget_unavailable') => t(
      '暂时无法确认剩余额度，已暂停整理，避免重复扣费。',
      'The remaining allowance could not be checked. Updates are paused to avoid repeated charges.',
    ),
    StateError(message: 'profile_result_more_complete') => t(
      '已保留先前更完整的结果。可继续生成，补充尚未整理的消息。',
      'Your more complete results were kept. Resume generation to process the remaining messages.',
    ),
    StateError(message: 'profile_no_saved_observations') => t(
      '没有可复用的已整理内容。请先生成近况；资料、授权或模型变更后，需要重新整理。',
      'No saved observations are available. Generate updates first; changes to sources, permissions or model require processing again.',
    ),
    AgentFailure(code: 'profile_not_published') => t(
      '本次没有生成可用内容，消息仍保存在手机。',
      'No usable content was generated. Messages remain on this phone.',
    ),
    FeishuFailure(code: 'registration_expired') => '网页绑定已过期，请重新开始。',
    FeishuFailure(code: 'registration_denied') => '已取消网页绑定，没有保存应用凭据。',
    StateError(message: 'profile_context_too_large') =>
      '完整原文、纠正或模型结果超过本轮上下文容量，已停止且未截断内容。请缩小处理范围后重试。',
    StateError(message: 'source_storage_full') =>
      '本机缓存已满，读取尚未完成。已保存进度；可缩小范围或删除不需要的来源后继续。',
    FeishuFailure(code: 'missing_scopes') => '应用缺少所需读取权限，请在飞书开放平台确认权限后重新授权。',
    FeishuFailure(code: 'rate_limited') => '飞书暂时限流，请稍后继续读取。当前进度已保留。',
    FeishuFailure(code: 'reauthorization_required') => '凭据需要重新授权，已有授权不能继续使用。',
    FeishuFailure(code: 'revocation_pending') => '本机已停止访问；远端撤销尚未完成，请重试撤销。',
    FeishuFailure(code: 'unsupported_token_binding') =>
      '该应用返回的令牌绑定方式暂不支持，请保留当前状态并反馈。',
    FeishuFailure(code: 'browser_unavailable') => '系统未能打开官方授权网页，请重试打开。',
    MissingPluginException() => '授权页面组件未初始化，请重启应用后重试。',
    PlatformException(code: 'channel-error') => '授权页面组件连接失败，请重启应用后重试。',
    _ => '操作未完成，请检查应用配置、网络和权限后重试。读取进度不会提前推进。',
  };
  Future<void> _register() async {
    session = await host.auth.beginAppRegistration(brand);
    registering = true;
    await _openSession();
  }

  /// Manual binding for an app the user already created in the Feishu console.
  /// It deliberately ignores [host.collection.running]: a long sync must not
  /// keep credentials from being entered. Identity and collection state are
  /// handed back to the host through [FeishuHost.synchronizeIdentity].
  Future<void> _bindExisting() async {
    if (_busy) return;
    final appId = app.text.trim(), appSecret = secret.text.trim();
    final invalid = !appId.startsWith('cli_')
        ? t('应用 ID 需以 cli_ 开头。', 'App ID must start with cli_.')
        : appSecret.isEmpty
        ? t('请填写 App Secret。', 'Enter the App Secret.')
        : null;
    if (invalid != null) {
      setState(() {
        bindError = invalid;
        error = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      bindError = null;
      error = null;
    });
    try {
      await host.auth.bindApp(brand: brand, appId: appId, secret: appSecret);
      secret.clear();
      await host.synchronizeIdentity();
      if (mounted) {
        setState(() {
          manualBind = false;
          bindError = null;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => bindError = _message(failure));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openSession() async {
    if (!mounted) return;
    timer?.cancel();
    timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    await openFeishuBrowser(session!.verificationUri);
  }

  Future<void> _authorize() async {
    registering = false;
    session = await host.auth.beginAuthorization();
    await host.synchronizeIdentity();
    await _openSession();
  }

  Future<void> _poll() async {
    if (polling ||
        session == null ||
        !mounted ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    polling = true;
    try {
      if (await (registering
          ? host.auth.pollAppRegistration()
          : host.auth.pollAuthorization())) {
        timer?.cancel();
        await host.synchronizeIdentity();
        if (mounted) {
          setState(() {
            session = null;
            registering = false;
            error = null;
          });
        }
      }
    } catch (e) {
      if (e is FeishuFailure &&
          const {
            'network_timeout',
            'network_tls_failed',
            'network_unreachable',
            'http_transport_failed',
            'network_or_response_error',
          }.contains(e.code)) {
        if (mounted) setState(() => error = '连接暂时中断，正在重试核验；授权会话未过期时无需重新开始。');
        return;
      }
      timer?.cancel();
      if (mounted) {
        setState(() {
          session = null;
          error = _message(e);
        });
      }
    } finally {
      polling = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_poll());
  }

  Future<void> _listChats() async {
    final page = await host.ingest.chats(pageToken: chatPage);
    if (page['items'] is! List) throw const FeishuFailure('invalid_page');
    for (final value in page['items'] as List) {
      if (value is Map &&
          value['chat_id'] is String &&
          !chats.any((c) => c['chat_id'] == value['chat_id'])) {
        chats.add(Map<String, dynamic>.from(value));
      }
    }
    // Reads name the chats the user picks here, after a restart too.
    await host.sources.rememberChatNames(
      (page['items'] as List).whereType<Map>(),
    );
    hasMoreChats = page['has_more'] == true;
    chatPage = hasMoreChats ? page['page_token'] as String? : null;
  }

  Future<void> _select(String id) async {
    final date = await showNovaDateWheel(
      context,
      mode: CupertinoDatePickerMode.date,
      language: widget.language,
      initial: host.ingest.historyFrom().toLocal(),
      minimum: DateTime(1970),
      maximum: DateTime.now(),
    );
    if (date != null) await host.sources.select(id, date, updateRange: true);
  }

  // A sync runs on its own: the page does not hold its busy flag for the
  // whole sync (binding and pause-then-generate stay usable), and the
  // collection keeps its own error.
  Future<void> _read(String id) async =>
      unawaited(host.collection.start(chat: id));

  Future<void> _readScope() async {
    await _grantOnSync();
    unawaited(host.collection.start());
  }

  /// Generation in progress, on this page or through the coordinator: no
  /// sync may start meanwhile, since it would write what generation reads.
  bool get _generating =>
      profile.busy || widget.generation?.working == true || _pausing;

  /// Connecting Feishu and tapping 「同步消息」 is the consent: the synced
  /// text may go to the chosen model for updates and personal info. No sheet.
  Future<void> _processing() async {
    await _loadProvider();
    if (!mounted || provider == null) throw StateError('model_required');
    final selectedProvider = provider!;
    await _requireProvider(selectedProvider);
    // Generating here is choosing to organize: the Space's switch says so too.
    if (!sync.policy.organize) await sync.change(organize: true);
    await host.sources.grantProcessing(selectedProvider, 'profile', true);
  }

  /// Grants on sync when a model is already chosen and the user chose
  /// 「开始整理」 (board feishu-scope-1213: reading alone is no consent);
  /// without one the sync still runs and generation grants later.
  Future<void> _grantOnSync() async {
    if (processingAllowed || !sync.policy.organize) return;
    try {
      await _processing();
    } on StateError catch (error) {
      // No model yet, or no chats yet to grant on: generation grants later.
      if (error.message != 'model_required' &&
          error.message != 'invalid_processing_grant') {
        rethrow;
      }
    }
  }

  Future<void> _organize({bool savedObservationsOnly = false}) async {
    if (busy) return;
    if (widget.generation != null && !savedObservationsOnly) {
      if (!processingAllowed) await _processing();
      if (processingAllowed) await widget.generation!.retry();
      return;
    }
    setState(() {
      _busy = true;
      error = null;
      processingError = null;
    });
    try {
      if (!processingAllowed) await _processing();
      if (processingAllowed) {
        profile.requestCompaction();
        await profile.run(savedObservationsOnly: savedObservationsOnly);
      }
    } catch (failure) {
      if (mounted) setState(() => processingError = _message(failure));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Asks on the one action sheet; [title] stays for callers' wording, the
  /// sheet shows what happens ([body]) and names the action.
  Future<bool> _confirm(String title, String body, String action) async =>
      await showNovaActions(
        context,
        language: widget.language,
        title: body,
        actions: [(value: 'go', label: action, destructive: true)],
      ) ==
      'go';

  Future<void> _removeChat(String id) async {
    if (!await _confirm(
      t('停止同步并删除消息？', 'Stop syncing and delete messages?'),
      t(
        '这个聊天已同步到手机的消息会删除。所有聊天都会停止用于生成近况，再次生成时需要重新同意。飞书里的消息不受影响。',
        'Messages synced from this chat will be deleted from this phone. All chats stop being used for updates until you consent again. Messages in Feishu are not affected.',
      ),
      t('停止并删除', 'Stop and delete'),
    )) {
      return;
    }
    await _run(() => host.sources.remove(id));
  }

  void _closeSession() {
    timer?.cancel();
    session = null;
    chats.clear();
    chatPage = null;
    _chatSearch.clear();
    _chatQuery = '';
  }

  Future<void> _disconnect() async {
    if (!await _confirm(
      t('断开飞书？', 'Disconnect Feishu?'),
      t(
        '会撤销飞书授权，并删除同步到这台手机的消息，以及由它们生成的近况与个人信息。飞书里的消息不受影响，之后可以重新授权。',
        'This revokes Feishu access and deletes the messages synced to this phone, with the updates and personal info generated from them. Messages in Feishu are not affected, and you can authorize again later.',
      ),
      t('断开并删除', 'Disconnect and delete'),
    )) {
      return;
    }
    await _run(() async {
      _closeSession();
      await host.disconnect(revoke: true);
    });
  }

  Future<void> _forgetApp() async {
    if (!await _confirm(
      t('改用其他飞书应用？', 'Use another Feishu app?'),
      t(
        '会移除这台手机上保存的应用凭据。要再用现在这个应用，需要重新绑定。',
        'This removes the app credentials saved on this phone. To use the current app again you will need to bind it again.',
      ),
      t('移除', 'Remove'),
    )) {
      return;
    }
    await _run(() async {
      _closeSession();
      await host.auth.forgetApp();
      await host.synchronizeIdentity();
    });
  }

  bool get processingAllowed {
    if (provider == null) return false;
    try {
      host.sources.validateProcessing(
        provider!,
        'profile',
        host.sources.processingRevision,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Widget _card({
    required IconData icon,
    required String title,
    String? subtitle,
    required List<Widget> children,
  }) => NovaSection(
    margin: const EdgeInsets.only(bottom: 16),
    children: [
      Semantics(
        header: true,
        child: NovaTile(
          leading: NovaIconTile(icon),
          title: title,
          subtitle: subtitle == null ? null : Text(subtitle),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ],
  );

  /// The connected account at the top: whose Feishu it is and whether access
  /// is granted, with the one next step when it is not.
  Widget _connectedHeader() {
    final authorized = host.auth.authorized;
    final name = (host.auth.identity?['name'] as String?)?.trim();
    final pending = host.auth.revocationPending;
    return Container(
      key: const ValueKey('feishu.header'),
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: novaSurface(
        context,
        level: NovaLevel.resting,
        radius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AppIconTile.asset('assets/connectors/feishu.png', size: 46),
              const SizedBox(width: 14),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        authorized
                            ? t('已连接飞书', 'Connected to Feishu')
                            : t('应用已绑定', 'App connected'),
                        style: TextStyle(color: Nova.secondary, fontSize: 13),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        authorized
                            ? (name?.isNotEmpty == true
                                  ? name!
                                  : t('授权已完成', 'Authorization complete'))
                            : t('需要前往飞书授权', 'Authorization required in Feishu'),
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                      // Under the name, so a long one or large text never
                      // squeezes it off the row.
                      const SizedBox(height: 6),
                      NovaStatusChip(
                        pending
                            ? t('待撤销授权', 'Revocation pending')
                            : authorized
                            ? t('已授权', 'Authorized')
                            : t('待授权', 'Authorization needed'),
                        tone: authorized && !pending
                            ? NovaTone.success
                            : NovaTone.warning,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (!authorized && !pending) ...[
            const SizedBox(height: 14),
            FilledButton(
              onPressed: busy ? null : () => _run(_authorize),
              child: Text(t('前往飞书授权', 'Authorize in Feishu')),
            ),
          ],
          if (pending) ...[
            const SizedBox(height: 14),
            FilledButton(
              onPressed: busy ? null : () => _run(host.auth.retryRevocation),
              child: Text(t('重试撤销授权', 'Retry revoking access')),
            ),
          ],
        ],
      ),
    );
  }

  static String _grouped(num value) => value
      .toInt()
      .toString()
      .replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

  Widget _stat(int value, String unit) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      NovaCount(
        value,
        format: _grouped,
        style: TextStyle(
          color: Nova.text,
          fontSize: 26,
          fontWeight: FontWeight.w600,
          height: 1.15,
        ),
      ),
      const SizedBox(height: 2),
      Text(unit, style: TextStyle(color: Nova.secondary, fontSize: 13)),
    ],
  );

  /// 「开始整理」: the Space may organize, and this phone's model too once
  /// one is chosen.
  Future<void> _startOrganizing() async {
    await sync.change(organize: true);
    if (mounted) await _grantOnSync();
  }

  /// Board feishu-scope-1213: the Space's Feishu switch, the window read on
  /// turning it on, and what organizing costs before 「开始整理」. The same
  /// switch as the computer's; whichever device reads writes the estimate.
  Widget _syncCard(int saved) {
    final p = sync.policy;
    final estimate = p.enabled && !p.organize ? sync.estimate : null;
    final daily = sync.estimate;
    String days(int d) => d == 0 ? t('全部', 'All') : t('$d 天', '$d days');
    Future<void> turn(bool on) async {
      await sync.change(enabled: on);
      if (on && host.collection.pullsHere()) {
        _run(_readScope);
      } else if (!on && host.collection.running) {
        host.collection.pause();
      }
    }

    void choose(int next) {
      final wider = next == 0
          ? p.historyDays != 0
          : p.historyDays != 0 && next > p.historyDays;
      if (p.organize && wider) {
        setState(() => _widen = next);
        return;
      }
      unawaited(sync.change(historyDays: next));
    }

    final extra = _widen == 30 && p.historyDays == 14 && daily != null
        ? yuanRange(
            daily.dailyLow == null ? null : daily.dailyLow! * 16,
            daily.dailyHigh == null ? null : daily.dailyHigh! * 16,
          )
        : null;
    final small = TextStyle(color: Nova.tertiary, fontSize: 12, height: 1.45);
    return NovaSection(
      key: const ValueKey('feishu.sync'),
      margin: const EdgeInsets.only(bottom: 16),
      children: [
        NovaSwitchRow(
          title: t('飞书同步', 'Feishu sync'),
          subtitle: t(
            '读取飞书会话，用于时间线、画像与建议',
            'Reads Feishu chats for the timeline, profile and suggestions',
          ),
          value: p.enabled,
          onChanged: _busy ? null : (on) => unawaited(turn(on)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!p.enabled)
                Text(
                  t(
                    '开启后先读取最近 14 天消息，整理前会显示预计花费。',
                    'Turning it on reads the last 14 days first. The estimated cost is shown before organizing.',
                  ),
                  style: small,
                )
              else ...[
                Text(t('回补范围', 'History'), style: small),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: CupertinoSlidingSegmentedControl<int>(
                    key: const ValueKey('feishu.sync.history'),
                    groupValue: _widen ?? p.historyDays,
                    thumbColor: Nova.sheetCell,
                    backgroundColor: Nova.inset,
                    onValueChanged: (v) {
                      if (v != null) choose(v);
                    },
                    children: {
                      for (final d in const [14, 30, 0]) d: Text(days(d)),
                    },
                  ),
                ),
                if (_widen case final w?) ...[
                  const SizedBox(height: 10),
                  Text(
                    t(
                      '更早的消息读取后会直接整理。',
                      'Older messages are organized as soon as they are read.',
                    ),
                    style: small,
                  ),
                  if (extra != null) Text(t('预计约 $extra', 'Estimated $extra')),
                  Row(
                    children: [
                      TextButton(
                        onPressed: () async {
                          await sync.change(historyDays: w);
                          if (mounted) setState(() => _widen = null);
                        },
                        child: Text(t('读取并整理', 'Read and organize')),
                      ),
                      TextButton(
                        onPressed: () => setState(() => _widen = null),
                        child: Text(t('取消', 'Cancel')),
                      ),
                    ],
                  ),
                ],
                // This phone reads alone (no computer prices it): what was
                // read, and the one step, priced at the chosen model.
                if (estimate == null && !p.organize && saved > 0) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          t(
                            '已读取 $saved 条消息，尚未整理。整理按所选模型计费。',
                            '$saved messages read, not organized yet. Organizing is charged at the selected model\'s price.',
                          ),
                          style: small,
                        ),
                      ),
                      TextButton(
                        onPressed: host.collection.running
                            ? null
                            : () => unawaited(_startOrganizing()),
                        child: Text(t('开始整理', 'Start organizing')),
                      ),
                    ],
                  ),
                ],
                if (estimate != null) ...[
                  const SizedBox(height: 12),
                  if (_later)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            t(
                              '已读取 ${estimate.messages} 条消息，尚未整理。',
                              '${estimate.messages} messages read, not organized yet.',
                            ),
                            style: small,
                          ),
                        ),
                        TextButton(
                          onPressed: estimate.reading || host.collection.running
                              ? null
                              : () => unawaited(_startOrganizing()),
                          child: Text(t('开始整理', 'Start organizing')),
                        ),
                      ],
                    )
                  else
                    Container(
                      key: const ValueKey('feishu.sync.estimate'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Nova.wash.withValues(alpha: Nova.dark ? .5 : .6),
                        borderRadius: BorderRadius.circular(NovaRadius.panel),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            t(
                              '已读取 ${estimate.messages} 条 · ${estimate.chats} 个会话',
                              '${estimate.messages} messages · ${estimate.chats} chats',
                            ),
                            style: small,
                          ),
                          Text(
                            switch (yuanRange(estimate.low, estimate.high)) {
                              final r? => t(
                                '整理预计约 $r',
                                'Organizing is estimated at $r',
                              ),
                              null => t(
                                '约 ${estimate.messages} 条消息待整理，按所选模型计费',
                                'About ${estimate.messages} messages to organize, charged at the selected model\'s price',
                              ),
                            },
                            style: TextStyle(
                              color: Nova.text,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              height: 1.3,
                            ),
                          ),
                          if (yuanRange(estimate.dailyLow, estimate.dailyHigh)
                              case final r?)
                            Text(
                              t(
                                '之后每天约 $r · 按电脑上的模型计价',
                                'Then about $r per day · priced for the computer\'s model',
                              ),
                              style: small,
                            ),
                          const SizedBox(height: 8),
                          if (estimate.reading)
                            Text(
                              t(
                                '电脑仍在读取，读完后可开始整理。',
                                'The computer is still reading; organizing can start once it finishes.',
                              ),
                              style: small,
                            ),
                          FilledButton(
                            onPressed:
                                estimate.reading || host.collection.running
                                ? null
                                : () => unawaited(_startOrganizing()),
                            child: Text(t('开始整理', 'Start organizing')),
                          ),
                          TextButton(
                            onPressed: () => setState(() => _later = true),
                            child: Text(t('暂不整理', 'Not now')),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// 聊天记录: what is on this phone, the sync while it runs, and the one
  /// action (sync or pause).
  Widget _historyCard(
    ({Map<String, int> byStatus, Map<String, int> byChat}) counts,
  ) {
    final saved = counts.byStatus['available'] ?? 0;
    final chatCount = host.sources.sources.length;
    final running = host.collection.running;
    return _card(
      icon: LucideIcons.history,
      title: t('聊天记录', 'Chat history'),
      children: [
        Semantics(
          container: true,
          label: t(
            '已保存 $saved 条消息 · $chatCount 个对话',
            '$saved messages saved · $chatCount chats',
          ),
          child: ExcludeSemantics(
            child: Wrap(
              spacing: 32,
              runSpacing: 12,
              children: [
                _stat(saved, t('条消息已保存', 'messages saved')),
                _stat(chatCount, t('个对话', 'chats')),
              ],
            ),
          ),
        ),
        NovaSwitcher(
          sized: true,
          alignment: Alignment.topCenter,
          child: running
              ? Padding(
                  key: const ValueKey('feishu.sync.running'),
                  padding: const EdgeInsets.only(top: 14),
                  child: _syncProgress(),
                )
              : const SizedBox(
                  key: ValueKey('feishu.sync.idle'),
                  width: double.infinity,
                ),
        ),
        if (host.collection.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              liveRegion: true,
              child: NovaNotice(_message(host.collection.error!)),
            ),
          ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: running
                ? host.collection.pause
                : _busy || _generating
                ? null
                : () => _run(_readScope),
            icon: Icon(
              running ? LucideIcons.pause : LucideIcons.refreshCw,
              size: 16,
            ),
            label: Text(
              running ? t('暂停同步', 'Pause sync') : t('同步消息', 'Sync messages'),
            ),
          ),
        ),
      ],
    );
  }

  /// The running sync: what it is doing, and how many chats of this round
  /// are done. The bar appears only once the round's size is known, so it
  /// never shows a made-up percentage.
  Widget _syncProgress() {
    final c = host.collection;
    // A new round keeps the last round's total until its own queue is built;
    // only trust it once this round has saved something.
    final known =
        !c.discovering && c.total > 0 && (c.completed > 0 || c.pages > 0);
    final fraction = known ? (c.completed / c.total).clamp(0.0, 1.0) : 0.0;
    final phase = c.discovering
        ? t('正在查找可访问的对话…', 'Finding chats you can access…')
        : !known
        ? t('正在准备同步…', 'Getting ready to sync…')
        : c.pausedBySystem
        ? t('回到前台后继续同步', 'Continues when the app is in front')
        : t('正在读取聊天记录', 'Reading chat history');
    final small = TextStyle(color: Nova.tertiary, fontSize: 12, height: 1.4);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: Nova.wash.withValues(alpha: Nova.dark ? .5 : .6),
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _running(
            phase,
            id: 'sync',
            trailing: known
                ? Text(
                    t(
                      '${c.completed} / ${c.total} 个对话',
                      '${c.completed} / ${c.total} chats',
                    ),
                    style: TextStyle(
                      color: Nova.accentInk,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  )
                : null,
          ),
          if (known) ...[
            const SizedBox(height: 10),
            ExcludeSemantics(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: SizedBox(
                  height: 6,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: ColoredBox(
                          color: Nova.accent.withValues(alpha: .15),
                        ),
                      ),
                      TweenAnimationBuilder<double>(
                        tween: Tween(end: fraction),
                        duration: NovaMotion.of(context).reduced
                            ? Duration.zero
                            : NovaMotion.page,
                        curve: NovaMotion.standard,
                        builder: (context, value, _) => FractionallySizedBox(
                          key: const ValueKey('feishu.sync.bar'),
                          widthFactor: value,
                          heightFactor: 1,
                          child: ColoredBox(color: Nova.accent),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            [
              t('正在同步，可继续使用其他页面。', 'Syncing. You can use other pages.'),
              if (c.pages > 0)
                t('本次已存 ${c.pages} 页', '${c.pages} pages saved this round'),
              if (c.failures > 0)
                t('${c.failures} 个对话读取失败', '${c.failures} chats failed'),
            ].join(t('', ' ')),
            style: small,
          ),
        ],
      ),
    );
  }

  /// While messages sync, updates can still be generated from what is
  /// already here once the sync is paused; say so, and offer to do both.
  Widget _syncingHint(
    ({Map<String, int> byStatus, Map<String, int> byChat}) counts,
  ) {
    final saved = counts.byStatus['available'] ?? 0;
    final canGenerate = widget.publication.canPublish && saved > 0;
    return Container(
      key: const ValueKey('feishu.syncing-hint'),
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      decoration: BoxDecoration(
        color: Nova.inset,
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            canGenerate
                ? t(
                    '消息还在同步。不想等的话，可以先暂停同步，用已同步的 ${_grouped(saved)} 条消息生成近况；之后继续同步，新消息会在下次更新时补上。',
                    'Messages are still syncing. To see updates now, pause the sync and generate from the ${_grouped(saved)} messages already here; new messages are added on the next refresh.',
                  )
                : t(
                    '消息还在同步。暂停同步后，就能用已同步的部分生成近况。',
                    'Messages are still syncing. Pause the sync to generate updates from what is already here.',
                  ),
            style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.5),
          ),
          if (canGenerate)
            TextButton.icon(
              key: const ValueKey('feishu.pause-and-generate'),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: _busy || _pausing ? null : _pauseAndGenerate,
              icon: const Icon(LucideIcons.sparkles, size: 16),
              label: Text(
                _pausing
                    ? t('正在暂停同步…', 'Pausing sync…')
                    : t('暂停同步，先生成', 'Pause sync and generate'),
              ),
            ),
        ],
      ),
    );
  }

  /// Pauses the sync, waits for its current page to settle, then generates
  /// from what has been saved. Generation never runs alongside a sync: the
  /// sync may still be writing the messages it would read.
  /// True from the tap until the sync has stopped and generation started.
  bool _pausing = false;

  Future<void> _pauseAndGenerate() async {
    if (_pausing) return;
    final collection = host.collection;
    setState(() {
      _pausing = true;
      error = null;
      processingError = null;
    });
    try {
      // No model, no generation: leave the sync running and say why.
      await _loadProvider();
      if (provider == null) throw StateError('model_required');
      collection.pause();
      if (collection.running) {
        final settled = Completer<void>();
        void check() {
          if (!collection.running && !settled.isCompleted) settled.complete();
        }

        collection.addListener(check);
        try {
          await settled.future.timeout(const Duration(seconds: 30));
        } on TimeoutException {
          // Reported below; the sync stays paused.
        } finally {
          collection.removeListener(check);
        }
      }
      if (!mounted) return;
      if (collection.running) {
        setState(
          () => processingError = t(
            '同步还在收尾，稍后再点一次生成。',
            'The sync is still finishing a page. Try generating again shortly.',
          ),
        );
        return;
      }
      await _organize();
    } catch (failure) {
      // The coordinator path of _organize reports nothing itself.
      if (mounted) setState(() => processingError = _message(failure));
    } finally {
      if (mounted) setState(() => _pausing = false);
    }
  }

  /// A folded group: an icon well, a title and its state, opening in place
  /// without Material's divider lines.
  Widget _fold({
    required IconData icon,
    required String title,
    String? subtitle,
    bool initiallyExpanded = false,
    ValueChanged<bool>? onExpansionChanged,
    EdgeInsetsGeometry childrenPadding = const EdgeInsets.fromLTRB(
      16,
      0,
      16,
      16,
    ),
    required List<Widget> children,
  }) => NovaSection(
    margin: const EdgeInsets.only(bottom: 12),
    children: [
      Material(
        type: MaterialType.transparency,
        child: NovaDisclosure(
          leading: NovaIconTile(icon),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          childrenPadding: childrenPadding,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          chevronColor: Nova.tertiary,
          title: Text(
            title,
            style: TextStyle(
              color: Nova.text,
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
          subtitle: subtitle == null
              ? null
              : Text(
                  subtitle,
                  style: TextStyle(color: Nova.secondary, fontSize: 13),
                ),
          initiallyExpanded: initiallyExpanded,
          onExpansionChanged: onExpansionChanged,
          children: children,
        ),
      ),
    ],
  );

  final _chatSearch = TextEditingController();
  String _chatQuery = '';

  String _chatName(String id) {
    final name =
        (chats.where((c) => c['chat_id'] == id).firstOrNull?['name'] as String?)
            ?.trim();
    return name == null || name.isEmpty ? id : name;
  }

  /// 同步范围, open: everything or a choice of chats, the chats to choose
  /// from (searchable once there are many), then each synced chat with its
  /// progress and controls.
  List<Widget> _scope(
    ({Map<String, int> byStatus, Map<String, int> byChat}) counts,
  ) {
    final query = _chatQuery.trim().toLowerCase();
    final shown = query.isEmpty
        ? chats
        : [
            for (final chat in chats)
              if (((chat['name'] as String?) ?? chat['chat_id'] as String)
                  .toLowerCase()
                  .contains(query))
                chat,
          ];
    final note = TextStyle(color: Nova.secondary, fontSize: 13, height: 1.5);
    return [
      NovaSwitchRow(
        title: t('全部可访问的聊天', 'All accessible chats'),
        surface: Colors.transparent,
        value: host.sources.allAccessible,
        onChanged: busy
            ? null
            : (value) => _run(() => host.sources.setAllAccessible(value)),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
        child: Text(
          '读取全部可访问的文本历史。原文自本次成功读取起在手机保留 30 天；消息的原始日期不会改变。暂停或移除的对话不会自动恢复。达到本机容量上限会停止并保留续传进度，不代表全量读取完成。',
          style: note,
        ),
      ),
      if (chats.length > 6)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: CupertinoSearchTextField(
            key: const ValueKey('feishu.chat-search'),
            controller: _chatSearch,
            placeholder: t('搜索聊天', 'Search chats'),
            onChanged: (value) => setState(() => _chatQuery = value),
          ),
        ),
      for (final chat in shown) _chatRow(chat),
      if (query.isNotEmpty && shown.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(
            t('没有名字含「$_chatQuery」的聊天', 'No chats match “$_chatQuery”'),
            style: note,
          ),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        child: OutlinedButton.icon(
          onPressed: busy ? null : () => _run(_listChats),
          icon: Icon(
            chats.isEmpty
                ? LucideIcons.messagesSquare
                : LucideIcons.chevronDown,
            size: 16,
          ),
          label: Text(hasMoreChats ? '加载更多聊天' : '查看可访问聊天'),
        ),
      ),
      for (final id in host.sources.sources) _sourceTile(id, counts),
    ];
  }

  /// One synced chat: what is cached, how far reading got, and its controls.
  Widget _sourceTile(
    String id,
    ({Map<String, int> byStatus, Map<String, int> byChat}) counts,
  ) {
    final checkpoint = host.sources.checkpoint(id);
    final paused = checkpoint['paused'] == true;
    final small = TextStyle(color: Nova.tertiary, fontSize: 12, height: 1.45);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      decoration: BoxDecoration(
        color: Nova.inset,
        borderRadius: BorderRadius.circular(NovaRadius.panel),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _chatName(id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (paused)
                NovaStatusChip(t('已暂停', 'Paused'), tone: NovaTone.warning),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${counts.byChat[id] ?? 0} 条缓存 · ${checkpoint['read_through'] == null ? '尚未完成首次读取' : '已读取至 ${checkpoint['read_through']}'}',
            style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.45),
          ),
          if (checkpoint['history_refresh_pending'] == true)
            Text('部分缓存已过期，当前分页完成后再次读取可刷新历史。', style: small),
          if (checkpoint['page_token'] != null)
            Text('历史读取尚未完成，可继续下一页', style: small),
          Wrap(
            spacing: 4,
            children: [
              TextButton(
                onPressed: busy || paused || _generating
                    ? null
                    : () => _run(() => _read(id)),
                child: const Text('继续读取选定范围'),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => _run(() => host.sources.pause(id, !paused)),
                child: Text(
                  paused ? t('继续同步', 'Resume sync') : t('暂停同步', 'Pause sync'),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: Nova.red),
                onPressed: busy ? null : () => _removeChat(id),
                child: Text(t('停止同步并删除', 'Stop syncing and delete')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// A chat to pick: its avatar (or a group/person mark), name, and a clear
  /// check once it is synced.
  Widget _chatRow(Map<String, dynamic> chat) {
    final id = chat['chat_id'] as String;
    final name = (chat['name'] as String?)?.trim();
    final label = name == null || name.isEmpty ? id : name;
    final selected = host.sources.sources.contains(id);
    final avatar =
        chat['avatar'] is String &&
            (chat['avatar'] as String).startsWith('https://')
        ? chat['avatar'] as String
        : null;
    final group = chat['chat_mode'] != 'p2p';
    Widget fallback() => ColoredBox(
      color: Nova.accent.withValues(alpha: .12),
      child: Icon(
        group ? LucideIcons.usersRound : LucideIcons.userRound,
        size: 18,
        color: Nova.accentInk,
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        key: ValueKey('feishu.chat.$id'),
        borderRadius: BorderRadius.circular(NovaRadius.panel),
        onTap: busy ? null : () => _run(() => _select(id)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox.square(
                  dimension: 36,
                  child: avatar == null
                      ? fallback()
                      : Image.network(
                          avatar,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => fallback(),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Nova.text, fontSize: 15),
                    ),
                    if (selected || chat['external'] == true)
                      Text(
                        [
                          if (selected)
                            host.sources.checkpoint(id)['paused'] == true
                                ? t('已暂停', 'Paused')
                                : t('已选', 'Selected'),
                          if (chat['external'] == true) t('外部群', 'External'),
                        ].join(' · '),
                        style: TextStyle(color: Nova.tertiary, fontSize: 12),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              NovaSwitcher.icon(
                child: selected
                    ? Container(
                        key: const ValueKey('on'),
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: Nova.accent,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          LucideIcons.check,
                          size: 15,
                          color: Nova.onAccent,
                        ),
                      )
                    : Container(
                        key: const ValueKey('off'),
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: Nova.separator, width: 1.5),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _running(String label, {required String id, Widget? trailing}) =>
      Semantics(
        liveRegion: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3, right: 10),
              child: ExcludeSemantics(
                child: SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(
                    key: ValueKey('feishu.$id.spinner'),
                    strokeWidth: 2,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Text(
                label,
                style: TextStyle(color: Nova.secondary, height: 1.5),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing],
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final counts = host.ready
        ? host.sources.messageCounts
        : (byStatus: const <String, int>{}, byChat: const <String, int>{});
    final skipped = host.sources.skippedSummaryFor(counts.byStatus);
    // NovaPage paints an opaque ground, so the translucent shell never shows
    // through mid-transition.
    return NovaPage(
      title: t('飞书', 'Feishu'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (!host.auth.configured) ...[
            Text(
              t(
                '连接飞书，查看聊天中的近况。',
                'Connect Feishu to see updates from your chats.',
              ),
            ),
            const SizedBox(height: 16),
            NovaSection(
              margin: const EdgeInsets.only(bottom: 12),
              header: t('连接应用', 'CONNECT AN APP'),
              children: [
                NovaTile(
                  leading: const NovaIconTile(LucideIcons.plus),
                  title: t('通过飞书网页绑定', 'Connect in Feishu'),
                  subtitle: Text(
                    t(
                      '在飞书网页创建新应用，或直接选择已有应用；无需复制密钥。',
                      'Create a new app or choose an existing one in Feishu; no keys to copy.',
                    ),
                  ),
                  trailing: const CupertinoListTileChevron(),
                  onTap: busy || session != null ? null : () => _run(_register),
                ),
                NovaTile(
                  leading: const NovaIconTile(LucideIcons.link),
                  title: t('手动绑定已有应用', 'Connect an existing app manually'),
                  subtitle: Text(
                    t(
                      '已有 App ID 和 App Secret 时使用。',
                      'Use this when you already have an App ID and App Secret.',
                    ),
                  ),
                  trailing: const CupertinoListTileChevron(),
                  onTap: bindBusy
                      ? null
                      : () => setState(() {
                          manualBind = !manualBind;
                          bindError = null;
                        }),
                ),
              ],
            ),
            if (manualBind) ...[
              Text(
                t(
                  '在飞书开放平台的应用详情中，找到「凭证与基础信息」。',
                  'Find these under Credentials & Basic Info in the Feishu Open Platform app details.',
                ),
                style: TextStyle(color: Nova.secondary, fontSize: 13),
              ),
              const SizedBox(height: 12),
              NovaMenuField<String>(
                value: brand,
                keyPrefix: 'feishu.brand',
                decoration: InputDecoration(labelText: t('应用品牌', 'App brand')),
                items: const [
                  NovaMenuItem(value: 'feishu', title: '飞书'),
                  NovaMenuItem(value: 'lark', title: 'Lark'),
                ],
                onChanged: bindBusy
                    ? null
                    : (value) => setState(() => brand = value),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: app,
                autocorrect: false,
                enabled: !bindBusy,
                decoration: const InputDecoration(labelText: 'App ID'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: secret,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enabled: !bindBusy,
                decoration: const InputDecoration(labelText: 'App Secret'),
              ),
              if (bindError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    bindError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: bindBusy ? null : _bindExisting,
                child: Text(t('绑定应用', 'Connect app')),
              ),
              const SizedBox(height: 4),
            ],
          ] else
            _connectedHeader(),
          if (session != null)
            _card(
              icon: LucideIcons.clock,
              title: registering
                  ? t('等待应用绑定', 'Waiting for app connection')
                  : t('等待飞书授权', 'Waiting for authorization'),
              subtitle: t(
                '请在飞书网页完成${registering ? '应用绑定' : '授权'}，然后返回 NearSide。',
                'Finish ${registering ? 'connecting the app' : 'authorization'} in Feishu, then return to NearSide.',
              ),
              children: [
                TextButton(
                  onPressed: () => _run(_openSession),
                  child: Text(t('重新打开飞书网页', 'Reopen Feishu')),
                ),
                if (registering)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => _run(() async {
                            timer?.cancel();
                            await host.auth.cancelAppRegistration();
                            session = null;
                            registering = false;
                          }),
                    child: Text(t('取消绑定', 'Cancel connection')),
                  ),
              ],
            ),
          if (host.ready) ...[
            _syncCard(counts.byStatus['available'] ?? 0),
            if (sync.policy.enabled) _historyCard(counts),
            if (host.sources.sources.isNotEmpty) ...[
              _card(
                icon: LucideIcons.sparkles,
                title: t('近况与个人信息', 'Updates and personal info'),
                subtitle: t(
                  '根据已同步的聊天生成，可查看原文。',
                  'Generated from synced chats, with source messages available.',
                ),
                children: [
                  if (widget.generation == null && !profile.busy)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: NovaStatusChip(
                        processingError != null
                            ? t('待重试', 'Retry needed')
                            : profile.repository.value != null
                            ? t('已有近况', 'Updates available')
                            : host.collection.running
                            ? t('同步中', 'Syncing')
                            : t('待生成', 'Ready to generate'),
                        tone: processingError != null
                            ? NovaTone.warning
                            : profile.repository.value != null
                            ? NovaTone.success
                            : NovaTone.neutral,
                      ),
                    ),
                  if (widget.generation != null)
                    ProfileGenerationStatus(
                      generation: widget.generation!,
                      language: widget.language,
                      empty: profile.repository.value == null,
                      compact: true,
                    )
                  else if (profile.busy) ...[
                    _running(
                      profileProgressLabel(
                        profile.status,
                        language: widget.language,
                      ),
                      id: 'generation',
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: profile.cancel,
                        child: Text(t('取消生成', 'Cancel')),
                      ),
                    ),
                  ],
                  if (processingError != null && !profile.busy)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Semantics(
                        liveRegion: true,
                        child: NovaNotice(processingError!),
                      ),
                    ),
                  if (host.collection.running && !profile.busy)
                    _syncingHint(counts),
                  if (profile.repository.value != null) ...[
                    FilledButton(
                      onPressed: _showResults,
                      child: Text(t('查看近况', 'View updates')),
                    ),
                    if (widget.generation == null &&
                        widget.publication.canPublish &&
                        !profile.busy)
                      OutlinedButton(
                        onPressed: busy ? null : _organize,
                        child: Text(
                          processingError == null
                              ? t('更新近况', 'Refresh updates')
                              : t('继续生成', 'Resume generation'),
                        ),
                      ),
                  ] else ...[
                    if (widget.generation == null &&
                        widget.publication.canPublish &&
                        !profile.busy)
                      FilledButton(
                        onPressed: busy ? null : _organize,
                        child: Text(
                          processingError == null
                              ? t('生成近况', 'Generate updates')
                              : t('继续生成', 'Resume generation'),
                        ),
                      ),
                    TextButton(
                      onPressed: _showResults,
                      child: Text(t('个人信息', 'Personal info')),
                    ),
                  ],
                  if (widget.generation == null &&
                      widget.publication.canPublish &&
                      !profile.busy) ...[
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => _organize(savedObservationsOnly: true),
                      child: Text(
                        t('先生成已整理部分', 'Generate from saved progress'),
                      ),
                    ),
                    Text(
                      t(
                        '先查看已整理的内容，剩余记录稍后继续。',
                        'See verified results now; process the remaining messages later.',
                      ),
                      style: TextStyle(color: Nova.secondary, fontSize: 12),
                    ),
                  ],
                  if (!widget.publication.canPublish)
                    Text(
                      t(
                        '此空间的个人信息由电脑更新；已同步的消息保留在这台设备。',
                        'This Space uses its Host to update personal info. Synced messages stay on this device.',
                      ),
                    ),
                ],
              ),
            ],
            _fold(
              icon: LucideIcons.info,
              title: t('同步详情', 'Sync details'),
              children: [
                Text(
                  host.collection.status,
                  style: TextStyle(
                    color: Nova.secondary,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
                if (skipped.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    t(
                      '以下消息仅保留基本信息，不会发送给模型：$skipped',
                      'Only metadata is retained for these messages; they are not sent to the model: $skipped',
                    ),
                    style: TextStyle(
                      color: Nova.tertiary,
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                ],
              ],
            ),
            _fold(
              icon: LucideIcons.listFilter,
              title: t('同步范围', 'Sync scope'),
              subtitle: host.sources.allAccessible
                  ? t('全部可访问的聊天记录', 'All accessible chat history')
                  : t('已选聊天', 'Selected chats'),
              initiallyExpanded: _scopeExpanded,
              onExpansionChanged: (value) =>
                  setState(() => _scopeExpanded = value),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              children: _scopeExpanded ? _scope(counts) : const [],
            ),
          ],
          if (host.auth.configured && !host.auth.revocationPending)
            _fold(
              icon: LucideIcons.settings2,
              title: t('连接管理', 'Connection settings'),
              children: [
                // Disconnecting keeps the app, so authorizing again is
                // one step; only then can the app itself be replaced.
                Align(
                  alignment: Alignment.centerLeft,
                  child: host.auth.identity != null
                      ? TextButton(
                          key: const ValueKey('feishu.disconnect'),
                          style: TextButton.styleFrom(
                            foregroundColor: Nova.red,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: busy ? null : _disconnect,
                          child: Text(t('断开飞书', 'Disconnect Feishu')),
                        )
                      : TextButton(
                          key: const ValueKey('feishu.forget'),
                          style: TextButton.styleFrom(padding: EdgeInsets.zero),
                          onPressed: busy ? null : _forgetApp,
                          child: Text(t('改用其他飞书应用', 'Use another Feishu app')),
                        ),
                ),
              ],
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Semantics(liveRegion: true, child: NovaNotice(error!)),
            ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    widget.generation?.removeListener(_changed);
    profile.removeListener(_changed);
    if (widget.profileAgent == null) profile.dispose();
    timer?.cancel();
    unawaited(_modelChanges?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    host.removeListener(_changed);
    sync.removeListener(_changed);
    app.dispose();
    secret.dispose();
    _chatSearch.dispose();
    super.dispose();
  }
}
