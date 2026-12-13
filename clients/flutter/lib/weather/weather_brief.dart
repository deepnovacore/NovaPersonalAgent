import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent_core/schedule_wake.dart' show Reminder, ScheduleWake;
import '../sync/schedule_reminders.dart' show ExtraReminders;
import '../conversation/local_conversation_store.dart';
import '../conversation/proactive_inbox.dart';
import '../space/space_storage.dart';
import 'weather_connector.dart';

// The morning weather brief: with Weather connected, the day's weather
// comes into the main conversation at 9:00 local time. The phone alone does
// it, from a forecast it looked up beforehand (the evening before, usually):
// each time NearSide is open, or the system lends it background time, it looks
// up tomorrow and books a 9:00 notification with the words already written,
// so it rings offline too. Whether it rings is decided then: only a day
// with rain, or another reason to say so, rings; any other day only reaches
// the conversation, the first time NearSide opens at or after 9:00 that day.

/// The brief's hour, local time.
const weatherBriefHour = 9;

/// The notification's tag (one at a time: the next day replaces it).
const weatherBriefTag = 'weather-brief';

/// A forecast day as the native side sends it (see `NovaWeather`):
/// `date` (yyyy-MM-dd), `condition`, `high_c`, `low_c`,
/// `precipitation_chance_percent`, `precipitation` (none, rain, snow, sleet,
/// hail or mixed), `wind_max_kmh` and `uv_index_max`.
typedef ForecastDay = Map<String, dynamic>;

/// Why a day is worth a notification, in the order the brief says them.
enum WeatherReason { rain, snow, cooling, heat, freeze, wind, uv }

num _num(ForecastDay day, String key) => (day[key] as num?) ?? 0;

/// The fixed rules (no model: the forecast is often read in the background,
/// the evening before). [previous] is the day before, when known, for a
/// sharp drop in temperature.
List<WeatherReason> weatherReasons(ForecastDay day, {ForecastDay? previous}) {
  final falls = day['precipitation'];
  final chance = _num(day, 'precipitation_chance_percent');
  final high = _num(day, 'high_c'), low = _num(day, 'low_c');
  return [
    if (falls == 'snow')
      WeatherReason.snow
    else if (const ['rain', 'sleet', 'hail', 'mixed'].contains(falls) ||
        chance >= 50)
      WeatherReason.rain,
    if (previous != null && _num(previous, 'high_c') - high >= 6)
      WeatherReason.cooling,
    if (high >= 35) WeatherReason.heat,
    // The first frost only: a cold spell's every day below zero stays quiet.
    // Unknown when the day before is not known.
    if (previous != null && _num(previous, 'low_c') > 0 && low <= 0)
      WeatherReason.freeze,
    // Beaufort 6, a strong breeze: umbrellas are hard to hold.
    if (_num(day, 'wind_max_kmh') >= 39) WeatherReason.wind,
    if (_num(day, 'uv_index_max') >= 8) WeatherReason.uv,
  ];
}

/// Apple Weather's condition names (and Open-Meteo's, mapped to them on
/// Android) in Chinese. A name already localized by iOS stays as it is.
const _conditionsZh = {
  'Clear': '晴',
  'Mostly Clear': '晴间多云',
  'Partly Cloudy': '多云',
  'Mostly Cloudy': '多云',
  'Cloudy': '阴',
  'Foggy': '雾',
  'Haze': '霾',
  'Smoky': '烟雾',
  'Breezy': '有风',
  'Windy': '大风',
  'Drizzle': '毛毛雨',
  'Light Rain': '小雨',
  'Rain': '雨',
  'Heavy Rain': '大雨',
  'Sun Showers': '太阳雨',
  'Scattered Showers': '阵雨',
  'Freezing Drizzle': '冻毛毛雨',
  'Freezing Rain': '冻雨',
  'Sleet': '雨夹雪',
  'Wintry Mix': '雨夹雪',
  'Flurries': '小阵雪',
  'Light Snow': '小雪',
  'Snow': '雪',
  'Heavy Snow': '大雪',
  'Snow Grains': '米雪',
  'Blowing Snow': '风吹雪',
  'Blizzard': '暴风雪',
  'Hail': '冰雹',
  'Thunderstorms': '雷阵雨',
  'Isolated Thunderstorms': '局部雷阵雨',
  'Scattered Thunderstorms': '雷阵雨',
  'Strong Storms': '强雷暴',
  'Thunderstorms with Hail': '雷阵雨伴冰雹',
  'Hot': '炎热',
  'Frigid': '严寒',
  'Tropical Storm': '热带风暴',
  'Hurricane': '飓风',
};

String _condition(ForecastDay day, String language) {
  final raw = '${day['condition'] ?? ''}'.trim();
  if (language != 'zh') return raw.isEmpty ? 'Weather' : raw;
  return _conditionsZh[raw] ?? (raw.isEmpty ? '天气' : raw);
}

String _degrees(num value) {
  final rounded = value.round();
  return '$rounded';
}

String _two(int n) => n.toString().padLeft(2, '0');

/// When the forecast was read, said from [now]'s side: 「09:12」, 「昨天
/// 21:40」 or 「12月9日 21:40」.
String _asOf(DateTime at, DateTime now, String language) {
  final local = at.toLocal(), today = DateTime(now.year, now.month, now.day);
  final day = DateTime(local.year, local.month, local.day);
  final clock = '${_two(local.hour)}:${_two(local.minute)}';
  final zh = language == 'zh';
  if (day == today) return clock;
  if (day == today.subtract(const Duration(days: 1))) {
    return zh ? '昨天 $clock' : 'yesterday $clock';
  }
  return zh
      ? '${local.month}月${local.day}日 $clock'
      : '${local.month}/${local.day} $clock';
}

String _reason(
  WeatherReason reason,
  ForecastDay day,
  ForecastDay? previous,
  String language,
) {
  final zh = language == 'zh';
  switch (reason) {
    case WeatherReason.rain:
      return zh ? '记得带伞。' : 'Take an umbrella.';
    case WeatherReason.snow:
      return zh ? '有雪，路上注意防滑。' : 'Snow: mind the slippery roads.';
    case WeatherReason.cooling:
      final drop = (_num(previous!, 'high_c') - _num(day, 'high_c')).round();
      return zh
          ? '比前一天凉了 $drop°C，多穿一件。'
          : '$drop°C cooler than the day before: dress warmer.';
    case WeatherReason.heat:
      return zh ? '高温，注意防暑。' : 'Hot: stay cool and drink water.';
    case WeatherReason.freeze:
      return zh
          ? '最低 ${_degrees(_num(day, 'low_c'))}°C，首次跌破 0°C，注意保暖。'
          : 'Down to ${_degrees(_num(day, 'low_c'))}°C, the first frost: '
                'keep warm.';
    case WeatherReason.wind:
      return zh
          ? '风大，阵风可达 ${_num(day, 'wind_max_kmh')} km/h。'
          : 'Windy, up to ${_num(day, 'wind_max_kmh')} km/h.';
    case WeatherReason.uv:
      return zh ? '紫外线强，注意防晒。' : 'Strong UV: wear sunscreen.';
  }
}

/// The brief's words for [day]: a headline (the notification's title) and
/// the rest, which ends by naming the source and when it was read.
({String title, String body, List<WeatherReason> reasons}) weatherBriefText(
  ForecastDay day, {
  ForecastDay? previous,
  required String source,
  required DateTime readAt,
  required DateTime now,
  required String language,
}) {
  final zh = language == 'zh';
  final reasons = weatherReasons(day, previous: previous);
  final low = _degrees(_num(day, 'low_c')),
      high = _degrees(_num(day, 'high_c'));
  final chance = _num(day, 'precipitation_chance_percent').round();
  final title = zh
      ? '今天${_condition(day, language)}，$low–$high°C'
      : 'Today: ${_condition(day, language)}, $low–$high°C';
  final lines = [
    if (chance > 0) zh ? '降水概率 $chance%。' : '$chance% chance of rain.',
    for (final reason in reasons) _reason(reason, day, previous, language),
  ];
  final when = _asOf(readAt, now, language);
  final credit = zh ? '$source · $when 的预报' : '$source · forecast from $when';
  return (
    title: title,
    body: [if (lines.isNotEmpty) lines.join(zh ? '' : ' '), credit].join('\n'),
    reasons: reasons,
  );
}

/// [time]'s local calendar date, e.g. 2026-12-11.
String weatherBriefDate(DateTime time) {
  final local = time.toLocal();
  return '${local.year.toString().padLeft(4, '0')}-${_two(local.month)}-'
      '${_two(local.day)}';
}

/// 9:00 local time on [date] (yyyy-MM-dd).
DateTime weatherBriefTime(String date) {
  final day = DateTime.parse(date);
  return DateTime(day.year, day.month, day.day, weatherBriefHour);
}

/// The forecast booked for one morning: what the phone read, when, and
/// whether that morning rings.
class WeatherBriefPlan {
  const WeatherBriefPlan({
    required this.date,
    required this.day,
    required this.previous,
    required this.source,
    required this.readAt,
  });

  /// The morning, yyyy-MM-dd.
  final String date;
  final ForecastDay day;
  final ForecastDay? previous;
  final String source;
  final DateTime readAt;

  bool get rings => weatherReasons(day, previous: previous).isNotEmpty;

  Map<String, dynamic> toJson() => {
    'date': date,
    'day': day,
    if (previous != null) 'previous': previous,
    'source': source,
    'read_at': readAt.toUtc().toIso8601String(),
  };

  static WeatherBriefPlan? fromJson(Object? json) {
    if (json is! Map) return null;
    final date = json['date'], day = json['day'], read = json['read_at'];
    if (date is! String || day is! Map || read is! String) return null;
    final readAt = DateTime.tryParse(read);
    if (readAt == null || DateTime.tryParse(date) == null) return null;
    final previous = json['previous'];
    return WeatherBriefPlan(
      date: date,
      day: Map<String, dynamic>.from(day),
      previous: previous is Map ? Map<String, dynamic>.from(previous) : null,
      source: json['source'] is String ? json['source'] as String : 'Weather',
      readAt: readAt,
    );
  }

  /// The plan [reply] (a `weather_now` answer read at [now]) gives: today's
  /// forecast before 9:00 while today's brief is still to come, tomorrow's
  /// otherwise. Null when the reply holds no such day. A morning re-read
  /// keeps the day before from the [booked] plan for it: today's reply no
  /// longer holds yesterday, and the cooling and frost alerts need it.
  static WeatherBriefPlan? from(
    Map<String, dynamic> reply,
    DateTime now, {
    required bool todayDelivered,
    WeatherBriefPlan? booked,
  }) {
    if (reply['available'] != true) return null;
    final today = reply['today'], tomorrow = reply['tomorrow'];
    final date = weatherBriefDate(now);
    final source = reply['source'] is String
        ? reply['source'] as String
        : 'Weather';
    if (!todayDelivered &&
        now.isBefore(weatherBriefTime(date)) &&
        today is Map &&
        today['date'] == date) {
      return WeatherBriefPlan(
        date: date,
        day: Map<String, dynamic>.from(today),
        previous: booked?.date == date ? booked!.previous : null,
        source: source,
        readAt: now,
      );
    }
    final next = weatherBriefDate(
      DateTime(now.year, now.month, now.day + 1, 12),
    );
    if (tomorrow is! Map || tomorrow['date'] != next) return null;
    return WeatherBriefPlan(
      date: next,
      day: Map<String, dynamic>.from(tomorrow),
      previous: today is Map && today['date'] == date
          ? Map<String, dynamic>.from(today)
          : null,
      source: source,
      readAt: now,
    );
  }
}

/// The morning's notification for [plan], or null when it does not ring or
/// its 9:00 has passed.
Reminder? weatherBriefReminder(
  WeatherBriefPlan? plan,
  DateTime now,
  String language,
) {
  if (plan == null || !plan.rings) return null;
  final at = weatherBriefTime(plan.date);
  if (!at.isAfter(now)) return null;
  // Told as it will read at 9:00 that morning.
  final text = weatherBriefText(
    plan.day,
    previous: plan.previous,
    source: plan.source,
    readAt: plan.readAt,
    now: at,
    language: language,
  );
  return (
    tag: weatherBriefTag,
    title: text.title,
    body: text.body,
    at: at,
    todo: null,
  );
}

/// The id of [date]'s message: one per day in the conversation, wherever
/// it was written (the sync drops a second copy).
String weatherBriefMessageId(String date) => 'weather-brief:$date';

/// The proactive envelope of [date]'s brief.
Map<String, dynamic> weatherBriefEnvelope(
  String date,
  List<WeatherReason> reasons,
  String language,
) => {
  'v': 1,
  'kind': 'brief',
  'source': {
    'type': 'weather',
    'id': date,
    'title': language == 'zh' ? '今日天气' : "Today's weather",
  },
  'admission': 'gated',
  'urgency': reasons.isEmpty ? 'low' : 'normal',
};

/// Keeps the morning brief going for one Space: looks up the forecast,
/// books the morning's notification through [reminder], and writes the
/// day's message once 9:00 has come. Every failure only leaves the brief
/// [unavailable] with a reason code; nothing here throws.
class WeatherBrief extends ChangeNotifier implements ExtraReminders {
  WeatherBrief({
    required this.weather,
    required this.language,
    required this.conversations,
    Future<SharedPreferences> Function()? preferences,
    DateTime Function()? now,
  }) : _preferences = preferences ?? SharedPreferences.getInstance,
       _now = now ?? DateTime.now {
    weather.addListener(_connectorChanged);
    _wasConnected = weather.connected;
    ScheduleWake.osWakes.addListener(_osWake);
  }

  /// The system lent the scheduler background time: best effort, with the
  /// last position the system has (a while-in-use permission gets no new
  /// fix there).
  void _osWake() => refresh(lastKnown: true);

  final WeatherConnector weather;
  final String Function() language;

  /// Where the day's message goes; null while the chat is not open yet.
  final ConversationStore? Function() conversations;
  final Future<SharedPreferences> Function() _preferences;
  final DateTime Function() _now;
  WeatherBriefPlan? _plan;
  String? _delivered;

  /// When the brief first found Weather connected: a morning whose 9:00
  /// came before it is not written (no 「今天…」 at night on the day the
  /// user connects).
  DateTime? _since;
  bool _loaded = false, _disposed = false, _wasConnected = false;
  Future<void> _tail = Future.value();
  Timer? _morning;

  /// Why the brief cannot go on right now (`weather_unavailable`,
  /// `location_off`, …); null while it works or Weather is not connected.
  String? unavailable;

  static String get _planKey => SpaceStorage.secureKey('weather_brief_plan_v1');
  static String get _deliveredKey =>
      SpaceStorage.secureKey('weather_brief_delivered_v1');
  static String get _sinceKey =>
      SpaceStorage.secureKey('weather_brief_since_v1');

  /// The plan booked now; null with none.
  WeatherBriefPlan? get plan => _plan;

  /// The notification to book now: empty unless Weather is connected and
  /// the next morning rings.
  @override
  List<Reminder> get reminders {
    if (!weather.wanted) return const [];
    final reminder = weatherBriefReminder(_plan, _now(), language());
    return reminder == null ? const [] : [reminder];
  }

  void _connectorChanged() {
    final connected = weather.connected;
    if (connected == _wasConnected) return;
    _wasConnected = connected;
    if (connected) {
      refresh();
    } else {
      // Disconnected: the booked morning is taken back with the plan.
      unavailable = null;
      _morning?.cancel();
      _serial(() async {
        _plan = null;
        try {
          await (await _preferences()).remove(_planKey);
        } catch (_) {}
      });
      _serial(() async {
        _since = null;
        try {
          await (await _preferences()).remove(_sinceKey);
        } catch (_) {}
      });
      _changed();
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _serial(Future<void> Function() step) =>
      _tail = _tail.catchError((Object _) {}).then((_) => step());

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await _preferences();
      _delivered = prefs.getString(_deliveredKey);
      _since = DateTime.tryParse(prefs.getString(_sinceKey) ?? '');
      final raw = prefs.getString(_planKey);
      _plan = raw == null ? null : WeatherBriefPlan.fromJson(jsonDecode(raw));
    } catch (error) {
      debugPrint('weather_brief: could not read the plan: $error');
    }
  }

  void _fail(String code) {
    if (unavailable == code) return;
    unavailable = code;
    debugPrint('weather_brief_unavailable code=$code');
    _changed();
  }

  /// At or after 9:00 writes today's message, then reads the forecast
  /// again and books the next morning. [lastKnown] lets a background wake
  /// use the last position the system has. Called on each open and return
  /// to NearSide, on a background wake and when Weather connects.
  Future<void> refresh({bool lastKnown = false}) => _serial(() async {
    if (_disposed) return;
    final store = conversations();
    await _load();
    if (!weather.connected) {
      _morning?.cancel();
      return;
    }
    if (_since == null) {
      _since = _now();
      try {
        await (await _preferences()).setString(
          _sinceKey,
          _since!.toUtc().toIso8601String(),
        );
      } catch (_) {}
    }
    if (store != null) await _deliver(store, lastKnown: lastKnown);
    final early = _now();
    final mayBeDue =
        store == null ||
        early.isBefore(weatherBriefTime(weatherBriefDate(early)));
    final reply = await weather.now(lastKnown: lastKnown);
    if (_disposed || !weather.connected) return;
    // The lookup may have crossed 9:00, or the chat opened meanwhile (a
    // cold start): today's message first, before tomorrow replaces it.
    final later = conversations();
    if (mayBeDue && later != null) {
      await _deliver(later, lastKnown: lastKnown, read: reply);
      if (_disposed || !weather.connected) return;
    }
    if (reply['available'] != true) {
      // The booked morning stays: it was read earlier and may still hold.
      _fail('${reply['reason'] ?? 'weather_unavailable'}');
      _armBooked();
      return;
    }
    final now = _now();
    final next = WeatherBriefPlan.from(
      reply,
      now,
      todayDelivered: _delivered == weatherBriefDate(now),
      booked: _plan,
    );
    if (next == null) {
      _fail('weather_forecast_missing');
      _armBooked();
      return;
    }
    unavailable = null;
    _plan = next;
    try {
      await (await _preferences()).setString(
        _planKey,
        jsonEncode(next.toJson()),
      );
    } catch (error) {
      debugPrint('weather_brief: could not save the plan: $error');
    }
    _arm();
    _changed();
  });

  /// A refresh that read no forecast still keeps the booked morning: arm
  /// for 9:00 only while the plan is today's or later.
  void _armBooked() {
    final plan = _plan;
    if (plan == null || plan.date.compareTo(weatherBriefDate(_now())) < 0) {
      return;
    }
    _arm();
  }

  /// While NearSide stays open across 9:00, the brief comes at 9:00. Armed
  /// even before the chat is open (a cold start): the 9:00 refresh looks
  /// for it again then.
  void _arm() {
    _morning?.cancel();
    final now = _now();
    final today = weatherBriefTime(weatherBriefDate(now));
    final next = today.isAfter(now)
        ? today
        : weatherBriefTime(
            weatherBriefDate(DateTime(now.year, now.month, now.day + 1, 12)),
          );
    _morning = Timer(next.difference(now), refresh);
  }

  /// Today's message, once, at or after 9:00: the newest forecast when it
  /// can be read now, else the one booked earlier for today. A morning
  /// whose day has passed is not written.
  Future<void> _deliver(
    ConversationStore store, {
    bool lastKnown = false,
    Map<String, dynamic>? read,
  }) async {
    final now = _now(), date = weatherBriefDate(now);
    final morning = weatherBriefTime(date);
    if (_delivered == date || now.isBefore(morning)) return;
    if (_since == null || _since!.isAfter(morning)) return;
    final booked = _plan?.date == date ? _plan : null;
    WeatherBriefPlan? use;
    // [read]: a lookup just made, when it already holds today.
    final fresh =
        read != null &&
            read['available'] == true &&
            read['today'] is Map &&
            (read['today'] as Map)['date'] == date
        ? read
        : await weather.now(lastKnown: lastKnown);
    if (_disposed || !weather.connected) return;
    final today = fresh['today'];
    if (fresh['available'] == true && today is Map && today['date'] == date) {
      use = WeatherBriefPlan(
        date: date,
        day: Map<String, dynamic>.from(today),
        // The day before, as it was forecast when this morning was booked.
        previous: booked?.previous,
        source: fresh['source'] is String
            ? fresh['source'] as String
            : (booked?.source ?? 'Weather'),
        readAt: now,
      );
    } else {
      use = booked;
      if (fresh['available'] != true) {
        _fail('${fresh['reason'] ?? 'weather_unavailable'}');
      }
    }
    if (use == null) return;
    final text = weatherBriefText(
      use.day,
      previous: use.previous,
      source: use.source,
      readAt: use.readAt,
      now: now,
      language: language(),
    );
    try {
      await deliverProactive(
        store,
        id: weatherBriefMessageId(date),
        text: '${text.title}\n${text.body}',
        envelope: weatherBriefEnvelope(date, text.reasons, language()),
      );
      _delivered = date;
      await (await _preferences()).setString(_deliveredKey, date);
    } catch (error) {
      // Not recorded: the next open tries again.
      debugPrint('weather_brief: could not write the message: $error');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _morning?.cancel();
    weather.removeListener(_connectorChanged);
    ScheduleWake.osWakes.removeListener(_osWake);
    super.dispose();
  }
}
