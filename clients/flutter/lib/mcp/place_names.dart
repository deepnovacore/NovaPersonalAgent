import 'dart:convert';

/// Place names seen in this run's map lookups, by coordinate. Map links
/// (Amap's `amapuri://navi`, DiDi's ride link) often carry only
/// coordinates; the chat's cards name their start and end from here.
///
/// Fed by Apple Maps search and geocoding, Amap's lookups and DiDi's place
/// search. A name is found again within about 50 m of where it was seen, so a
/// link whose coordinates were rounded on the way through the model still
/// matches.
abstract final class PlaceNames {
  static final _seen = <({double lat, double lng, String name})>[];

  /// Kept small: the newest names win.
  static const _most = 200;

  static double? _number(Object? value) =>
      value is num ? value.toDouble() : double.tryParse('${value ?? ''}');

  static void remember(Object? lat, Object? lng, Object? name) {
    final a = _number(lat), b = _number(lng);
    final label = name is String ? name.trim() : '';
    if (a == null || b == null || label.isEmpty || label.length > 60) return;
    if (a.abs() > 90 || b.abs() > 180) return;
    _seen.removeWhere((p) => _near(p, a, b));
    _seen.add((lat: a, lng: b, name: label));
    if (_seen.length > _most) _seen.removeAt(0);
  }

  static bool _near(
    ({double lat, double lng, String name}) p,
    double a,
    double b,
  ) => (p.lat - a).abs() < .0005 && (p.lng - b).abs() < .0005;

  /// The name seen at this coordinate in this run, if any.
  static String? nameAt(Object? lat, Object? lng) {
    final a = _number(lat), b = _number(lng);
    if (a == null || b == null) return null;
    for (final p in _seen.reversed) {
      if (_near(p, a, b)) return p.name;
    }
    return null;
  }

  /// Every named place in a lookup's answer: rows with a name and either
  /// `latitude`/`longitude`, `lat`/`lng`, a `location` map, or Amap's
  /// `location: "lng,lat"`. [fallback] names a row that has none (an
  /// address that was geocoded).
  static void learn(Object? value, {String? fallback}) {
    if (value is String) {
      try {
        value = jsonDecode(value);
      } catch (_) {
        return;
      }
    }
    void walk(Object? node, int depth) {
      if (depth > 6) return;
      if (node is List) {
        for (final item in node) {
          walk(item, depth + 1);
        }
        return;
      }
      if (node is! Map) return;
      final name =
          node['name'] ??
          node['display_name'] ??
          node['formatted_address'] ??
          fallback;
      final at = node['location'];
      if (node['latitude'] != null) {
        remember(node['latitude'], node['longitude'], name);
      } else if (node['lat'] != null) {
        remember(node['lat'], node['lng'] ?? node['lon'], name);
      } else if (at is Map) {
        remember(at['lat'], at['lng'] ?? at['lon'], name);
      } else if (at is String) {
        final parts = at.split(',');
        if (parts.length == 2) remember(parts[1], parts[0], name);
      }
      for (final child in node.values) {
        if (child is Map || child is List) walk(child, depth + 1);
      }
    }

    walk(value, 0);
  }

  /// An MCP `decorate` hook: learns from the answer, changes nothing.
  static String decorate(String tool, Map<String, dynamic> args, String text) {
    learn(text, fallback: args['address'] is String ? args['address'] : null);
    return text;
  }
}
