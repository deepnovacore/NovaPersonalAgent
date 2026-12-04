import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:shared_preferences/shared_preferences.dart';

import 'push_client.dart';

// 12-hub-spec §2.7.1 / 15 §3.4 (T3) on the phone: what a notice shows. The
// content toggle stays on this phone; quiet hours are the synced
// `quiet_hours` setting (14 §3.1), shared with the desktop's. Both are handed
// to the native side, which decides when a notice arrives (the app may not be
// running then).

const _showContentKey = 'nova.notice.show_content';
const _quietKey = 'nova.notice.quiet_hours';
final _clock = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');

/// A wall-clock time, "HH:mm".
bool clockValid(Object? value) => value is String && _clock.hasMatch(value);

/// Quiet hours, local wall clock; [start] after [end] spans midnight.
typedef QuietHours = ({String start, String end});

/// Board B ⑤ starts the user at 23:00–7:00.
const QuietHours defaultQuietHours = (start: '23:00', end: '07:00');

/// The synced `quiet_hours` value as quiet hours. A side another device left
/// out takes the desktop's default (22:00, 08:00); null when off or unusable.
QuietHours? quietHoursFrom(Object? value) {
  if (value is! Map) return null;
  final start = value['start'] ?? '22:00', end = value['end'] ?? '08:00';
  if (!clockValid(start) || !clockValid(end) || start == end) return null;
  return (start: start as String, end: end as String);
}

class NoticePrefsStore extends ChangeNotifier {
  NoticePrefsStore({
    Future<SharedPreferences> Function()? preferences,
    PushPlatform? platform,
  }) : _preferences = preferences ?? SharedPreferences.getInstance,
       _platform = platform ?? const NativePushPlatform();

  static NoticePrefsStore get shared => _shared ??= NoticePrefsStore()..load();
  static NoticePrefsStore? _shared;
  @visibleForTesting
  static set debugShared(NoticePrefsStore? value) => _shared = value;

  final Future<SharedPreferences> Function() _preferences;
  final PushPlatform _platform;
  bool _loaded = false, _showContent = true;
  QuietHours? _quiet;

  bool get loaded => _loaded;

  /// T3: content by default; off shows only the kind (「有新结果」).
  bool get showContent => _showContent;

  /// Null when off.
  QuietHours? get quietHours => _quiet;

  Future<void> load() async {
    final prefs = await _preferences();
    _showContent = prefs.getBool(_showContentKey) ?? true;
    final raw = prefs.getString(_quietKey);
    try {
      _quiet = raw == null ? null : quietHoursFrom(jsonDecode(raw));
    } on FormatException {
      _quiet = null;
    }
    _loaded = true;
    notifyListeners();
    await _push();
  }

  /// Writes run one at a time, so a native write never carries a value
  /// another write is about to replace.
  Future<void> _tail = Future.value();
  Future<void> _serial(Future<void> Function() write) {
    final next = _tail.then((_) => write());
    _tail = next.catchError((Object _) {});
    return next;
  }

  Future<void> setShowContent(bool value) => _serial(() async {
    if (!_loaded) await load();
    if (value == _showContent) return;
    // The native side first: if it refuses, the switch stays where the
    // extension actually is (content must not show while it reads off).
    if (!await _push(showContent: value)) return;
    _showContent = value;
    await (await _preferences()).setBool(_showContentKey, value);
    notifyListeners();
  });

  Future<void> setQuietHours(QuietHours? value) => _serial(() async {
    if (value != null &&
        (!clockValid(value.start) ||
            !clockValid(value.end) ||
            value.start == value.end)) {
      throw ArgumentError('invalid_quiet_hours');
    }
    if (!_loaded) await load();
    if (value == _quiet) return;
    _quiet = value;
    final prefs = await _preferences();
    if (value == null) {
      await prefs.remove(_quietKey);
    } else {
      await prefs.setString(
        _quietKey,
        jsonEncode({'start': value.start, 'end': value.end}),
      );
    }
    notifyListeners();
    await _push();
  });

  /// Ticks once the native side holds a change: what reads the prefs
  /// natively (booking reminders) goes after this, not [notifyListeners].
  final pushed = ValueNotifier<int>(0);

  /// False when the native side refused the change.
  Future<bool> _push({bool? showContent}) async {
    try {
      await _platform.setNoticePrefs(
        showContent: showContent ?? _showContent,
        quietStart: _quiet?.start,
        quietEnd: _quiet?.end,
      );
      pushed.value++;
      return true;
    } on PlatformException {
      return false;
    } catch (_) {
      // No native side (tests, desktop builds): nothing shows notices there.
      return true;
    }
  }
}
