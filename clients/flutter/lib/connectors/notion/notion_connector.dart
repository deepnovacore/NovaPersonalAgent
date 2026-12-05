import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../agent_core/tool_registry.dart';
import '../../context/secure_persistence.dart';
import '../../mcp/mcp_client.dart';
import '../../personal/local_life.dart';
import '../account_connector.dart';
import '../oauth.dart';

final notionMcpEndpoint = Uri.parse('https://mcp.notion.com/mcp');

/// Notion through its official MCP server, signed in with OAuth. Only four
/// of the server's tools reach the model, under Nova's own flat names; the
/// rest stay hidden so they cannot crowd the model's choice.
class NotionConnector extends AccountConnector {
  NotionConnector({
    LifePersistence? persistence,
    McpOAuth? oauth,
    NotionCall Function(String access)? connect,
    DateTime Function()? now,
  }) : persistence = persistence ?? SecureContextPersistence('nova.notion.v1'),
       oauth =
           oauth ??
           McpOAuth(
             endpoint: notionMcpEndpoint,
             clientName: 'Nova Personal Agent',
           ),
       _injected = connect,
       now = now ?? DateTime.now;

  final LifePersistence persistence;
  final McpOAuth oauth;
  final DateTime Function() now;

  final NotionCall Function(String access)? _injected;
  McpClient? _client;

  /// Opens an MCP session with the given access token. The client is kept
  /// so [_dropCall] can close its HTTP connections.
  NotionCall connect(String access) {
    final injected = _injected;
    if (injected != null) return injected(access);
    final client = McpClient(
      notionMcpEndpoint,
      headers: {'Authorization': 'Bearer $access'},
    );
    _client = client;
    return (tool, args) => client.callTool(tool, args);
  }

  @visibleForTesting
  bool get hasOpenSession => _call != null;

  /// Forgets the open session and closes its client.
  void _dropCall() {
    _call = null;
    final client = _client;
    _client = null;
    client?.close();
  }

  @override
  void dispose() {
    _dropCall();
    super.dispose();
  }

  @override
  String get id => 'notion';

  var _state = AccountState.off;
  OAuthTokens? _tokens;
  String? _workspace;
  NotionCall? _call;
  bool _opened = false;
  Future<void>? _refreshing;

  /// Bumped by every sign-in and disconnect; a refresh started under an
  /// older generation is dropped rather than bringing a sign-in back.
  var _generation = 0;

  @override
  AccountState get state => _state;
  @override
  String? get account => _workspace;

  void _set(AccountState next) {
    if (_state == next) return;
    _state = next;
    notifyListeners();
  }

  Future<void> _save({bool broken = false}) => persistence.write(
    jsonEncode({
      'tokens': _tokens!.toJson(),
      'workspace': ?_workspace,
      if (broken) 'broken': true,
    }),
  );

  @override
  Future<void> open() async {
    if (_opened) return;
    _opened = true;
    final saved = await persistence.read();
    if (saved == null || saved.isEmpty) return;
    try {
      final value = jsonDecode(saved) as Map;
      _tokens = OAuthTokens.fromJson(value['tokens'] as Map);
      _workspace = value['workspace'] as String?;
      _set(value['broken'] == true ? AccountState.broken : AccountState.on);
    } catch (_) {
      await persistence.write('');
    }
  }

  /// Opens Notion's own consent page; returns once the user is back.
  Future<bool> signIn() async {
    final previous = _state;
    final generation = ++_generation;
    _set(AccountState.connecting);
    try {
      final tokens = await oauth.signIn();
      if (generation != _generation) return false;
      _tokens = tokens;
      _dropCall();
      _workspace = await _workspaceName();
      if (generation != _generation) return false;
      await _save();
      _set(AccountState.on);
      return true;
    } on ConnectorFailure catch (failure) {
      // A newer sign-in owns the state now; this attempt just steps aside.
      if (generation != _generation) return false;
      _set(previous == AccountState.connecting ? AccountState.off : previous);
      if (failure.code == 'cancelled' || failure.code == 'declined') {
        return false;
      }
      rethrow;
    } catch (_) {
      if (generation != _generation) return false;
      _set(previous == AccountState.connecting ? AccountState.off : previous);
      rethrow;
    }
  }

  /// The workspace the sign-in reached, for the row; null when Notion does
  /// not say.
  Future<String?> _workspaceName() async {
    try {
      final self = await _invoke('notion-get-self', const {});
      final match = RegExp(
        r'"?(?:workspace_name|workspaceName|name)"?\s*[:=]\s*"([^"]{1,60})"',
      ).firstMatch(self.text);
      return match?[1];
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> disconnect() async {
    _generation++;
    _refreshing = null;
    _tokens = null;
    _workspace = null;
    _dropCall();
    await persistence.write('');
    _set(AccountState.off);
  }

  Future<void> _refresh() => _refreshing ??= () async {
    final generation = _generation;
    final current = _tokens;
    if (current == null) throw const ConnectorFailure('unauthorized');
    try {
      final next = await oauth.refresh(current);
      if (generation != _generation) {
        throw const ConnectorFailure('unauthorized');
      }
      _tokens = next;
      _dropCall();
      await _save();
    } on ConnectorFailure catch (failure) {
      if (generation == _generation && failure.code == 'unauthorized') {
        _dropCall();
        await _save(broken: true);
        _set(AccountState.broken);
      }
      rethrow;
    } finally {
      _refreshing = null;
    }
  }();

  /// Calls one remote tool, refreshing the token once if Notion refuses it.
  Future<({String text, bool failed})> _invoke(
    String tool,
    Map<String, dynamic> args,
  ) async {
    if (_tokens == null) throw const ConnectorFailure('unauthorized');
    if (_tokens!.expiringBy(now().add(const Duration(minutes: 1)))) {
      await _refresh();
      if (_tokens == null) throw const ConnectorFailure('unauthorized');
    }
    final generation = _generation;
    try {
      return await (_call ??= connect(_tokens!.access))(tool, args);
    } on McpFailure catch (failure) {
      if (failure.code != 'mcp_unauthorized') rethrow;
      await _refresh();
      if (generation != _generation || _tokens == null) {
        throw const ConnectorFailure('unauthorized');
      }
      return (_call ??= connect(_tokens!.access))(tool, args);
    }
  }

  // ---- Tools ------------------------------------------------------------

  @override
  List<ToolDefinition> get definitions => _state != AccountState.on
      ? const []
      : [
          ToolDefinition(
            'notion.search',
            'read',
            false,
            {
              'type': 'object',
              'properties': {
                'query': {
                  'type': 'string',
                  'maxLength': 500,
                  'description': 'Words to look for.',
                },
              },
              'required': ['query'],
              'additionalProperties': false,
            },
            description:
                'Search the user\'s own Notion workspace${_workspace == null ? '' : ' ($_workspace)'} for pages and databases. Use only when the user asks about their Notion, notes or docs kept there. Not for the public web.',
          ),
          ToolDefinition(
            'notion.fetch',
            'read',
            false,
            {
              'type': 'object',
              'properties': {
                'page': {
                  'type': 'string',
                  'maxLength': 500,
                  'description': 'A Notion link or page id from notion.search.',
                },
              },
              'required': ['page'],
              'additionalProperties': false,
            },
            description:
                'Read one Notion page or database of the user\'s, as text. Use after notion.search or when the user gives a Notion link.',
          ),
          ToolDefinition(
            'notion.append',
            'write',
            true,
            {
              'type': 'object',
              'properties': {
                'page': {
                  'type': 'string',
                  'maxLength': 500,
                  'description': 'A Notion link or page id.',
                },
                'page_title': {
                  'type': 'string',
                  'maxLength': 500,
                  'description':
                      'The page\'s title, shown to the user when they confirm.',
                },
                'content': {
                  'type': 'string',
                  'maxLength': 50000,
                  'description': 'Markdown to add at the end of the page.',
                },
              },
              'required': ['page', 'content'],
              'additionalProperties': false,
            },
            alwaysConfirm: true,
            description:
                'Add content at the end of one of the user\'s Notion pages. Only when the user asks to write, record or add something to Notion. The user confirms every call.',
          ),
          ToolDefinition(
            'notion.create_page',
            'write',
            true,
            {
              'type': 'object',
              'properties': {
                'title': {'type': 'string', 'maxLength': 500},
                'content': {
                  'type': 'string',
                  'maxLength': 50000,
                  'description': 'Markdown body.',
                },
                'parent': {
                  'type': 'string',
                  'maxLength': 500,
                  'description':
                      'Optional Notion link or id of the page to put it under. Omit for a private top-level page.',
                },
              },
              'required': ['title'],
              'additionalProperties': false,
            },
            alwaysConfirm: true,
            description:
                'Create a new page in the user\'s Notion. Only when the user asks for a new Notion page. The user confirms every call.',
          ),
        ];

  /// The title Notion itself gives [page], for the confirm card: the model's
  /// own label is never shown, so without this the card can only show an id.
  /// Null when Notion is off, slow or does not say.
  Future<String?> pageTitle(String page) async {
    // The model's text is checked before any request leaves the device.
    final id = notionPageId(page);
    if (_state != AccountState.on || id == null) return null;
    try {
      final result = await _invoke('notion-fetch', {
        'id': id,
      }).timeout(const Duration(seconds: 4));
      if (result.failed) return null;
      final decoded = jsonDecode(result.text);
      final title = decoded is Map ? decoded['title'] : null;
      return title is String && title.trim().isNotEmpty
          ? clip(title.trim(), 120)
          : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>> execute(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    if (_state != AccountState.on) {
      return connectorFailed(
        'notion_not_connected',
        message:
            'Notion is not connected. Tell the user to connect it under Connectors.',
      );
    }
    final call = notionRemoteCall(name, arguments);
    if (call == null) return connectorFailed('notion_arguments_invalid');
    try {
      final result = await _invoke(call.tool, call.args);
      if (result.failed) {
        return connectorFailed(
          'notion_failed',
          message: 'Notion refused: ${clip(result.text, 300)}',
        );
      }
      return connectorText(
        result.text,
        limit: name == 'notion.fetch' ? 6000 : 4000,
      );
    } on McpFailure catch (failure) {
      final write = name == 'notion.append' || name == 'notion.create_page';
      if (write &&
          const {
            'mcp_unreachable',
            'mcp_invalid_response',
            'mcp_too_large',
          }.contains(failure.code)) {
        rethrow; // May have been written: recorded as an unknown outcome.
      }
      return connectorFailed('notion_${failure.code.replaceFirst('mcp_', '')}');
    } on ConnectorFailure catch (failure) {
      return connectorFailed(
        'notion_${failure.code}',
        message: failure.code == 'unauthorized'
            ? 'Notion refused the sign-in. Tell the user to reconnect Notion under Connectors.'
            : null,
      );
    }
  }
}

typedef NotionCall =
    Future<({String text, bool failed})> Function(
      String tool,
      Map<String, dynamic> args,
    );

/// Nova's flat tool → the Notion MCP tool and its arguments. Null when the
/// arguments are not usable.
({String tool, Map<String, dynamic> args})? notionRemoteCall(
  String name,
  Map<String, dynamic> a,
) {
  String s(String key) => argText(a, key);
  switch (name) {
    case 'notion.search':
      return s('query').isEmpty
          ? null
          : (
              tool: 'notion-search',
              args: {'query': s('query'), 'query_type': 'internal'},
            );
    case 'notion.fetch':
      final id = notionPageId(s('page'));
      return id == null ? null : (tool: 'notion-fetch', args: {'id': id});
    case 'notion.append':
      final page = notionPageId(s('page'));
      if (page == null || s('content').isEmpty) return null;
      return (
        tool: 'notion-update-page',
        args: {
          'page_id': page,
          'command': 'insert_content',
          'content': s('content'),
          'position': {'type': 'end'},
        },
      );
    case 'notion.create_page':
      if (s('title').isEmpty) return null;
      final parent = notionPageId(s('parent'));
      return (
        tool: 'notion-create-pages',
        args: {
          'pages': [
            {
              'properties': {'title': s('title')},
              if (s('content').isNotEmpty) 'content': s('content'),
            },
          ],
          if (parent != null)
            'parent': {'type': 'page_id', 'page_id': parent}
          else
            'creation_mode': 'draft',
        },
      );
  }
  return null;
}

/// The 32-hex page id inside a Notion link, a bare 32-hex id or a UUID, or
/// null. A trailing slash, query string or fragment on a link is ignored.
String? notionPageId(String raw) {
  var text = raw.trim();
  final cut = text.indexOf(RegExp(r'[?#]'));
  if (cut >= 0) text = text.substring(0, cut);
  text = text.replaceAll(RegExp(r'/+$'), '');
  final match = RegExp(
    r'([0-9a-fA-F]{32})$',
  ).firstMatch(text.replaceAll('-', ''));
  return match?[1]?.toLowerCase();
}
