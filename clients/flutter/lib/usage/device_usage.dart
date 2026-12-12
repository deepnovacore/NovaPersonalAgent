import 'dart:convert';

import 'usage_pricing.dart';
import 'usage_record.dart';
import 'usage_summary.dart';

/// A device's monthly usage totals, as every Space member publishes them
/// under `device.<id>.usage` (docs/specs/usage-cross-device.md). Only totals:
/// no single call, prompt or reply ever leaves the device.
class DeviceUsage {
  const DeviceUsage({
    required this.updatedAt,
    required this.priceDate,
    required this.months,
  });

  final DateTime updatedAt;
  final String priceDate;

  /// Newest first, at most [maxMonths].
  final List<DeviceUsageMonth> months;

  static const maxMonths = 3, maxBytes = 8192;
  static const _maxVendors = 40, _maxModels = 20, _maxFeatures = 12;

  /// Whether these totals speak for month [key] (`YYYY-MM`): the month they
  /// were written in and the [maxMonths] - 1 before it. Outside that, a
  /// missing month is unknown, not nothing spent.
  bool covers(String key) {
    final at = updatedAt.toLocal();
    final newest = DateTime(at.year, at.month);
    final oldest = DateTime(at.year, at.month - (maxMonths - 1));
    return key.compareTo(DeviceUsageMonth.key(oldest)) >= 0 &&
        key.compareTo(DeviceUsageMonth.key(newest)) <= 0;
  }

  DeviceUsageMonth? month(String key) {
    for (final m in months) {
      if (m.month == key) return m;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'v': 1,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'priceDate': priceDate,
    'months': [for (final m in months) m.toJson()],
  };

  /// The same totals, ignoring when they were written.
  String get content => jsonEncode({
    'priceDate': priceDate,
    'months': [for (final m in months) m.toJson()],
  });

  /// [v] when it follows every rule of the contract, else null: one broken
  /// device only drops out of the merged view.
  static DeviceUsage? fromJson(Object? v) {
    try {
      if (v is! Map || v['v'] != 1) return null;
      if (utf8.encode(jsonEncode(v)).length > maxBytes) return null;
      final updated = v['updatedAt'],
          date = v['priceDate'],
          months = v['months'];
      if (updated is! String || updated.length > 40) return null;
      if (date is! String || date.length > 40) return null;
      final at = DateTime.tryParse(updated);
      if (at == null || months is! List || months.length > maxMonths) {
        return null;
      }
      final parsed = <DeviceUsageMonth>[];
      for (final m in months) {
        final month = DeviceUsageMonth._fromJson(m);
        if (month == null) return null;
        // Newest first, no repeats.
        if (parsed.isNotEmpty &&
            parsed.last.month.compareTo(month.month) <= 0) {
          return null;
        }
        parsed.add(month);
      }
      return DeviceUsage(updatedAt: at, priceDate: date, months: parsed);
    } catch (_) {
      return null;
    }
  }

  /// This device's last [maxMonths] months, from its own ledger: [records]
  /// by month start. Trimmed to [maxBytes]: models go first, then the
  /// oldest months.
  static DeviceUsage build(
    Map<DateTime, List<UsageRecord>> records, {
    required DateTime now,
  }) {
    // The current month and the two before it, by the calendar.
    final oldest = DateTime(now.year, now.month - (maxMonths - 1));
    final keys = records.keys.where((k) => !k.isBefore(oldest)).toList()
      ..sort((a, b) => b.compareTo(a));
    var months = [
      for (final k in keys.take(maxMonths))
        if (records[k]!.any((r) => !usageLocalHost(r.host)))
          DeviceUsageMonth.of(k, records[k]!),
    ];
    DeviceUsage make() =>
        DeviceUsage(updatedAt: now, priceDate: usagePriceDate, months: months);
    int size() => utf8.encode(jsonEncode(make().toJson())).length;
    if (size() > maxBytes) {
      months = [for (final m in months) m._withoutModels()];
    }
    while (months.isNotEmpty && size() > maxBytes) {
      months = months.sublist(0, months.length - 1);
    }
    return make();
  }
}

/// Totals for one vendor, model or feature.
class DeviceUsageLine {
  const DeviceUsageLine({
    required this.id,
    this.cny = 0,
    this.usd = 0,
    this.calls = 0,
    this.unpriced = 0,
    this.models = const [],
  });

  final String id;
  final double cny, usd;
  final int calls, unpriced;

  /// A vendor's models; empty for models and features.
  final List<DeviceUsageLine> models;

  bool get priced => cny > 0 || usd > 0;

  Map<String, Object?> toJson({bool withModels = false}) => {
    'id': id,
    'cny': _round(cny),
    'usd': _round(usd),
    'calls': calls,
    'unpriced': unpriced,
    if (withModels) 'models': [for (final m in models) m.toJson()],
  };

  static DeviceUsageLine? _fromJson(Object? v, {int? models}) {
    if (v is! Map) return null;
    final id = v['id'];
    if (id is! String || id.isEmpty || id.length > 128) return null;
    final cny = _money(v['cny']), usd = _money(v['usd']);
    final calls = _count(v['calls']), unpriced = _count(v['unpriced']);
    if (cny == null || usd == null || calls == null || unpriced == null) {
      return null;
    }
    final lines = <DeviceUsageLine>[];
    // Only a vendor's line lists models, and then as a list.
    if (v.containsKey('models')) {
      final list = v['models'];
      if (models == null) return null;
      if (list is! List || list.length > models) return null;
      for (final m in list) {
        final line = _fromJson(m);
        if (line == null) return null;
        lines.add(line);
      }
    }
    return DeviceUsageLine(
      id: id,
      cny: cny,
      usd: usd,
      calls: calls,
      unpriced: unpriced,
      models: lines,
    );
  }
}

/// One month of a device's usage.
class DeviceUsageMonth {
  const DeviceUsageMonth({
    required this.month,
    required this.total,
    this.vendors = const [],
    this.features = const [],
  });

  /// `YYYY-MM`.
  final String month;
  final DeviceUsageLine total;
  final List<DeviceUsageLine> vendors, features;

  static final _monthPattern = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');

  static String key(DateTime month) =>
      '${month.year.toString().padLeft(4, '0')}-'
      '${month.month.toString().padLeft(2, '0')}';

  factory DeviceUsageMonth.of(DateTime month, List<UsageRecord> records) {
    final total = _Sum(), vendors = <String, _Sum>{};
    final models = <String, Map<String, _Sum>>{}, features = <String, _Sum>{};
    for (final r in records) {
      // A model on this machine or the home network is like an on-device
      // one: not in the shared totals.
      if (usageLocalHost(r.host)) continue;
      final vendor = usageVendor(r), feature = sharedUsageFeature(r.feature);
      for (final sum in [
        total,
        vendors[vendor] ??= _Sum(),
        (models[vendor] ??= {})[r.model] ??= _Sum(),
        features[feature] ??= _Sum(),
      ]) {
        sum.add(r);
      }
    }
    List<DeviceUsageLine> lines(
      Map<String, _Sum> sums,
      int limit, [
      Map<String, Map<String, _Sum>>? nested,
    ]) {
      final sorted = sums.entries.toList()
        ..sort((a, b) => b.value.weight.compareTo(a.value.weight));
      return [
        for (final e in sorted.take(limit))
          e.value.line(
            e.key,
            models: nested == null
                ? const []
                : lines(nested[e.key] ?? const {}, DeviceUsage._maxModels),
          ),
      ];
    }

    return DeviceUsageMonth(
      month: key(month),
      total: total.line('total'),
      vendors: lines(vendors, DeviceUsage._maxVendors, models),
      features: lines(features, DeviceUsage._maxFeatures),
    );
  }

  DeviceUsageMonth _withoutModels() => DeviceUsageMonth(
    month: month,
    total: total,
    vendors: [
      for (final v in vendors)
        DeviceUsageLine(
          id: v.id,
          cny: v.cny,
          usd: v.usd,
          calls: v.calls,
          unpriced: v.unpriced,
        ),
    ],
    features: features,
  );

  Map<String, Object?> toJson() => {
    'month': month,
    ...total.toJson()..remove('id'),
    'vendors': [for (final v in vendors) v.toJson(withModels: true)],
    'features': [for (final f in features) f.toJson()],
  };

  static DeviceUsageMonth? _fromJson(Object? v) {
    if (v is! Map) return null;
    final month = v['month'];
    if (month is! String || !_monthPattern.hasMatch(month)) return null;
    final total = DeviceUsageLine._fromJson({...v, 'id': 'total'});
    final vendors = v['vendors'], features = v['features'];
    if (total == null || vendors is! List || features is! List) return null;
    if (vendors.length > DeviceUsage._maxVendors ||
        features.length > DeviceUsage._maxFeatures) {
      return null;
    }
    final vs = <DeviceUsageLine>[], fs = <DeviceUsageLine>[];
    for (final x in vendors) {
      final line = DeviceUsageLine._fromJson(x, models: DeviceUsage._maxModels);
      if (line == null) return null;
      vs.add(line);
    }
    for (final x in features) {
      final line = DeviceUsageLine._fromJson(x);
      if (line == null) return null;
      fs.add(line);
    }
    return DeviceUsageMonth(
      month: month,
      total: total,
      vendors: vs,
      features: fs,
    );
  }
}

/// The feature ids both kinds of device share.
const sharedUsageFeatures = [
  'chat',
  'call',
  'speech',
  'memory',
  'background',
  'other',
];

String sharedUsageFeature(UsageFeature f) => switch (f) {
  UsageFeature.chat => 'chat',
  UsageFeature.call => 'call',
  UsageFeature.dictation || UsageFeature.readAloud => 'speech',
  UsageFeature.profile || UsageFeature.diary => 'memory',
  UsageFeature.probe || UsageFeature.other => 'other',
};

String sharedUsageFeatureLabel(String id, String language) {
  final zh = language == 'zh';
  return switch (id) {
    'chat' => zh ? '对话' : 'Chat',
    'call' => zh ? '语音通话' : 'Calls',
    'speech' => zh ? '听写与朗读' : 'Dictation and read aloud',
    'memory' => zh ? '画像与记忆' : 'Profile and memory',
    'background' => zh ? '定时与后台' : 'Scheduled and background',
    _ => zh ? '其他' : 'Other',
  };
}

class _Sum {
  double cny = 0, usd = 0;
  int calls = 0, unpriced = 0;

  /// For ordering rows: yuan and dollars side by side, then calls.
  double get weight => cny + usd * 7 + calls / 1e6;

  void add(UsageRecord r) {
    calls++;
    if (usageUnbilled(r)) return;
    final price = priceUsage(r);
    if (price == null) {
      unpriced++;
      return;
    }
    cny += price.cny;
    usd += price.usd;
  }

  DeviceUsageLine line(String id, {List<DeviceUsageLine> models = const []}) =>
      DeviceUsageLine(
        // A long custom model name must not void the whole summary.
        id: id.length > 128 ? id.substring(0, 128) : id,
        cny: cny,
        usd: usd,
        calls: calls,
        unpriced: unpriced,
        models: models,
      );
}

double _round(double v) => (v * 1e6).roundToDouble() / 1e6;

double? _money(Object? v) =>
    v is num && v.isFinite && v >= 0 ? v.toDouble() : null;

/// A JSON whole number the computer reads too: `1.0` is one, and nothing
/// past JavaScript's safe integers.
int? _count(Object? v) {
  if (v is! num || !v.isFinite || v < 0 || v > 9007199254740991) return null;
  return v == v.truncate() ? v.toInt() : null;
}

/// Loopback, link-local and private-network hosts (the computer's
/// `localHost` in runtime/src/usage/device-usage.ts).
bool usageLocalHost(String host) {
  final h = host.toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
  if (h == 'localhost' || h.endsWith('.localhost') || h.endsWith('.local')) {
    return true;
  }
  if (h == '::1' || h == '::') return true;
  if (RegExp(r'^(?:fc|fd)[0-9a-f]{0,2}:').hasMatch(h) ||
      RegExp(r'^fe[89ab][0-9a-f]?:').hasMatch(h)) {
    return true;
  }
  final v4 = RegExp(
    r'^(?:::ffff:)?(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}$',
  ).firstMatch(h);
  if (v4 == null) return false;
  final a = int.parse(v4[1]!), b = int.parse(v4[2]!);
  return a == 127 ||
      a == 10 ||
      a == 0 ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      (a == 169 && b == 254);
}
