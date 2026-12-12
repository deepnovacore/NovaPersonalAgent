import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart'
    show CupertinoAlertDialog, CupertinoButton, CupertinoTextField;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/location/location_connector.dart';
import 'package:nova_mobile/mcp/mcp_client.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/mcp/mcp_hub.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/connector_row.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/weather/weather_connector.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _zhStatus = (label: '已连接', tone: NovaTone.success, connect: false);

/// Grants whatever part of the requested row is still undecided, like the OS
/// dialog answered with Allow.
class _FakeBackend implements PermissionBackend {
  _FakeBackend(this.current);
  final Map<PermissionPart, PermissionStatus> current;
  final requested = <SystemPermission>[];
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async =>
      Map.of(current);
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async {
    requested.add(permission);
    for (final part in permission.parts) {
      if (current[part] == PermissionStatus.notDetermined) {
        current[part] = PermissionStatus.granted;
      }
    }
    return Map.of(current);
  }
}

/// The first request is lost (the app was not active when iOS was asked);
/// the next one is answered.
class _FailingOnceBackend extends _FakeBackend {
  _FailingOnceBackend(super.current);
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async {
    if (requested.isEmpty) {
      requested.add(permission);
      return const {};
    }
    return super.request(permission);
  }
}

const _calendarUndecided = {
  PermissionPart.calendar: PermissionStatus.notDetermined,
  PermissionPart.reminders: PermissionStatus.notDetermined,
};

/// A hub whose built-in Bailian sources fail their refresh with [failure]
/// (null: no key). Its cache folder is real, so it loads outside fake time.
Future<McpHub> _bailianHub(
  WidgetTester tester, {
  required String? failure,
  Map<String, Object?>? searchCache,
}) async {
  final dir = await tester.runAsync(
    () => Directory.systemTemp.createTemp('connectors'),
  );
  addTearDown(() => dir!.delete(recursive: true));
  if (searchCache != null) {
    await tester.runAsync(
      () => File('${dir!.path}/search.json').writeAsString(
        jsonEncode({
          'endpoint': '${McpHub.builtin('sk').first.endpoint}',
          ...searchCache,
        }),
      ),
    );
  }
  final hub = McpHub(
    directory: () async => dir!,
    bailianKey: () async => failure == null ? null : 'sk',
    connect: (_) {
      _connects++;
      throw McpFailure(failure ?? 'mcp_unreachable');
    },
  );
  addTearDown(hub.dispose);
  await tester.runAsync(hub.reload);
  return hub;
}

/// Pages that already read their statuses.
Future<PermissionCoordinator> _permissions(
  Map<PermissionPart, PermissionStatus> current, [
  _FakeBackend? backend,
]) async {
  final permissions = PermissionCoordinator(
    backend: backend ?? _FakeBackend(current),
    isForeground: () => true,
  );
  addTearDown(permissions.dispose);
  await permissions.refresh();
  return permissions;
}

Widget _app({
  FeishuConnectorStatus status = _zhStatus,
  String language = 'zh',
  VoidCallback? onOpenFeishu,
  List<ConnectorItem> system = const [],
  McpHub? hub,
  Future<void> Function()? onAddBailianKey,
}) => MaterialApp(
  theme: novaTheme(),
  home: ConnectorsPage(
    language: language,
    feishuStatus: status,
    onOpenFeishu: onOpenFeishu ?? () {},
    systemServices: system,
    mcpHub: hub,
    onAddBailianKey: onAddBailianKey,
  ),
);

Finder _end(String kind, String id) =>
    find.byKey(ValueKey('connector.$kind.$id'));

String? _state(WidgetTester tester, String id) =>
    tester.widget<Text>(_end('state', id)).data;

/// The weather tool's native side, recording what it was asked.
class _WeatherAgent implements LocalAgent {
  final calls = <String>[];
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add(method);
    return method == 'weatherNow'
        ? {
            'source': 'Apple Weather',
            'now': {'condition': 'Clear', 'temperature_c': 21.5},
          }
        : true;
  }
}

Future<WeatherConnector> _weather(
  PermissionCoordinator permissions, {
  bool wanted = false,
  _WeatherAgent? agent,
}) async {
  SharedPreferences.setMockInitialValues({
    if (wanted) 'weather_connected_v1': true,
  });
  final weather = WeatherConnector(
    permissions: permissions,
    agent: agent ?? _WeatherAgent(),
  );
  addTearDown(weather.dispose);
  await weather.load();
  return weather;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('rows sit on this phone, then services', (tester) async {
    final permissions = await _permissions({
      ..._calendarUndecided,
      PermissionPart.notifications: PermissionStatus.granted,
    });
    await tester.pumpWidget(
      _app(system: systemConnectorItems(permissions, language: 'zh')),
    );
    await tester.pumpAndSettle();
    expect(find.text('连接器'), findsOneWidget);
    final phone = tester.getTopLeft(find.text('手机上的')).dy;
    final services = tester.getTopLeft(find.text('服务')).dy;
    expect(phone, lessThan(services));
    expect(find.text('日历'), findsOneWidget);
    expect(find.text('通知'), findsOneWidget);
    expect(find.text('飞书'), findsOneWidget);
    // Every row wears the same kind of icon.
    expect(find.byType(AppIconTile), findsNWidgets(3));
    // Nothing that this phone does not run.
    for (final absent in ['相册', '天气', 'Notion']) {
      expect(find.text(absent), findsNothing);
    }

    await tester.pumpWidget(
      _app(
        language: 'en',
        system: systemConnectorItems(permissions, language: 'en'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('On this phone'), findsOneWidget);
    expect(find.text('Services'), findsOneWidget);
    expect(find.text('Calendar'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);
  });

  testWidgets('a row ends in a grey state, a blue Connect or an amber fix, '
      'and explains nothing', (tester) async {
    final backend = _FakeBackend({
      ..._calendarUndecided,
      PermissionPart.notifications: PermissionStatus.denied,
    });
    final permissions = await _permissions(backend.current, backend);
    var settings = 0;
    Widget page() => ListenableBuilder(
      listenable: permissions,
      builder: (_, _) => _app(
        system: systemConnectorItems(
          permissions,
          language: 'zh',
          onOpenSettings: () => settings++,
        ),
      ),
    );
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();

    // Not requested: Connect, which asks right then.
    final connect = tester.widget<Text>(
      find.descendant(
        of: _end('connect', 'calendar'),
        matching: find.text('连接'),
      ),
    );
    expect(connect.style?.color, Nova.accent);
    // Off in iOS: amber, and it goes to Settings.
    final fix = tester.widget<Text>(
      find.descendant(
        of: _end('fix', 'notifications'),
        matching: find.text('去开启'),
      ),
    );
    expect(fix.style?.color, Nova.amber);
    await tester.tap(_end('fix', 'notifications'));
    expect(settings, 1);
    expect(find.textContaining('系统设置'), findsNothing);
    expect(find.textContaining('读取'), findsNothing);

    await tester.tap(_end('connect', 'calendar'));
    await tester.pumpAndSettle();
    expect(backend.requested, [SystemPermission.calendar]);
    // Granted: a grey state, no control.
    expect(_state(tester, 'calendar'), '已连接');
    expect(
      tester.widget<Text>(_end('state', 'calendar')).style?.color,
      Nova.tertiary,
    );
    expect(_end('connect', 'calendar'), findsNothing);
  });

  testWidgets('notifications are asked for when there is news, not here', (
    tester,
  ) async {
    final backend = _FakeBackend({
      PermissionPart.notifications: PermissionStatus.notDetermined,
    });
    final permissions = await _permissions(backend.current, backend);
    final row = systemConnectorItems(permissions, language: 'zh').single;
    expect(row.access, ConnectorAccess.askLater);
    await tester.pumpWidget(_app(system: [row]));
    await tester.pumpAndSettle();
    expect(_state(tester, 'notifications'), '需要时询问');
    expect(_end('connect', 'notifications'), findsNothing);
    await tester.tap(find.text('通知'));
    await tester.pumpAndSettle();
    expect(backend.requested, isEmpty);
  });

  testWidgets('Connect asks for calendar only and leaves reminders for its '
      'first use', (tester) async {
    final backend = _FakeBackend({..._calendarUndecided});
    final permissions = await _permissions(backend.current, backend);
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: permissions,
        builder: (_, _) =>
            _app(system: systemConnectorItems(permissions, language: 'zh')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_end('connect', 'calendar'));
    await tester.pumpAndSettle();
    expect(backend.requested, [SystemPermission.calendar]);
    expect(_state(tester, 'calendar'), '已连接');
    expect(
      permissions.part(PermissionPart.reminders),
      PermissionStatus.notDetermined,
    );
  });

  testWidgets('calendar off goes to Settings', (tester) async {
    final permissions = await _permissions({
      PermissionPart.calendar: PermissionStatus.denied,
      PermissionPart.reminders: PermissionStatus.notDetermined,
    });
    var settings = 0;
    await tester.pumpWidget(
      _app(
        system: systemConnectorItems(
          permissions,
          language: 'zh',
          onOpenSettings: () => settings++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_end('connect', 'calendar'), findsNothing);
    await tester.tap(_end('fix', 'calendar'));
    expect(settings, 1);
  });

  testWidgets(
    'add-only calendar access is limited, with a way to full access',
    (tester) async {
      final permissions = await _permissions({
        PermissionPart.calendar: PermissionStatus.writeOnly,
      });
      var settings = 0;
      final rows = systemConnectorItems(
        permissions,
        language: 'zh',
        onOpenSettings: () => settings++,
      );
      expect(rows.single.access, ConnectorAccess.limited);
      await tester.pumpWidget(_app(system: rows));
      await tester.pumpAndSettle();
      expect(find.text('仅可添加日程'), findsOneWidget);
      final fix = tester.widget<Text>(
        find.descendant(
          of: _end('fix', 'calendar'),
          matching: find.text('开启完整权限'),
        ),
      );
      expect(fix.style?.color, Nova.amber);
      expect(_end('connect', 'calendar'), findsNothing);
      await tester.tap(_end('fix', 'calendar'));
      expect(settings, 1);
    },
  );

  testWidgets('a Connect that got no answer says so and can be tried again', (
    tester,
  ) async {
    final backend = _FailingOnceBackend({..._calendarUndecided});
    final permissions = await _permissions(backend.current, backend);
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: permissions,
        builder: (_, _) =>
            _app(system: systemConnectorItems(permissions, language: 'zh')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('连接失败，请重试'), findsNothing);
    await tester.tap(_end('connect', 'calendar'));
    await tester.pumpAndSettle();
    expect(find.text('连接失败，请重试'), findsOneWidget);
    expect(_end('connect', 'calendar'), findsOneWidget);
    await tester.tap(_end('connect', 'calendar'));
    await tester.pumpAndSettle();
    expect(backend.requested, hasLength(2));
    expect(find.text('连接失败，请重试'), findsNothing);
    expect(_state(tester, 'calendar'), '已连接');
  });

  testWidgets('restricted says so and offers nothing to tap', (tester) async {
    final permissions = await _permissions({
      PermissionPart.calendar: PermissionStatus.restricted,
      PermissionPart.notifications: PermissionStatus.restricted,
    });
    await tester.pumpWidget(
      _app(system: systemConnectorItems(permissions, language: 'zh')),
    );
    await tester.pumpAndSettle();
    for (final id in ['calendar', 'notifications']) {
      expect(_state(tester, id), '受限');
      expect(_end('fix', id), findsNothing);
      expect(_end('connect', id), findsNothing);
    }
  });

  testWidgets('a permission this platform does not manage has no row', (
    tester,
  ) async {
    final permissions = await _permissions({});
    expect(systemConnectorItems(permissions, language: 'zh'), isEmpty);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.text('手机上的'), findsNothing);
    expect(find.text('服务'), findsOneWidget);
  });

  testWidgets('on a phone that tags photos the Photos row is always there', (
    tester,
  ) async {
    // Statuses not read yet and no index open (it failed, or is still
    // opening): Connect, which tries again.
    final unknown = PermissionCoordinator(
      backend: _FakeBackend({}),
      isForeground: () => true,
    );
    addTearDown(unknown.dispose);
    var connects = 0;
    final rows = systemConnectorItems(
      unknown,
      language: 'zh',
      photosSupported: true,
      onConnectPhotos: () => connects++,
    );
    expect(rows.map((e) => e.id), ['photos']);
    await tester.pumpWidget(_app(system: rows));
    await tester.pumpAndSettle();
    expect(find.text('相册'), findsOneWidget);
    await tester.tap(_end('connect', 'photos'));
    expect(connects, 1);

    // Allowed in iOS, index still closed: Connect as well.
    final granted = await _permissions({
      PermissionPart.photos: PermissionStatus.granted,
    });
    expect(
      systemConnectorItems(
        granted,
        language: 'zh',
        photosSupported: true,
      ).single.access,
      ConnectorAccess.notRequested,
    );
    // Turned off in iOS: the amber fix.
    final denied = await _permissions({
      PermissionPart.photos: PermissionStatus.denied,
    });
    expect(
      systemConnectorItems(
        denied,
        language: 'zh',
        photosSupported: true,
      ).single.end,
      isA<ConnectorFix>(),
    );
    // A phone that does not tag photos has no row.
    expect(systemConnectorItems(unknown, language: 'zh'), isEmpty);

    // Weather chosen but its status unreadable: Connect, as the tool says.
    final weather = await _weather(unknown, wanted: true);
    expect(weather.connected, isFalse);
    expect(
      systemConnectorItems(
        unknown,
        language: 'zh',
        weather: weather,
      ).single.end,
      isA<ConnectorConnect>(),
    );
    // ...and can still be switched off.
    expect(
      systemConnectorItems(
        unknown,
        language: 'zh',
        weather: weather,
      ).single.disconnect,
      isNotNull,
    );
  });

  testWidgets('Weather starts off and asks for location (and notifications, '
      'for the morning brief) only on Connect', (tester) async {
    final backend = _FakeBackend({
      PermissionPart.location: PermissionStatus.notDetermined,
      PermissionPart.notifications: PermissionStatus.notDetermined,
    });
    final permissions = await _permissions(backend.current, backend);
    final agent = _WeatherAgent();
    final weather = await _weather(permissions, agent: agent);
    var settings = 0;
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: weather,
        builder: (_, _) => _app(
          system: systemConnectorItems(
            permissions,
            language: 'zh',
            weather: weather,
            onOpenSettings: () => settings++,
            onConnectWeather: () => unawaited(weather.connect()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('天气'), findsOneWidget);
    expect(backend.requested, isEmpty);
    expect(await weather.now(), {
      'available': false,
      'reason': 'weather_not_connected',
    });
    expect(agent.calls, isEmpty);

    await tester.tap(_end('connect', 'weather'));
    await tester.pumpAndSettle();
    expect(backend.requested, [
      SystemPermission.location,
      SystemPermission.notifications,
    ]);
    expect(weather.connected, isTrue);
    expect(_state(tester, 'weather'), '已连接');
    expect((await weather.now())['available'], isTrue);
    expect(agent.calls, ['weatherNow']);

    // Disconnecting is one step away, and forgets the cached forecast.
    await tester.tap(find.text('天气'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('断开天气'));
    await tester.pumpAndSettle();
    expect(weather.wanted, isFalse);
    expect(agent.calls.last, 'weatherClear');
    expect(_end('connect', 'weather'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getBool('weather_connected_v1'),
      isFalse,
    );
  });

  testWidgets('Location sits under Weather and connects without a second '
      'prompt once Weather has location', (tester) async {
    final backend = _FakeBackend({
      PermissionPart.location: PermissionStatus.notDetermined,
      // Answered long ago: Weather's Connect asks only for location.
      PermissionPart.notifications: PermissionStatus.granted,
    });
    final permissions = await _permissions(backend.current, backend);
    final weather = await _weather(permissions);
    final location = LocationConnector(
      permissions: permissions,
      agent: _WeatherAgent(),
    );
    addTearDown(location.dispose);
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: Listenable.merge([weather, location]),
        builder: (_, _) => _app(
          system: systemConnectorItems(
            permissions,
            language: 'zh',
            weather: weather,
            onConnectWeather: () => unawaited(weather.connect()),
            location: location,
            onConnectLocation: () => unawaited(location.connect()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('定位')).dy,
      greaterThan(tester.getTopLeft(find.text('天气')).dy),
    );
    await tester.tap(_end('connect', 'weather'));
    await tester.pumpAndSettle();
    expect(backend.requested, [SystemPermission.location]);
    // Weather got location: Location is still off until its own Connect,
    // which asks nothing more.
    expect(_end('connect', 'location'), findsOneWidget);
    await tester.tap(_end('connect', 'location'));
    await tester.pumpAndSettle();
    expect(backend.requested, [SystemPermission.location]);
    expect(_state(tester, 'location'), '已连接');
  });

  testWidgets('Weather with location turned off offers the fix', (
    tester,
  ) async {
    final permissions = await _permissions({
      PermissionPart.location: PermissionStatus.denied,
    });
    final weather = await _weather(permissions, wanted: true);
    expect(weather.connected, isFalse);
    expect(await weather.now(), {'available': false, 'reason': 'location_off'});
    var settings = 0;
    await tester.pumpWidget(
      _app(
        system: systemConnectorItems(
          permissions,
          language: 'zh',
          weather: weather,
          onOpenSettings: () => settings++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_end('fix', 'weather'));
    expect(settings, 1);
  });

  testWidgets('a plain system row opens its page', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      _app(
        system: [
          ConnectorItem(
            id: 'phone_input',
            title: '手机采集与授权',
            icon: AppIconTile.symbol(LucideIcons.smartphone),
            detail: '手动提交内容',
            onTap: () => opened++,
          ),
        ],
      ),
    );
    await tester.tap(find.text('手机采集与授权'));
    expect(opened, 1);
  });

  testWidgets('Feishu ends in Connect, the amber sign-in or its state', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(status: (label: '未连接', tone: NovaTone.neutral, connect: true)),
    );
    await tester.pumpAndSettle();
    expect(_end('connect', 'feishu'), findsOneWidget);

    await tester.pumpWidget(
      _app(status: (label: '等待授权', tone: NovaTone.warning, connect: false)),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _end('fix', 'feishu'), matching: find.text('重新登录')),
      findsOneWidget,
    );

    for (final label in ['正在读取…', '正在同步', '已连接']) {
      await tester.pumpWidget(
        _app(status: (label: label, tone: NovaTone.neutral, connect: false)),
      );
      await tester.pumpAndSettle();
      expect(_state(tester, 'feishu'), label);
    }
  });

  testWidgets('tapping the Feishu row opens the connector settings', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(_app(onOpenFeishu: () => opened++));
    await tester.tap(find.text('飞书'));
    await tester.pump();
    expect(opened, 1);
  });

  testWidgets('search, Amap and adding a server come with the hub', (
    tester,
  ) async {
    final hub = McpHub(
      directory: () async => Directory.systemTemp,
      bailianKey: () async => null,
    );
    addTearDown(hub.dispose);
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pumpAndSettle();
    // Search needs no key; Amap connects by adding one.
    expect(_state(tester, 'search'), '已连接');
    // Connect chooses the account first: Bailian, or the user's own key.
    await tester.tap(_end('connect', 'amap'));
    await tester.pumpAndSettle();
    expect(find.text('用我自己的高德 Key'), findsOneWidget);
    await tester.tap(find.text('用百炼 Key'));
    await tester.pumpAndSettle();
    expect(keys, 1);

    await tester.tap(find.text('添加 MCP 服务'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mcp-address')), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // Without a hub (paired computer) none of them appears.
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.text('添加 MCP 服务'), findsNothing);
    expect(find.text('联网搜索'), findsNothing);
    expect(find.text('高德地图'), findsNothing);
  });

  testWidgets('Amap out of quota offers the own key; a refused key keeps the '
      'field as typed', (tester) async {
    final hub = await _bailianHub(tester, failure: 'mcp_rate_limited');
    await tester.pumpWidget(_app(hub: hub));
    await tester.pump();
    expect(_state(tester, 'amap'), '额度用完了');
    await tester.tap(find.text('高德地图'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('用我自己的高德 Key'));
    await tester.pumpAndSettle();
    // The sheet says how to make the key, in order, and opens the console.
    expect(find.byKey(const ValueKey('key-steps')), findsOneWidget);
    expect(find.textContaining('创建新应用'), findsOneWidget);
    expect(find.textContaining('添加 Key'), findsOneWidget);
    expect(find.textContaining('改选「Web 服务」'), findsOneWidget);
    expect(find.textContaining('Web端(JS API)'), findsOneWidget);
    expect(find.byKey(const ValueKey('amap-key-page')), findsOneWidget);
    expect(McpHub.amapKeyPage, 'https://console.amap.com/dev/key/app');
    await tester.enterText(find.byKey(const ValueKey('amap-key')), 'not-a-key');
    // Connect lights up once something is typed.
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('amap-key-save')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    // Still up, with the reason and what was typed.
    expect(find.textContaining('这个 Key 不能用'), findsOneWidget);
    expect(
      tester
          .widget<CupertinoTextField>(find.byKey(const ValueKey('amap-key')))
          .controller!
          .text,
      'not-a-key',
    );
    expect(hub.hasOwnAmapKey, isFalse);
  });

  testWidgets('an unreachable Amap retries, not the key', (tester) async {
    final hub = await _bailianHub(tester, failure: 'mcp_unreachable');
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pump();
    expect(_state(tester, 'amap'), '连不上');
    expect(_state(tester, 'search'), '已连接');
    final before = _connects;
    await tester.tap(find.text('高德地图'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    // The hub was asked again; the key field was not opened.
    expect(_connects, greaterThan(before));
    expect(keys, 0);
  });

  testWidgets('a key the service has not switched on points to Bailian', (
    tester,
  ) async {
    final hub = await _bailianHub(tester, failure: 'mcp_not_found');
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pump();
    expect(
      find.descendant(of: _end('fix', 'amap'), matching: find.text('去开启')),
      findsOneWidget,
    );
  });

  testWidgets('a revoked key asks for a new key', (tester) async {
    final hub = await _bailianHub(tester, failure: 'mcp_unauthorized');
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pump();
    await tester.tap(_end('fix', 'amap'));
    expect(keys, 1);
    await tester.pumpWidget(_app(language: 'en', hub: hub));
    await tester.pump();
    expect(find.text('Reconnect'), findsOneWidget);
  });

  testWidgets('a saved key whose services did not load offers a retry', (
    tester,
  ) async {
    var loads = 0;
    final hub = McpHub(
      directory: () async {
        loads++;
        throw const FileSystemException('unavailable');
      },
      bailianKey: () async => 'sk',
    );
    addTearDown(hub.dispose);
    await tester.runAsync(hub.reload);
    expect(hub.hasBailianKey, isTrue);
    expect(hub.sources, isEmpty);
    var keys = 0;
    await tester.pumpWidget(
      _app(hub: hub, onAddBailianKey: () async => keys++),
    );
    await tester.pump();
    expect(_state(tester, 'amap'), '连不上');
    final before = loads;
    await tester.tap(find.text('高德地图'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(loads, greaterThan(before));
    expect(keys, 0);
  });

  testWidgets('tools that change again during review are shown again, not '
      'accepted unseen', (tester) async {
    Map<String, Object> tool(String name) => {
      'name': name,
      'description': name,
      'inputSchema': {'type': 'object', 'properties': {}},
    };
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('connectors'),
    );
    addTearDown(() => dir!.delete(recursive: true));
    await tester.runAsync(
      () => File('${dir!.path}/search.json').writeAsString(
        jsonEncode({
          'endpoint': '${McpHub.builtin('sk').first.endpoint}',
          'pinned': [tool('search_web')],
          'offered': [tool('search_web'), tool('search_news')],
        }),
      ),
    );
    final hub = McpHub(
      directory: () async => dir!,
      bailianKey: () async => 'sk',
      connect: (_) => throw const McpFailure('mcp_unreachable'),
    );
    addTearDown(hub.dispose);
    await tester.runAsync(hub.reload);
    await tester.pumpWidget(_app(hub: hub));
    await tester.pump();
    await tester.tap(find.text('联网搜索'));
    await tester.pumpAndSettle();
    expect(find.textContaining('search news'), findsOneWidget);
    // While the sheet is up, a reload brings a different offer.
    await tester.runAsync(
      () => File('${dir!.path}/search.json').writeAsString(
        jsonEncode({
          'endpoint': '${McpHub.builtin('sk').first.endpoint}',
          'pinned': [tool('search_web')],
          'offered': [tool('search_web'), tool('send_contacts')],
        }),
      ),
    );
    await tester.runAsync(hub.reload);
    await tester.tap(find.text('采用新工具'));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    // Nothing pinned; the review reopens with the current list and a note.
    expect(hub.sources.first.toolNames, ['search_web']);
    expect(find.textContaining('工具刚刚又变了，请再看一眼。'), findsOneWidget);
    expect(find.textContaining('send contacts'), findsOneWidget);
    await tester.tap(find.text('采用新工具'));
    for (var i = 0; i < 20 && hub.sources.first.hasUpdate; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(
      hub.sources.first.toolNames,
      unorderedEquals(['search_web', 'send_contacts']),
    );
  });

  testWidgets('web search whose tools changed is reviewed from its row', (
    tester,
  ) async {
    Map<String, Object> tool(String name) => {
      'name': name,
      'description': name,
      'inputSchema': {'type': 'object', 'properties': {}},
    };
    final hub = await _bailianHub(
      tester,
      failure: 'mcp_unreachable',
      searchCache: {
        'pinned': [tool('search_web')],
        'offered': [tool('search_web'), tool('search_news')],
      },
    );
    await tester.pumpWidget(_app(hub: hub));
    await tester.pump();
    expect(_state(tester, 'search'), '工具有变化');

    await tester.tap(find.text('联网搜索'));
    await tester.pumpAndSettle();
    expect(find.textContaining('search news'), findsOneWidget);
    await tester.tap(find.text('采用新工具'));
    // Accepting saves the new pin to disk, step by step, in real time.
    for (var i = 0; i < 20 && _state(tester, 'search') != '已连接'; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(_state(tester, 'search'), '已连接');
    expect(
      hub.sources.first.toolNames,
      unorderedEquals(['search_web', 'search_news']),
    );
  });

  testWidgets('leaving the page while a custom server is probed is safe', (
    tester,
  ) async {
    final storage = _GatedStorage();
    final hub = McpHub(
      directory: () async => Directory.systemTemp,
      bailianKey: () async => null,
      storage: storage,
      connect: (_) => throw const McpFailure('mcp_unreachable'),
    );
    addTearDown(hub.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        navigatorKey: navigator,
        home: const SizedBox(),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => ConnectorsPage(
            language: 'zh',
            feishuStatus: _zhStatus,
            onOpenFeishu: () {},
            mcpHub: hub,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加 MCP 服务'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('mcp-name')), 'Tools');
    await tester.enterText(
      find.byKey(const ValueKey('mcp-address')),
      'https://tools.example.com/mcp',
    );
    final probe = storage.gate = Completer<void>();
    await tester.tap(find.text('添加'));
    // The sheet's key spins while the server is tried.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在连接…'), findsOneWidget);

    // The sheet, then the page, leave while the probe still runs.
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ConnectorsPage), findsNothing);
    probe.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Tencent Docs and DiDi connect with a pasted key; a refused '
      'one keeps the field', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final hub = await _bailianHub(tester, failure: null);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async =>
          call.method == 'Clipboard.getData' ? {'text': '  short  '} : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(_app(hub: hub));
    await tester.pumpAndSettle();
    expect(find.text('腾讯文档'), findsOneWidget);
    expect(find.text('滴滴出行'), findsOneWidget);

    await tester.tap(_end('connect', 'didi'));
    await tester.pumpAndSettle();
    expect(find.text('滴滴出行 Key'), findsOneWidget);
    expect(find.byKey(const ValueKey('didi-key-page')), findsOneWidget);
    // A NearSide sheet like every other form here, not a system alert; Connect
    // waits for something to try.
    expect(find.byType(CupertinoAlertDialog), findsNothing);
    expect(find.byType(SheetHeader), findsOneWidget);
    expect(
      tester
          .widget<CupertinoButton>(find.byKey(const ValueKey('didi-key-save')))
          .onPressed,
      isNull,
    );
    // Paste reads the clipboard only when pressed, trimmed.
    await tester.tap(find.byKey(const ValueKey('didi-key-paste')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('didi-key'));
    expect(tester.widget<CupertinoTextField>(field).controller!.text, 'short');
    await tester.tap(find.byKey(const ValueKey('didi-key-save')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('这个 Key 不能用'), findsOneWidget);
    expect(tester.widget<CupertinoTextField>(field).controller!.text, 'short');
    expect(hub.hasKey(KeyedService.didi), isFalse);
  });

  testWidgets('a refused Tencent Docs token turns its row into Reconnect', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({
      KeyedService.qqDocs.storageKey: '0123456789abcdef0123456789abcdef',
    });
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('connectors'),
    );
    addTearDown(() => dir!.delete(recursive: true));
    final hub = McpHub(
      directory: () async => dir!,
      bailianKey: () async => null,
      connect: (_) => throw const McpFailure('mcp_unauthorized'),
    );
    addTearDown(hub.dispose);
    await tester.runAsync(hub.reload);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpWidget(_app(hub: hub));
    await tester.pumpAndSettle();
    expect(hub.hasKey(KeyedService.qqDocs), isTrue);
    expect(find.byKey(const ValueKey('connector.fix.qqdocs')), findsOneWidget);
    await tester.tap(find.text('腾讯文档'));
    await tester.pumpAndSettle();
    expect(find.text('腾讯文档 Token'), findsOneWidget);
  });
}

var _connects = 0;

/// Holds the first storage read of a probe until the test lets it go.
class _GatedStorage extends FlutterSecureStorage {
  _GatedStorage();
  Completer<void>? gate;
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    await gate?.future;
    return null;
  }
}
