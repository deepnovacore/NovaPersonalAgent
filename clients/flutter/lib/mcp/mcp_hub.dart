import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../agent_core/tool_registry.dart';
import '../agent_core/web_search.dart';
import 'didi_trips.dart';
import 'mcp_client.dart';
import 'place_names.dart';
import 'qq_docs_files.dart';
import 'mcp_tool_source.dart';

/// Every remote MCP server NearSide talks to. With an Alibaba Bailian key saved,
/// web search and Amap are connected without further setup; other servers are
/// added by address in settings.
final class McpHub extends ChangeNotifier implements ExternalToolSource {
  McpHub({
    required this.directory,
    required this.bailianKey,
    this.storage = const FlutterSecureStorage(),
    this.connect,
  });

  static const storageKey = 'nova.mcp.servers.v1';
  static const serverLimit = 6;
  static const bailianEndpoint =
      'https://dashscope.aliyuncs.com/compatible-mode/v1';

  /// Where each built-in service is switched on for a Bailian account.
  static const bailianConsole = 'https://bailian.console.aliyun.com/?tab=mcp';

  final Future<Directory> Function() directory;
  final Future<String?> Function() bailianKey;
  final FlutterSecureStorage storage;
  final McpClient Function(McpServer)? connect;
  List<McpToolSource> _sources = const [];
  var _generation = 0;
  bool _disposed = false;
  bool hasBailianKey = false;

  List<McpToolSource> get sources => List.unmodifiable(_sources);

  /// The user's own Amap Web Service key, kept on this phone only.
  static const amapKeyStorage = 'nova.amap.key.v1';

  /// Where the user makes that key: the Amap console's app list (after
  /// sign-in), where an app gets a key whose platform is Web Service. Web
  /// (JS API), iOS and Android keys do not work here.
  static const amapKeyPage = 'https://console.amap.com/dev/key/app';

  /// Whether Amap runs on the user's own key rather than Bailian's.
  bool hasOwnAmapKey = false;

  /// Bailian's search and Amap, with [amapKey] Amap goes to Amap's own hosted
  /// server instead; it keeps the id `amap`, so the Map skill, its links and
  /// its quota state stay as they are. Either key alone is enough for Amap.
  static List<McpServer> builtin(
    String? key, {
    String? amapKey,
    Map<KeyedService, String> keys = const {},
  }) => [
    if (key != null && key.isNotEmpty)
      for (final (id, name, path) in const [
        ('search', 'web search', 'WebSearch'),
        ('amap', 'Amap maps', 'amap-maps'),
      ])
        if (id != 'amap' || amapKey == null || amapKey.isEmpty)
          McpServer(
            id: id,
            name: name,
            endpoint: Uri.parse(
              'https://dashscope.aliyuncs.com/api/v1/mcps/$path/mcp',
            ),
            headers: {'Authorization': 'Bearer $key'},
            builtin: true,
            keyFailure: id == 'amap' ? amapKeyFailure : null,
            decorate: id == 'amap' ? PlaceNames.decorate : null,
          ),
    if (amapKey != null && amapKey.isNotEmpty) ownAmap(amapKey),
    for (final MapEntry(key: service, value: serviceKey) in keys.entries)
      if (serviceKey.isNotEmpty) service.server(serviceKey),
  ];

  static McpServer ownAmap(String key) => McpServer(
    id: 'amap',
    name: 'Amap maps',
    endpoint: Uri.https('mcp.amap.com', '/mcp', {'key': key}),
    builtin: true,
    keyFailure: amapKeyFailure,
    decorate: PlaceNames.decorate,
  );

  /// Saves the user's own Amap key after one successful read of its tools.
  /// Throws [McpFailure] when it is malformed or refused.
  Future<void> setAmapKey(String key) async {
    final trimmed = key.trim();
    if (!RegExp(r'^[A-Za-z0-9]{16,64}$').hasMatch(trimmed)) {
      throw const McpFailure('mcp_invalid_endpoint');
    }
    final probe = (connect ?? _defaultConnect)(ownAmap(trimmed));
    try {
      await probe.listTools();
      // Listing works for any key; one small lookup is what checks it.
      final check = await probe.callTool('maps_ip_location', {
        'ip': '114.114.114.114',
      });
      // An unrecognised failure is still no proof the key works. A key made
      // for another platform (Web JS API, iOS, Android) is the usual
      // mistake: say so.
      final failure = !check.failed
          ? null
          : check.text.contains('USERKEY_PLAT_NOMATCH')
          ? 'mcp_amap_wrong_platform'
          : amapKeyFailure(check.text) ?? 'mcp_error';
      if (failure != null) throw McpFailure(failure);
    } finally {
      probe.close();
    }
    if (_disposed) return;
    await storage.write(key: amapKeyStorage, value: trimmed);
    await _switchAmap();
  }

  /// Back to Bailian: the user's own key is deleted.
  Future<void> clearAmapKey() async {
    await storage.delete(key: amapKeyStorage);
    await _switchAmap();
  }

  final _serviceKeys = <KeyedService>{};

  /// Whether the user saved their own key for [service].
  bool hasKey(KeyedService service) => _serviceKeys.contains(service);

  /// The keyed services as connectors of the chat's skills, by id, and
  /// whether each has a key.
  Map<String, bool> get connectorStates => {
    for (final service in KeyedService.values) service.id: hasKey(service),
  };

  /// Saves the user's key for [service] after one successful read of its
  /// tools and one small call. Throws [McpFailure] when it is malformed or
  /// refused.
  Future<void> setServiceKey(KeyedService service, String key) async {
    final trimmed = key.trim();
    if (!RegExp(r'^[A-Za-z0-9]{16,64}$').hasMatch(trimmed)) {
      throw const McpFailure('mcp_invalid_endpoint');
    }
    final server = service.server(trimmed);
    final probe = (connect ?? _defaultConnect)(server);
    try {
      await probe.listTools();
      final (tool, arguments) = service.check;
      final check = await probe.callTool(tool, arguments);
      // An unrecognised failure is still no proof the key works.
      final failure = check.failed
          ? server.keyFailure?.call(check.text) ?? 'mcp_error'
          : null;
      if (failure != null) throw McpFailure(failure);
    } finally {
      probe.close();
    }
    if (_disposed) return;
    await storage.write(key: service.storageKey, value: trimmed);
    await _dropCache(service.id);
    // Pinned before this returns, so the chat's next request already has
    // the tools instead of waiting for the background refresh.
    final source = _sources.where((s) => s.server.id == service.id).firstOrNull;
    if (source == null || source.definitions.isNotEmpty) return;
    await source.refresh();
    if (!_disposed) notifyListeners();
  }

  Future<void> clearServiceKey(KeyedService service) async {
    await storage.delete(key: service.storageKey);
    await _dropCache(service.id);
  }

  Future<void> _dropCache(String id) async {
    try {
      await File('${(await directory()).path}/$id.json').delete();
    } catch (_) {}
    await reload();
  }

  /// The two sources offer different tool lists; the user chose the switch,
  /// so the old cached list goes instead of asking to review the new one.
  Future<void> _switchAmap() => _dropCache('amap');

  /// The saved servers; storage that can't be read or parsed reads as none.
  Future<List<McpServer>> customServers() async {
    try {
      return await _savedServers();
    } catch (_) {
      return const [];
    }
  }

  /// Like [customServers], but a failed read throws: a write built on it
  /// must never take an unreadable list for an empty one.
  Future<List<McpServer>> _savedServers() async {
    final saved = jsonDecode(await storage.read(key: storageKey) ?? '[]');
    return [
      for (final entry in saved is List ? saved : const [])
        if (entry is Map &&
            entry['id'] is String &&
            McpServer.idPattern.hasMatch(entry['id'] as String) &&
            entry['name'] is String &&
            entry['endpoint'] is String &&
            Uri.tryParse(entry['endpoint'] as String) != null)
          McpServer(
            id: entry['id'] as String,
            name: entry['name'] as String,
            endpoint: Uri.parse(entry['endpoint'] as String),
            headers: {
              for (final header
                  in (entry['headers'] as Map? ?? const {}).entries)
                if (header.value is String)
                  '${header.key}': header.value as String,
            },
          ),
    ].take(serverLimit).toList();
  }

  /// Saves a server by address after one successful read of its tools.
  /// Throws [McpFailure] when the address is unusable or does not answer.
  Future<void> addServer(
    String name,
    String endpoint, {
    Map<String, String> headers = const {},
  }) async {
    final uri = Uri.tryParse(endpoint.trim());
    final label = name.trim();
    final servers = await _savedServers();
    if (uri == null ||
        label.isEmpty ||
        label.length > 40 ||
        servers.length >= serverLimit ||
        headers.length > 8 ||
        headers.entries.any(
          (e) =>
              !RegExp(r"^[A-Za-z0-9!#$%&'*+.^_`|~-]{1,64}$").hasMatch(e.key) ||
              e.value.isEmpty ||
              e.value.length > 4096 ||
              e.value.contains(RegExp(r'[\r\n]')),
        )) {
      throw const McpFailure('mcp_invalid_endpoint');
    }
    final random = Random.secure();
    final server = McpServer(
      id: 'c${List.generate(7, (_) => random.nextInt(36).toRadixString(36)).join()}',
      name: label,
      endpoint: uri,
      headers: headers,
    );
    final probe = (connect ?? _defaultConnect)(server);
    try {
      await probe.listTools();
    } finally {
      probe.close();
    }
    // The Space may have changed during the probe: this hub is gone.
    if (_disposed) return;
    await _write([...servers, server]);
    await reload();
  }

  Future<void> removeServer(String id) async {
    // Unreadable storage refuses the removal rather than saving an empty list.
    await _write([
      for (final server in await _savedServers())
        if (server.id != id) server,
    ]);
    try {
      await File('${(await directory()).path}/$id.json').delete();
    } catch (_) {}
    await reload();
  }

  Future<void> _write(List<McpServer> servers) => storage.write(
    key: storageKey,
    value: jsonEncode([
      for (final server in servers)
        {
          'id': server.id,
          'name': server.name,
          'endpoint': '${server.endpoint}',
          'headers': server.headers,
        },
    ]),
  );

  static McpClient _defaultConnect(McpServer server) =>
      McpClient(server.endpoint, headers: server.headers);

  /// Rebuilds the server list, shows cached tools at once and then asks each
  /// server for its current list in the background. Never throws: without
  /// storage (or a key) there are simply no remote tools.
  Future<void> reload() async {
    if (_disposed) return;
    final generation = ++_generation;
    String? key, amapKey;
    final keys = <KeyedService, String>{};
    var sources = <McpToolSource>[];
    try {
      try {
        key = await bailianKey();
      } catch (_) {}
      try {
        amapKey = await storage.read(key: amapKeyStorage);
      } catch (_) {}
      for (final service in KeyedService.values) {
        try {
          final saved = await storage.read(key: service.storageKey);
          if (saved != null && saved.isNotEmpty) keys[service] = saved;
        } catch (_) {}
      }
      final servers = [
        ...builtin(key, amapKey: amapKey, keys: keys),
        ...await customServers(),
      ];
      final root = servers.isEmpty ? null : await directory();
      sources = [
        for (final server in servers)
          McpToolSource(
            server,
            File('${root!.path}/${server.id}.json'),
            connect: connect,
          ),
      ];
      await Future.wait(sources.map((source) => source.open()));
    } catch (_) {
      sources = [];
    }
    if (generation != _generation || _disposed) {
      for (final source in sources) {
        source.close();
      }
      return;
    }
    for (final old in _sources) {
      for (final source in sources) {
        source.adopt(old);
      }
      old.close();
    }
    hasBailianKey = key != null && key.isNotEmpty;
    hasOwnAmapKey = amapKey != null && amapKey.isNotEmpty;
    _serviceKeys
      ..clear()
      ..addAll(keys.keys);
    _sources = sources;
    notifyListeners();
    unawaited(
      Future.wait(sources.map((source) => source.refresh())).then((_) {
        if (generation == _generation && !_disposed) notifyListeners();
      }),
    );
  }

  /// Pins the tools the user reviewed on [source]. A reload may have replaced
  /// the source since, so the live one for that server is used; false when
  /// its offer is no longer the one [reviewed] (default: what [source] offered).
  Future<bool> acceptUpdate(McpToolSource source, [String? reviewed]) async {
    final digest = reviewed ?? source.offerDigest;
    final live = _sources.where((s) => s.server.id == source.server.id);
    if (digest == null || live.isEmpty) return false;
    final accepted = await live.first.acceptUpdate(digest);
    if (accepted && !_disposed) notifyListeners();
    return accepted;
  }

  void _changed() => notifyListeners();

  McpToolSource? get _bailianSearch => _sources
      .where((e) => e.server.builtin && e.server.id == 'search')
      .firstOrNull;

  /// The user's own Bailian search as a place `web.search` asks first.
  /// Without a key, or before the account has the service switched on, it
  /// reports itself as not set up and the next source is asked.
  late final WebSearchSource searchSource = _BailianSearch(this);

  /// Bailian search is reached through `web.search`, so the model is not
  /// shown a second search tool beside it.
  @override
  List<ToolDefinition> get definitions => [
    for (final source in _sources)
      if (source != _bailianSearch) ...source.definitions,
  ];

  @override
  Future<Map<String, dynamic>> execute(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    for (final source in _sources) {
      if (name.startsWith('mcp.${source.server.id}.')) {
        final before = source.status;
        final result = await source.execute(name, arguments);
        if (source.status != before && !_disposed) notifyListeners();
        return result;
      }
    }
    throw StateError('tool_not_allowed');
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    for (final source in _sources) {
      source.close();
    }
    super.dispose();
  }
}

final class _BailianSearch implements WebSearchSource {
  _BailianSearch(this.hub);
  final McpHub hub;

  @override
  String get id => 'bailian';

  @override
  Future<String?> search(String query, int count) async {
    final source = hub._bailianSearch;
    final tool = source?.pinnedTools
        .where((e) => (e['name'] as String).toLowerCase().contains('search'))
        .firstOrNull;
    if (source == null || tool == null) return null;
    final before = source.status;
    try {
      final answer = await source.call(tool['name'] as String, {
        'query': query,
        if (((tool['inputSchema'] as Map)['properties'] as Map?)?.containsKey(
              'count',
            ) ??
            false)
          'count': count,
      });
      if (!answer.failed) return answer.text;
      throw SearchFailure(
        WebSearch.saysLimited(answer.text) ? 'rate_limited' : 'unavailable',
      );
    } on McpFailure catch (failure) {
      // A key that may not search is the same as no key for this purpose.
      if (failure.code == 'mcp_unauthorized') return null;
      throw SearchFailure(
        failure.code == 'mcp_rate_limited' ? 'rate_limited' : 'unavailable',
      );
    } finally {
      if (source.status != before) hub._changed();
    }
  }
}

/// Services the user connects with a key of their own, generated on the
/// service's site. Each keeps a fixed id, so its cached tools, status and
/// skills survive a key change.
enum KeyedService {
  /// Tencent Docs (腾讯文档). The token goes as the bare `Authorization`
  /// value, not as a Bearer token. Of its 250 or so tools only the everyday
  /// ones are offered: find, read, create and append. Nothing deletes,
  /// moves or changes sharing.
  qqDocs(
    id: 'qqdocs',
    storageKey: 'nova.qqdocs.key.v1',
    check: ('get_user_info', {}),
  ),

  /// DiDi (滴滴出行). The key sits in the address. Only places, fares and the
  /// link that opens DiDi with the trip filled in: the user orders and pays
  /// there, so NearSide never orders or cancels a ride itself.
  didi(
    id: 'didi',
    storageKey: 'nova.didi.key.v1',
    check: ('maps_regeocode', {'location': '116.3975,39.9087'}),
  );

  const KeyedService({
    required this.id,
    required this.storageKey,
    required this.check,
  });

  final String id, storageKey;

  /// One cheap read that a refused key fails.
  final (String, Map<String, dynamic>) check;

  /// Where the user generates the key.
  String get keyPage => switch (this) {
    qqDocs => 'https://docs.qq.com/open/auth/mcp.html',
    didi => 'https://mcp.didichuxing.com/claw',
  };

  McpServer server(String key) => switch (this) {
    qqDocs => McpServer(
      id: id,
      name: 'Tencent Docs',
      endpoint: Uri.https('docs.qq.com', '/openapi/mcp'),
      headers: {'Authorization': key},
      builtin: true,
      allowedTools: _qqDocsTools,
      keyFailure: _qqDocsKeyFailure,
      decorate: QqDocsFiles().decorate,
      hint:
          "This acts on the user's own Tencent Docs account: create or change only what the user asked for. Put the link of each file you mention on its own line, copied as returned: the chat hides the links and shows them as a card with each file's name and type, so add no label such as Link: and do not list the files again by name.",
    ),
    didi => McpServer(
      id: id,
      name: 'DiDi',
      endpoint: Uri.https('mcp.didichuxing.com', '/mcp-servers', {'key': key}),
      builtin: true,
      allowedTools: _didiTools,
      decorate: DidiTrips().decorate,
      hint:
          'NearSide cannot order or cancel a ride. Take coordinates only from maps_textsearch. After taxi_estimate shows the fares, call taxi_generate_ride_app_link and give the user its App link: they confirm, order and pay in DiDi. Never say a ride was ordered. Every ride link must come from a taxi_generate_ride_app_link call made for this trip: never write, reuse or edit a DiDi link yourself. Put the App link on its own line, copied exactly as returned (including everything after #); the chat shows it as a card, so add no label such as "App:", do not repeat it, and leave out the mini program link. In the reply, show each ride type by its name with its fare and time only: never show product_category numbers (such as 191 or 201), estimate, trace or request ids, or other internal fields; pass them to the tools unchanged.',
    ),
  };
}

const _qqDocsTools = {
  'manage.search_file',
  'manage.recent_online_file',
  'manage.folder_list',
  'get_content',
  'smartcanvas.read',
  'sheet.get_sheet_info',
  'sheet.get_cell_data',
  'smartsheet.list_tables',
  'smartsheet.list_fields',
  'smartsheet.list_records',
  'create_smartcanvas_by_mdx',
  'doc.create_with_markdown',
  'create_mind_by_markdown',
  'manage.create_file',
  'sheet.set_range_value',
  'smartcanvas.edit',
  'doc.get_last_operable_pos',
  'doc.insert_markdown',
  'smartsheet.add_records',
  'smartsheet.update_records',
};

const _didiTools = {
  'maps_textsearch',
  'maps_regeocode',
  'taxi_estimate',
  'taxi_generate_ride_app_link',
};

/// Tencent Docs answers a refused token with HTTP 401, but a token revoked
/// mid-session can come back inside a failed call as code 400006.
String? _qqDocsKeyFailure(String text) =>
    text.contains('400006') ? 'mcp_unauthorized' : null;
