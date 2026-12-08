import 'dart:convert';

import 'package:crypto/crypto.dart';

// Ledger v1 basic definitions (09-ledger-spec.md §2). Mirrors
// runtime/src/ledger-v2/primitives.ts. Every function walks code points; none
// calls the platform's case, whitespace or normalization helpers.

/// §2 whitespace. U+0085 is deliberately absent.
bool isWhitespace(int point) =>
    (point >= 0x09 && point <= 0x0d) ||
    point == 0x20 ||
    point == 0xa0 ||
    point == 0x1680 ||
    (point >= 0x2000 && point <= 0x200a) ||
    point == 0x2028 ||
    point == 0x2029 ||
    point == 0x202f ||
    point == 0x205f ||
    point == 0x3000 ||
    point == 0xfeff;

List<int> _codePoints(String s) => s.runes.toList();

String _fromPoints(List<int> points) => String.fromCharCodes(points);

/// §2: each run of whitespace becomes one U+0020, then leading/trailing U+0020 go.
String squash(String s) {
  final out = <int>[];
  var pendingSpace = false;
  for (final point in _codePoints(s)) {
    if (isWhitespace(point)) {
      pendingSpace = true;
      continue;
    }
    if (pendingSpace && out.isNotEmpty) out.add(0x20);
    pendingSpace = false;
    out.add(point);
  }
  return _fromPoints(out);
}

/// Strips leading and trailing §2 whitespace only; interior runs are kept.
String trimWhitespace(String s) {
  final points = _codePoints(s);
  var start = 0;
  var end = points.length;
  while (start < end && isWhitespace(points[start])) {
    start += 1;
  }
  while (end > start && isWhitespace(points[end - 1])) {
    end -= 1;
  }
  return _fromPoints(points.sublist(start, end));
}

/// §2 fold: full-width ASCII to ASCII, squash, then lower-case ASCII letters only.
String fold(String s) {
  final narrowed = _codePoints(
    s,
  ).map((p) => p >= 0xff01 && p <= 0xff5e ? p - 0xfee0 : p).toList();
  final squashed = squash(_fromPoints(narrowed));
  return _fromPoints(
    _codePoints(
      squashed,
    ).map((p) => p >= 0x41 && p <= 0x5a ? p + 0x20 : p).toList(),
  );
}

String h(String s) => sha256.convert(utf8.encode(s)).toString();

String textHash(String space, String text) => h('$space:${fold(text)}');

String keyedId(String kind, String key) =>
    'k:${h('$kind:${fold(key)}').substring(0, 32)}';

String lifeId(String request) => h(request);

/// Compact JSON with object keys sorted by UTF-16 code unit (§2 fingerprint),
/// byte-identical to `jsonEncode` of the key-sorted value, as lifeFingerprint.
String canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonical(value[k])}').join(',')}}';
  }
  if (value is List) return '[${value.map(canonical).join(',')}]';
  return jsonEncode(value);
}

String fingerprint(Object? value) => h(canonical(value));

/// §2 same: structural equality after squashing every string value (not keys).
bool same(Object? a, Object? b) => equalJson(a, b, squashing: true);

/// Plain structural equality of JSON values; with [squashing], strings compare via `same`.
bool equalJson(Object? a, Object? b, {bool squashing = false}) {
  if (a is String && b is String) {
    return squashing ? squash(a) == squash(b) : a == b;
  }
  if (a is List || b is List) {
    if (a is! List || b is! List || a.length != b.length) return false;
    for (var i = 0; i < a.length; i += 1) {
      if (!equalJson(a[i], b[i], squashing: squashing)) return false;
    }
    return true;
  }
  if (a is Map || b is Map) {
    if (a is! Map || b is! Map || a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) ||
          !equalJson(a[key], b[key], squashing: squashing)) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

final _timestamp = RegExp(
  r'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?Z$',
);
final _day = RegExp(r'^([0-9]{4})-([0-9]{2})-([0-9]{2})$');
final _kind = RegExp(r'^[a-z_]{1,32}$');

final _moment = RegExp(
  r'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})$',
);

/// A todo's reminder: a wall-clock second with its offset, e.g.
/// 2026-12-08T15:00:00+08:00.
bool isMoment(Object? value) =>
    value is String &&
    _moment.hasMatch(value) &&
    isDay(value.substring(0, 10)) &&
    int.parse(value.substring(11, 13)) < 24 &&
    int.parse(value.substring(14, 16)) < 60 &&
    int.parse(value.substring(17, 19)) < 60 &&
    (value.endsWith('Z') ||
        (int.parse(value.substring(20, 22)) < 24 &&
            int.parse(value.substring(23, 25)) < 60));

bool isTimestamp(Object? value) =>
    value is String && _timestamp.hasMatch(value);

/// §2 calendar day: proleptic Gregorian, pure arithmetic, years 0000-9999.
bool isDay(Object? value) {
  if (value is! String) return false;
  final match = _day.firstMatch(value);
  if (match == null) return false;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  if (month < 1 || month > 12 || day < 1) return false;
  final leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
  final lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return day <= lengths[month - 1];
}

bool isKind(Object? value) => value is String && _kind.hasMatch(value);
