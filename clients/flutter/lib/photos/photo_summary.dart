import 'photo_index.dart';

final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');

DateTime? _parse(Object? value) =>
    value is String && _date.hasMatch(value) ? DateTime.tryParse(value) : null;

/// What `photos.summary` returns: labels, places, counts and day summaries
/// for a range of days. Only display names, dates and counts: no pixels,
/// coordinates, asset identifiers or screenshot text exist in the index.
///
/// [args] may carry `start` and `end` (`YYYY-MM-DD`, both inclusive); the
/// default is the last 30 days. The range is clamped to the 90 days indexed.
Map<String, dynamic> photoSummary(
  PhotoIndex? index,
  Map<String, dynamic> args, {
  required DateTime now,
  String language = 'zh',
}) {
  if (index == null || !index.opened || index.length == 0) {
    return {
      'available': false,
      'reason': 'photos_not_indexed',
      'message':
          'Photos are not connected or not tagged yet. The user can connect Photos under Connectors.',
    };
  }
  final today = DateTime(now.year, now.month, now.day);
  // Calendar days, not 24-hour spans: a fall-back day is 25 hours long.
  final earliest = DateTime(now.year, now.month, now.day - 90);
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  var from =
      _parse(args['start']) ?? DateTime(now.year, now.month, now.day - 29);
  final end = _parse(args['end']) ?? today;
  var to = DateTime(end.year, end.month, end.day + 1);
  if (from.isBefore(earliest)) from = earliest;
  if (to.isAfter(tomorrow)) to = tomorrow;
  if (!from.isBefore(to)) {
    return {'available': true, 'photos': 0, 'days': const []};
  }
  final days = index.days(from, to, language: language);
  String day(DateTime value) => value.toIso8601String().substring(0, 10);
  return {
    'available': true,
    'start': day(from),
    'end': day(DateTime(to.year, to.month, to.day - 1)),
    'photos': days.fold<int>(0, (sum, d) => sum + d.count),
    'labels': [
      for (final count
          in index.labelCounts(from, to, language: language).take(20))
        {'name': count.name, 'count': count.count},
    ],
    'places': [
      for (final count in index.placeCounts(from, to).take(10))
        {'name': count.name, 'count': count.count},
    ],
    'days': [
      for (final d in days.take(31))
        {
          'date': d.day,
          'count': d.count,
          if (d.places.isNotEmpty) 'places': d.places.take(3).toList(),
          if (d.labels.isNotEmpty) 'labels': d.labels.take(6).toList(),
          if (d.people > 0) 'with_people': d.people,
          if (d.pets > 0) 'with_pets': d.pets,
        },
    ],
    'note':
        'Tagged on this phone by the system image classifier; labels can be wrong. The photos themselves are not available.',
  };
}
