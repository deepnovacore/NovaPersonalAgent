import 'dart:convert';

/// What DiDi's ride link leaves out: the place names and the car type. The
/// link itself carries only coordinates and a product code, so the names
/// seen in earlier calls (place search, fare estimate) are remembered by
/// coordinate and added after `#` (`from`, `to`, `car`), where the chat's
/// ride card reads them. A fragment never reaches DiDi's server, and the
/// card opens the link without it. What is learnt is also kept for this
/// run ([nameAt], [carFor]), so a card can still name a trip whose link
/// lost its notes on the way through the model.
final class DidiTrips {
  final _names = <String, String>{};
  final _cars = <String, String>{};
  static final _seenNames = <String, String>{};
  static final _seenCars = <String, String>{};

  /// The place name seen at this coordinate in this run, if any.
  static String? nameAt(Object? lat, Object? lng) => _seenNames[_key(lat, lng)];

  /// The car type name for a DiDi product code seen in this run, if any.
  static String? carFor(String code) => _seenCars[code];

  static String? _key(Object? lat, Object? lng) {
    final a = double.tryParse('$lat'), b = double.tryParse('$lng');
    if (a == null || b == null) return null;
    return '${a.toStringAsFixed(4)},${b.toStringAsFixed(4)}';
  }

  void _remember(Object? lat, Object? lng, Object? name) {
    final key = _key(lat, lng);
    final label = name is String ? name.trim() : '';
    if (key != null && label.isNotEmpty && label.length <= 60) {
      _names[key] = label;
      _seenNames[key] = label;
    }
  }

  /// Returns [text], with the ride links in it completed when this is the
  /// link tool's answer.
  String decorate(String tool, Map<String, dynamic> args, String text) {
    switch (tool) {
      case 'maps_textsearch':
        try {
          final places = jsonDecode(text);
          for (final place in places is List ? places : const []) {
            if (place is! Map || place['location'] is! Map) continue;
            final at = place['location'] as Map;
            _remember(at['lat'], at['lng'], place['display_name']);
          }
        } catch (_) {}
      case 'taxi_estimate':
        _remember(args['from_lat'], args['from_lng'], args['from_name']);
        _remember(args['to_lat'], args['to_lng'], args['to_name']);
        for (final m in RegExp(
          r'(?:^|\n)\s*\d+\.\s*([^\n(（]+?)\s*\(product_category:\s*(\d+)\)',
        ).allMatches(text)) {
          _cars[m[2]!] = m[1]!.trim();
          _seenCars[m[2]!] = m[1]!.trim();
        }
      case 'taxi_generate_ride_app_link':
        final from = _names[_key(args['from_lat'], args['from_lng'])];
        final to = _names[_key(args['to_lat'], args['to_lng'])];
        final codes = '${args['product_category'] ?? ''}'.split(',');
        final car = codes.length == 1 ? _cars[codes.single.trim()] : null;
        final fragment = [
          if (from != null) 'from=${Uri.encodeComponent(from)}',
          if (to != null) 'to=${Uri.encodeComponent(to)}',
          if (car != null) 'car=${Uri.encodeComponent(car)}',
        ].join('&');
        if (fragment.isEmpty) return text;
        return text.replaceAllMapped(
          RegExp(r'https://v\.didi\.cn/(?!p/)[^\s"\\#]+'),
          (m) => '${m[0]}#$fragment',
        );
    }
    return text;
  }
}
