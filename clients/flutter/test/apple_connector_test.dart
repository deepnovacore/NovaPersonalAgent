import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/apple_tools.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/system_prompt.dart' show musicSkillBody;
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/connector_approval.dart';
import 'package:nova_mobile/ui/connector_row.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/apple/apple_connector.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

class _Backend implements PermissionBackend {
  _Backend(this.current);
  final Map<PermissionPart, PermissionStatus> current;
  final asked = <SystemPermission>[];
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async =>
      Map.of(current);
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async {
    asked.add(permission);
    current[permission.parts.single] = PermissionStatus.granted;
    return Map.of(current);
  }
}

class _Native implements LocalAgent {
  final calls = <(String, Map<String, dynamic>)>[];
  String? failWith;
  Object? failDetails;
  Map<String, dynamic>? reply;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add((method, input));
    if (failWith != null) {
      throw PlatformException(code: failWith!, details: failDetails);
    }
    if (reply != null) return reply;
    return {
      'items': [
        {'name': 'Cafe'},
      ],
    };
  }
}

Future<(AppleConnector, _Backend, _Native)> _connector(
  AppleConnectorKind kind,
  Map<PermissionPart, PermissionStatus> statuses,
) async {
  final backend = _Backend(statuses);
  final permissions = PermissionCoordinator(
    backend: backend,
    isForeground: () => true,
  );
  addTearDown(permissions.dispose);
  await permissions.refresh();
  final native = _Native();
  final connector = AppleConnector(
    kind: kind,
    permissions: permissions,
    agent: native,
  );
  addTearDown(connector.dispose);
  return (connector, backend, native);
}

ToolRegistry _registry({
  Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? maps,
  Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? music,
  Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? alarms,
  Map<String, bool> Function()? connectors,
}) => ToolRegistry(
  snapshot: () => {},
  mutate: (input, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  appleMaps: maps,
  appleMusic: music,
  appleAlarms: alarms,
  connectors: connectors,
);

class _Reply extends ModelClient {
  int streams = 0;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    streams++;
    yield {'content': '已连接，继续。'};
  }
}

/// A turn whose skill_read answered that Maps is not connected.
Future<(ConversationStore, String)> _unconnectedTurn() async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  await store.append(id, {'role': 'user', 'content': '附近有咖啡店吗'});
  await store.append(id, {
    'role': 'assistant',
    'content': '',
    'tool_calls': [
      {
        'id': 's1',
        'type': 'function',
        'function': {'name': 'skill_read', 'arguments': '{"name":"map"}'},
      },
    ],
  });
  await store.append(id, {
    'role': 'tool',
    'tool_call_id': 's1',
    'tool_name': 'skill_read',
    'content': jsonEncode({
      'status': 'completed',
      'data': {
        'name': 'map',
        'available': false,
        'reason': 'needs_connection',
        'connector': 'maps',
      },
    }),
  });
  await store.append(id, {'role': 'assistant', 'content': '地图还没连接。'});
  return (store, id);
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('a connector that is off answers and asks nothing', () async {
    final (connector, backend, native) = await _connector(
      AppleConnectorKind.music,
      {PermissionPart.music: PermissionStatus.notDetermined},
    );
    expect(await connector.call('library', {}), {
      'available': false,
      'reason': 'music_not_connected',
    });
    expect(native.calls, isEmpty);
    expect(backend.asked, isEmpty);
  });

  test('Maps connects without asking iOS and runs its tools', () async {
    final (connector, backend, native) = await _connector(
      AppleConnectorKind.maps,
      {},
    );
    expect(connector.connected, isFalse);
    expect(await connector.connect(), PermissionStatus.granted);
    expect(backend.asked, isEmpty);
    expect(connector.connected, isTrue);
    final reply = await connector.call('search', {'query': 'cafe'});
    expect(reply['available'], isTrue);
    expect(reply['items'], isNotEmpty);
    expect(native.calls.single.$1, 'appleMaps');
    expect(native.calls.single.$2, {
      'tool': 'search',
      'args': {'query': 'cafe'},
    });
  });

  test(
    'Music asks iOS once, on Connect, and says when access is off',
    () async {
      final (connector, backend, native) = await _connector(
        AppleConnectorKind.music,
        {PermissionPart.music: PermissionStatus.notDetermined},
      );
      await connector.connect();
      expect(backend.asked, [SystemPermission.music]);
      expect(connector.connected, isTrue);

      backend.current[PermissionPart.music] = PermissionStatus.denied;
      expect(await connector.call('state', {}), {
        'available': false,
        'reason': 'music_permission_off',
      });
      expect(native.calls, isEmpty);
    },
  );

  test('Alarms below iOS 26 cannot be connected', () async {
    // The native side reports "unsupported", which the Dart side reads as
    // a permission this phone does not manage.
    final (connector, backend, native) = await _connector(
      AppleConnectorKind.alarms,
      {},
    );
    expect(connector.supported, isFalse);
    expect(await connector.connect(), PermissionStatus.unavailable);
    expect(connector.wanted, isFalse);
    expect(backend.asked, isEmpty);
    expect(native.calls, isEmpty);
  });

  test(
    'a refused write is reported as failed, with the native reason',
    () async {
      final (connector, _, native) = await _connector(
        AppleConnectorKind.alarms,
        {PermissionPart.alarms: PermissionStatus.granted},
      );
      await connector.connect();
      native.failWith = 'fire_date_in_past';
      expect(await connector.call('create', {}), {
        'available': true,
        'status': 'failed',
        'reason': 'fire_date_in_past',
      });
    },
  );

  test(
    'a failed catalogue search carries Apple\'s own error to the model',
    () async {
      final (connector, _, native) = await _connector(
        AppleConnectorKind.music,
        {PermissionPart.music: PermissionStatus.granted},
      );
      await connector.connect();
      native
        ..failWith = 'music_catalog_search_failed'
        ..failDetails =
            'MusicTokenRequestError.developerTokenRequestFailed: '
            'The operation couldn’t be completed.';
      expect(await connector.call('catalog_search', {'query': '晴天'}), {
        'available': true,
        'status': 'failed',
        'reason': 'music_catalog_search_failed',
        'detail':
            'MusicTokenRequestError.developerTokenRequestFailed: '
            'The operation couldn’t be completed.',
      });
      // No detail from the phone: none is made up.
      native
        ..failWith = 'native_operation_failed'
        ..failDetails = null;
      expect(
        await connector.call('catalog_search', {'query': '晴天'}),
        isNot(contains('detail')),
      );
    },
  );

  test(
    'without a subscription the search still answers, marked unplayable',
    () async {
      final (connector, _, native) = await _connector(
        AppleConnectorKind.music,
        {PermissionPart.music: PermissionStatus.granted},
      );
      await connector.connect();
      final song = {
        'id': 'catalog:song:1',
        'title': '晴天',
        'artist': '周杰伦',
        'album': '叶惠美',
      };
      native.reply = {
        'items': [song],
        'subscribed': false,
        'can_become_subscriber': true,
      };
      expect(await connector.call('catalog_search', {'query': '晴天'}), {
        'available': true,
        'items': [song],
        'subscribed': false,
        'can_become_subscriber': true,
      });
      final description = appleToolDescriptions['music.catalog_search']!;
      expect(description, contains('subscribed false'));
      expect(description, contains('subscription_unknown'));
      expect(description, contains('detail'));
      expect(musicSkillBody, contains('subscribed false'));
      expect(musicSkillBody, contains('music_open'));
    },
  );

  test('music_open hands over to the Music app after a confirm card', () async {
    final seen = <String>[];
    final registry = _registry(
      music: (tool, args) async {
        seen.add(tool);
        return {'status': 'handoff_requested'};
      },
    );
    final tool = registry.resolve('music_open', {});
    expect(tool.alwaysConfirm, isTrue);
    expect(tool.risk, 'write');
    expect(tool.wire['function']['description'], contains('Music app'));
    expect(await registry.execute(tool, {}, 'op'), isNotNull);
    expect(seen, ['open']);
    final zh = connectorApproval('music.open', {}, 'zh')!;
    expect(zh.title, '打开音乐 App？');
    expect(zh.verb, '打开音乐');
    expect(
      connectorApproval('music.open', {}, 'en')!.preview,
      contains('Music app'),
    );
  });

  test('disconnecting stops the tools and keeps the iOS answer', () async {
    final (connector, backend, _) = await _connector(AppleConnectorKind.music, {
      PermissionPart.music: PermissionStatus.granted,
    });
    await connector.connect();
    await connector.disconnect();
    expect(connector.wanted, isFalse);
    expect(backend.current[PermissionPart.music], PermissionStatus.granted);
    expect(
      (await connector.call('state', {}))['reason'],
      'music_not_connected',
    );
  });

  test('tools are defined only while their connector is connected', () {
    bool apple(ToolRegistry r, String prefix) =>
        r.definitions.any((e) => e.name.startsWith(prefix));
    // No callback: nothing, whatever the connectors say.
    expect(
      _registry(connectors: () => {'maps': true}).definitions
          .map((e) => e.name)
          .where((n) => n.startsWith(RegExp('maps|music|alarms'))),
      isEmpty,
    );
    final states = {'maps': true, 'music': false, 'alarms': true};
    final registry = _registry(
      maps: (tool, args) async => {'tool': tool},
      music: (tool, args) async => {'tool': tool},
      alarms: (tool, args) async => {'tool': tool},
      connectors: () => states,
    );
    expect(apple(registry, 'maps.'), isTrue);
    expect(apple(registry, 'alarms.'), isTrue);
    expect(apple(registry, 'music.'), isFalse);
    // Connecting later is seen by the same registry.
    states['music'] = true;
    states['maps'] = false;
    expect(apple(registry, 'music.'), isTrue);
    expect(apple(registry, 'maps.'), isFalse);
  });

  test(
    'what leaves NearSide, starts playing or sets an alarm is confirmed every time',
    () {
      final registry = _registry(
        maps: (tool, args) async => {},
        music: (tool, args) async => {},
        alarms: (tool, args) async => {},
      );
      final confirmed = {
        for (final tool in registry.definitions)
          if (tool.alwaysConfirm) tool.name,
      };
      expect(
        confirmed.where((n) => n.startsWith(RegExp('maps|music|alarms'))),
        {
          'maps.open',
          'music.play',
          'music.open',
          'alarms.create',
          'alarms.cancel',
        },
      );
      // The user's own plain commands: they change the phone but run at once.
      for (final plain in ['music.pause', 'music.seek']) {
        final tool = registry.definitions.firstWhere((e) => e.name == plain);
        expect(tool.risk, 'write');
        expect(tool.alwaysConfirm, isFalse);
      }
      for (final read in [
        'maps.search',
        'maps.geocode',
        'maps.directions',
        'music.library',
        'music.catalog_search',
        'music.state',
        'alarms.list',
      ]) {
        expect(
          registry.definitions.firstWhere((e) => e.name == read).risk,
          'read',
        );
        expect(confirmed, isNot(contains(read)));
      }
    },
  );

  test('a tool call reaches its connector under the short tool name', () async {
    final seen = <String>[];
    final registry = _registry(
      music: (tool, args) async {
        seen.add('$tool ${args['item_id']}');
        return {'started': true};
      },
    );
    final tool = registry.resolve('music_play', {'item_id': 'library:song:1'});
    expect(tool.wire['function']['description'], contains('music_library'));
    await registry.execute(tool, {'item_id': 'library:song:1'}, 'op');
    expect(seen, ['play library:song:1']);
  });

  test(
    'Apple reads and writes run again within a turn; reads are not kept',
    () async {
      final seen = <String>[];
      final persistence = MemoryPersistence();
      final journal = ToolJournal(persistence);
      await journal.open();
      final runner = ToolRunner(
        registry: _registry(
          music: (tool, args) async {
            seen.add(tool);
            return tool == 'library'
                ? {
                    'items': ['我的歌'],
                  }
                : {'status': 'n${seen.length}'};
          },
        ),
        journal: journal,
      );
      Future<Map<String, dynamic>> run(String call, String name) => runner.run(
        turnId: 'turn',
        callId: call,
        name: name,
        arguments: {},
        approve: (_) async => true,
      );
      expect((await run('a', 'music_state'))['data']['status'], 'n1');
      await run('b', 'music_pause');
      await run('c', 'music_pause');
      expect((await run('d', 'music_state'))['data']['status'], 'n4');
      await run('e', 'music_library');
      expect(seen, ['state', 'pause', 'pause', 'state', 'library']);
      expect(persistence.value ?? '', isNot(contains('我的歌')));
    },
  );

  const connectKey = ValueKey('chat.skill.connect.maps');

  testWidgets('a skill that needs a connection offers Connect and retries', (
    tester,
  ) async {
    final (store, id) = await _unconnectedTurn();
    final model = _Reply();
    final host = AgentCoreHost(
      store: store,
      settings: FixtureSettings(),
      clientFactory: () => model,
    );
    addTearDown(host.dispose);
    final asked = <String>[];
    var connected = false;
    Future<void> pump({bool withConnect = true}) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: id,
            onConnectSkill: withConnect
                ? (connector) async {
                    asked.add(connector);
                    return connected;
                  }
                : null,
          ),
        ),
      ),
    );
    await pump();
    await tester.pumpAndSettle();
    expect(find.byKey(connectKey), findsOneWidget);
    expect(find.text('连接地图'), findsOneWidget);
    // Under the reply, not above it.
    expect(
      tester.getTopLeft(find.byKey(connectKey)).dy,
      greaterThan(tester.getTopLeft(find.text('地图还没连接。')).dy),
    );

    // Refused or not yet connected: nothing is answered again.
    await tester.tap(find.byKey(connectKey));
    await tester.pumpAndSettle();
    expect(asked, ['maps']);
    expect(model.streams, 0);

    // Connected: the latest reply is answered again, as a new turn.
    connected = true;
    await tester.tap(find.byKey(connectKey));
    await tester.pumpAndSettle();
    expect(asked, ['maps', 'maps']);
    expect(model.streams, 1);
    expect(find.text('已连接，继续。'), findsOneWidget);
    // The old needs_connection answer is gone from the latest turn.
    expect(find.byKey(connectKey), findsNothing);

    // No connect flow offered: no button.
    final (store2, id2) = await _unconnectedTurn();
    final host2 = AgentCoreHost(store: store2, settings: FixtureSettings());
    addTearDown(host2.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(host: host2, conversationId: id2),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(connectKey), findsNothing);
  });

  testWidgets('Connect after the talk moved on answers nothing again', (
    tester,
  ) async {
    final (store, id) = await _unconnectedTurn();
    final model = _Reply();
    final host = AgentCoreHost(
      store: store,
      settings: FixtureSettings(),
      clientFactory: () => model,
    );
    addTearDown(host.dispose);
    final answer = Completer<bool>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: id,
            onConnectSkill: (_) => answer.future,
            canConnectSkill: (connector) => connector == 'maps',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(connectKey));
    await tester.pump();
    await store.append(id, {'role': 'user', 'content': '算了'});
    await store.append(id, {'role': 'assistant', 'content': '好的。'});
    answer.complete(true);
    await tester.pumpAndSettle();
    expect(model.streams, 0);
    expect(find.text('地图还没连接。'), findsOneWidget);
    expect(find.text('好的。'), findsOneWidget);
    expect(find.byKey(connectKey), findsNothing);
  });

  group('connector rows', () {
    Future<List<ConnectorItem>> rows(
      Map<PermissionPart, PermissionStatus> statuses,
    ) async {
      final backend = _Backend(statuses);
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      addTearDown(permissions.dispose);
      await permissions.refresh();
      final apple = {
        for (final kind in AppleConnectorKind.values)
          kind: AppleConnector(kind: kind, permissions: permissions)..load(),
      };
      addTearDown(() {
        for (final c in apple.values) {
          c.dispose();
        }
      });
      return systemConnectorItems(permissions, language: 'zh', apple: apple);
    }

    test('Maps is named 地图; Alarms has no row below iOS 26', () async {
      final items = await rows({
        PermissionPart.music: PermissionStatus.notDetermined,
        PermissionPart.alarms: PermissionStatus.unavailable,
      });
      final titles = {for (final i in items) i.id: i.title};
      expect(titles['maps'], '地图');
      expect(titles['music'], '音乐');
      expect(titles.containsKey('alarms'), isFalse);
      expect(titles.values, isNot(contains('苹果地图')));
      expect(
        items.firstWhere((i) => i.id == 'maps').end,
        isA<ConnectorConnect>(),
      );
    });

    test('Alarms has its row where iOS 26 supports it', () async {
      final items = await rows({
        PermissionPart.music: PermissionStatus.notDetermined,
        PermissionPart.alarms: PermissionStatus.notDetermined,
      });
      expect(items.map((i) => i.id), containsAll(['maps', 'music', 'alarms']));
    });
  });

  group('confirm cards', () {
    test('an alarm card shows the calendar card\'s relative time', () {
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      final at = DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 7, 30);
      final card = connectorApproval('alarms.create', {
        'operation_id': 'op-12345678',
        'title': '起床',
        'fire_date': at.toIso8601String(),
      }, 'zh');
      expect(card!.title, contains('起床'));
      expect(card.preview, matches(RegExp(r'时间：明天\(周.\)07:30')));
    });

    group('connectorWhen', () {
      // Thursday 2026-12-03, 09:00 local.
      final now = DateTime(2026, 12, 3, 9);
      String? when(DateTime at, String lang, {DateTime? end}) => connectorWhen(
        at.toIso8601String(),
        end?.toIso8601String(),
        lang,
        now: now,
      );

      test('today, tomorrow and the day after', () {
        expect(when(DateTime(2026, 12, 3, 18), 'zh'), '今天(周四)18:00');
        expect(when(DateTime(2026, 12, 4, 7, 30), 'zh'), '明天(周五)07:30');
        expect(when(DateTime(2026, 12, 5, 7, 30), 'zh'), '后天(周六)07:30');
        expect(when(DateTime(2026, 12, 3, 18), 'en'), 'Today (Thu) 18:00');
        expect(
          when(DateTime(2026, 12, 4, 7, 30), 'en'),
          'Tomorrow (Fri) 07:30',
        );
        expect(
          when(DateTime(2026, 12, 5, 7, 30), 'en'),
          'Day after tomorrow (Sat) 07:30',
        );
      });

      test('a later date and another year', () {
        expect(when(DateTime(2026, 12, 7, 7, 30), 'zh'), '12月7日(周一) 07:30');
        expect(when(DateTime(2027, 1, 5, 7, 30), 'zh'), '2027年1月5日(周二) 07:30');
        expect(
          when(DateTime(2026, 12, 7, 7, 30), 'en'),
          '2026-12-07 (Mon) 07:30',
        );
        expect(
          when(DateTime(2027, 1, 5, 7, 30), 'en'),
          '2027-01-05 (Tue) 07:30',
        );
      });

      test('a time already past stays absolute', () {
        expect(when(DateTime(2026, 12, 3, 8), 'zh'), '12月3日 08:00');
        expect(when(DateTime(2026, 11, 28, 15), 'zh'), '11月28日 15:00');
        expect(when(DateTime(2025, 11, 28, 15), 'zh'), '2025年11月28日 15:00');
        expect(when(DateTime(2026, 11, 28, 15), 'en'), '2026-11-28 15:00');
      });

      test('ranges', () {
        expect(
          when(DateTime(2026, 12, 4, 15), 'zh', end: DateTime(2026, 12, 4, 16)),
          '明天(周五)15:00–16:00',
        );
        expect(
          when(DateTime(2026, 12, 4, 23), 'zh', end: DateTime(2026, 12, 5, 1)),
          '明天(周五)23:00 – 后天(周六)01:00',
        );
        expect(connectorWhen('nope', null, 'zh', now: now), isNull);
      });
    });

    test('a play card says where the song comes from', () {
      final library = connectorApproval('music.play', {
        'item_id': 'library:song:12345',
      }, 'zh');
      final catalogue = connectorApproval('music.play', {
        'item_id': 'catalog:song:12345',
      }, 'en');
      expect(library!.preview, contains('我的资料库'));
      expect(catalogue!.preview, contains('needs a subscription'));
    });
  });
}
