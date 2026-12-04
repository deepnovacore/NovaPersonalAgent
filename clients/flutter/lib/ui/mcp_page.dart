import 'dart:async';
import '../persona/persona.dart' show named;

import 'package:flutter/cupertino.dart';
import 'package:url_launcher/url_launcher.dart';

import '../mcp/mcp_client.dart';
import '../mcp/mcp_hub.dart';
import '../mcp/mcp_tool_source.dart';
import 'components.dart';
import 'connector_row.dart';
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

  /// Amap comes with a Bailian key: Connect adds one, and a key that stopped
  /// working is the one amber fix.
  Widget amapRow(BuildContext context, {Future<void> Function()? onAddKey}) {
    final source = _builtin('amap');
    void retry() => unawaited(hub.reload());
    final unreachable = ConnectorState(t('连不上', 'Can’t connect'));
    final (end, onTap) = !hub.hasBailianKey
        ? (ConnectorConnect(onAddKey), onAddKey)
        : source == null
        // A key is saved but nothing loaded at all (storage, say).
        ? (unreachable, retry)
        : switch (source.status) {
            McpStatus.ready when source.hasUpdate => (
              ConnectorState(t('工具有变化', 'Tools changed')),
              () => unawaited(review(context, source)),
            ),
            McpStatus.ready => (ConnectorState(t('已连接', 'Connected')), null),
            McpStatus.unauthorized => (
              ConnectorFix(t('重新连接', 'Reconnect'), onAddKey),
              onAddKey,
            ),
            McpStatus.notEnabled => (
              ConnectorFix(
                t('去开启', 'Turn on'),
                () => unawaited(openBailianConsole()),
              ),
              () => unawaited(openBailianConsole()),
            ),
            McpStatus.unreachable => (unreachable, retry),
            McpStatus.rateLimited => (
              ConnectorState(t('额度用完了，稍后再试', 'Out of quota, try later')),
              retry,
            ),
            McpStatus.unknown => (
              ConnectorState(t('正在连接…', 'Connecting…')),
              null,
            ),
          };
    return ConnectorRow(
      id: 'amap',
      icon: AppIconTile.amap(),
      title: t('高德地图', 'Amap'),
      language: language,
      end: end,
      onTap: onTap == null ? null : () => onTap(),
    );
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
              '${named(t('这个服务器的工具变了。采用后 Nova 会按新的说明使用：', 'This server changed its tools. Nova will use the new list once you accept: '))}'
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

  Future<void> add(BuildContext context) async {
    var form = (name: '', address: '', header: '');
    String? problem;
    // A refused server reopens the form with what was typed and why.
    while (context.mounted) {
      final typed = await showCupertinoDialog<_ServerForm>(
        context: context,
        builder: (_) => _AddServerDialog(
          language: language,
          initial: form,
          problem: problem,
        ),
      );
      if (typed == null || !context.mounted || _disposed) return;
      form = typed;
      _setAdding(true);
      problem = null;
      try {
        final headers = mcpAuthHeaders(form.header.trim());
        if (headers == null) throw const McpFailure('mcp_invalid_endpoint');
        await hub.addServer(form.name, form.address, headers: headers);
      } on McpFailure catch (failure) {
        problem = switch (failure.code) {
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
        problem = t('没能保存，请重试。', 'Couldn’t save. Try again.');
      }
      _setAdding(false);
      if (_disposed || !context.mounted) return;
      if (problem == null) return;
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
        await showCupertinoDialog<void>(
          context: context,
          builder: (context) => CupertinoAlertDialog(
            content: Text(t('没能移除，请重试。', 'Couldn’t remove it. Try again.')),
            actions: [
              CupertinoDialogAction(
                isDefaultAction: true,
                onPressed: () => Navigator.pop(context),
                child: Text(t('好', 'OK')),
              ),
            ],
          ),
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

/// The add-a-server form. It owns its fields, so they go with the dialog
/// itself once it has left the screen, however long that takes.
class _AddServerDialog extends StatefulWidget {
  const _AddServerDialog({
    required this.language,
    required this.initial,
    this.problem,
  });
  final String language;
  final _ServerForm initial;
  final String? problem;

  @override
  State<_AddServerDialog> createState() => _AddServerDialogState();
}

class _AddServerDialogState extends State<_AddServerDialog> {
  late final _name = TextEditingController(text: widget.initial.name);
  late final _address = TextEditingController(text: widget.initial.address);
  late final _header = TextEditingController(text: widget.initial.header);

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _header.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = widget.problem;
    return CupertinoAlertDialog(
      title: Text(t('添加服务器', 'Add a server')),
      content: Column(
        children: [
          if (shown != null) ...[
            const SizedBox(height: 8),
            Text(shown, style: TextStyle(color: Nova.red, fontSize: 13)),
          ],
          const SizedBox(height: 6),
          Text(
            t(
              named('只添加你信任的服务器：Nova 会把查询内容发给它，并读取它返回的结果。'),
              named(
                'Add only servers you trust: Nova sends them your lookups and reads what they return.',
              ),
            ),
            style: TextStyle(color: Nova.secondary, fontSize: 13),
          ),
          const SizedBox(height: 12),
          CupertinoTextField(
            key: const ValueKey('mcp-name'),
            controller: _name,
            placeholder: t('名称', 'Name'),
          ),
          const SizedBox(height: 8),
          CupertinoTextField(
            key: const ValueKey('mcp-address'),
            controller: _address,
            placeholder: 'https://…/mcp',
            keyboardType: TextInputType.url,
            autocorrect: false,
          ),
          const SizedBox(height: 8),
          CupertinoTextField(
            key: const ValueKey('mcp-header'),
            controller: _header,
            placeholder: t('访问令牌（可不填）', 'Access token (optional)'),
            autocorrect: false,
            obscureText: true,
          ),
        ],
      ),
      actions: [
        CupertinoDialogAction(
          onPressed: () => Navigator.pop(context),
          child: Text(t('取消', 'Cancel')),
        ),
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: () => Navigator.pop(context, (
            name: _name.text,
            address: _address.text,
            header: _header.text,
          )),
          child: Text(t('添加', 'Add')),
        ),
      ],
    );
  }
}
