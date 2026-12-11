import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/location/location_connector.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/weather/weather_connector.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements PermissionBackend {
  _Backend(this.current, {this.grants = true});
  final Map<PermissionPart, PermissionStatus> current;
  final bool grants;
  int requests = 0;
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async =>
      Map.of(current);
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async {
    requests++;
    if (grants) current[PermissionPart.location] = PermissionStatus.granted;
    return Map.of(current);
  }
}

class _Native implements LocalAgent {
  final calls = <String>[];
  bool fail = false;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add(method);
    if (fail) throw StateError('no fix');
    return {
      'latitude': 31.231,
      'longitude': 121.474,
      'place': {'city': '上海市', 'district': '黄浦区'},
    };
  }
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('location_now is a read-only tool only where the connector exists', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    ToolRegistry registry({Future<Map<String, dynamic>> Function()? read}) =>
        ToolRegistry(
          snapshot: () => {},
          mutate: (input, {required operationId}) async => {},
          hasConflict: () => false,
          fetch: (_) async => {},
          readLocation: read,
        );
    expect(
      registry().definitions.map((e) => e.wireName),
      isNot(contains('location_now')),
    );
    final tool = registry(
      read: () async => {'available': true},
    ).resolve('location_now', {});
    expect(tool.wire['function']['description'], contains('WGS-84'));
  });

  test('Location asks nothing until connected, and shares the permission '
      'Weather already got', () async {
    final backend = _Backend({
      PermissionPart.location: PermissionStatus.notDetermined,
    });
    final permissions = PermissionCoordinator(
      backend: backend,
      isForeground: () => true,
    );
    addTearDown(permissions.dispose);
    final native = _Native();
    final location = LocationConnector(permissions: permissions, agent: native);
    addTearDown(location.dispose);
    final weather = WeatherConnector(permissions: permissions, agent: native);
    addTearDown(weather.dispose);
    await location.load();

    expect((await location.now())['reason'], 'location_not_connected');
    expect(native.calls, isEmpty);
    expect(backend.requests, 0);

    // Weather asks for location, then notifications for the morning brief;
    // Location then connects without another prompt.
    await weather.connect();
    expect(backend.requests, 2);
    expect(location.connected, isFalse);
    expect(await location.connect(), PermissionStatus.granted);
    expect(location.connected, isTrue);

    final here = await location.now();
    expect(here['available'], isTrue);
    expect((here['place'] as Map)['district'], '黄浦区');
    expect(native.calls.last, 'locationNow');

    native.fail = true;
    expect((await location.now())['reason'], 'location_unavailable');

    // Disconnecting Location leaves Weather connected.
    await location.disconnect();
    expect((await location.now())['reason'], 'location_not_connected');
    expect(weather.connected, isTrue);
  });

  test('location turned off in the OS says so', () async {
    final permissions = PermissionCoordinator(
      backend: _Backend({
        PermissionPart.location: PermissionStatus.denied,
      }, grants: false),
      isForeground: () => true,
    );
    addTearDown(permissions.dispose);
    final location = LocationConnector(
      permissions: permissions,
      agent: _Native(),
    );
    addTearDown(location.dispose);
    await location.connect();
    expect((await location.now())['reason'], 'location_off');
  });
}
