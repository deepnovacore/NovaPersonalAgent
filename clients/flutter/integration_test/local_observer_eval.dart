// On-device observation eval on a real iPhone: the installed on-device model, the production
// runtime, the production parser and validation. A plain app entry point, not a `flutter test`
// target: `flutter test` uninstalls the app when it finishes, which would delete the downloaded
// model and everything else in the app's container. Build it as the app and launch it:
//
//   flutter build ios --release --config-only -t integration_test/local_observer_eval.dart
//   xcodebuild … && xcrun devicectl device install app …
//   xcrun devicectl device process launch --console --device <udid> <bundle id>
//
// Prints one `LOCAL_OBSERVER_EVAL` line per case and a summary, and writes the same lines to
// Documents/local-observer-eval.jsonl. Reinstall the normal build afterwards.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:nova_local_ai/nova_local_ai.dart' show LocalLlmText;
import 'package:nova_mobile/context/local_observer.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_runtime.dart';
import 'package:path_provider/path_provider.dart';

import 'local_observer_eval_cases.dart';
import 'local_observer_eval_score.dart';

final _status = ValueNotifier('端侧观察评测：准备中');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder(
            valueListenable: _status,
            builder: (_, value, _) => Text(value, textAlign: TextAlign.center),
          ),
        ),
      ),
    ),
  );
  final log = File(
    '${(await getApplicationDocumentsDirectory()).path}/local-observer-eval.jsonl',
  );
  if (await log.exists()) await log.delete();
  Future<void> emit(String tag, Map<String, dynamic> value) async {
    final line = localObserverEvalLine(tag, value);
    // ignore: avoid_print
    print(line);
    await log.writeAsString('$line\n', mode: FileMode.append, flush: true);
  }

  try {
    final runtime = LocalRuntime.instance;
    if (!await runtime.installed(iosLocalLlmId)) {
      await emit('error', {'code': 'local_model_missing'});
      _status.value = '本地模型尚未下载';
      return;
    }
    // The engine refuses to load until the app is in the foreground.
    await Future<void>.delayed(const Duration(seconds: 2));
    final epoch = runtime.epoch;
    final loading = DateTime.now();
    await runtime.ensureLlm(iosLocalLlmId, epoch: epoch);
    await emit('load', {
      'ms': DateTime.now().difference(loading).inMilliseconds,
    });
    final scores = <Map<String, dynamic>>[];
    for (final testCase in localObserverEvalCases) {
      _status.value =
          '端侧观察评测：${scores.length + 1} / ${localObserverEvalCases.length}\n请保持屏幕常亮';
      final started = DateTime.now();
      var output = '';
      final observed = await observeLocally(
        (testCase['messages'] as List).cast<Map<String, dynamic>>(),
        existing: (testCase['existing'] as List).cast<String>(),
        generate: (turns, maxTokens) async {
          final output = StringBuffer();
          await for (final event in runtime.generate(
            epoch,
            turns,
            maxTokens: maxTokens,
          )) {
            if (event is LocalLlmText) output.write(event.text);
          }
          return '$output';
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
      await emit('case', score);
    }
    await emit('summary', summarizeLocalObservations(scores));
    _status.value = '端侧观察评测：完成';
  } catch (error) {
    await emit('error', {'code': '$error'});
    _status.value = '端侧观察评测：失败\n$error';
  }
}
