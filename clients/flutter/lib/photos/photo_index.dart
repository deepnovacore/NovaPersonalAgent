import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../personal/local_life.dart' show LifePersistence;
import 'photo_labels.dart';

/// What the index keeps of one photo or video: when it was taken, its scene
/// labels (raw Vision identifiers), a place name, and how many faces and pets
/// it shows. No pixels, thumbnails, coordinates or text are ever kept.
@immutable
class PhotoRecord {
  const PhotoRecord({
    required this.at,
    this.labels = const [],
    this.place,
    this.faces = 0,
    this.pets = 0,
  });

  final DateTime at;
  final List<String> labels;
  final String? place;
  final int faces, pets;

  String get day => _day(at);

  Map<String, dynamic> toJson() => {
    't': at.millisecondsSinceEpoch,
    if (labels.isNotEmpty) 'l': labels,
    'p': ?place,
    if (faces > 0) 'f': faces,
    if (pets > 0) 'a': pets,
  };

  static PhotoRecord? fromJson(Object? value) {
    if (value is! Map || value['t'] is! int) return null;
    final place = value['p'];
    return PhotoRecord(
      at: DateTime.fromMillisecondsSinceEpoch(value['t'] as int),
      labels: [
        for (final label in value['l'] as List? ?? const [])
          if (label is String) label,
      ],
      place: place is String && place.trim().isNotEmpty ? place.trim() : null,
      faces: value['f'] is int ? value['f'] as int : 0,
      pets: value['a'] is int ? value['a'] as int : 0,
    );
  }
}

String _day(DateTime time) {
  final local = time.toLocal();
  return '${local.year.toString().padLeft(4, '0')}-'
      '${local.month.toString().padLeft(2, '0')}-'
      '${local.day.toString().padLeft(2, '0')}';
}

/// A label or place with how often it shows up, and on which days.
@immutable
class PhotoCount {
  const PhotoCount(this.name, this.count, this.days);
  final String name;
  final int count;

  /// Days it appears on, newest first, with that day's count.
  final List<({String day, int count})> days;
}

/// One day of photos, as the timeline and the model may see it.
@immutable
class PhotoDay {
  const PhotoDay({
    required this.day,
    required this.count,
    required this.labels,
    required this.places,
    required this.people,
    required this.pets,
  });
  final String day;

  /// Photos and videos taken that day.
  final int count;

  /// Display names, most frequent first.
  final List<String> labels;
  final List<String> places;

  /// How many of the day's photos show people, and pets.
  final int people, pets;
}

/// The photo index of one Space, stored as JSON in its private directory.
/// Keys are PhotoKit local identifiers; they never leave this phone.
class PhotoIndex extends ChangeNotifier {
  PhotoIndex(this.persistence);
  final LifePersistence persistence;

  final Map<String, PhotoRecord> _records = {};
  String? token;
  bool usePlaces = true;

  /// On once the user connects Photos in this Space, off again after they
  /// disconnect: nothing is tagged meanwhile, whatever iOS allows (the
  /// grant is app-wide, the choice is per Space).
  bool enabled = false;

  /// Place names were turned back on: the next full run looks them up for
  /// the photos already tagged.
  bool refill = false;

  /// Counts requests for a refill in this process, so a run clears only the
  /// requests made before it planned its work ([apply]'s `refilledAt`).
  int refillRequests = 0;
  bool _opened = false;
  Future<void> _writes = Future.value();

  bool get opened => _opened;
  int get length => _records.length;
  Iterable<String> get ids => _records.keys;
  Iterable<PhotoRecord> get records => _records.values;
  bool contains(String id) => _records.containsKey(id);

  Future<void> open() async {
    if (_opened) return;
    final text = await persistence.read();
    enabled = false;
    if (text != null && text.trim().isNotEmpty) {
      final value = jsonDecode(text);
      if (value is Map && value['v'] == 1) {
        token = value['token'] is String ? value['token'] as String : null;
        usePlaces = value['places'] != false;
        enabled = value['enabled'] != false;
        refill = value['refill'] == true;
        final assets = value['assets'];
        if (assets is Map) {
          assets.forEach((id, row) {
            final record = PhotoRecord.fromJson(row);
            if (id is String && record != null) _records[id] = record;
          });
        }
      }
    }
    _opened = true;
    notifyListeners();
  }

  /// Adds or replaces [records] and forgets [removed], then saves once.
  Future<void> apply({
    Map<String, PhotoRecord> records = const {},
    Iterable<String> removed = const [],
    String? token,
    int? refilledAt,
  }) {
    // A refill asked for after the run planned its work stays for the next.
    if (refilledAt != null && refilledAt == refillRequests) refill = false;
    for (final id in removed) {
      _records.remove(id);
    }
    // Place names switched off while a batch was out are not kept.
    _records.addAll(
      usePlaces
          ? records
          : {
              for (final MapEntry(key: id, value: r) in records.entries)
                id: r.place == null
                    ? r
                    : PhotoRecord(
                        at: r.at,
                        labels: r.labels,
                        faces: r.faces,
                        pets: r.pets,
                      ),
            },
    );
    if (token != null) this.token = token;
    notifyListeners();
    return _save();
  }

  /// Turns place names on or off. Off also forgets the names already found.
  Future<void> setUsePlaces(bool value) {
    if (value && !usePlaces) {
      refill = true;
      refillRequests++;
    }
    usePlaces = value;
    if (!value) {
      _records.updateAll(
        (_, r) => r.place == null
            ? r
            : PhotoRecord(
                at: r.at,
                labels: r.labels,
                faces: r.faces,
                pets: r.pets,
              ),
      );
    }
    notifyListeners();
    return _save();
  }

  /// Starts tagging again after a disconnect.
  Future<void> enable() {
    enabled = true;
    notifyListeners();
    return _save();
  }

  /// Forgets everything the index knows and stops tagging (disconnect).
  Future<void> clear() {
    _records.clear();
    token = null;
    enabled = false;
    notifyListeners();
    return _save();
  }

  Future<void> _save() {
    final text = jsonEncode({
      'v': 1,
      'token': token,
      'places': usePlaces,
      'enabled': enabled,
      if (refill) 'refill': true,
      'assets': {
        for (final entry in _records.entries) entry.key: entry.value.toJson(),
      },
    });
    final next = _writes.then((_) => persistence.write(text));
    _writes = next.catchError((Object _) {});
    return next;
  }

  /// Records taken within [from, to).
  Iterable<PhotoRecord> within(DateTime from, DateTime to) =>
      _records.values.where((r) => !r.at.isBefore(from) && r.at.isBefore(to));

  /// Days within [from, to), newest first. Labels without a display name
  /// are too generic to say anything and are left out.
  List<PhotoDay> days(DateTime from, DateTime to, {String language = 'zh'}) {
    final byDay = <String, List<PhotoRecord>>{};
    for (final record in within(from, to)) {
      (byDay[record.day] ??= []).add(record);
    }
    final days = [
      for (final MapEntry(key: day, value: rows) in byDay.entries)
        PhotoDay(
          day: day,
          count: rows.length,
          labels: _ranked([
            for (final row in rows) ...{
              for (final label in row.labels) ?photoLabelName(label, language),
            },
          ]),
          places: _ranked([for (final row in rows) ?row.place]),
          people: rows.where((r) => r.faces > 0).length,
          pets: rows.where((r) => r.pets > 0).length,
        ),
    ];
    return days..sort((a, b) => b.day.compareTo(a.day));
  }

  /// Display labels by how many photos show them, most first.
  List<PhotoCount> labelCounts(
    DateTime from,
    DateTime to, {
    String language = 'zh',
  }) => _counts(
    within(from, to),
    (r) => {for (final l in r.labels) ?photoLabelName(l, language)},
  );

  List<PhotoCount> placeCounts(DateTime from, DateTime to) =>
      _counts(within(from, to), (r) => {?r.place});

  static List<PhotoCount> _counts(
    Iterable<PhotoRecord> rows,
    Set<String> Function(PhotoRecord) names,
  ) {
    final perDay = <String, Map<String, int>>{};
    for (final row in rows) {
      for (final name in names(row)) {
        final days = perDay[name] ??= {};
        days[row.day] = (days[row.day] ?? 0) + 1;
      }
    }
    final counts = [
      for (final MapEntry(key: name, value: days) in perDay.entries)
        PhotoCount(
          name,
          days.values.fold(0, (a, b) => a + b),
          [
            for (final MapEntry(key: day, value: count) in days.entries)
              (day: day, count: count),
          ]..sort((a, b) => b.day.compareTo(a.day)),
        ),
    ];
    return counts..sort(
      (a, b) =>
          b.count != a.count ? b.count - a.count : a.name.compareTo(b.name),
    );
  }

  static List<String> _ranked(List<String> names) {
    final counts = <String, int>{};
    for (final name in names) {
      counts[name] = (counts[name] ?? 0) + 1;
    }
    return counts.keys.toList()..sort(
      (a, b) =>
          counts[b] != counts[a] ? counts[b]! - counts[a]! : a.compareTo(b),
    );
  }
}
