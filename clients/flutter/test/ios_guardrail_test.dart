// iOS zero-regression guardrails for bringing iOS-only native abilities to
// Android. Written against the code before the Android work and kept: under
// iOS, the registered tools (names and the exact wire the model sees), the
// permission backend, the Connectors rows and the evidence sources must stay
// what they were. Regenerate the golden only for an intended iOS change:
//   UPDATE_IOS_GOLDENS=1 flutter test test/ios_guardrail_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/weather/weather_connector.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Agent implements LocalAgent {
  final calls = <String>[];
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add(method);
    return {
      'calendar': 'granted',
      'reminders': 'not_determined',
      'notifications': 'denied',
      'photos': 'restricted',
      'location': 'granted',
    };
  }
}

class _Backend implements PermissionBackend {
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async => {
    for (final part in PermissionPart.values) part: PermissionStatus.granted,
  };
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) => statuses();
}

/// The registry the standalone chat builds on iOS (`app.dart`): the native
/// lookups and the direct Calendar and Reminders writes, no phone control.
ToolRegistry iosChatRegistry({bool contextOnly = false}) => ToolRegistry(
  snapshot: () => {},
  mutate: (input, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  guardedFetch: (_, {allowHop}) async => {},
  search: (query, count) async => {},
  readProfile: (args, model) async => {},
  readPhotos: (args) async => {},
  readWeather: () async => {},
  queryNative: (input) async => {},
  writeNative: (input) async => {},
  cancelChatTask: ({owner}) async {},
  automaticExecution: true,
  contextOnly: contextOnly,
);

String _wire(ToolRegistry registry) => const JsonEncoder.withIndent(
  '  ',
).convert([for (final tool in registry.definitions) tool.wire]);

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('iOS chat tools and their wire are unchanged', () {
    final golden = File('test/goldens/ios_chat_tools.json');
    final actual = _wire(iosChatRegistry());
    if (Platform.environment['UPDATE_IOS_GOLDENS'] == '1') {
      golden
        ..createSync(recursive: true)
        ..writeAsStringSync(actual);
    }
    expect(actual, golden.readAsStringSync());
    expect(
      [for (final t in iosChatRegistry().definitions) t.name],
      [
        'profile.read',
        'photos.summary',
        'weather.now',
        'calendar.list',
        'reminders.list',
        'calendar.save',
        'reminders.save',
        'life.list',
        'life.get',
        'life.create',
        'life.update',
        'web.search',
        'web.fetch',
      ],
    );
    expect([
      for (final t in iosChatRegistry(contextOnly: true).definitions) t.name,
    ], isNot(contains('weather.now')));
  });

  test(
    'iOS permission backend reads and asks through the native host',
    () async {
      final agent = _Agent();
      final backend = NativePermissionBackend(agent);
      expect(await backend.statuses(), {
        PermissionPart.calendar: PermissionStatus.granted,
        PermissionPart.reminders: PermissionStatus.notDetermined,
        PermissionPart.notifications: PermissionStatus.denied,
        PermissionPart.photos: PermissionStatus.restricted,
        PermissionPart.location: PermissionStatus.granted,
      });
      expect((await backend.request(SystemPermission.photos)).keys, [
        PermissionPart.calendar,
        PermissionPart.reminders,
        PermissionPart.notifications,
        PermissionPart.photos,
        PermissionPart.location,
      ]);
      expect(agent.calls, ['permissionStatus', 'requestPermission']);
    },
  );

  test(
    'iOS Connectors rows: calendar, photos, notifications, weather',
    () async {
      SharedPreferences.setMockInitialValues({});
      final permissions = PermissionCoordinator(
        backend: _Backend(),
        isForeground: () => true,
      );
      addTearDown(permissions.dispose);
      await permissions.refresh();
      final weather = WeatherConnector(permissions: permissions);
      addTearDown(weather.dispose);
      // iOS passes photosSupported exactly when Weather runs on this phone.
      final rows = systemConnectorItems(
        permissions,
        language: 'zh',
        photosSupported: true,
        weather: weather,
      );
      expect(
        [for (final row in rows) row.id],
        ['calendar', 'photos', 'notifications', 'weather'],
      );
    },
  );
}
