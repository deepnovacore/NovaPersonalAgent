import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_version.dart';
import 'telemetry_schema.dart';

/// Where the signals go, set per build (`--dart-define=NOVA_TELEMETRY_URL`).
/// Public source leaves it empty, so a build of it sends nothing at all.
const telemetryUrl = String.fromEnvironment('NOVA_TELEMETRY_URL');

const _installKey = 'telemetry.install_id';
const _activeKey = 'telemetry.daily_active';
const _usageKey = 'telemetry.usage';
const _askedKey = 'telemetry.asked';
const _lastActiveKey = 'telemetry.last_active_day';
const _lastSentKey = 'telemetry.last_sent';

/// Days of statistics kept while sending fails.
const _keepDays = 3;

typedef TelemetryPost = Future<bool> Function(Uri url, String body);

/// The server will never take this body (413): sending it again is
/// useless, so the day is dropped instead of holding up the days after it.
class TelemetryRefused implements Exception {
  const TelemetryRefused(this.status);
  final int status;
}

/// The daily active signal (on by default) and usage statistics (off until
/// the person says yes). Both are counted here, on the device, and sent at
/// most once a day. Every count is checked against [telemetryEvents] when it
/// is made, so text never enters the queue.
class Telemetry extends ChangeNotifier {
  Telemetry({
    String url = telemetryUrl,
    TelemetryPost? post,
    DateTime Function()? now,
  }) : _url = url.replaceFirst(RegExp(r'/+$'), ''),
       _post = post ?? _httpPost,
       _now = now ?? DateTime.now;

  static final instance = Telemetry();

  final String _url;
  final TelemetryPost _post;
  final DateTime Function() _now;
  SharedPreferences? _prefs;
  File? _file;
  String _lang = 'en';

  /// Pending counts by local day, then by `event|dims json`.
  final _days = <String, Map<String, int>>{};
  Timer? _saveTimer;
  Future<void>? _sending;

  bool get configured => _url.isNotEmpty;
  bool get opened => _prefs != null;

  /// Completes once [open] has run (whether or not the file could be read).
  Future<void> get ready => _ready.future;
  final _ready = Completer<void>();

  /// The pending file has been read: until then nothing is written over it,
  /// so a count made meanwhile is merged with it once, never instead of it.
  bool _loaded = false;
  bool get dailyActive => _prefs?.getBool(_activeKey) ?? true;
  bool get usage => _prefs?.getBool(_usageKey) ?? false;

  /// Ask once, and only in a build that could send anything.
  bool get shouldAsk =>
      configured && opened && !(_prefs!.getBool(_askedKey) ?? false);

  /// The body last accepted by the server, as sent.
  String? get lastSent => _prefs?.getString(_lastSentKey);

  Future<void> open({
    required SharedPreferences prefs,
    required Directory directory,
    required String language,
  }) async {
    _prefs = prefs;
    _lang = language == 'zh' ? 'zh' : 'en';
    _file = File('${directory.path}/telemetry/pending.json');
    try {
      final raw = jsonDecode(await _file!.readAsString());
      if (raw is Map && raw['days'] is Map) {
        for (final MapEntry(:key, :value) in (raw['days'] as Map).entries) {
          if (key is String && _dayPattern.hasMatch(key) && value is Map) {
            // Merged into what was counted while the file was read (a
            // crash at start-up), not put in its place.
            final day = _days.putIfAbsent(key, () => <String, int>{});
            for (final e in value.entries) {
              if (e.key is! String ||
                  e.value is! int ||
                  (e.value as int) < 1 ||
                  !_validKey(e.key as String)) {
                continue;
              }
              final name = e.key as String;
              // No more per day than counting could have made.
              if (!day.containsKey(name) && day.length >= telemetryMaxEvents) {
                continue;
              }
              day[name] = min(
                telemetryCountMax,
                (day[name] ?? 0) + (e.value as int),
              );
            }
          }
        }
      }
    } catch (_) {}
    if (!usage) _days.clear();
    _loaded = true;
    // A count made while the file was read (a crash at start-up) is on disk
    // now, merged, rather than only after the next save.
    _saveNow();
    if (!_ready.isCompleted) _ready.complete();
    notifyListeners();
  }

  static final _dayPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// A saved `event|dims json` key that [count] could have made.
  static bool _validKey(String key) {
    final bar = key.indexOf('|');
    if (bar < 1) return false;
    try {
      final dims = jsonDecode(key.substring(bar + 1));
      return dims is Map &&
          dims.values.every((v) => v is String) &&
          telemetryDimsValid(
            key.substring(0, bar),
            dims.cast<String, String>(),
          );
    } catch (_) {
      return false;
    }
  }

  set language(String value) => _lang = value == 'zh' ? 'zh' : 'en';

  String get installId {
    final prefs = _prefs!;
    final saved = prefs.getString(_installKey);
    if (saved != null && RegExp(r'^[0-9a-f]{32}$').hasMatch(saved)) {
      return saved;
    }
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    unawaited(prefs.setString(_installKey, id));
    return id;
  }

  Future<void> setDailyActive(bool value) async {
    await _prefs?.setBool(_activeKey, value);
    notifyListeners();
  }

  /// Off clears what was counted and not yet sent.
  Future<void> setUsage(bool value) async {
    await _prefs?.setBool(_askedKey, true);
    await _prefs?.setBool(_usageKey, value);
    if (!value) {
      _days.clear();
      await _save();
    }
    notifyListeners();
  }

  /// The one-time question was shown and closed without a choice: that is no.
  Future<void> markAsked() async {
    await _prefs?.setBool(_askedKey, true);
    notifyListeners();
  }

  static String day(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-'
      '${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';

  /// Counts one [event]; dropped unless usage statistics are on and [dims]
  /// match the schema exactly.
  void count(String event, Map<String, String> dims, {int by = 1}) {
    if (!opened || !usage || by < 1) return;
    if (!telemetryDimsValid(event, dims)) {
      assert(() {
        debugPrint('[Telemetry] dropped $event $dims');
        return true;
      }());
      return;
    }
    final keys = dims.keys.toList()..sort();
    final key = '$event|${jsonEncode({for (final k in keys) k: dims[k]})}';
    final today = _days.putIfAbsent(day(_now()), () => {});
    if (!today.containsKey(key) && today.length >= telemetryMaxEvents) return;
    today[key] = min(telemetryCountMax, (today[key] ?? 0) + by);
    // A crash may be the last thing this process does: written now.
    if (event == 'crash') return _saveNow();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () => unawaited(_save()));
  }

  /// Replaces today's snapshot of one setup [key].
  void setup(String key, String value) {
    final today = _days[day(_now())];
    today?.removeWhere((k, _) => k.startsWith('setup|{"key":"$key"'));
    count('setup', {'key': key, 'value': value});
  }

  Map<String, Object> envelope() {
    final view = PlatformDispatcher.instance.views.firstOrNull;
    final short = view == null
        ? 0.0
        : view.physicalSize.shortestSide / view.devicePixelRatio;
    final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    return {
      'v': telemetrySchemaVersion,
      'install_id': installId,
      'platform': Platform.operatingSystem,
      'app_version': appVersion,
      // Android reports its kernel here, not its release: 0 says unknown.
      'os_major': Platform.isAndroid
          ? 0
          : int.tryParse(
                  RegExp(
                        r'\d+',
                      ).firstMatch(Platform.operatingSystemVersion)?[0] ??
                      '',
                )?.clamp(0, 999) ??
                0,
      'lang': _lang,
      'form': desktop
          ? 'desktop'
          : short >= 600
          ? 'tablet'
          : 'phone',
    };
  }

  /// The body for [dayKey]'s statistics, exactly as it would be sent.
  Map<String, Object> eventsBody(String dayKey) => {
    ...envelope(),
    'day': dayKey,
    'events': [
      for (final MapEntry(:key, :value) in (_days[dayKey] ?? {}).entries)
        {
          'e': key.substring(0, key.indexOf('|')),
          ...(jsonDecode(key.substring(key.indexOf('|') + 1)) as Map)
              .cast<String, Object>(),
          'count': value,
        },
    ],
  };

  Map<String, Object> activeBody(String dayKey) => {
    ...envelope(),
    'day': dayKey,
  };

  /// What today would send, for the page that shows it; [asking]: what it
  /// would send with usage statistics on, while the user decides.
  String? preview({bool asking = false}) {
    if (!opened || !configured) return null;
    final today = day(_now());
    if (usage || asking) return _pretty(eventsBody(today));
    if (dailyActive) return _pretty(activeBody(today));
    return null;
  }

  static String _pretty(Object body) =>
      const JsonEncoder.withIndent('  ').convert(body);

  /// On each return to the foreground: the day's active signal, then earlier
  /// days' statistics.
  Future<void> foreground() => _sending ??= _send().whenComplete(() {
    _sending = null;
  });

  Future<void> _send() async {
    final prefs = _prefs;
    if (prefs == null || !configured) return;
    final today = day(_now());
    if (dailyActive && prefs.getString(_lastActiveKey) != today) {
      final body = activeBody(today);
      final sent = await _deliver('active', body);
      // Refused (null) is done for today too: it would be refused again.
      if (sent != false) await prefs.setString(_lastActiveKey, today);
      if (sent == true) await prefs.setString(_lastSentKey, _pretty(body));
    }
    if (!usage) {
      notifyListeners();
      return;
    }
    final cutoff = day(_now().subtract(const Duration(days: _keepDays)));
    _days.removeWhere((k, _) => k.compareTo(cutoff) < 0);
    for (final past
        in _days.keys.where((k) => k.compareTo(today) < 0).toList()..sort()) {
      // Switched off while a day was being sent: the rest is gone, not sent.
      final events = _days[past];
      if (!usage || events == null) break;
      if (events.isEmpty) {
        _days.remove(past);
        continue;
      }
      final body = eventsBody(past);
      final sent = await _deliver('events', body);
      if (sent == null) {
        // Refused for good: drop this day, send the next ones.
        _days.remove(past);
        continue;
      }
      if (!sent) break;
      // Sent is sent, even if switched off while it was on its way.
      await prefs.setString(_lastSentKey, _pretty(body));
      if (!usage) break;
      _days.remove(past);
    }
    await _save();
    notifyListeners();
  }

  /// True when sent, false to try again later, null when the server refused
  /// it for good.
  Future<bool?> _deliver(String route, Map<String, Object> body) async {
    if (!telemetryBodyValid(body)) return false;
    try {
      return await _post(Uri.parse('$_url/v1/$route'), jsonEncode(body));
    } on TelemetryRefused {
      return null;
    } catch (_) {
      return false;
    }
  }

  /// Written synchronously, every time: the file is small, and an async
  /// write still in flight could land after (and undo) a crash written now.
  void _saveNow() {
    _saveTimer?.cancel();
    final file = _file;
    if (file == null || !_loaded) return;
    try {
      if (_days.isEmpty) {
        if (file.existsSync()) file.deleteSync();
        return;
      }
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode({'days': _days}), flush: true);
    } catch (_) {}
  }

  Future<void> _save() async => _saveNow();
}

Future<bool> _httpPost(Uri url, String body) async {
  const timeout = Duration(seconds: 8);
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    return await (() async {
      final request = await client.postUrl(url);
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.write(body);
      final response = await request.close();
      await response.drain<void>();
      final status = response.statusCode;
      // Too large never succeeds. A 400 may come from a proxy fault, so it is
      // tried again like any other failure.
      if (status == 413) throw TelemetryRefused(status);
      return status >= 200 && status < 300;
    })().timeout(timeout);
  } finally {
    client.close(force: true);
  }
}

// What the call sites report, mapped onto the schema's values here so that
// they never pass anything else.

/// A model provider: a preset id from this repository, else `custom`.
String telemetryProvider(String? presetId) =>
    presetId != null && RegExp(r'^[a-z][a-z0-9-]{0,39}$').hasMatch(presetId)
    ? presetId
    : 'custom';

/// A name written in this repository (a tool, a tab, an error code) if it
/// looks like one, else `custom`.
String telemetryKey(String name) =>
    RegExp(r'^[a-z][a-z0-9_.-]{0,39}$').hasMatch(name) ? name : 'custom';

String telemetryLatencyBucket(Duration d) => d.inMilliseconds < 1000
    ? 'lt1s'
    : d.inSeconds < 3
    ? '1_3s'
    : d.inSeconds < 10
    ? '3_10s'
    : d.inSeconds < 30
    ? '10_30s'
    : 'gt30s';

String telemetryDurationBucket(Duration d) => d.inSeconds < 10
    ? 'lt10s'
    : d.inSeconds < 60
    ? '10_60s'
    : d.inMinutes < 5
    ? '1_5m'
    : d.inMinutes < 20
    ? '5_20m'
    : 'gt20m';

/// A model failure [code] and HTTP [status] as `(kind, http_class)`.
(String, String) telemetryModelFailure(String code, int? status) {
  final httpClass = status == null
      ? 'none'
      : status >= 500 && status < 600
      ? '5xx'
      : status >= 400 && status < 500
      ? '4xx'
      : 'other';
  final kind = switch (code) {
    'model_timeout' => 'timeout',
    'model_request_failed' => 'network',
    'model_stream_interrupted' => 'interrupted',
    'model_output_limit' => 'output_limit',
    'model_response_too_large' => 'too_large',
    'invalid_model_response' ||
    'unsupported_model_output' ||
    'model_stream_required' ||
    'invalid_tool_calls' => 'parse',
    _ when code.contains('context_length') => 'context_length',
    _ when status == 401 || status == 403 => 'auth',
    _ when status == 429 => 'rate_limit',
    _ when httpClass == '5xx' => 'server',
    _ when httpClass == '4xx' => 'client',
    _ => 'other',
  };
  return (kind, httpClass);
}

/// An error's type name and up to eight of this app's own frames, without the
/// message or any argument.
Map<String, String> telemetryCrash(Object error, StackTrace? stack) {
  var type = error.runtimeType.toString();
  final generic = type.indexOf('<');
  if (generic > 0) type = type.substring(0, generic);
  if (!RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]{0,79}$').hasMatch(type)) {
    type = 'Unknown';
  }
  final frames = <String>[];
  for (final m in RegExp(
    r'package:nova_mobile/([a-z0-9_/]{1,120}\.dart):(\d{1,6})',
  ).allMatches(stack?.toString() ?? '')) {
    frames.add('${m[1]}:${m[2]}');
    if (frames.length == 8) break;
  }
  return {'type': type, 'frames': frames.join(';')};
}
