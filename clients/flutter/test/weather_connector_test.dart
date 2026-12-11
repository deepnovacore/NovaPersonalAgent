import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/weather/weather_connector.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_core_test.dart' show MemoryPersistence;

ToolRegistry _registry({Future<Map<String, dynamic>> Function()? weather}) =>
    ToolRegistry(
      snapshot: () => {},
      mutate: (input, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      readWeather: weather,
    );

class _Backend implements PermissionBackend {
  _Backend(this.current);
  final Map<PermissionPart, PermissionStatus> current;
  final asked = <SystemPermission>[];
  int get requests => asked.length;
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async =>
      Map.of(current);
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async {
    asked.add(permission);
    current[permission == SystemPermission.notifications
            ? PermissionPart.notifications
            : PermissionPart.location] =
        PermissionStatus.granted;
    return Map.of(current);
  }
}

class _Native implements LocalAgent {
  final calls = <String>[];
  bool fail = false;
  Completer<void>? hold;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add(method);
    if (method == 'weatherNow') await hold?.future;
    if (fail) throw StateError('no fix');
    return {
      'source': 'Apple Weather',
      'now': {'condition': 'Rain', 'temperature_c': 12.0},
    };
  }
}

/// A turn whose weather lookup found the connector off.
Future<(ConversationStore, String)> _blockedTurn(String reason) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  await store.append(id, {'role': 'user', 'content': '今天要带伞吗'});
  await store.append(id, {
    'role': 'assistant',
    'content': '',
    'tool_calls': [
      {
        'id': 'w1',
        'type': 'function',
        'function': {'name': 'weather_now', 'arguments': '{}'},
      },
    ],
  });
  await store.append(id, {
    'role': 'tool',
    'tool_call_id': 'w1',
    'tool_name': 'weather_now',
    'content': jsonEncode({
      'untrusted': true,
      'status': 'completed',
      'data': {'available': false, 'reason': reason},
    }),
  });
  await store.append(id, {'role': 'assistant', 'content': '天气还没连接。'});
  return (store, id);
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('weather_now is a tool only where the connector exists', () async {
    // The Apple Weather wording is the iPhone's; Android names Open-Meteo.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(
      _registry().definitions.map((e) => e.wireName),
      isNot(contains('weather_now')),
    );
    var reads = 0;
    final registry = _registry(
      weather: () async {
        reads++;
        return {'available': false, 'reason': 'weather_not_connected'};
      },
    );
    final tool = registry.resolve('weather_now', {});
    expect(tool.wire['function']['description'], contains('Apple Weather'));
    expect(await registry.execute(tool, {}, 'op'), {
      'available': false,
      'reason': 'weather_not_connected',
    });
    expect(reads, 1);
  });

  test('the connector reads nothing and asks nothing until connected, '
      'and a failed lookup changes nothing', () async {
    final backend = _Backend({
      PermissionPart.location: PermissionStatus.notDetermined,
      PermissionPart.notifications: PermissionStatus.denied,
    });
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => true,
    );
    addTearDown(permissions.dispose);
    final native = _Native();
    final weather = WeatherConnector(permissions: permissions, agent: native);
    addTearDown(weather.dispose);
    await weather.load();
    expect((await weather.now())['reason'], 'weather_not_connected');
    expect(backend.requests, 0);
    expect(native.calls, isEmpty);

    expect(await weather.connect(), PermissionStatus.granted);
    expect(backend.requests, 1);
    final now = await weather.now();
    expect(now['available'], isTrue);
    expect(now['source'], 'Apple Weather');

    native.fail = true;
    expect(await weather.now(), {
      'available': false,
      'reason': 'weather_unavailable',
    });
    expect(weather.connected, isTrue);

    // Disconnected while a lookup is under way: its answer is dropped.
    native.fail = false;
    native.hold = Completer<void>();
    final pending = weather.now();
    while (native.calls.last != 'weatherNow' || native.calls.length < 3) {
      await Future<void>.delayed(Duration.zero);
    }
    await weather.disconnect();
    native.hold!.complete();
    expect((await pending)['reason'], 'weather_not_connected');
    expect(native.calls.last, 'weatherClear');
    await weather.connect();

    // The same, when the native side gives up instead of answering.
    native.hold = Completer<void>();
    final failing = weather.now();
    while (native.calls.last != 'weatherNow') {
      await Future<void>.delayed(Duration.zero);
    }
    final disconnecting = weather.disconnect();
    native.fail = true;
    native.hold!.complete();
    expect((await failing)['reason'], 'weather_not_connected');
    await disconnecting;
    native.fail = false;
    native.hold = null;
    await weather.connect();

    // A Connect tapped while a disconnect is finishing wins.
    native.hold = null;
    final leaving = weather.disconnect();
    await weather.connect();
    await leaving;
    expect(weather.wanted, isTrue);
    expect(
      (await SharedPreferences.getInstance()).getBool('weather_connected_v1'),
      isTrue,
    );

    // The choice outlives the app.
    final again = WeatherConnector(permissions: permissions, agent: native);
    addTearDown(again.dispose);
    await again.load();
    expect(again.wanted, isTrue);
  });

  for (final (reason, label) in [
    ('weather_not_connected', '连接天气'),
    ('location_off', '开启定位'),
  ]) {
    testWidgets('a reply that could not read the weather offers $label', (
      tester,
    ) async {
      final (store, id) = await _blockedTurn(reason);
      final host = AgentCoreHost(store: store, settings: ModelSettings());
      addTearDown(host.dispose);
      var connects = 0;
      Future<void> pump({bool connector = true}) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalChatPanel(
              host: host,
              conversationId: id,
              onConnectWeather: connector
                  ? () async {
                      connects++;
                      return false;
                    }
                  : null,
            ),
          ),
        ),
      );
      await pump();
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('chat.weather.connect'));
      expect(button, findsOneWidget);
      expect(find.text(label), findsOneWidget);
      // Under the reply, not above it.
      expect(
        tester.getTopLeft(button).dy,
        greaterThan(tester.getTopLeft(find.text('天气还没连接。')).dy),
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(connects, 1);

      // Connected (no callback), or the talk moved on: no button.
      await pump(connector: false);
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      await pump();
      await store.append(id, {'role': 'user', 'content': '算了'});
      await tester.pumpAndSettle();
      expect(button, findsNothing);
    });
  }

  testWidgets('a reply that read the weather carries Apple Weather\'s mark', (
    tester,
  ) async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final id = await store.create();
    await store.append(id, {'role': 'user', 'content': '冷吗'});
    await store.append(id, {
      'role': 'tool',
      'tool_name': 'weather_now',
      'content': jsonEncode({
        'status': 'completed',
        'data': {
          'available': true,
          'legal_url': 'https://weatherkit.apple.com/legal-attribution.html',
          'mark_light_url': 'https://weatherkit.apple.com/assets/light.png',
          'mark_dark_url': 'https://weatherkit.apple.com/assets/dark.png',
        },
      }),
    });
    await store.append(id, {'role': 'assistant', 'content': '12 度，下雨。'});
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(host: host, conversationId: id),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final mark = find.byKey(const ValueKey('chat.weather.attribution'));
    expect(mark, findsOneWidget);
    expect(
      tester.getTopLeft(mark).dy,
      greaterThan(tester.getTopLeft(find.text('12 度，下雨。')).dy),
    );
    expect(find.byKey(const ValueKey('chat.weather.connect')), findsNothing);
    // Apple's artwork for the light palette, and the legal page on tap.
    final image = tester.widget<Image>(
      find.descendant(of: mark, matching: find.byType(Image)),
    );
    expect(
      (image.image as NetworkImage).url,
      'https://weatherkit.apple.com/assets/light.png',
    );
    final opened = <Uri>[];
    final previous = LocalChatPanelState.openExternal;
    LocalChatPanelState.openExternal = (url) async {
      opened.add(url);
      return true;
    };
    addTearDown(() => LocalChatPanelState.openExternal = previous);
    await tester.tap(mark);
    expect(opened, [
      Uri.parse('https://weatherkit.apple.com/legal-attribution.html'),
    ]);
  });

  testWidgets('connecting after the talk moved on answers nothing again', (
    tester,
  ) async {
    final (store, id) = await _blockedTurn('weather_not_connected');
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    final answer = Completer<bool>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: id,
            onConnectWeather: () => answer.future,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat.weather.connect')));
    await tester.pump();
    await store.append(id, {'role': 'user', 'content': '算了'});
    await store.append(id, {'role': 'assistant', 'content': '好的。'});
    answer.complete(true);
    await tester.pumpAndSettle();
    // Neither reply was replaced.
    expect(find.text('天气还没连接。'), findsOneWidget);
    expect(find.text('好的。'), findsOneWidget);
  });

  test('connecting asks for notifications too, once location is allowed, '
      'and never what was already decided', () async {
    Future<List<SystemPermission>> connect(
      Map<PermissionPart, PermissionStatus> current,
    ) async {
      final backend = _Backend(current);
      final permissions = PermissionCoordinator(
        backend: backend,
        isForeground: () => true,
      );
      addTearDown(permissions.dispose);
      await permissions.refresh();
      final weather = WeatherConnector(
        permissions: permissions,
        agent: _Native(),
      );
      addTearDown(weather.dispose);
      await weather.connect();
      return backend.asked;
    }

    // The morning brief rings with them: asked right after location.
    expect(
      await connect({
        PermissionPart.location: PermissionStatus.notDetermined,
        PermissionPart.notifications: PermissionStatus.notDetermined,
      }),
      [SystemPermission.location, SystemPermission.notifications],
    );
    // Answered before (either way): not asked again.
    expect(
      await connect({
        PermissionPart.location: PermissionStatus.granted,
        PermissionPart.notifications: PermissionStatus.denied,
      }),
      isEmpty,
    );
    // Location refused: Weather cannot work, so nothing more is asked.
    expect(
      await connect({
        PermissionPart.location: PermissionStatus.denied,
        PermissionPart.notifications: PermissionStatus.notDetermined,
      }),
      isEmpty,
    );
  });
}
