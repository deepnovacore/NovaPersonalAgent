// Re-scores a device run offline: the naming answers recorded in a `local-observer-eval.jsonl`
// are replayed through the current parser and host rules, so those can be changed and compared
// without the phone.
//
//   NOVA_EVAL_LOG=/path/eval.jsonl flutter test test/eval/local_observer_replay.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/local_observer.dart';

import '../../integration_test/local_observer_eval_cases.dart';
import '../../integration_test/local_observer_eval_score.dart';

void main() {
  test('replay a device run', () async {
    final recorded = <String, Map<String, dynamic>>{};
    for (final line in File(
      Platform.environment['NOVA_EVAL_LOG']!,
    ).readAsLinesSync()) {
      const prefix = 'LOCAL_OBSERVER_EVAL case ';
      if (!line.startsWith(prefix)) continue;
      final score = jsonDecode(line.substring(prefix.length)) as Map;
      recorded['${score['id']}'] = Map<String, dynamic>.from(score);
    }
    final scores = <Map<String, dynamic>>[];
    for (final testCase in localObserverEvalCases) {
      final log = recorded[testCase['id']]!;
      final observed = await observeLocally(
        (testCase['messages'] as List).cast<Map<String, dynamic>>(),
        existing: (testCase['existing'] as List).cast<String>(),
        generate: (_, _) async => log['output'] as String,
      );
      final score = scoreLocalObservation(
        testCase,
        observed,
        output: log['output'] as String,
        milliseconds: log['ms'] as int,
      );
      scores.add(score);
      // ignore: avoid_print
      print(
        '${score['id']} hits ${score['hits']}/${score['expected']} extra ${score['extra']} ${score['items']}',
      );
    }
    // ignore: avoid_print
    print(localObserverEvalLine('summary', summarizeLocalObservations(scores)));
  });
}
