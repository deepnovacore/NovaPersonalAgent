import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../space/space_storage.dart';

/// Board feishu-scope-1213: the Space's Feishu switch (`feishu.sync`), the
/// same value on every device. Off by default: nothing is read. On reads the
/// chosen window (14 or 30 days, or 0 for every message) without the model;
/// `organize` is the user's 「开始整理」 after seeing the estimate. Mirrors
/// runtime/src/personal-agent/settings-sync.ts.
const feishuSyncKey = 'feishu.sync';

/// What organizing the messages read so far would cost, written by the device
/// that reads (`feishu.estimate`); amounts in CNY, null without a known price.
const feishuEstimateKey = 'feishu.estimate';

typedef FeishuSyncPolicy = ({bool enabled, int historyDays, bool organize});
typedef FeishuEstimate = ({
  int messages,
  int chats,
  double? low,
  double? high,
  double? dailyLow,
  double? dailyHigh,
  String model,
  bool reading,
});

const FeishuSyncPolicy feishuSyncDefault = (
  enabled: false,
  historyDays: 14,
  organize: false,
);

/// A `feishu.sync` value, or null for any other shape.
FeishuSyncPolicy? feishuSyncFrom(Object? v) {
  final days = v is Map ? v['history_days'] : null;
  if (v is! Map ||
      v['enabled'] is! bool ||
      v['organize'] is! bool ||
      days is! int ||
      !const [0, 14, 30].contains(days)) {
    return null;
  }
  return (
    enabled: v['enabled'] as bool,
    historyDays: v['history_days'] as int,
    organize: v['organize'] as bool,
  );
}

Map<String, Object?> feishuSyncJson(FeishuSyncPolicy p) => {
  'enabled': p.enabled,
  'history_days': p.historyDays,
  'organize': p.organize,
};

/// A `feishu.estimate` value, or null for any other shape.
FeishuEstimate? feishuEstimateFrom(Object? v) {
  bool count(Object? x) => x is int && x >= 0;
  bool amount(Object? x) => x == null || (x is num && x.isFinite && x >= 0);
  const amounts = ['low', 'high', 'daily_low', 'daily_high'];
  if (v is! Map ||
      !amounts.every(v.containsKey) ||
      !count(v['messages']) ||
      !count(v['chats']) ||
      !amounts.every((k) => amount(v[k])) ||
      v['model'] is! String ||
      (v['model'] as String).length > 128 ||
      (v['reading'] != null && v['reading'] != true) ||
      v['at'] is! String ||
      DateTime.tryParse(v['at'] as String) == null) {
    return null;
  }
  double? d(Object? x) => (x as num?)?.toDouble();
  return (
    messages: v['messages'] as int,
    chats: v['chats'] as int,
    low: d(v['low']),
    high: d(v['high']),
    dailyLow: d(v['daily_low']),
    dailyHigh: d(v['daily_high']),
    model: v['model'] as String,
    reading: v['reading'] == true,
  );
}

/// `¥4.1–6.9`; one decimal under ¥10, null without both ends. Same as the
/// desktop's `yuanRange`.
String? yuanRange(double? low, double? high) {
  if (low == null || high == null) return null;
  // A few fen read as ¥0.1, never ¥0: the estimate errs high.
  String f(double v) => v > 0 && v < 0.1
      ? '0.1'
      : v < 10
      ? ((v * 10).round() / 10).toString().replaceAll(RegExp(r'\.0$'), '')
      : v.round().toString();
  return f(low) == f(high) ? '¥${f(low)}' : '¥${f(low)}–${f(high)}';
}

/// The switch and the estimate as this phone keeps them; set here or by the
/// Space.
class FeishuSyncStore extends ChangeNotifier {
  /// Kept per Space: consent in one Space never carries into another.
  FeishuSyncStore({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance,
      _policyKey = SpaceStorage.secureKey('nova.feishu.sync.v1'),
      _estimateKey = SpaceStorage.secureKey('nova.feishu.estimate.v1');

  /// Held in memory only, already loaded: for tests.
  @visibleForTesting
  FeishuSyncStore.memory([this._policy, this._estimate])
    : _preferences = null,
      _policyKey = '',
      _estimateKey = '',
      _loaded = true;

  /// The current Space's.
  static FeishuSyncStore get shared => of(SpaceStorage.scope);
  static FeishuSyncStore of(SpaceRecord? space) =>
      _debug ??
      (_byScope[space?.id] ??= SpaceStorage.runScoped(
        space,
        () => FeishuSyncStore()..load().catchError((Object _) {}),
      ));
  static final _byScope = <String?, FeishuSyncStore>{};
  static FeishuSyncStore? _debug;
  @visibleForTesting
  static set debugShared(FeishuSyncStore? value) => _debug = value;

  final String _policyKey, _estimateKey;
  final Future<SharedPreferences> Function()? _preferences;
  bool _loaded = false;
  Object? _policy, _estimate;

  bool get loaded => _loaded;

  /// The switch; unset is off.
  FeishuSyncPolicy get policy => feishuSyncFrom(_policy) ?? feishuSyncDefault;

  /// The value as set (here or by the Space), null while never set: an
  /// untouched phone sends nothing.
  Object? get policyValue => _policy;
  Object? get estimateValue => _estimate;

  /// What organizing would cost; null when nothing waits (a settled estimate
  /// says zero messages).
  FeishuEstimate? get estimate => switch (feishuEstimateFrom(_estimate)) {
    final e? when e.messages > 0 => e,
    _ => null,
  };

  /// Where a chat's history starts for the chosen window.
  DateTime historyFrom(DateTime now) => policy.historyDays == 0
      ? DateTime.utc(1970)
      : now.subtract(Duration(days: policy.historyDays));

  Future<void> load() async {
    final preferences = _preferences;
    if (preferences == null) return;
    final prefs = await preferences();
    Object? read(String key) {
      try {
        final raw = prefs.getString(key);
        return raw == null ? null : jsonDecode(raw);
      } on FormatException {
        return null;
      }
    }

    _policy = feishuSyncFrom(read(_policyKey)) == null
        ? null
        : read(_policyKey);
    _estimate = feishuEstimateFrom(read(_estimateKey)) == null
        ? null
        : read(_estimateKey);
    _loaded = true;
    notifyListeners();
  }

  Future<void> _tail = Future.value();
  Future<void> _serial(Future<void> Function() write) {
    final next = _tail.then((_) => write());
    _tail = next.catchError((Object _) {});
    return next;
  }

  /// Changes part of the switch here.
  Future<void> change({bool? enabled, int? historyDays, bool? organize}) {
    final p = policy;
    return setPolicy(
      feishuSyncJson((
        enabled: enabled ?? p.enabled,
        historyDays: historyDays ?? p.historyDays,
        organize: organize ?? p.organize,
      )),
    );
  }

  /// A value from the Space or this phone; null clears it, another shape is
  /// ignored.
  Future<void> setPolicy(Object? value) => _write(_policyKey, value, true);
  Future<void> setEstimate(Object? value) => _write(_estimateKey, value, false);

  Future<void> _write(String key, Object? value, bool isPolicy) =>
      _serial(() async {
        if (!_loaded) await load();
        if (value != null &&
            (isPolicy ? feishuSyncFrom(value) : feishuEstimateFrom(value)) ==
                null) {
          return;
        }
        final prior = isPolicy ? _policy : _estimate;
        if (jsonEncode(prior) == jsonEncode(value)) return;
        if (isPolicy) {
          _policy = value;
        } else {
          _estimate = value;
        }
        final preferences = _preferences;
        if (preferences == null) return notifyListeners();
        final prefs = await preferences();
        if (value == null) {
          await prefs.remove(key);
        } else {
          await prefs.setString(key, jsonEncode(value));
        }
        notifyListeners();
      });
}
