import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/schedule_wake.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/proactive_envelope.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/sync/schedule_reminders.dart';
import 'package:nova_mobile/weather/weather_brief.dart';
import 'package:nova_mobile/weather/weather_connector.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;

ForecastDay _day(
  String date, {
  String condition = 'Partly Cloudy',
  num high = 16,
  num low = 8,
  num chance = 10,
  String precipitation = 'none',
  num wind = 12,
  num uv = 3,
}) => {
  'date': date,
  'condition': condition,
  'high_c': high,
  'low_c': low,
  'precipitation_chance_percent': chance,
  'precipitation': precipitation,
  'wind_max_kmh': wind,
  'uv_index_max': uv,
};

class _Backend implements PermissionBackend {
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async => {
    PermissionPart.location: PermissionStatus.granted,
  };
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) => statuses();
}

/// The native weather: [reply] answers, or the lookup fails.
class _Native implements LocalAgent {
  Map<String, dynamic>? reply;
  final inputs = <Map<String, dynamic>>[];

  /// Runs while a lookup is under way.
  void Function()? during;
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> input = const {},
  ]) async {
    if (method != 'weatherNow') return {'cleared': true};
    inputs.add(input);
    during?.call();
    if (reply == null) throw StateError('no fix');
    return reply;
  }
}

void main() {
  group('the rules', () {
    test('a plain day rings for nothing', () {
      expect(weatherReasons(_day('2026-12-11')), isEmpty);
    });

    test('rain, snow, a sharp drop, heat, frost, wind and UV ring', () {
      expect(weatherReasons(_day('d', precipitation: 'rain', chance: 30)), [
        WeatherReason.rain,
      ]);
      // A likely shower counts even where the day is not called rainy.
      expect(weatherReasons(_day('d', chance: 60)), [WeatherReason.rain]);
      expect(weatherReasons(_day('d', precipitation: 'snow', chance: 80)), [
        WeatherReason.snow,
      ]);
      expect(
        weatherReasons(_day('d', high: 9), previous: _day('c', high: 15)),
        [WeatherReason.cooling],
      );
      expect(
        weatherReasons(_day('d', high: 11), previous: _day('c', high: 15)),
        isEmpty,
      );
      expect(weatherReasons(_day('d', high: 36)), [WeatherReason.heat]);
      // Only the first frost: from above zero the day before.
      expect(weatherReasons(_day('d', low: -2), previous: _day('c', low: 3)), [
        WeatherReason.freeze,
      ]);
      expect(
        weatherReasons(_day('d', low: -2), previous: _day('c', low: -4)),
        isEmpty,
      );
      expect(weatherReasons(_day('d', low: -2)), isEmpty);
      expect(
        weatherBriefText(
          _day('d', low: -2, chance: 0),
          previous: _day('c', low: 3),
          source: 'Apple Weather',
          readAt: DateTime(2026, 12, 10, 21),
          now: DateTime(2026, 12, 11, 9),
          language: 'zh',
        ).body,
        startsWith('最低 -2°C，首次跌破 0°C，注意保暖。'),
      );
      expect(weatherReasons(_day('d', wind: 45)), [WeatherReason.wind]);
      expect(weatherReasons(_day('d', uv: 9)), [WeatherReason.uv]);
    });
  });

  test('the brief names the day, its reasons, the source and when it '
      'was read', () {
    final text = weatherBriefText(
      _day(
        '2026-12-11',
        condition: 'Light Rain',
        high: 9,
        low: 4,
        chance: 70,
        precipitation: 'rain',
      ),
      previous: _day('2026-12-10', high: 16),
      source: 'Apple Weather',
      readAt: DateTime(2026, 12, 10, 21, 40),
      now: DateTime(2026, 12, 11, 9),
      language: 'zh',
    );
    expect(text.title, '今天小雨，4–9°C');
    expect(
      text.body,
      '降水概率 70%。记得带伞。比前一天凉了 7°C，多穿一件。\n'
      'Apple Weather · 昨天 21:40 的预报',
    );
    expect(text.reasons, [WeatherReason.rain, WeatherReason.cooling]);
    final en = weatherBriefText(
      _day('2026-12-11', chance: 0),
      source: 'Open-Meteo',
      readAt: DateTime(2026, 12, 11, 9, 12),
      now: DateTime(2026, 12, 11, 9, 12),
      language: 'en',
    );
    expect(en.title, 'Today: Partly Cloudy, 8–16°C');
    expect(en.body, 'Open-Meteo · forecast from 09:12');
  });

  group('the plan', () {
    Map<String, dynamic> reply(ForecastDay today, ForecastDay tomorrow) => {
      'available': true,
      'source': 'Apple Weather',
      'today': today,
      'tomorrow': tomorrow,
    };

    test('in the evening, tomorrow is booked against today', () {
      final plan = WeatherBriefPlan.from(
        reply(_day('2026-12-10', high: 16), _day('2026-12-11', high: 9)),
        DateTime(2026, 12, 10, 21, 40),
        todayDelivered: true,
      )!;
      expect(plan.date, '2026-12-11');
      expect(plan.previous?['date'], '2026-12-10');
      expect(plan.rings, isTrue);
      final reminder = weatherBriefReminder(
        plan,
        DateTime(2026, 12, 10, 21, 40),
        'zh',
      )!;
      expect(reminder.tag, weatherBriefTag);
      expect(reminder.at, DateTime(2026, 12, 11, 9));
      expect(reminder.title, '今天多云，8–9°C');
      expect(reminder.body, endsWith('昨天 21:40 的预报'));
      // Its 9:00 gone, nothing is booked.
      expect(
        weatherBriefReminder(plan, DateTime(2026, 12, 11, 9), 'zh'),
        isNull,
      );
    });

    test('before 9:00, this morning is still to come', () {
      final plan = WeatherBriefPlan.from(
        reply(_day('2026-12-11'), _day('2026-12-12')),
        DateTime(2026, 12, 11, 7, 30),
        todayDelivered: false,
      )!;
      expect(plan.date, '2026-12-11');
      expect(plan.previous, isNull);
    });

    test('a morning re-read keeps the day before from the evening plan', () {
      final evening = WeatherBriefPlan.from(
        reply(_day('2026-12-10', high: 16), _day('2026-12-11', high: 9)),
        DateTime(2026, 12, 10, 21, 40),
        todayDelivered: true,
      )!;
      expect(evening.rings, isTrue);
      final morning = WeatherBriefPlan.from(
        reply(_day('2026-12-11', high: 9), _day('2026-12-12')),
        DateTime(2026, 12, 11, 7, 30),
        todayDelivered: false,
        booked: evening,
      )!;
      expect(morning.date, '2026-12-11');
      expect(morning.previous?['date'], '2026-12-10');
      expect(morning.rings, isTrue);
      // A plan booked for another morning lends nothing.
      expect(
        WeatherBriefPlan.from(
          reply(_day('2026-12-11', high: 9), _day('2026-12-12')),
          DateTime(2026, 12, 11, 7, 30),
          todayDelivered: false,
          booked: WeatherBriefPlan.fromJson({
            ...evening.toJson(),
            'date': '2026-12-10',
          }),
        )!.previous,
        isNull,
      );
    });

    test('a plain day books no notification, a reply without tomorrow no '
        'plan', () {
      final plain = WeatherBriefPlan.from(
        reply(_day('2026-12-10'), _day('2026-12-11')),
        DateTime(2026, 12, 10, 20),
        todayDelivered: true,
      );
      expect(plain!.rings, isFalse);
      expect(
        weatherBriefReminder(plain, DateTime(2026, 12, 10, 20), 'zh'),
        isNull,
      );
      expect(
        WeatherBriefPlan.from(
          {'available': true, 'today': _day('2026-12-10')},
          DateTime(2026, 12, 10, 20),
          todayDelivered: true,
        ),
        isNull,
      );
      expect(
        WeatherBriefPlan.fromJson(plain.toJson())!.toJson(),
        plain.toJson(),
      );
    });
  });

  test('the envelope is a gated brief from the weather', () {
    final envelope = weatherBriefEnvelope('2026-12-11', [
      WeatherReason.rain,
    ], 'zh');
    expect(validProactiveEnvelope(envelope), isTrue);
    expect(envelope['kind'], 'brief');
    expect(envelope['admission'], 'gated');
    expect(proactiveSourceLabel(envelope, 'zh'), '天气：今日天气');
  });

  group('the brief', () {
    late DateTime now;
    late _Native native;
    late WeatherConnector weather;
    late ConversationStore store;
    late WeatherBrief brief;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      now = DateTime(2026, 12, 10, 21, 40);
      native = _Native()
        ..reply = {
          'available': true,
          'source': 'Apple Weather',
          'today': _day('2026-12-10', high: 16),
          'tomorrow': _day(
            '2026-12-11',
            condition: 'Light Rain',
            high: 9,
            low: 4,
            chance: 70,
            precipitation: 'rain',
          ),
        };
      final permissions = PermissionCoordinator(
        backend: _Backend(),
        isForeground: () => true,
      );
      addTearDown(permissions.dispose);
      weather = WeatherConnector(permissions: permissions, agent: native);
      addTearDown(weather.dispose);
      store = ConversationStore(MemoryPersistence());
      await store.open();
      brief = WeatherBrief(
        weather: weather,
        language: () => 'zh',
        conversations: () => store,
        now: () => now,
      );
      addTearDown(brief.dispose);
    });

    List<Map> messages() => [
      for (final m
          in (store.conversations.firstWhere(
                    (c) => c['id'] == ConversationStore.mainId,
                    orElse: () => {'messages': []},
                  )['messages']
                  as List? ??
              const []))
        m as Map,
    ];

    test('does nothing until Weather is connected', () async {
      await brief.refresh();
      expect(native.inputs, isEmpty);
      expect(brief.reminders, isEmpty);
    });

    test('books a rainy morning the evening before, writes it at 9:00 with '
        'the newest forecast, once', () async {
      await weather.connect();
      await brief.refresh();
      expect(brief.plan?.date, '2026-12-11');
      expect(
        [for (final r in brief.reminders) r.at],
        [DateTime(2026, 12, 11, 9)],
      );
      // Before 9:00 nothing is written.
      expect(messages(), isEmpty);

      now = DateTime(2026, 12, 11, 9, 12);
      native.reply = {
        'available': true,
        'source': 'Apple Weather',
        'today': _day(
          '2026-12-11',
          condition: 'Rain',
          high: 10,
          low: 5,
          chance: 90,
          precipitation: 'rain',
        ),
        'tomorrow': _day('2026-12-12'),
      };
      await brief.refresh();
      final written = messages().single;
      expect(written['id'], 'weather-brief:2026-12-11');
      expect(written['content'], startsWith('今天雨，5–10°C\n降水概率 90%。记得带伞。'));
      // Read just now, not the evening before.
      expect(written['content'], endsWith('Apple Weather · 09:12 的预报'));
      expect(validProactiveEnvelope(written['proactive']), isTrue);
      expect((written['proactive'] as Map)['source'], {
        'type': 'weather',
        'id': '2026-12-11',
        'title': '今日天气',
      });
      // Tomorrow is plain: booked, but it does not ring.
      expect(brief.plan?.date, '2026-12-12');
      expect(brief.reminders, isEmpty);

      await brief.refresh();
      expect(messages(), hasLength(1));
    });

    test('with no lookup at 9:00, the booked forecast says when it was '
        'read', () async {
      await weather.connect();
      await brief.refresh();
      now = DateTime(2026, 12, 11, 10, 5);
      native.reply = null;
      await brief.refresh();
      expect(
        messages().single['content'],
        endsWith('Apple Weather · 昨天 21:40 的预报'),
      );
      expect(brief.unavailable, 'weather_unavailable');
    });

    test('offline, the booked morning still arrives at 9:00 while NearSide stays '
        'open', () async {
      await weather.connect();
      await brief.refresh();
      expect(brief.plan?.date, '2026-12-11');
      native.reply = null;
      // The clock runs for real, starting 300 ms before 9:00.
      final start = DateTime(2026, 12, 11, 8, 59, 59, 700);
      final watch = Stopwatch()..start();
      final reopened = WeatherBrief(
        weather: weather,
        language: () => 'zh',
        conversations: () => store,
        now: () => start.add(watch.elapsed),
      );
      addTearDown(reopened.dispose);
      // Opened just before 9:00 with no network: the booking must hold.
      await reopened.refresh();
      expect(reopened.unavailable, 'weather_unavailable');
      expect(messages(), isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(messages().single['id'], 'weather-brief:2026-12-11');
    });

    test('a cold start before the chat is open still arms 9:00', () async {
      await weather.connect();
      await brief.refresh();
      native.reply = null;
      final start = DateTime(2026, 12, 11, 8, 59, 59, 700);
      final watch = Stopwatch()..start();
      ConversationStore? open;
      final cold = WeatherBrief(
        weather: weather,
        language: () => 'zh',
        conversations: () => open,
        now: () => start.add(watch.elapsed),
      );
      addTearDown(cold.dispose);
      await cold.refresh();
      // The chat opens after the refresh, before 9:00.
      open = store;
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(messages().single['id'], 'weather-brief:2026-12-11');
    });

    test('a lookup that crosses 9:00 while the chat opens writes today '
        'first', () async {
      // Connected just now: no morning booked before.
      await weather.connect();
      ConversationStore? open;
      now = DateTime(2026, 12, 11, 8, 59, 50);
      final cold = WeatherBrief(
        weather: weather,
        language: () => 'zh',
        conversations: () => open,
        now: () => now,
      );
      addTearDown(cold.dispose);
      native.during = () {
        // A second lookup would fail: the one just made must do.
        native.during = () => native.reply = null;
        now = DateTime(2026, 12, 11, 9, 0, 5);
        open = store;
        native.reply = {
          'available': true,
          'source': 'Apple Weather',
          'today': _day('2026-12-11', high: 9),
          'tomorrow': _day('2026-12-12'),
        };
      };
      await cold.refresh();
      expect(messages().single['id'], 'weather-brief:2026-12-11');
      expect(cold.plan?.date, '2026-12-12');
    });

    test(
      'a background wake past 9:00 writes with the last known position',
      () async {
        await weather.connect();
        await brief.refresh();
        now = DateTime(2026, 12, 11, 9, 30);
        native.inputs.clear();
        await brief.refresh(lastKnown: true);
        expect(native.inputs, everyElement(equals({'last_known': true})));
        expect(native.inputs, hasLength(2));
      },
    );

    test('a morning whose day has passed is not written', () async {
      await weather.connect();
      await brief.refresh();
      now = DateTime(2026, 12, 12, 10);
      native.reply = null;
      await brief.refresh();
      expect(messages(), isEmpty);
    });

    test('a background wake uses the last known position', () async {
      await weather.connect();
      ScheduleWake.osWakes.value++;
      await brief.refresh();
      expect(native.inputs, anyElement(equals({'last_known': true})));
    });

    test('disconnecting takes the booked morning back', () async {
      await weather.connect();
      await brief.refresh();
      expect(brief.reminders, hasLength(1));
      await weather.disconnect();
      await brief.refresh();
      expect(brief.reminders, isEmpty);
      expect(brief.plan, isNull);
    });
  });

  test('the morning rides along with the other reminders', () async {
    final extra = _Extra();
    final booked = <List<Reminder>>[];
    final reminders = ScheduleReminders(
      repository: null,
      space: () => (shared: false, device: 'd', finished: null),
      todos: () => const [],
      book: (plan) async {
        booked.add(plan);
        return true;
      },
      dismiss: (_) async {},
      extra: extra,
      now: () => DateTime(2026, 12, 10, 21),
    );
    addTearDown(reminders.dispose);
    await pumpEventQueue();
    expect(booked.last, isEmpty);
    extra.value = [
      (
        tag: weatherBriefTag,
        title: '今天小雨，4–9°C',
        body: '记得带伞。',
        at: DateTime(2026, 12, 11, 9),
        todo: null,
      ),
    ];
    await pumpEventQueue();
    expect([for (final r in booked.last) r.tag], [weatherBriefTag]);
  });
}

class _Extra extends ValueNotifier<List<Reminder>> implements ExtraReminders {
  _Extra() : super(const []);
  @override
  List<Reminder> get reminders => value;
}
