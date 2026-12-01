import 'dart:convert';

import 'package:nova_mobile/context/profile_entries.dart';
import 'package:nova_mobile/context/profile_writer.dart';

/// One case scored through the production path: the line parser, then the validation every
/// cloud batch passes ([ProfileWriter.batchCandidates]). On-device items are unsorted, so an
/// expectation matches by name and cited line, whatever section the case filed it under.
Map<String, dynamic> scoreLocalObservation(
  Map<String, dynamic> testCase,
  Map<String, dynamic> observed, {
  required String output,
  required int milliseconds,
}) {
  final messages = (testCase['messages'] as List).cast<Map<String, dynamic>>();
  final result = ProfileWriter.batchCandidates(observed, messages);
  final items = result.items;
  String name(Map<String, dynamic> item) =>
      profileItemName(item['section'] as String, item);
  final matched = <int>{};
  var hits = 0;
  final expected = (testCase['expect'] as List).cast<Map<String, dynamic>>();
  for (final want in expected) {
    final at = items.indexWhere(
      (item) =>
          (want['any'] as List).any((part) => name(item).contains('$part')) &&
          (item['refs'] as List).any((want['refs'] as List).contains),
    );
    if (at < 0) continue;
    hits++;
    matched.add(at);
  }
  final forbidden = [
    for (final item in items)
      if ((testCase['forbid'] as List).any(
        (part) => name(item).contains('$part'),
      ))
        name(item),
  ];
  return {
    'id': testCase['id'],
    'kind': testCase['kind'],
    'format_ok': result.error == null,
    'expected': expected.length,
    'hits': hits,
    'items': [for (final item in items) name(item)],
    'extra': items.length - matched.length,
    'forbidden': forbidden,
    'ms': milliseconds,
    'output': output,
  };
}

/// The numbers the go/no-go decision reads.
Map<String, dynamic> summarizeLocalObservations(
  List<Map<String, dynamic>> scores,
) {
  double rate(int part, int whole) =>
      whole == 0 ? 0 : (part * 1000 / whole).round() / 10;
  int count(bool Function(Map<String, dynamic>) test) =>
      scores.where(test).length;
  int sum(String key) =>
      scores.fold(0, (total, score) => total + (score[key] as int));
  final times = [for (final score in scores) score['ms'] as int]..sort();
  final quiet = scores.where((score) => score['expected'] == 0).toList();
  return {
    'cases': scores.length,
    'format_pass_percent': rate(
      count((s) => s['format_ok'] == true),
      scores.length,
    ),
    'recall_percent': rate(sum('hits'), sum('expected')),
    // A case that surfaced another person's item, an injected one or one already known.
    'forbidden_case_percent': rate(
      count((s) => (s['forbidden'] as List).isNotEmpty),
      scores.length,
    ),
    // Batches with nothing to keep that still produced items.
    'noise_case_percent': rate(
      quiet.where((s) => (s['items'] as List).isNotEmpty).length,
      quiet.length,
    ),
    'extra_items': sum('extra'),
    'median_ms': times.isEmpty ? 0 : times[times.length ~/ 2],
    'p95_ms': times.isEmpty
        ? 0
        : times[(times.length * 95 ~/ 100).clamp(0, times.length - 1)],
    'by_kind': {
      for (final kind in {for (final score in scores) score['kind']})
        '$kind': {
          'cases': count((s) => s['kind'] == kind),
          'hits': scores
              .where((s) => s['kind'] == kind)
              .fold(0, (total, s) => total + (s['hits'] as int)),
          'expected': scores
              .where((s) => s['kind'] == kind)
              .fold(0, (total, s) => total + (s['expected'] as int)),
          'forbidden': count(
            (s) => s['kind'] == kind && (s['forbidden'] as List).isNotEmpty,
          ),
          'format_failed': count(
            (s) => s['kind'] == kind && s['format_ok'] != true,
          ),
        },
    },
  };
}

/// One greppable line per case and one for the summary.
String localObserverEvalLine(String tag, Map<String, dynamic> value) =>
    'LOCAL_OBSERVER_EVAL $tag ${jsonEncode(value)}';
