import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/conversation/dictation_composer.dart';
import 'package:nova_mobile/conversation/phone_dictation.dart';
import 'package:nova_mobile/ui/glass.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/voice/audio_owner.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/speech_player.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

import 'support/fake_audio.dart';
import 'support/speech_fixture.dart';

class _Audio extends FakeAudio {
  int? generation;
  @override
  Future<void> startRelay({
    required int generation,
    required bool capture,
    required double threshold,
    bool recordingCompatible = false,
    bool echoCancellation = true,
  }) async {
    this.generation = generation;
    await super.startRelay(
      generation: generation,
      capture: capture,
      threshold: threshold,
    );
    // A started microphone delivers sound right away.
    speak(20);
  }

  void speak(int ms) => controller.add({
    'kind': 'pcm',
    'generation': generation,
    'pcm': (Int16List(
      ms * 16,
    )..fillRange(0, ms * 16, 4000)).buffer.asUint8List(),
  });
}

class _Asr implements CascadeAsr {
  int calls = 0;
  final events = StreamController<CascadeTranscript>.broadcast(sync: true);
  @override
  Stream<CascadeTranscript> transcribe(Uint8List pcm, CascadeCancellation c) {
    calls++;
    return events.stream;
  }
}

/// The two composers' wiring in miniature: text or pad between the toggle and
/// a trailing button, with the status line above.
class _Composer extends StatefulWidget {
  const _Composer({
    required this.dictation,
    required this.mode,
    required this.text,
    this.language = 'zh',
    this.enabled = true,
    this.onSettings,
  });
  final PhoneDictation dictation;
  final DictationMode mode;
  final TextEditingController text;
  final String language;
  final bool enabled;
  final VoidCallback? onSettings;
  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final focus = FocusNode();
  late final changes = Listenable.merge([
    widget.dictation,
    widget.mode,
    widget.text,
  ]);
  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: changes,
    builder: (context, _) => Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        DictationStatus(
          dictation: widget.dictation,
          mode: widget.mode,
          language: widget.language,
          onSettings: widget.onSettings ?? () {},
        ),
        Row(
          children: [
            DictationToggle(
              dictation: widget.dictation,
              mode: widget.mode,
              language: widget.language,
              focus: focus,
            ),
            Expanded(
              child: widget.mode.pad
                  ? DictationPad(
                      key: const ValueKey('pad'),
                      dictation: widget.dictation,
                      mode: widget.mode,
                      language: widget.language,
                      enabled: widget.enabled,
                      hasDraft: widget.text.text.isNotEmpty,
                      onBegin: () =>
                          unawaited(widget.dictation.begin(widget.language)),
                    )
                  : TextField(controller: widget.text, focusNode: focus),
            ),
            DictationCollapse(
              collapsed: widget.mode.holding,
              child: const SizedBox(width: 48, height: 48),
            ),
          ],
        ),
      ],
    ),
  );
}

void main() {
  late _Audio audio;
  late _Asr asr;
  late TextEditingController text;
  late DictationMode mode;
  late PhoneDictation dictation;
  VoiceConfiguration? configuration;
  var microphone = true;

  // Built inside each test: futures made in setUp complete outside its clock.
  void make() {
    audio = _Audio();
    asr = _Asr();
    text = TextEditingController();
    mode = DictationMode(text);
    configuration = const VoiceConfiguration();
    microphone = true;
    dictation = PhoneDictation(
      onText: (value) {
        mode.transcribed();
        text.text = value;
      },
      audio: audio,
      audioOwner: AudioOwner(),
      requestMicrophone: () async => microphone,
      readConfiguration: () async => configuration,
      createAsr: (_) => asr,
    );
  }

  Future<void> open(
    WidgetTester tester, {
    String language = 'zh',
    bool enabled = true,
    bool pad = true,
    VoidCallback? onSettings,
  }) async {
    make();
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          body: _Composer(
            dictation: dictation,
            mode: mode,
            text: text,
            language: language,
            enabled: enabled,
            onSettings: onSettings,
          ),
        ),
      ),
    );
    if (pad) {
      mode.open();
      await tester.pump();
    }
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      dictation.dispose();
      await tester.pump();
    });
  }

  final pad = find.byKey(const ValueKey('pad'));

  Future<TestGesture> hold(WidgetTester tester, {int speakMs = 1000}) async {
    final gesture = await tester.startGesture(tester.getCenter(pad));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    if (dictation.recording && speakMs > 0) audio.speak(speakMs);
    await tester.pump();
    return gesture;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final release in [true, false]) {
    testWidgets(
      'holding while a message is spoken ${release ? 'and letting go before it yields records nothing' : 'records once it yields, until release'}',
      (tester) async {
        await open(tester);
        final speechAudio = SpeechAudio()..stopGate = Completer<void>();
        final player = SpeechPlayer(
          audio: speechAudio,
          owner: AudioOwner(),
          readConfiguration: () async => speakable(),
          createTts: (_) => FakeTts(chunks: [pcm(48000)]),
        );
        unawaited(player.speak('m', 'hello'));
        await tester.pump();
        await tester.pump();
        expect(player.active, true);
        final gesture = await hold(tester, speakMs: 0);
        expect(dictation.starting, true);
        expect(mode.holding, true);
        if (release) {
          await gesture.up();
          await settle(tester);
        }
        speechAudio.stopGate!.complete();
        await settle(tester);
        expect(player.active, false);
        expect(dictation.recording, !release);
        if (!release) {
          audio.speak(1000);
          await gesture.up();
          await settle(tester);
        }
        expect(dictation.recording, false);
        expect(mode.holding, false);
        await dictation.cancel();
        player.dispose();
        await settle(tester);
      },
    );
  }

  testWidgets('the toggle switches between typing and the hold pad', (
    tester,
  ) async {
    await open(tester, pad: false);
    expect(find.byType(TextField), findsOneWidget);
    expect(pad, findsNothing);
    await tester.tap(find.byTooltip('语音输入'));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('按住说话'), findsOneWidget);
    expect(audio.startCount, 0);
    await tester.tap(find.byTooltip('键盘输入'));
    await settle(tester);
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
  });

  testWidgets('holding records and releasing turns speech into a draft', (
    tester,
  ) async {
    final haptics = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await open(tester);
    final gesture = await hold(tester, speakMs: 2000);
    expect(dictation.recording, isTrue);
    expect(mode.holding, isTrue);
    expect(haptics, contains('HapticFeedbackType.mediumImpact'));
    expect(find.text('松开转文字 · 上滑取消'), findsOneWidget);
    expect(find.text('0:02'), findsOneWidget);
    await gesture.up();
    await settle(tester);
    expect(mode.holding, isFalse);
    expect(dictation.transcribing, isTrue);
    expect(find.text('正在识别…'), findsOneWidget);
    asr.events.add(const CascadeTranscript('你好', isFinal: true));
    await settle(tester);
    // The draft is shown for review; nothing takes focus or sends.
    expect(text.text, '你好');
    expect(mode.pad, isFalse);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isFalse);
  });

  testWidgets('the pad fills the row while held', (tester) async {
    await open(tester);
    final before = tester.getSize(pad).width;
    final gesture = await hold(tester);
    await settle(tester);
    expect(tester.getSize(pad).width, greaterThan(before + 80));
    await gesture.up();
    await settle(tester);
    expect(tester.getSize(pad).width, before);
    await dictation.cancel();
  });

  testWidgets('sliding up and releasing cancels without recognition', (
    tester,
  ) async {
    await open(tester);
    final gesture = await hold(tester);
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump();
    expect(mode.armed, isTrue);
    expect(find.text('松手取消'), findsOneWidget);
    await gesture.up();
    await settle(tester);
    expect(dictation.busy, isFalse);
    expect(asr.calls, 0);
    expect(audio.stopCount, 1);
    expect(mode.pad, isTrue);
    expect(mode.armed, isFalse);
  });

  testWidgets('on glass the composer itself takes the recording colour', (
    tester,
  ) async {
    debugNovaGlass = true;
    addTearDown(() => debugNovaGlass = null);
    await open(tester);
    expect(DictationPad.glassTint(dictation, mode), isNull);
    final gesture = await hold(tester);
    expect(DictationPad.glassTint(dictation, mode), Nova.voice);
    // The pad draws no panel of its own over the tinted glass.
    final box = tester.widget<AnimatedContainer>(
      find.descendant(of: pad, matching: find.byType(AnimatedContainer)),
    );
    expect((box.decoration! as BoxDecoration).color, Colors.transparent);
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump();
    expect(DictationPad.glassTint(dictation, mode), Nova.red);
    await gesture.up();
    await settle(tester);
    expect(DictationPad.glassTint(dictation, mode), isNull);
  });

  testWidgets('off glass the pad keeps its own colour', (tester) async {
    debugNovaGlass = false;
    addTearDown(() => debugNovaGlass = null);
    await open(tester);
    final gesture = await hold(tester);
    expect(DictationPad.glassTint(dictation, mode), isNull);
    final box = tester.widget<AnimatedContainer>(
      find.descendant(of: pad, matching: find.byType(AnimatedContainer)),
    );
    expect((box.decoration! as BoxDecoration).color, Nova.voice);
    await gesture.up();
    await settle(tester);
    await dictation.cancel();
  });

  testWidgets('sliding back down before release still transcribes', (
    tester,
  ) async {
    await open(tester);
    final gesture = await hold(tester);
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 120));
    await tester.pump();
    expect(mode.armed, isFalse);
    await gesture.up();
    await settle(tester);
    expect(asr.calls, 1);
    await dictation.cancel();
  });

  testWidgets('a recording under 0.3 seconds is discarded with a hint', (
    tester,
  ) async {
    await open(tester);
    // With the 20 ms the microphone sends as it starts.
    final gesture = await hold(tester, speakMs: 260);
    await gesture.up();
    await settle(tester);
    expect(asr.calls, 0);
    expect(dictation.busy, isFalse);
    expect(find.text('说话时间太短'), findsOneWidget);
  });

  testWidgets('the microphone starts on contact, before the hold registers', (
    tester,
  ) async {
    await open(tester);
    final gesture = await tester.startGesture(tester.getCenter(pad));
    await tester.pump(const Duration(milliseconds: 10));
    expect(audio.startCount, 1);
    expect(dictation.recording, isTrue);
    await tester.pump(const Duration(milliseconds: 150));
    audio.speak(1000);
    await gesture.up();
    await settle(tester);
    expect(asr.calls, 1);
    await dictation.cancel();
  });

  testWidgets('a tap explains the gesture and records nothing', (tester) async {
    await open(tester);
    await tester.tap(pad);
    await settle(tester);
    expect(find.text('按住说话，松开转文字'), findsOneWidget);
    // The microphone a tap started on contact is let go at once.
    expect(dictation.busy, isFalse);
    expect(audio.stopCount, audio.startCount);
    expect(asr.calls, 0);
    // The next press replaces the hint.
    final gesture = await hold(tester);
    expect(find.text('按住说话，松开转文字'), findsNothing);
    await gesture.moveBy(const Offset(0, -120));
    await gesture.up();
    await settle(tester);
  });

  testWidgets('a system-cancelled touch stops the recording', (tester) async {
    await open(tester);
    final gesture = await hold(tester);
    await gesture.cancel();
    await settle(tester);
    expect(dictation.busy, isFalse);
    expect(mode.holding, isFalse);
    expect(audio.stopCount, 1);
    expect(asr.calls, 0);
  });

  testWidgets('losing the pad mid-press stops the recording', (tester) async {
    await open(tester);
    final gesture = await hold(tester);
    text.text = 'from a card';
    await settle(tester);
    expect(pad, findsNothing);
    expect(dictation.busy, isFalse);
    expect(audio.stopCount, 1);
    await gesture.up();
    // Removed from the tree without a mode change (a call took the composer).
    mode.open();
    await tester.pump();
    final again = await hold(tester);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(dictation.busy, isFalse);
    expect(mode.holding, isFalse);
    await again.up();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a disabled pad ignores presses', (tester) async {
    await open(tester, enabled: false);
    final gesture = await hold(tester);
    expect(dictation.busy, isFalse);
    expect(mode.holding, isFalse);
    await gesture.up();
    await settle(tester);
    expect(find.text('按住说话，松开转文字'), findsNothing);
  });

  testWidgets('the last ten seconds count down', (tester) async {
    await open(tester);
    final gesture = await hold(tester, speakMs: 0);
    for (var i = 0; i < 37; i++) {
      audio.speak(1000);
    }
    audio.speak(980);
    await tester.pump();
    expect(find.text('还剩 7 秒'), findsOneWidget);
    expect(find.text('0:38'), findsNothing);
    await gesture.moveBy(const Offset(0, -120));
    await gesture.up();
    await settle(tester);
  });

  testWidgets('the limit ends capture while the finger stays down', (
    tester,
  ) async {
    await open(tester);
    final gesture = await hold(tester, speakMs: 0);
    for (var i = 0; i < 45; i++) {
      audio.speak(1000);
    }
    await settle(tester);
    expect(dictation.transcribing, isTrue);
    await gesture.up();
    await settle(tester);
    expect(dictation.transcribing, isTrue, reason: 'release is not a cancel');
    await dictation.cancel();
  });

  testWidgets('transcribing can be cancelled from the leading key', (
    tester,
  ) async {
    await open(tester);
    final gesture = await hold(tester);
    await gesture.up();
    await settle(tester);
    await tester.tap(find.byTooltip('取消'));
    await settle(tester);
    expect(dictation.busy, isFalse);
    expect(mode.pad, isTrue);
  });

  testWidgets('each failure is named above the pad', (tester) async {
    var settings = 0;
    await open(tester, onSettings: () => settings++);
    for (final (code, message) in [
      ('microphone_denied', '请在系统设置中允许麦克风访问'),
      ('audio_in_use', '麦克风正被其他功能使用'),
      ('dictation_empty', '没有识别到内容，草稿已保留'),
      ('dictation_unavailable', '刚才没听清，草稿给你留着。'),
      ('dictation_settings_required', '请先配置语音识别服务'),
    ]) {
      dictation.notice = code;
      mode.open();
      await tester.pump();
      expect(find.text(message), findsOneWidget, reason: code);
    }
    // The line opens in above the pad before its key is in reach.
    await tester.pump(NovaMotion.base);
    await tester.tap(find.text('设置'));
    expect(settings, 1);
    // Typing is not interrupted by a voice failure.
    mode.close();
    await tester.pump();
    // The line fades and closes rather than vanishing.
    await tester.pump(NovaMotion.base);
    await tester.pump(NovaMotion.quick);
    expect(find.text('请先配置语音识别服务'), findsNothing);
  });

  testWidgets('a screen reader starts and ends recording by activating', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    Future<void> activate() async {
      tester.semantics.tap(find.semantics.byLabel(RegExp('按住说话|结束录音')));
      await settle(tester);
    }

    await activate();
    expect(dictation.recording, isTrue);
    expect(mode.holding, isFalse);
    expect(find.byIcon(LucideIcons.x), findsOneWidget);
    audio.speak(1000);
    await tester.pump();
    await activate();
    expect(asr.calls, 1);
    await dictation.cancel();
    semantics.dispose();
  });

  test('a filled draft always shows as text', () {
    make();
    mode.open();
    expect(mode.pad, isTrue);
    text.text = 'from a card';
    expect(mode.pad, isFalse);
    // Opening over an existing draft keeps it and continues by voice.
    mode.open();
    expect(mode.pad, isTrue);
    expect(text.text, 'from a card');
  });

  test('sending returns to the pad only after a spoken draft', () {
    make();
    text.text = 'typed';
    text.clear();
    mode.sent();
    expect(mode.pad, isFalse);
    mode.open();
    mode.transcribed();
    text.text = 'spoken';
    expect(mode.pad, isFalse);
    text.clear();
    mode.sent();
    expect(mode.pad, isTrue);
    mode.transcribed();
    text.text = 'spoken again';
    mode.reset();
    text.clear();
    mode.sent();
    expect(mode.pad, isFalse);
  });

  for (final language in ['zh', 'en']) {
    for (final dark in [false, true]) {
      testWidgets('320 pt, large type, $language dark=$dark never overflows', (
        tester,
      ) async {
        make();
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        Nova.dark = dark;
        addTearDown(() => Nova.dark = false);
        await tester.pumpWidget(
          MaterialApp(
            theme: novaTheme(dark ? Brightness.dark : Brightness.light),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 568),
                textScaler: TextScaler.linear(1.5),
              ),
              child: Scaffold(
                body: _Composer(
                  dictation: dictation,
                  mode: mode,
                  text: text,
                  language: language,
                ),
              ),
            ),
          ),
        );
        mode.open();
        await settle(tester);
        final gesture = await hold(tester);
        await settle(tester);
        await gesture.moveBy(const Offset(0, -120));
        await settle(tester);
        await gesture.moveBy(const Offset(0, 120));
        await gesture.up();
        await settle(tester);
        expect(dictation.transcribing, isTrue);
        await dictation.cancel();
        dictation.notice = 'dictation_settings_required';
        mode.open();
        await settle(tester);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        dictation.dispose();
        await tester.pump();
      });
    }
  }
}
