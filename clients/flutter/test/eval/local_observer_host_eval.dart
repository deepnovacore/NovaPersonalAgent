// Scores the on-device observation prompt against a local OpenAI-compatible server holding the
// same weights (for example `mlx_lm.server --model mlx-community/Qwen3.5-2B-4bit`). Quality only:
// timing on a Mac says nothing about a phone. Not part of the test suite (no `_test` suffix):
//
//   flutter test test/eval/local_observer_host_eval.dart \
//     --dart-define=NOVA_EVAL_MODEL=mlx-community/Qwen3.5-2B-4bit
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/local_observer.dart';

import '../../integration_test/local_observer_eval_cases.dart';
import '../../integration_test/local_observer_eval_score.dart';

const _endpoint = String.fromEnvironment(
  'NOVA_EVAL_ENDPOINT',
  defaultValue: 'http://127.0.0.1:8080/v1/chat/completions',
);
const _model = String.fromEnvironment('NOVA_EVAL_MODEL');
const _runs = int.fromEnvironment('NOVA_EVAL_RUNS', defaultValue: 1);

void main() {
  test(
    'on-device observation prompt, scored on a local server',
    () async {
      final client = HttpClient();
      addTearDown(client.close);
      final scores = <Map<String, dynamic>>[];
      for (var run = 0; run < _runs; run++) {
        for (final testCase in localObserverEvalCases) {
          final started = DateTime.now();
          var output = '';
          final observed = await observeLocally(
            (testCase['messages'] as List).cast<Map<String, dynamic>>(),
            existing: (testCase['existing'] as List).cast<String>(),
            generate: (turns, maxTokens) async {
              final request = await client.postUrl(Uri.parse(_endpoint));
              request.headers.contentType = ContentType.json;
              request.add(
                utf8.encode(
                  jsonEncode({
                    if (_model.isNotEmpty) 'model': _model,
                    'messages': turns,
                    'max_tokens': maxTokens,
                    'chat_template_kwargs': {'enable_thinking': false},
                  }),
                ),
              );
              final response = await request.close();
              final body = await utf8.decodeStream(response);
              expect(response.statusCode, 200, reason: body);
              return ((jsonDecode(body) as Map)['choices'] as List)
                          .first['message']['content']
                      as String? ??
                  '';
            },
            onOutput: (value) => output = value,
          );
          final score = scoreLocalObservation(
            testCase,
            observed,
            output: output,
            milliseconds: DateTime.now().difference(started).inMilliseconds,
          );
          scores.add(score);
          // ignore: avoid_print
          print(localObserverEvalLine('case', score));
        }
      }
      // ignore: avoid_print
      print(
        localObserverEvalLine('summary', summarizeLocalObservations(scores)),
      );
    },
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
