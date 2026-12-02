import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/apple/apple_connector.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add((method, input));
    if (failWith != null) throw PlatformException(code: failWith!);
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
}) => ToolRegistry(
  snapshot: () => {},
  mutate: (input, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  appleMaps: maps,
  appleMusic: music,
  appleAlarms: alarms,
);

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

  test('tools appear only for a connector that is on', () {
    expect(
      _registry().definitions
          .map((e) => e.name)
          .where((n) => n.startsWith(RegExp('maps|music|alarms'))),
      isEmpty,
    );
    final registry = _registry(
      maps: (tool, args) async => {'tool': tool},
      alarms: (tool, args) async => {'tool': tool},
    );
    final names = registry.definitions.map((e) => e.name).toSet();
    expect(names, containsAll(['maps.search', 'maps.open', 'alarms.create']));
    expect(names.any((n) => n.startsWith('music.')), isFalse);
  });

  test(
    'what leaves Nova, starts playing or sets an alarm is confirmed every time',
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
        {'maps.open', 'music.play', 'alarms.create', 'alarms.cancel'},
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
}
