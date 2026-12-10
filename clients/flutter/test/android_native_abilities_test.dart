import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/ui/connector_approval.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/ui/native_abilities.dart';
import 'package:nova_mobile/weather/weather_connector.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;

class _Agent implements LocalAgent {
  _Agent(this.reply);
  final Object? Function(String method, Map<String, dynamic> input) reply;
  final calls = <(String, Map<String, dynamic>)>[];
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    calls.add((method, input));
    return reply(method, input);
  }
}

class _Backend implements PermissionBackend {
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async => {
    PermissionPart.calendar: PermissionStatus.granted,
    PermissionPart.reminders: PermissionStatus.granted,
    PermissionPart.notifications: PermissionStatus.notDetermined,
    PermissionPart.location: PermissionStatus.granted,
  };
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) => statuses();
}

/// The registry the standalone chat builds on Android (`app.dart`): phone
/// control, plus the system Calendar and Weather.
ToolRegistry _androidRegistry({
  Future<Map<String, dynamic>> Function(Map<String, dynamic>)? write,
}) => ToolRegistry(
  snapshot: () => {},
  mutate: (input, {required operationId}) async => {},
  hasConflict: () => false,
  fetch: (_) async => {},
  search: (query, count) async => {},
  readWeather: () async => {},
  queryNative: (input) async => {},
  writeNative: write ?? (input) async => input,
  requestDeviceTask: (input, id) async => {},
  listDeviceApps: () async => {},
  automaticExecution: true,
);

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('Android runs Calendar and Weather, Photos stays iOS only', () {
    expect(nativeCalendarSupported(TargetPlatform.android), isTrue);
    expect(nativeWeatherSupported(TargetPlatform.android), isTrue);
    expect(nativePhotosSupported(TargetPlatform.android), isFalse);
    for (final ios in [
      nativeCalendarSupported,
      nativeWeatherSupported,
      nativePhotosSupported,
    ]) {
      expect(ios(TargetPlatform.iOS), isTrue);
      expect(ios(TargetPlatform.macOS), isFalse);
    }
  });

  test('Android permission backend reads the native statuses', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final agent = _Agent(
      (method, input) => {
        'calendar': 'not_determined',
        'reminders': 'not_determined',
        'notifications': 'granted',
        'location': 'denied',
      },
    );
    final backend = NativePermissionBackend(agent);
    final statuses = await backend.statuses();
    expect(statuses[PermissionPart.calendar], PermissionStatus.notDetermined);
    expect(statuses[PermissionPart.location], PermissionStatus.denied);
    expect(statuses.containsKey(PermissionPart.photos), isFalse);
    await backend.request(SystemPermission.location);
    expect(agent.calls.last.$1, 'requestPermission');
    expect(agent.calls.last.$2, {'permission': 'location'});
  });

  test('Android tools: calendar read and save, weather, no photos', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final names = [for (final t in _androidRegistry().definitions) t.name];
    expect(
      names,
      containsAll([
        'calendar.list',
        'reminders.list',
        'calendar.save',
        'weather.now',
        'device.run_task',
      ]),
    );
    expect(names, isNot(contains('photos.summary')));
    final save = _androidRegistry().definitions.firstWhere(
      (t) => t.name == 'calendar.save',
    );
    expect(save.alwaysConfirm, isTrue);
    final wire = save.wire['function'] as Map;
    expect(wire['description'], contains('never device_run_task'));
    final weather = _androidRegistry().definitions.firstWhere(
      (t) => t.name == 'weather.now',
    );
    expect(
      (weather.wire['function'] as Map)['description'],
      contains('Open-Meteo'),
    );

    Map<String, dynamic>? sent;
    final registry = _androidRegistry(write: (input) async => sent = input);
    final args = {
      'op': 'create',
      'title': '国贸吃饭',
      'start': '2026-11-28T15:00:00+08:00',
      'end': '2026-11-28T16:00:00+08:00',
      'location': '国贸',
      'alarm_minutes': 30,
    };
    final tool = registry.resolve('calendar_save', args);
    expect(registry.needsApproval(tool, args), isTrue);
    await registry.execute(tool, args, 'op-1');
    expect(sent, {
      'scope': 'calendar',
      'action': {'tool': 'calendar', 'input': args},
    });
  });

  test('iOS registers calendar.save only with a direct writer', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final ios = ToolRegistry(
      snapshot: () => {},
      mutate: (input, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      queryNative: (input) async => {},
      automaticExecution: true,
    ).definitions;
    expect(ios.map((t) => t.name), isNot(contains('calendar.save')));
    expect(ios.map((t) => t.name), isNot(contains('reminders.save')));
    final list = ios.firstWhere((t) => t.name == 'calendar.list');
    expect((list.wire['function'] as Map)['description'], contains('iPhone'));
    final withWriter = _androidRegistry().definitions;
    final save = withWriter.firstWhere((t) => t.name == 'calendar.save');
    expect(save.alwaysConfirm, isTrue);
    final description = (save.wire['function'] as Map)['description'] as String;
    expect(description, contains('use reminders_save'));
    expect(description, isNot(contains('Android')));
  });

  test(
    'saveNativeCalendar: refused before the write says nothing changed',
    () async {
      final ok = _Agent((method, input) => {'id': '7', 'location': '国贸'});
      expect(await saveNativeCalendar(ok, {'scope': 'calendar'}), {
        'status': 'completed',
        'event': {'id': '7', 'location': '国贸'},
      });
      expect(ok.calls.single.$1, 'save');
      final refused = _Agent(
        (method, input) => throw PlatformException(code: 'invalid_event_dates'),
      );
      expect(await saveNativeCalendar(refused, const {}), {
        'status': 'failed',
        'reason': 'invalid_event_dates',
        'effects': 'none',
      });
      final unknown = _Agent(
        (method, input) =>
            throw PlatformException(code: 'action_outcome_unknown'),
      );
      expect(
        saveNativeCalendar(unknown, const {}),
        throwsA(isA<PlatformException>()),
      );
    },
  );

  test('Android Connectors rows: calendar, notifications, weather', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    final permissions = PermissionCoordinator(
      backend: _Backend(),
      isForeground: () => true,
    );
    addTearDown(permissions.dispose);
    await permissions.refresh();
    final weather = WeatherConnector(permissions: permissions);
    addTearDown(weather.dispose);
    final rows = systemConnectorItems(
      permissions,
      language: 'zh',
      photosSupported: nativePhotosSupported(defaultTargetPlatform),
      weather: weather,
    );
    expect(
      [for (final row in rows) row.id],
      ['calendar', 'notifications', 'weather'],
    );
  });

  test('the calendar confirm card names time, place and alert', () {
    final card = connectorApproval('calendar.save', {
      'op': 'create',
      'title': '国贸吃饭',
      'start': DateTime(2026, 11, 28, 15).toIso8601String(),
      'end': DateTime(2026, 11, 28, 16).toIso8601String(),
      'location': '国贸',
      'alarm_minutes': 30,
    }, 'zh')!;
    expect(card.title, '添加到日历：「国贸吃饭」？');
    expect(card.preview, contains('时间：11月28日 15:00–16:00'));
    expect(card.preview, contains('地点：国贸'));
    expect(card.preview, contains('提醒：提前 30 分钟'));
    expect(card.verb, '添加');
  });

  test(
    'a calendar save refused before the write is journaled as failed',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final journal = ToolJournal(MemoryPersistence());
      await journal.open();
      final runner = ToolRunner(
        registry: _androidRegistry(
          write: (input) => saveNativeCalendar(
            _Agent(
              (method, input) =>
                  throw PlatformException(code: 'version_conflict'),
            ),
            input,
          ),
        ),
        journal: journal,
      );
      final result = await runner.run(
        turnId: 't1',
        callId: 'c1',
        name: 'calendar_save',
        arguments: {
          'op': 'update',
          'id': '7',
          'expected_version': 'v',
          'end': '2026-11-28T17:00:00+08:00',
        },
        approve: (_) async => true,
      );
      expect(result['status'], 'failed');
      expect((result['data'] as Map)['effects'], 'none');
      expect(journal.hasUnresolved, isFalse);
    },
  );

  test('the update card names the event and every change, clears too', () {
    final card = connectorApproval('calendar.save', {
      'op': 'update',
      'id': '7',
      'expected_version': 'v',
      'end': DateTime(2026, 11, 28, 17).toIso8601String(),
      'location': '',
      'note': '',
    }, 'zh')!;
    expect(card.title, '修改日历里的这个日程？');
    expect(card.preview, contains('日程编号：7'));
    expect(card.preview, contains('结束改为：11月28日 17:00'));
    expect(card.preview, contains('清除地点'));
    expect(card.preview, contains('清除备注'));
  });
}
