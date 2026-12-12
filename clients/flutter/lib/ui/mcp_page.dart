import 'dart:async';
import '../persona/persona.dart' show named;

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../mcp/mcp_client.dart';
import '../mcp/mcp_hub.dart';
import '../mcp/mcp_tool_source.dart';
import 'components.dart';
import 'connector_row.dart';
import 'local_dialog.dart';
import 'motion.dart';
import 'nova_notice.dart';
import 'theme.dart';

/// A token alone becomes `Authorization: Bearer …`. A header name, a colon
/// and a space (`X-Api-Key: …`) is taken as the whole header, for servers
/// that want another one; a token with a colon in it stays a token.
Map<String, String>? mcpAuthHeaders(String line) {
  if (line.isEmpty) return const {};
  final header = RegExp(
    r'^([A-Za-z][A-Za-z0-9-]*):\s+(\S.*)$',
  ).firstMatch(line);
  if (header != null) return {header.group(1)!: header.group(2)!.trim()};
  final token = line.replaceFirst(
    RegExp(r'^bearer\s+', caseSensitive: false),
    '',
  );
  return token.contains(RegExp(r'\s'))
      ? null
      : {'Authorization': 'Bearer $token'};
}

/// Custom MCP servers on the Connectors page: their rows, adding, removing
/// and accepting changed tools. The page owns where they sit; this owns what
/// they do.
/// A keyed service's name, as its rows and forms say it.
String keyedServiceName(KeyedService service, String language) {
  final zh = language == 'zh';
  return switch (service) {
    KeyedService.qqDocs => zh ? '腾讯文档' : 'Tencent Docs',
    KeyedService.didi => zh ? '滴滴出行' : 'DiDi',
  };
}

class McpServerRows {
  McpServerRows(this.hub, {this.language = 'zh'});
  final McpHub hub;
  final String language;

  /// True while a just-typed server is being probed.
  final ValueNotifier<bool> adding = ValueNotifier(false);

  String t(String zh, String en) => language == 'zh' ? zh : en;

  List<McpToolSource> get custom =>
      hub.sources.where((e) => !e.server.builtin).toList();

  bool get canAdd => !adding.value && custom.length < McpHub.serverLimit;

  bool _disposed = false;

  /// The page may close while a probe is still running.
  void _setAdding(bool value) {
    if (!_disposed) adding.value = value;
  }

  void dispose() {
    _disposed = true;
    adding.dispose();
  }

  String _name(McpToolSource source) => switch (source.server.id) {
    'search' when source.server.builtin => t('联网搜索', 'Web search'),
    'amap' when source.server.builtin => t('高德地图', 'Amap'),
    _ => source.server.name,
  };

  McpToolSource? _builtin(String id) => hub.sources
      .where((e) => e.server.builtin && e.server.id == id)
      .firstOrNull;

  Future<void> openBailianConsole() => launchUrl(
    Uri.parse(McpHub.bailianConsole),
    mode: LaunchMode.externalApplication,
  );

  /// Web search always works: without a Bailian key, or while Bailian is
  /// down, the hosted sources that need no key answer instead. Its row only
  /// has something to do when Bailian's search tools changed.
  Widget searchRow(BuildContext context) {
    final source = _builtin('search');
    final changed = source != null && source.hasUpdate;
    return ConnectorRow(
      id: 'search',
      icon: AppIconTile.search(),
      title: t('联网搜索', 'Web search'),
      language: language,
      end: ConnectorState(
        changed ? t('工具有变化', 'Tools changed') : t('已连接', 'Connected'),
      ),
      onTap: changed ? () => unawaited(review(context, source)) : null,
    );
  }

  /// Amap runs on a Bailian key or on the user's own Amap key (board
  /// amap-own-key-1209). Connect, and a tap on a working row, choose which; a
  /// key that stopped working is the one amber fix, for whichever is in use.
  Widget amapRow(BuildContext context, {Future<void> Function()? onAddKey}) {
    final source = _builtin('amap');
    final own = hub.hasOwnAmapKey;
    void retry() => unawaited(hub.reload());
    Future<void> choose() => chooseAmap(context, onAddKey: onAddKey);
    Future<void> fix() async =>
        own ? await enterAmapKey(context) : await onAddKey?.call();
    final unreachable = ConnectorState(t('连不上', 'Can’t connect'));
    final (end, onTap) = !hub.hasBailianKey && !own
        ? (ConnectorConnect(choose), choose)
        : source == null
        // A key is saved but nothing loaded at all (storage, say).
        ? (unreachable, retry)
        : switch (source.status) {
            McpStatus.ready when source.hasUpdate => (
              ConnectorState(t('工具有变化', 'Tools changed')),
              () => unawaited(review(context, source)),
            ),
            McpStatus.ready => (ConnectorState(t('已连接', 'Connected')), choose),
            McpStatus.unauthorized => (
              ConnectorFix(t('重新连接', 'Reconnect'), fix),
              fix,
            ),
            McpStatus.notEnabled when !own => (
              ConnectorFix(
                t('去开启', 'Turn on'),
                () => unawaited(openBailianConsole()),
              ),
              () => unawaited(openBailianConsole()),
            ),
            McpStatus.notEnabled ||
            McpStatus.unreachable => (unreachable, retry),
            // Out of quota is where the user's own key helps most: choose.
            // Unreachable stays a retry; another key would not reach it.
            McpStatus.rateLimited => (
              ConnectorState(t('额度用完了', 'Out of quota')),
              choose,
            ),
            McpStatus.unknown => (
              ConnectorState(t('正在连接…', 'Connecting…')),
              null,
            ),
          };
    return ConnectorRow(
      id: 'amap',
      icon: AppIconTile.appIcon('assets/connectors/amap.png'),
      title: t('高德地图', 'Amap'),
      subtitle: own
          ? t('自有 Key', 'Your own key')
          : hub.hasBailianKey
          ? t('百炼', 'Bailian')
          : null,
      language: language,
      end: end,
      onTap: onTap == null ? null : () => onTap(),
    );
  }

  /// Bailian or the user's own Amap key. Choosing Bailian deletes the own key.
  Future<void> chooseAmap(
    BuildContext context, {
    Future<void> Function()? onAddKey,
  }) async {
    final own = hub.hasOwnAmapKey;
    final current = t(' · 当前', ' · current');
    final choice = await showNovaActions(
      context,
      language: language,
      title: t(
        '高德地图用哪个账号？自有 Key 走高德官方服务，额度归你，还多了行程地图、导航和打车唤端。',
        'Which account should Amap use? Your own key goes to Amap’s own service, with your own quota, plus trip maps, navigation and ride links.',
      ),
      actions: [
        (
          value: 'bailian',
          label:
              '${t('用百炼 Key', 'Use the Bailian key')}${own || !hub.hasBailianKey ? '' : current}',
          destructive: false,
        ),
        (
          value: 'own',
          label:
              '${t('用我自己的高德 Key', 'Use my own Amap key')}${own ? current : ''}',
          destructive: false,
        ),
      ],
    );
    if (!context.mounted || _disposed) return;
    if (choice == 'own') await enterAmapKey(context);
    if (choice == 'bailian') {
      if (!hub.hasBailianKey) await onAddKey?.call();
      if (own && hub.hasBailianKey) await hub.clearAmapKey();
    }
  }

  /// The own-key form: saved only once Amap answers with it. The dialog
  /// stays up while the key is tried, keeps what was typed and says why
  /// when it is refused.
  Future<void> enterAmapKey(BuildContext context) async {
    if (!context.mounted || _disposed) return;
    await _showKeySheet(
      context,
      _KeySheet(
        id: 'amap',
        language: language,
        title: t('高德 Web 服务 Key', 'Amap Web Service key'),
        steps: [
          t(
            '登录高德开放平台，在「我的应用」里点「创建新应用」（名称、类型随意）',
            'Sign in to the Amap open platform and choose Create App under My Apps (any name and type)',
          ),
          t('在这个应用上点「添加 Key」', 'On that app, choose Add Key'),
          t(
            '服务平台改选「Web 服务」：表单默认是 Android；也不是旁边的「Web端(JS API)」',
            'Switch the platform to Web Service. The form starts on Android, and Web (JS API) next to it is a different key',
          ),
          t(
            '填个 Key 名称，IP 白名单留空，勾选同意后提交，复制 Key 粘贴到上面',
            'Name the key, leave the IP allowlist empty, accept the terms, submit, then paste the key above',
          ),
        ],
        link: (
          label: t('打开高德应用管理 ›', 'Open Amap My Apps ›'),
          url: McpHub.amapKeyPage,
        ),
        blurb: t(
          'Key 只存在这台手机里，保存前先连一次确认可用。',
          'The key stays on this phone and is tried once before saving.',
        ),
        submit: _saveAmapKey,
      ),
    );
  }

  String _serviceName(KeyedService service) =>
      keyedServiceName(service, language);

  /// Tencent Docs and DiDi: each runs on a key from the user's own account.
  /// Connect opens the key form; a working row offers a new key or
  /// disconnecting; a refused key is the one amber fix.
  Widget keyedRow(BuildContext context, KeyedService service) {
    final source = _builtin(service.id);
    void retry() => unawaited(hub.reload());
    Future<void> enter() => enterServiceKey(context, service);
    Future<void> manage() => manageServiceKey(context, service);
    final (end, onTap) = !hub.hasKey(service)
        ? (ConnectorConnect(enter), enter)
        : source == null
        ? (ConnectorState(t('连不上', 'Can’t connect')), retry)
        : switch (source.status) {
            McpStatus.ready when source.hasUpdate => (
              ConnectorState(t('工具有变化', 'Tools changed')),
              () => unawaited(review(context, source)),
            ),
            McpStatus.ready => (ConnectorState(t('已连接', 'Connected')), manage),
            McpStatus.unauthorized => (
              ConnectorFix(t('重新连接', 'Reconnect'), enter),
              enter,
            ),
            McpStatus.rateLimited => (
              ConnectorState(t('额度用完了', 'Out of quota')),
              manage,
            ),
            McpStatus.notEnabled || McpStatus.unreachable => (
              ConnectorState(t('连不上', 'Can’t connect')),
              retry,
            ),
            McpStatus.unknown => (
              ConnectorState(t('正在连接…', 'Connecting…')),
              null,
            ),
          };
    return ConnectorRow(
      id: service.id,
      icon: AppIconTile.appIcon('assets/connectors/${service.id}.png'),
      title: _serviceName(service),
      language: language,
      end: end,
      onTap: onTap == null ? null : () => onTap(),
    );
  }

  Future<void> manageServiceKey(
    BuildContext context,
    KeyedService service,
  ) async {
    final choice = await showNovaActions(
      context,
      language: language,
      title: t(
        '${_serviceName(service)}已连接，用的是你自己账号的 Key。',
        '${_serviceName(service)} is connected with a key from your own account.',
      ),
      actions: [
        (
          value: 'key',
          label: t('换一个 Key', 'Use another key'),
          destructive: false,
        ),
        (value: 'off', label: t('断开', 'Disconnect'), destructive: true),
      ],
    );
    if (!context.mounted || _disposed) return;
    if (choice == 'key') await enterServiceKey(context, service);
    if (choice == 'off') await hub.clearServiceKey(service);
  }

  /// The key form: saved only once the service answers with it.
  Future<void> enterServiceKey(
    BuildContext context,
    KeyedService service,
  ) async {
    if (!context.mounted || _disposed) return;
    await _showKeySheet(
      context,
      _KeySheet(
        id: service.id,
        language: language,
        title: switch (service) {
          KeyedService.qqDocs => t('腾讯文档 Token', 'Tencent Docs token'),
          KeyedService.didi => t('滴滴出行 Key', 'DiDi key'),
        },
        blurb: switch (service) {
          KeyedService.qqDocs => t(
            '在腾讯文档登录后复制 Token，回到这里粘贴。只存在这台手机里。',
            'Sign in to Tencent Docs, copy the token and paste it here. It stays on this phone.',
          ),
          KeyedService.didi => named(
            t(
              'NearSide 只帮你查价，并打开滴滴把起终点填好；下单和付款在滴滴里由你确认。只存在这台手机里。',
              'NearSide only checks fares and opens DiDi with the trip filled in; you order and pay in DiDi. It stays on this phone.',
            ),
          ),
        },
        link: (
          label: switch (service) {
            KeyedService.qqDocs => t('去腾讯文档获取 ›', 'Get it from Tencent Docs ›'),
            KeyedService.didi => t('去滴滴获取 Key ›', 'Get a key from DiDi ›'),
          },
          url: service.keyPage,
        ),
        submit: (key) => _saveServiceKey(service, key),
      ),
    );
  }

  Future<String?> _saveServiceKey(KeyedService service, String key) async {
    try {
      await hub.setServiceKey(service, key);
      return null;
    } on McpFailure catch (failure) {
      final name = _serviceName(service);
      return switch (failure.code) {
        'mcp_invalid_endpoint' || 'mcp_unauthorized' => t(
          '这个 Key 不能用，请重新复制一次。',
          'That key doesn’t work. Copy it again.',
        ),
        'mcp_rate_limited' => t('这个 Key 的额度用完了。', 'That key is out of quota.'),
        _ => t('连不上$name，请稍后再试。', 'Couldn’t reach $name. Try again later.'),
      };
    } catch (_) {
      return t('没能保存，请重试。', 'Couldn’t save. Try again.');
    }
  }

  /// Null once saved; otherwise what to tell the user.
  Future<String?> _saveAmapKey(String key) async {
    try {
      await hub.setAmapKey(key);
      return null;
    } on McpFailure catch (failure) {
      return switch (failure.code) {
        'mcp_invalid_endpoint' || 'mcp_unauthorized' => t(
          '这个 Key 不能用。要在高德开放平台创建「Web 服务」类型的 Key。',
          'That key doesn’t work. Create a “Web Service” key on the Amap open platform.',
        ),
        'mcp_amap_wrong_platform' => t(
          '这个 Key 的服务平台不是「Web 服务」（常见是选成了「Web端(JS API)」）。在同一个应用里再添加一个 Key，服务平台选「Web 服务」。',
          'That key isn’t a Web Service key (often it was made for Web (JS API)). Add another key to the same app with Web Service as the platform.',
        ),
        'mcp_rate_limited' => t('这个 Key 的额度用完了。', 'That key is out of quota.'),
        _ => t('连不上高德，请稍后再试。', 'Couldn’t reach Amap. Try again later.'),
      };
    } catch (_) {
      return t('没能保存，请重试。', 'Couldn’t save. Try again.');
    }
  }

  String _state(McpToolSource source) => switch (source.status) {
    _ when source.hasUpdate => t('工具有变化', 'Tools changed'),
    McpStatus.ready => t('已连接', 'Connected'),
    McpStatus.unauthorized => t('被拒绝', 'Refused'),
    McpStatus.unreachable || McpStatus.notEnabled => t('连不上', 'Can’t connect'),
    McpStatus.rateLimited => t('额度用完了', 'Out of quota'),
    McpStatus.unknown => t('正在连接…', 'Connecting…'),
  };

  /// `search_web` reads as "search web"; the server's own words, not code.
  static String _readable(String name) =>
      name.replaceAll(RegExp(r'[_\-.]+'), ' ').trim();

  /// Shows a server's changed tools and adopts them once accepted.
  Future<void> review(BuildContext context, McpToolSource source) async {
    {
      // Acceptance pins exactly the list on screen. If it changed while the
      // sheet was up, show the new one instead of pinning it unseen.
      String? note;
      var shown = source;
      while (true) {
        final reviewed = shown.offerDigest;
        if (reviewed == null || !context.mounted) return;
        final names = shown.offeredToolNames.map(_readable);
        final choice = await showNovaActions(
          context,
          language: language,
          title:
              '${note == null ? '' : '$note\n'}'
              // Only the sentence follows the assistant's name; the server's
              // tool names are shown exactly as they will be pinned.
              '${named(t('这个服务器的工具变了。采用后 NearSide 会按新的说明使用：', 'This server changed its tools. NearSide will use the new list once you accept: '))}'
              '${names.join(t('、', ', '))}',
          actions: [
            (
              value: 'accept',
              label: t('采用新工具', 'Use the new tools'),
              destructive: false,
            ),
          ],
        );
        if (choice != 'accept') return;
        if (await hub.acceptUpdate(shown, reviewed)) return;
        final live = hub.sources.where((e) => e.server.id == shown.server.id);
        if (live.isEmpty) return;
        shown = live.first;
        note = t(
          '工具刚刚又变了，请再看一眼。',
          'The tools changed again just now. Take another look.',
        );
      }
    }
  }

  /// The add-a-server sheet. It tries the server itself and stays up with
  /// what was typed and why when the server is refused.
  Future<void> add(BuildContext context) async {
    if (!context.mounted || _disposed) return;
    await showNovaSheet<void>(
      context,
      isScrollControlled: true,
      enableDrag: false,
      builder: (_) => _AddServerSheet(language: language, submit: _addServer),
    );
  }

  /// Null once added; otherwise what to tell the user.
  Future<String?> _addServer(_ServerForm form) async {
    _setAdding(true);
    try {
      final headers = mcpAuthHeaders(form.header.trim());
      if (headers == null) throw const McpFailure('mcp_invalid_endpoint');
      await hub.addServer(form.name, form.address, headers: headers);
      return null;
    } on McpFailure catch (failure) {
      return switch (failure.code) {
        'mcp_invalid_endpoint' => t(
          '名称、地址或令牌不对。地址要以 https:// 开头。',
          'The name, address or token isn’t right. The address must start with https://.',
        ),
        'mcp_blocked_address' => t(
          '这个地址指向本机网络的保留区（如云服务器元数据），不能作为 MCP 服务器。',
          'That address points into a reserved network range (such as cloud metadata) and can’t be an MCP server.',
        ),
        'mcp_unauthorized' => t(
          '服务器拒绝了访问，检查访问令牌。',
          'The server refused access. Check the access token.',
        ),
        _ => t(
          '连不上这个服务器，或者它不是 MCP 服务器。',
          'Couldn’t reach that server, or it isn’t an MCP server.',
        ),
      };
    } catch (_) {
      return t('没能保存，请重试。', 'Couldn’t save. Try again.');
    } finally {
      _setAdding(false);
    }
  }

  /// A custom server's tap: review changed tools, retry, or remove. Removing
  /// deletes its saved token, so it sits one step away, and stays possible
  /// without accepting a change first.
  Future<void> _options(BuildContext context, McpToolSource source) async {
    final choice = await showNovaActions(
      context,
      language: language,
      title: _name(source),
      actions: [
        if (source.hasUpdate)
          (
            value: 'review',
            label: t('查看变化', 'Review changes'),
            destructive: false,
          )
        else if (source.status != McpStatus.ready)
          (value: 'retry', label: t('重试', 'Retry'), destructive: false),
        (value: 'remove', label: t('移除', 'Remove'), destructive: true),
      ],
    );
    if (choice == 'review' && context.mounted) await review(context, source);
    if (choice == 'retry') await hub.reload();
    if (choice == 'remove') {
      try {
        await hub.removeServer(source.server.id);
      } catch (_) {
        // Storage refused: the server is still there, and the tap that asked
        // for it gone must not end in silence (or an unhandled error).
        if (!context.mounted || _disposed) return;
        NovaFloatingNotice.show(
          context,
          title: t('没能移除，请重试。', 'Couldn’t remove it. Try again.'),
          tone: NovaNoticeTone.error,
        );
      }
    }
  }

  Widget tile(BuildContext context, McpToolSource source) => ConnectorRow(
    id: 'mcp-${source.server.id}',
    icon: AppIconTile.mcp(),
    title: _name(source),
    language: language,
    end: ConnectorState(_state(source)),
    onTap: () => unawaited(_options(context, source)),
  );
}

typedef _ServerForm = ({String name, String address, String header});

Future<void> _showKeySheet(BuildContext context, Widget sheet) =>
    showNovaSheet<void>(
      context,
      isScrollControlled: true,
      enableDrag: false,
      builder: (_) => sheet,
    );

/// A field in a form sheet: the sheet's cell on its ground.
CupertinoTextField _field({
  required Key key,
  required TextEditingController controller,
  required String placeholder,
  bool enabled = true,
  bool obscure = false,
  bool autofocus = false,
  TextInputType? keyboard,
  Widget? suffix,
}) => CupertinoTextField(
  key: key,
  controller: controller,
  enabled: enabled,
  autofocus: autofocus,
  placeholder: placeholder,
  keyboardType: keyboard,
  autocorrect: false,
  obscureText: obscure,
  suffix: suffix,
  style: TextStyle(color: Nova.text, fontSize: 16),
  placeholderStyle: TextStyle(color: Nova.tertiary, fontSize: 16),
  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
  decoration: BoxDecoration(
    color: Nova.sheetCell,
    borderRadius: BorderRadius.circular(10),
  ),
);

/// The frame every form sheet here shares: Cancel · title · [done] on top
/// (spinning while [busy]), then the fields, the reason a try failed right
/// under them, and what the form is about. Leaving with something typed
/// asks first; nothing leaves while a try runs.
class _FormSheet extends StatelessWidget {
  const _FormSheet({
    required this.language,
    required this.title,
    required this.done,
    required this.busy,
    required this.dirty,
    required this.onDone,
    required this.fields,
    this.problem,
    this.doneKey,
    this.below = const [],
  });
  final Key? doneKey;
  final String language, title, done;
  final bool busy;
  final bool Function() dirty;
  final VoidCallback? onDone;
  final List<Widget> fields, below;
  final String? problem;

  @override
  Widget build(BuildContext context) {
    final shown = problem;
    return UnsavedGuard(
      dirty: dirty,
      blocked: () => busy,
      language: language,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(
              title: title,
              cancel: language == 'zh' ? '取消' : 'Cancel',
              done: done,
              busy: busy,
              onDone: onDone,
              doneKey: doneKey,
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, field) in fields.indexed) ...[
                      if (i > 0) const SizedBox(height: 8),
                      field,
                    ],
                    if (shown != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                        child: Text(
                          shown,
                          style: TextStyle(color: Nova.red, fontSize: 13),
                        ),
                      ),
                    const SizedBox(height: 10),
                    ...below,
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

Widget _blurb(String text) => Padding(
  padding: const EdgeInsets.symmetric(horizontal: 4),
  child: Text(
    text,
    style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.45),
  ),
);

/// The add-a-server form. It owns its fields, so they go with the sheet
/// itself once it has left the screen, however long that takes.
class _AddServerSheet extends StatefulWidget {
  const _AddServerSheet({required this.language, required this.submit});
  final String language;
  final Future<String?> Function(_ServerForm form) submit;

  @override
  State<_AddServerSheet> createState() => _AddServerSheetState();
}

class _AddServerSheetState extends State<_AddServerSheet> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  final _header = TextEditingController();
  late final _dirty = editedSince([_name, _address, _header]);
  String? _problem;
  bool _busy = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _header.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final problem = await widget.submit((
      name: _name.text,
      address: _address.text,
      header: _header.text,
    ));
    if (!mounted) return;
    if (problem == null) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _busy = false;
      _problem = problem;
    });
  }

  @override
  Widget build(BuildContext context) => _FormSheet(
    language: widget.language,
    title: t('添加 MCP 服务', 'Add an MCP server'),
    done: t('添加', 'Add'),
    busy: _busy,
    dirty: _dirty,
    problem: _problem,
    onDone: () => unawaited(_save()),
    fields: [
      _field(
        key: const ValueKey('mcp-name'),
        controller: _name,
        enabled: !_busy,
        autofocus: true,
        placeholder: t('名称', 'Name'),
      ),
      _field(
        key: const ValueKey('mcp-address'),
        controller: _address,
        enabled: !_busy,
        placeholder: 'https://…/mcp',
        keyboard: TextInputType.url,
      ),
      _field(
        key: const ValueKey('mcp-header'),
        controller: _header,
        enabled: !_busy,
        placeholder: t('访问令牌（可不填）', 'Access token (optional)'),
        obscure: true,
      ),
    ],
    below: [
      _blurb(
        t(
          named('只添加你信任的服务器：NearSide 会把查询内容发给它，并读取它返回的结果。'),
          named(
            'Add only servers you trust: NearSide sends them your lookups and reads what they return.',
          ),
        ),
      ),
    ],
  );
}

/// Numbered steps for making a key: a real sequence, so the numbers carry
/// meaning.
class _KeySteps extends StatelessWidget {
  const _KeySteps(this.steps);
  final List<String> steps;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
    child: Column(
      key: const ValueKey('key-steps'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, step) in steps.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 20,
                  height: 20,
                  margin: const EdgeInsets.only(top: 1, right: 10),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Nova.wash,
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                      color: Nova.accentInk,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    step,
                    style: TextStyle(
                      color: Nova.text,
                      fontSize: 14,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}

/// One field: a key from the user's own account. It tries the key itself,
/// so a refusal keeps the field as typed. [link] opens where the key is made;
/// Paste reads the clipboard only when pressed, so iOS asks nothing first.
class _KeySheet extends StatefulWidget {
  const _KeySheet({
    required this.id,
    required this.language,
    required this.title,
    required this.submit,
    this.blurb,
    this.link,
    this.steps,
  });
  final String id, language, title;
  final String? blurb;

  /// How to make the key, in order; shown as numbered steps above [link].
  final List<String>? steps;
  final ({String label, String url})? link;
  final Future<String?> Function(String key) submit;

  @override
  State<_KeySheet> createState() => _KeySheetState();
}

class _KeySheetState extends State<_KeySheet> {
  final _key = TextEditingController();
  late final _dirty = editedSince([_key]);
  String? _problem;
  bool _busy = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    // Connect lights up once there is something to try.
    _key.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted || text == null) return;
    _key.text = text.trim();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final problem = await widget.submit(_key.text.trim());
    if (!mounted) return;
    if (problem == null) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _busy = false;
      _problem = problem;
    });
  }

  @override
  Widget build(BuildContext context) {
    final link = widget.link, steps = widget.steps;
    final Widget? linkButton = link == null
        ? null
        : Align(
            alignment: Alignment.centerLeft,
            child: CupertinoButton(
              key: ValueKey('${widget.id}-key-page'),
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
              minimumSize: Size.zero,
              onPressed: () => unawaited(
                launchUrl(
                  Uri.parse(link.url),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              child: Text(
                link.label,
                style: TextStyle(
                  color: Nova.accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          );
    return _FormSheet(
      language: widget.language,
      title: widget.title,
      done: t('连接', 'Connect'),
      doneKey: ValueKey('${widget.id}-key-save'),
      busy: _busy,
      dirty: _dirty,
      problem: _problem,
      onDone: _key.text.trim().isEmpty ? null : () => unawaited(_save()),
      fields: [
        _field(
          key: ValueKey('${widget.id}-key'),
          controller: _key,
          enabled: !_busy,
          autofocus: true,
          placeholder: t('粘贴 Key', 'Paste the key'),
          obscure: true,
          suffix: Padding(
            padding: const EdgeInsets.only(right: 6),
            child: CupertinoButton(
              key: ValueKey('${widget.id}-key-paste'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              minimumSize: Size.zero,
              color: Nova.wash,
              borderRadius: BorderRadius.circular(8),
              onPressed: _busy ? null : () => unawaited(_paste()),
              child: Text(
                t('粘贴', 'Paste'),
                style: TextStyle(
                  color: Nova.accentInk,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ],
      below: [
        if (steps != null) ...[
          _KeySteps(steps),
          ?linkButton,
          const SizedBox(height: 8),
        ],
        _blurb(
          widget.blurb ??
              t(
                '只存在这台手机的安全存储里，不同步。保存前先连一次确认可用。',
                'Kept in this phone’s secure storage only, never synced. It is tried once before saving.',
              ),
        ),
        if (link != null && steps == null) linkButton!,
      ],
    );
  }
}
