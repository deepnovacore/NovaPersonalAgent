import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../mcp/mcp_client.dart';
import '../mcp/mcp_hub.dart';
import '../mcp/mcp_tool_source.dart';
import 'components.dart';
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

/// What a tap on the Bailian line does, when it does anything.
enum BailianFix { addKey, replaceKey, switchOn, retry }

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

  /// Built-in Bailian services whose tool list changed. They get a row only
  /// then, so the user can review and accept the change.
  List<McpToolSource> get builtinUpdates => [
    for (final source in hub.sources)
      if (source.server.builtin && source.hasUpdate) source,
  ];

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
    'amap' when source.server.builtin => t('高德地图', 'Amap maps'),
    _ => source.server.name,
  };

  /// One line for the Bailian-provided lookups (web search, Amap): whether
  /// they work now, and what a tap does when they don't.
  ({String text, BailianFix? fix}) bailianAvailability() {
    final builtin = hub.sources.where((e) => e.server.builtin).toList();
    if (!hub.hasBailianKey) {
      return (
        text: t('现在没有百炼密钥，点这里填一把。', 'No Bailian key yet. Tap to add one.'),
        fix: BailianFix.addKey,
      );
    }
    // A key is saved but nothing loaded at all (storage, say): try again.
    if (builtin.isEmpty) return _unreachable;
    if (builtin.every((e) => e.status == McpStatus.ready)) {
      return (text: t('现在可用。', 'Available now.'), fix: null);
    }
    if (builtin.any((e) => e.status == McpStatus.unauthorized)) {
      return (
        text: t(
          '密钥无效或已失效，点这里换一把。',
          'The key is invalid or revoked. Tap to replace it.',
        ),
        fix: BailianFix.replaceKey,
      );
    }
    if (builtin.any((e) => e.status == McpStatus.notEnabled)) {
      return (
        text: t(
          '密钥已填，但还没开通，点这里去百炼开通。',
          'Key saved but not switched on. Tap to switch it on in Bailian.',
        ),
        fix: BailianFix.switchOn,
      );
    }
    if (builtin.any((e) => e.status == McpStatus.unreachable)) {
      return _unreachable;
    }
    return (text: t('正在连接…', 'Connecting…'), fix: null);
  }

  ({String text, BailianFix? fix}) get _unreachable => (
    text: t('连不上，点这里重试。', 'Can’t reach it. Tap to retry.'),
    fix: BailianFix.retry,
  );

  Future<void> openBailianConsole() => launchUrl(
    Uri.parse(McpHub.bailianConsole),
    mode: LaunchMode.externalApplication,
  );

  String _state(McpToolSource source) => switch (source.status) {
    McpStatus.ready => t(
      '已连接 · ${source.toolNames.length} 个工具',
      'Connected · ${source.toolNames.length} tools',
    ),
    McpStatus.unauthorized => t(
      '服务器拒绝了访问，检查访问令牌。',
      'The server refused access. Check the access token.',
    ),
    McpStatus.unreachable ||
    McpStatus.notEnabled => t('暂时连不上，点这里重试。', 'Can’t connect. Tap to retry.'),
    McpStatus.unknown => t('正在连接…', 'Connecting…'),
  };

  /// `search_web` reads as "search web"; the server's own words, not code.
  static String _readable(String name) =>
      name.replaceAll(RegExp(r'[_\-.]+'), ' ').trim();

  Future<void> _tap(BuildContext context, McpToolSource source) async {
    if (source.hasUpdate) {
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
              '${t('这个服务器的工具变了。采用后 Nova 会按新的说明使用：${names.join('、')}', 'This server changed its tools. Nova will use the new list once you accept: ${names.join(', ')}')}',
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
    } else if (source.status != McpStatus.ready) {
      await hub.reload();
    }
  }

  Future<void> add(BuildContext context) async {
    final name = TextEditingController();
    final address = TextEditingController();
    final header = TextEditingController();
    String? problem;
    try {
      // A refused server reopens the form with what was typed and why.
      while (context.mounted) {
        final shown = problem;
        final confirmed = await showCupertinoDialog<bool>(
          context: context,
          builder: (context) => CupertinoAlertDialog(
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
                    '只添加你信任的服务器：Nova 会把查询内容发给它，并读取它返回的结果。',
                    'Add only servers you trust: Nova sends them your lookups and reads what they return.',
                  ),
                  style: TextStyle(color: Nova.secondary, fontSize: 13),
                ),
                const SizedBox(height: 12),
                CupertinoTextField(
                  key: const ValueKey('mcp-name'),
                  controller: name,
                  placeholder: t('名称', 'Name'),
                ),
                const SizedBox(height: 8),
                CupertinoTextField(
                  key: const ValueKey('mcp-address'),
                  controller: address,
                  placeholder: 'https://…/mcp',
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                ),
                const SizedBox(height: 8),
                CupertinoTextField(
                  key: const ValueKey('mcp-header'),
                  controller: header,
                  placeholder: t('访问令牌（可不填）', 'Access token (optional)'),
                  autocorrect: false,
                  obscureText: true,
                ),
              ],
            ),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(context, false),
                child: Text(t('取消', 'Cancel')),
              ),
              CupertinoDialogAction(
                isDefaultAction: true,
                onPressed: () => Navigator.pop(context, true),
                child: Text(t('添加', 'Add')),
              ),
            ],
          ),
        );
        if (confirmed != true || !context.mounted || _disposed) return;
        _setAdding(true);
        problem = null;
        try {
          final headers = mcpAuthHeaders(header.text.trim());
          if (headers == null) throw const McpFailure('mcp_invalid_endpoint');
          await hub.addServer(name.text, address.text, headers: headers);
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
    } finally {
      // The dialog may still be animating out with these fields on screen.
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 600), () {
          name.dispose();
          address.dispose();
          header.dispose();
        }),
      );
    }
  }

  Future<void> _remove(BuildContext context, McpToolSource source) async {
    final choice = await showNovaActions(
      context,
      language: language,
      title: t(
        '移除「${_name(source)}」？Nova 不会再用它，保存的访问令牌也会删掉。',
        'Remove “${_name(source)}”? Nova stops using it and its saved token is deleted.',
      ),
      actions: [(value: 'remove', label: t('移除', 'Remove'), destructive: true)],
    );
    if (choice == 'remove') await hub.removeServer(source.server.id);
  }

  Widget tile(BuildContext context, McpToolSource source) => NovaTile(
    key: ValueKey('mcp-${source.server.id}'),
    title: _name(source),
    titleLines: 1,
    subtitle: Text(
      source.hasUpdate
          ? t('工具有变化，点这里查看。', 'Its tools changed. Tap to review.')
          : _state(source),
    ),
    leading: NovaIconTile(switch (source.server.id) {
      'search' when source.server.builtin => LucideIcons.search,
      'amap' when source.server.builtin => LucideIcons.mapPin,
      _ => LucideIcons.plug,
    }),
    onTap: source.status == McpStatus.ready && !source.hasUpdate
        ? null
        : () => _tap(context, source),
    // Built-ins come with the Bailian key; there is nothing to remove.
    trailing: source.server.builtin
        ? null
        : CupertinoButton(
            key: ValueKey('mcp-remove-${source.server.id}'),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            minimumSize: const Size(44, 44),
            onPressed: () => _remove(context, source),
            child: Text(
              t('移除', 'Remove'),
              style: TextStyle(color: Nova.accent, fontSize: 15),
            ),
          ),
  );
}
