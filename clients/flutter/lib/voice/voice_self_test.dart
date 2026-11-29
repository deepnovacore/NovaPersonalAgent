import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'voice_provider.dart';
import 'voice_provider_factory.dart';
import 'voice_settings.dart';

/// Debug and profile builds only: when launched with NOVA_SELFTEST_WAV (a 16 kHz mono 16-bit
/// WAV in the app's container), runs one call turn through the configured voice pipeline with
/// no UI and logs its timings, so a device can be measured without anyone speaking to it.
/// NOVA_SELFTEST_ASIDE (another WAV) is played into the reply 3 s after it starts speaking.
Future<void> maybeRunVoiceSelfTest(
  Future<VoiceConfiguration?> Function() read,
) async {
  if (kReleaseMode || Platform.environment.containsKey('FLUTTER_TEST')) return;
  // Settings come from the environment or, as devicectl can copy files but a launch may drop
  // its environment, from Documents/selftest/run (KEY=VALUE lines), deleted once read.
  final String home;
  try {
    home = (await getApplicationDocumentsDirectory()).parent.path;
  } catch (_) {
    return;
  }
  final settings = {...Platform.environment};
  final run = File('$home/Documents/selftest/run');
  if (run.existsSync()) {
    for (final line in run.readAsLinesSync()) {
      final eq = line.indexOf('=');
      if (eq > 0) {
        settings[line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
      }
    }
    run.deleteSync();
  }
  // Relative to the app's container (its HOME), where devicectl copies files.
  String? file(String name) {
    final value = settings[name];
    if (value == null || value.startsWith('/')) return value;
    return '$home/$value';
  }

  final path = file('NOVA_SELFTEST_WAV');
  debugPrint('[SelfTest] home=$home wav=$path');
  if (path == null) return;
  final aside = file('NOVA_SELFTEST_ASIDE');
  final history = int.tryParse(settings['NOVA_SELFTEST_HISTORY'] ?? '');
  void log(String m) => debugPrint('[SelfTest] $m');
  try {
    await Future<void>.delayed(const Duration(seconds: 3));
    final config = await read();
    if (config == null) return log('no voice configuration');
    prewarmVoiceModel(config);
    await Future<void>.delayed(const Duration(seconds: 8));
    final provider = createVoiceProvider(config);
    final clock = Stopwatch();
    var audioMs = 0, firstAudio = -1, text = '';
    var done = Completer<void>();
    final sub = provider.events.listen((e) {
      final t = clock.elapsedMilliseconds;
      switch (e.kind) {
        case VoiceEventKind.transcript when e.isFinal:
          log('+${t}ms transcript "${e.text}"');
        case VoiceEventKind.audio:
          if (firstAudio < 0) {
            firstAudio = t;
            log('+${t}ms first audio');
          }
          audioMs += (e.pcm?.length ?? 0) * 1000 ~/ (2 * e.sampleRate);
          // Playback would have run dry if audio so far ends before now.
          final ahead = firstAudio + audioMs - t;
          if (ahead < 0) log('+${t}ms underrun ${-ahead}ms');
        case VoiceEventKind.text:
          text += e.text ?? '';
        case VoiceEventKind.cancelled:
          log('+${t}ms cancelled ${e.responseId}');
        case VoiceEventKind.responseEnd:
          log('+${t}ms end audio=${audioMs}ms text=${text.length} "$text"');
          if (!done.isCompleted) done.complete();
        default:
      }
    });
    await provider.connect(
      epoch: 1,
      instructions: 'Use Simplified Chinese.',
      history: [
        for (var i = 0; i < (history ?? 0); i++) ...[
          VoiceHistoryItem('user', '给我讲个故事，第$i个'),
          VoiceHistoryItem('assistant', '从前有一只小狐狸，它特别喜欢收集星星。' * 8),
        ],
      ],
    );
    // The second turn finds the model loaded: cold and warm latency side by side.
    for (var turn = 1; turn <= 2; turn++) {
      log('turn $turn');
      clock
        ..reset()
        ..start();
      audioMs = 0;
      firstAudio = -1;
      text = '';
      done = Completer<void>();
      await _play(provider, File(path).readAsBytesSync());
      if (aside != null && turn == 1) {
        while (firstAudio < 0 && clock.elapsed.inSeconds < 60) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        await Future<void>.delayed(const Duration(seconds: 3));
        log('+${clock.elapsedMilliseconds}ms aside');
        await _play(provider, File(aside).readAsBytesSync());
      }
      await done.future.timeout(const Duration(seconds: 150));
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    await sub.cancel();
    await provider.close();
    log('finished');
  } catch (error) {
    log('failed $error');
  }
}

/// Real-time feed in 100 ms frames, then a second of silence to end the turn.
Future<void> _play(VoiceProvider provider, Uint8List wav) async {
  // The samples follow the "data" chunk header, wherever the writer put it.
  var at = 12;
  while (at + 8 <= wav.length &&
      String.fromCharCodes(wav.sublist(at, at + 4)) != 'data') {
    at +=
        8 +
        ByteData.sublistView(wav, at + 4, at + 8).getUint32(0, Endian.little);
  }
  final pcm = Uint8List.sublistView(wav, at + 8);
  final silence = Uint8List(3200);
  for (var i = 0; i < pcm.length; i += 3200) {
    final end = i + 3200 > pcm.length ? pcm.length : i + 3200;
    await provider.sendAudio(
      Uint8List.fromList(pcm.sublist(i, end - (end - i).remainder(2))),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  for (var i = 0; i < 12; i++) {
    await provider.sendAudio(silence);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
