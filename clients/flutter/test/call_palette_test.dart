import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/voice/phone_voice_panel.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:nova_mobile/voice/voice_settings_sheet.dart';

void main() {
  for (final (brightness, expected) in [
    (Brightness.light, CallPalette.light),
    (Brightness.dark, CallPalette.night),
  ]) {
    testWidgets('the call page follows the ${brightness.name} theme', (
      tester,
    ) async {
      late CallPalette palette;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Builder(
            builder: (context) {
              palette = CallPalette.of(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(palette, same(expected));
      expect(palette.dark, brightness == Brightness.dark);
    });
  }

  test('the model list says what calls and reading use', () {
    const base = VoiceConfiguration();
    expect(voiceSummary(null, 'zh'), ('未设置', '未设置'));
    expect(voiceSummary(base, 'zh').$1, 'Qwen 实时');
    final offline = base.copyWith(
      pipeline: VoicePipeline.cascaded,
      asrProvider: SpeechProvider.local,
      ttsProvider: SpeechProvider.local,
    );
    expect(voiceSummary(offline, 'zh'), ('本地离线', '本地离线'));
    expect(
      voiceSummary(base.copyWith(pipeline: VoicePipeline.cascaded), 'zh').$1,
      startsWith('分步 · '),
    );
  });
}
