import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../mcp/mcp_client.dart';
import '../mcp/mcp_hub.dart';
import '../mcp/mcp_tool_source.dart';
import 'components.dart';
import 'theme.dart';

/// Remote lookups Nova can use: the two that come with a Bailian key, and
/// servers the user adds by address.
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

class McpPage extends StatefulWidget {
  const McpPage({
    super.key,
    required this.hub,
    this.language = 'zh',
    this.onAddBailianKey,
  });
  final McpHub hub;

  /// Opens the Bailian key field. The hub is reloaded by the caller after.
  final Future<void> Function()? onAddBailianKey;
  final String language;

  @override
  State<McpPage> createState() => _McpPageState();
}

class _McpPageState extends State<McpPage> with WidgetsBindingObserver {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  bool adding = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from the Bailian console (or anywhere): what was switched on there
  /// shows without a manual retry.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        widget.hub.sources.any((s) => s.status != McpStatus.ready)) {
      unawaited(widget.hub.reload());
    }
  }

  String _name(McpToolSource source) => switch (source.server.id) {
    'search' when source.server.builtin => t('联网搜索', 'Web search'),
    'amap' when source.server.builtin => t('高德地图', 'Amap maps'),
    _ => source.server.name,
  };

  String _state(McpToolSource source) => switch (source.status) {
    McpStatus.ready => t(
      '已连接 · ${source.toolNames.length} 个工具',
      'Connected · ${source.toolNames.length} tools',
    ),
    McpStatus.unauthorized =>
      source.server.builtin
          ? t(
              '还没开通。点这里去百炼开通，回来就能用。',
              'Not switched on yet. Tap to switch it on in Bailian.',
            )
          : t(
              '服务器拒绝了访问，检查访问令牌。',
              'The server refused access. Check the access token.',
            ),
    McpStatus.unreachable => t('暂时连不上，点这里重试。', 'Can’t connect. Tap to retry.'),
    McpStatus.unknown => t('正在连接…', 'Connecting…'),
  };

  /// `search_web` reads as "search web"; the server's own words, not code.
  static String _readable(String name) =>
      name.replaceAll(RegExp(r'[_\-.]+'), ' ').trim();

  Future<void> _tap(McpToolSource source) async {
    if (source.hasUpdate) {
      final choice = await showNovaActions(
        context,
        language: widget.language,
        title: t(
          '这个服务器的工具变了。采用后 Nova 会按新的说明使用：${source.offeredToolNames.map(_readable).join('、')}',
          'This server changed its tools. Nova will use the new list once you accept: ${source.offeredToolNames.map(_readable).join(', ')}',
        ),
        actions: [
          (
            value: 'accept',
            label: t('采用新工具', 'Use the new tools'),
            destructive: false,
          ),
        ],
      );
      if (choice == 'accept') await widget.hub.acceptUpdate(source);
    } else if (source.status == McpStatus.unauthorized &&
        source.server.builtin) {
      await launchUrl(
        Uri.parse(McpHub.bailianConsole),
        mode: LaunchMode.externalApplication,
      );
    } else if (source.status != McpStatus.ready) {
      await widget.hub.reload();
    }
  }

  Future<void> _add() async {
    final name = TextEditingController();
    final address = TextEditingController();
    final header = TextEditingController();
    String? problem;
    try {
      // A refused server reopens the form with what was typed and why.
      while (mounted) {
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
        if (confirmed != true || !mounted) return;
        setState(() => adding = true);
        problem = null;
        try {
          final headers = mcpAuthHeaders(header.text.trim());
          if (headers == null) throw const McpFailure('mcp_invalid_endpoint');
          await widget.hub.addServer(name.text, address.text, headers: headers);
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
        if (!mounted) return;
        setState(() => adding = false);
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

  Future<void> _remove(McpToolSource source) async {
    final choice = await showNovaActions(
      context,
      language: widget.language,
      title: t(
        '移除「${_name(source)}」？Nova 不会再用它，保存的访问令牌也会删掉。',
        'Remove “${_name(source)}”? Nova stops using it and its saved token is deleted.',
      ),
      actions: [(value: 'remove', label: t('移除', 'Remove'), destructive: true)],
    );
    if (choice == 'remove') await widget.hub.removeServer(source.server.id);
  }

  Widget _tile(McpToolSource source) => NovaTile(
    key: ValueKey('mcp-${source.server.id}'),
    title: _name(source),
    titleLines: 1,
    subtitle: Text(
      source.hasUpdate
          ? t('工具有变化，点这里查看。', 'Its tools changed. Tap to review.')
          : _state(source),
    ),
    leading: Icon(
      source.server.builtin && source.server.id == 'amap'
          ? LucideIcons.mapPin
          : source.server.builtin
          ? LucideIcons.search
          : LucideIcons.plug,
      size: 20,
      color: Nova.secondary,
    ),
    onTap: source.status == McpStatus.ready && !source.hasUpdate
        ? null
        : () => _tap(source),
    trailing: source.server.builtin
        ? null
        : CupertinoButton(
            key: ValueKey('mcp-remove-${source.server.id}'),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            minimumSize: const Size(44, 44),
            onPressed: () => _remove(source),
            child: Text(
              t('移除', 'Remove'),
              style: TextStyle(color: Nova.accent, fontSize: 15),
            ),
          ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.hub,
    builder: (context, _) {
      final sources = widget.hub.sources;
      final builtin = sources.where((e) => e.server.builtin).toList();
      final custom = sources.where((e) => !e.server.builtin).toList();
      return NovaPage(
        title: t('联网工具', 'Online tools'),
        body: ListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [
            NovaSection(
              header: t('随百炼密钥附带', 'Included with a Bailian key'),
              footer: widget.hub.hasBailianKey
                  ? t(
                      '用的是你保存的百炼密钥，查询直接发给阿里云，不经过 Nova 的服务器。费用按百炼的规则计。',
                      'These use your saved Bailian key. Lookups go straight to Alibaba Cloud, not through Nova’s servers, and are billed by Bailian.',
                    )
                  : t(
                      '保存一把阿里云百炼密钥后，联网搜索和高德地图会自动接上。',
                      'Once an Alibaba Bailian key is saved, web search and Amap connect by themselves.',
                    ),
              children: [
                if (builtin.isEmpty)
                  NovaTile(
                    title: t('联网搜索、高德地图', 'Web search, Amap maps'),
                    key: const ValueKey('mcp-add-bailian-key'),
                    subtitle: Text(
                      widget.onAddBailianKey == null
                          ? t('需要百炼密钥', 'Needs a Bailian key')
                          : t(
                              '填一把百炼密钥就能用，点这里',
                              'Add a Bailian key to use these. Tap here.',
                            ),
                    ),
                    onTap: widget.onAddBailianKey,
                    leading: Icon(
                      LucideIcons.search,
                      size: 20,
                      color: Nova.secondary,
                    ),
                  ),
                for (final source in builtin) _tile(source),
              ],
            ),
            const SizedBox(height: 14),
            NovaSection(
              header: t('自己添加的服务器', 'Servers you added'),
              footer: t(
                '只添加你信任的服务器：Nova 会把查询内容发给它，并读取它返回的结果。',
                'Add only servers you trust: Nova sends them your lookups and reads what they return.',
              ),
              children: [
                for (final source in custom) _tile(source),
                NovaTile(
                  key: const ValueKey('mcp-add'),
                  title: adding
                      ? t('正在连接…', 'Connecting…')
                      : t('添加服务器', 'Add a server'),
                  leading: Icon(LucideIcons.plus, size: 20, color: Nova.accent),
                  onTap: adding || custom.length >= McpHub.serverLimit
                      ? null
                      : _add,
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
