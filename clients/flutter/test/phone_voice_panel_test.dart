import 'package:flutter/foundation.dart' show ValueListenable, TargetPlatform;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/persona/persona.dart' show CallClips;
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/voice/phone_voice_panel.dart';
import 'package:nova_mobile/voice/phone_voice_session.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nova_mobile/voice/voice_delegate.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'support/fake_audio.dart';

class PanelSession extends PhoneVoiceSession {
  PanelSession({super.delegates})
    : super(
        audio: FakeAudio(),
        requestMicrophone: () async => true,
        store: ConversationStore(MemoryPersistence()),
      ) {
    active = true;
  }
  final level = ValueNotifier<double>(0);
  String phase = 'listening', caption = '周末想留一点时间，读书和散步。';
  bool playing = false,
      userSpeaking = false,
      userCaption = true,
      delegation = true;
  int interruptions = 0, endings = 0, taskCancellations = 0;
  Completer<void>? finishStop;
  bool disposing = false;
  @override
  Future<bool> minimizeToFloating() async => false;
  @override
  String get status => phase;
  @override
  ValueListenable<double> get audioLevel => level;
  @override
  double get inputLevel => level.value;
  @override
  bool get isUserSpeaking => userSpeaking;
  @override
  bool get isPlaying => playing;
  @override
  String get captionText => caption;
  @override
  bool get captionIsUser => userCaption;
  @override
  bool get supportsVoiceDelegation => delegation;
  @override
  Future<void> toggleMute() async {
    muted = !muted;
    notifyListeners();
  }

  @override
  Future<void> toggleSpeaker() async {
    speaker = !speaker;
    notifyListeners();
  }

  @override
  Future<void> interruptPlayback() async {
    interruptions++;
    playing = false;
    notifyListeners();
  }

  @override
  void cancelDelegate() {
    taskCancellations++;
  }

  @override
  Future<void> stop() async {
    endings++;
    if (finishStop != null) await finishStop!.future;
    active = false;
    if (!disposing) notifyListeners();
  }

  @override
  void dispose() {
    disposing = true;
    level.dispose();
    super.dispose();
  }
}

Widget panelHost(
  PanelSession session, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool reduced = false,
  bool compact = false,
  VoidCallback? onMinimize,
  VoidCallback? onExpand,
  VoidCallback? onEnd,
  ThemeData? theme,
  PetAvatarStore? petAvatar,
  CallClips? clips,
  bool onDevice = false,
  String? topic,
}) => MaterialApp(
  theme: theme ?? novaTheme(),
  home: RepaintBoundary(
    key: const ValueKey('call-preview'),
    child: Scaffold(
      backgroundColor: Nova.page,
      body: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(scale),
          disableAnimations: reduced,
        ),
        child: PhoneVoicePanel(
          session: session,
          petAvatar: petAvatar ?? PetAvatarStore(),
          onSettings: () {},
          onStart: () {},
          compact: compact,
          onMinimize: onMinimize,
          onExpand: onExpand,
          onEnd: onEnd,
          callClips: clips == null ? null : () async => clips,
          onDevice: onDevice,
          topic: topic == null ? null : () => topic,
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('silent input notice appears without stopping the call', (
    tester,
  ) async {
    final session = PanelSession()..microphoneSilent = true;
    addTearDown(session.dispose);
    await tester.pumpWidget(panelHost(session, reduced: true));
    expect(find.textContaining('未采集到麦克风声音'), findsOneWidget);
    expect(session.active, isTrue);
    session.microphoneSilent = false;
    session.notifyListeners();
    await tester.pump();
    expect(find.textContaining('未采集到麦克风声音'), findsNothing);
  });
  testWidgets(
    'voice stage uses the loaded selected pet across all call states',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'voice-selected-pet-',
      );
      final custom = File('${directory.path}/selected.png');
      custom.writeAsBytesSync(File('assets/pets/nova.png').readAsBytesSync());
      SharedPreferences.setMockInitialValues({
        petAvatarPreferenceKey: jsonEncode({
          'mode': 'custom',
          'path': custom.path,
        }),
      });
      final avatar = PetAvatarStore(supportDirectory: () async => directory);
      await tester.runAsync(avatar.load);
      final session = PanelSession();
      addTearDown(() async {
        session.dispose();
        avatar.dispose();
        directory.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
        panelHost(session, petAvatar: avatar, reduced: true),
      );
      expect(
        tester.widget<PetAvatar>(find.byType(PetAvatar)).store,
        same(avatar),
      );
      expect(avatar.customPath, custom.path);
      for (final entry in {
        'connecting': Nova.voice,
        'thinking': Nova.voice,
        'listening': Nova.voice,
        'speaking': Nova.accent,
        'error': Nova.red,
        'muted': Nova.tertiary,
      }.entries) {
        session.phase = entry.key;
        session.notifyListeners();
        await tester.pump();
        final aura = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('voice-pet-aura')),
        );
        final decoration = aura.decoration as BoxDecoration;
        expect((decoration.border as Border).top.color, entry.value);
        final provider = tester.widget<Image>(find.byType(Image)).image;
        final fileImage = provider is ResizeImage
            ? provider.imageProvider
            : provider;
        expect((fileImage as FileImage).file.path, custom.path);
      }
      await tester.runAsync(avatar.resetToDefault);
      await tester.pump();
      final provider = tester.widget<Image>(find.byType(Image)).image;
      final asset = provider is ResizeImage ? provider.imageProvider : provider;
      expect((asset as AssetImage).assetName, petAvatarAnimatedAsset);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'iOS PiP failure keeps the call and shows a non-permission error',
    (tester) async {
      final session = PanelSession()..floatingSupported = true;
      addTearDown(session.dispose);
      await tester.pumpWidget(panelHost(session, reduced: true));
      await tester.tap(find.byTooltip('悬浮通话'));
      await tester.pump();
      expect(find.textContaining('画中画暂不可用'), findsOneWidget);
      expect(find.textContaining('显示在其他应用上层'), findsNothing);
      expect(session.active, isTrue);
      expect(session.endings, 0);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final code in ['idle_timeout', 'provider_response_idle_timeout']) {
    testWidgets('$code reads as a quiet end, not a failure', (tester) async {
      final session = PanelSession()..error = code;
      await tester.pumpWidget(panelHost(session, reduced: true));
      expect(find.text('通话因长时间静音已自动结束，可随时重新开始。'), findsOneWidget);
      expect(find.textContaining('通话失败'), findsNothing);
      expect(isVoiceIdleEnd(code), isTrue);
      await tester.pumpWidget(const SizedBox());
      session.dispose();
    });
  }
  test('other provider errors are not idle ends', () {
    expect(isVoiceIdleEnd('provider_disconnected'), isFalse);
    expect(isVoiceIdleEnd(null), isFalse);
  });

  testWidgets('handshake rejection shows status and an actionable reason', (
    tester,
  ) async {
    final session = PanelSession()..error = 'connection_http_401';
    await tester.pumpWidget(panelHost(session, reduced: true));
    expect(find.textContaining('401'), findsOneWidget);
    expect(find.textContaining('密钥'), findsOneWidget);
    expect(find.text('请检查语音设置或网络，再重新通话。'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
  });
  for (final (code, experience, expected) in [
    ('provider_experience_quota_exhausted', true, '今天的体验通话时长用完了'),
    ('provider_experience_busy', true, '过一会儿再打'),
    ('provider_experience_replaced', true, '这一通已结束'),
    ('provider_experience_revoked', true, '体验码已停用'),
    ('provider_experience_upstream_unavailable', true, '暂时用不了'),
    ('provider_experience_invalid_request', true, '暂时用不了'),
    ('connection_http_401', true, '体验通话没接通'),
  ]) {
    testWidgets('$code never sends a trial caller to check a key', (
      tester,
    ) async {
      final session = PanelSession()..error = code;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PhoneVoicePanel(
              session: session,
              petAvatar: PetAvatarStore(),
              experience: experience,
              onSettings: () {},
              onStart: () {},
            ),
          ),
        ),
      );
      expect(find.textContaining(expected), findsOneWidget);
      expect(find.textContaining('密钥'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      session.dispose();
    });
  }
  testWidgets('capture failure is not mislabeled as a network failure', (
    tester,
  ) async {
    final session = PanelSession()..error = 'audio_capture_stalled';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PhoneVoicePanel(
            session: session,
            petAvatar: PetAvatarStore(),
            onSettings: () {},
            onStart: () {},
          ),
        ),
      ),
    );
    expect(find.text('音频采集暂时卡住，请重新开始通话。'), findsOneWidget);
    expect(find.text('请检查语音设置或网络，再重新通话。'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
  });
  testWidgets('playback failure is not mislabeled as a network failure', (
    tester,
  ) async {
    final session = PanelSession()..error = 'audio_playback_stalled';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PhoneVoicePanel(
            session: session,
            petAvatar: PetAvatarStore(),
            onSettings: () {},
            onStart: () {},
          ),
        ),
      ),
    );
    expect(find.text('音频播放暂时卡住，请重新开始通话。'), findsOneWidget);
    expect(find.text('请检查语音设置或网络，再重新通话。'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
  });

  for (final layout in [
    (size: const Size(320, 700), scale: 1.0),
    (size: const Size(390, 844), scale: 1.0),
    (size: const Size(320, 700), scale: 2.0),
    (size: const Size(700, 320), scale: 2.0),
  ]) {
    testWidgets(
      'call layout ${layout.size.width}x${layout.size.height} scale ${layout.scale}',
      (tester) async {
        tester.view.physicalSize = layout.size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final session = PanelSession();
        addTearDown(session.dispose);
        final path = layout.size.width == 390
            ? Platform.environment['NOVA_CALL_PREVIEW']
            : null;
        var theme = novaTheme();
        if (path != null && path.isNotEmpty) {
          await tester.runAsync(() async {
            final fontPath =
                Platform.environment['NOVA_CALL_PREVIEW_FONT'] ??
                '/System/Library/Fonts/Supplemental/Arial Unicode.ttf';
            await (FontLoader('CallPreview')..addFont(
                  File(fontPath).readAsBytes().then(ByteData.sublistView),
                ))
                .load();
            final config = File('.dart_tool/package_config.json');
            final packages =
                jsonDecode(await config.readAsString())['packages'] as List;
            final flutter = packages.singleWhere((p) => p['name'] == 'flutter');
            final cupertino = packages.singleWhere(
              (p) => p['name'] == 'cupertino_icons',
            );
            final cupertinoRoot = Directory.fromUri(
              config.absolute.uri.resolve(cupertino['rootUri'] as String),
            ).path;
            await (FontLoader('packages/cupertino_icons/CupertinoIcons')
                  ..addFont(
                    File(
                      '$cupertinoRoot/assets/CupertinoIcons.ttf',
                    ).readAsBytes().then(ByteData.sublistView),
                  ))
                .load();
            final sdk = Directory.fromUri(
              config.absolute.uri.resolve(flutter['rootUri'] as String),
            ).parent.parent.path;
            await (FontLoader('MaterialIcons')..addFont(
                  File(
                    '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
                  ).readAsBytes().then(ByteData.sublistView),
                ))
                .load();
          });
          theme = theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'CallPreview'),
            textButtonTheme: TextButtonThemeData(
              style: theme.textButtonTheme.style?.copyWith(
                textStyle: const WidgetStatePropertyAll<TextStyle>(
                  TextStyle(fontFamily: 'CallPreview', fontSize: 15),
                ),
              ),
            ),
          );
        }
        await tester.pumpWidget(
          panelHost(
            session,
            size: layout.size,
            scale: layout.scale,
            onMinimize: () {},
            theme: theme,
          ),
        );
        if (path != null && path.isNotEmpty) {
          await tester.runAsync(() async {
            for (final element in find.byType(Image).evaluate()) {
              await precacheImage((element.widget as Image).image, element);
            }
          });
        }
        await tester.pump();
        expect(find.byKey(const ValueKey('voice-captions')), findsOneWidget);
        expect(find.text(session.caption), findsOneWidget);
        // The caption carries no speaker label.
        expect(find.text('你'), findsNothing);
        expect(
          tester.getBottomRight(find.byTooltip('挂断')).dy,
          lessThanOrEqualTo(layout.size.height),
        );
        expect(tester.takeException(), isNull);
        if (path != null && path.isNotEmpty) {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const ValueKey('call-preview')),
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 2);
            try {
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final file = File(path);
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
            } finally {
              image.dispose();
            }
          });
        }
      },
    );
  }

  testWidgets(
    'a call started in a task names that task, a chat call does not',
    (tester) async {
      final session = PanelSession();
      addTearDown(session.dispose);
      await tester.pumpWidget(panelHost(session, topic: '整理这周的发票'));
      expect(find.byKey(const ValueKey('call-topic')), findsOneWidget);
      expect(find.text('整理这周的发票'), findsOneWidget);
      await tester.pumpWidget(
        panelHost(session, compact: true, topic: '整理这周的发票'),
      );
      expect(find.textContaining('整理这周的发票 ·'), findsOneWidget);
      expect(find.textContaining('NearSide ·'), findsNothing);
      await tester.pumpWidget(panelHost(session));
      expect(find.byKey(const ValueKey('call-topic')), findsNothing);
      await tester.pumpWidget(panelHost(session, compact: true));
      expect(find.textContaining('NearSide ·'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact bar hides captions and tasks and expands without stopping',
    (tester) async {
      final session = PanelSession();
      addTearDown(session.dispose);
      var expansions = 0;
      await tester.pumpWidget(
        panelHost(session, compact: true, onExpand: () => expansions++),
      );
      expect(find.byKey(const ValueKey('voice-compact-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-captions')), findsNothing);
      expect(find.text(session.caption), findsNothing);
      expect(find.byType(VoicePetVisual), findsNothing);
      expect(find.byKey(const ValueKey('voice-task')), findsNothing);
      await tester.tap(find.textContaining('NearSide ·'));
      expect(expansions, 1);
      expect(session.endings, 0);
    },
  );

  testWidgets(
    'compact controls mute, return and end without cross-triggering',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final session = PanelSession();
      addTearDown(session.dispose);
      var expansions = 0;
      await tester.pumpWidget(
        panelHost(
          session,
          compact: true,
          scale: 2,
          onExpand: () => expansions++,
        ),
      );
      await tester.tap(find.byTooltip('静音'));
      await tester.pump();
      expect(session.muted, isTrue);
      expect(expansions, 0);
      expect(session.endings, 0);
      await tester.tap(find.byTooltip('取消静音'));
      await tester.pump();
      expect(session.muted, isFalse);
      await tester.tap(find.byTooltip('返回通话'));
      expect(expansions, 1);
      expect(session.active, isTrue);
      await tester.tap(find.byTooltip('挂断'));
      await tester.pump();
      expect(session.endings, 1);
      expect(session.active, isFalse);
      expect(expansions, 1);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('controls: no interrupt button; end dismisses before cleanup', (
    tester,
  ) async {
    final session = PanelSession()..playing = true;
    addTearDown(session.dispose);
    var minimized = 0;
    var ended = 0;
    await tester.pumpWidget(
      panelHost(
        session,
        reduced: true,
        onMinimize: () => minimized++,
        onEnd: () => ended++,
      ),
    );
    await tester.tap(find.byTooltip('静音'));
    await tester.pump();
    expect(session.muted, isTrue);
    await tester.tap(find.byTooltip('扬声器'));
    await tester.pump();
    expect(session.speaker, isTrue);
    // Speaking interrupts NearSide; the call screen has no button for it.
    expect(find.text('打断播放'), findsNothing);
    session.finishStop = Completer<void>();
    await tester.tap(find.byTooltip('挂断'));
    await tester.pump();
    expect(minimized, 0);
    expect(ended, 1);
    expect(session.active, isTrue);
    session.finishStop!.complete();
    await tester.pump();
    expect(minimized, 0);
    expect(ended, 1);
    expect(session.endings, 1);
  });

  test('captions keep only the latest sentence', () {
    expect(lastSentence(''), '');
    expect(lastSentence('周末想留一点时间，读书和散步。'), '周末想留一点时间，读书和散步。');
    expect(lastSentence('好的。明天 15:00 提醒你取快递。'), '明天 15:00 提醒你取快递。');
    expect(lastSentence('Sure. I set it for 3 pm'), 'I set it for 3 pm');
    expect(lastSentence('真的吗？\n'), '真的吗？');
    expect(lastSentence('好。真的吗？！'), '真的吗？！');
    expect(lastSentence('她说：“明天见。”'), '她说：“明天见。”');
    expect(lastSentence('Version 1.2 is out'), 'Version 1.2 is out');
  });

  testWidgets('a live call shows a timer and no labelled empty caption', (
    tester,
  ) async {
    final session = PanelSession()..caption = '';
    addTearDown(session.dispose);
    await tester.pumpWidget(panelHost(session, reduced: true));
    String status() =>
        tester.widget<Text>(find.byKey(const ValueKey('voice-status'))).data!;
    String clock() =>
        tester.widget<Text>(find.byKey(const ValueKey('voice-clock'))).data!;
    expect(status(), '我在听');
    expect(clock(), '00:00 · ');
    // The clock reads wall time, so only its shape is checked here.
    await tester.pump(const Duration(seconds: 2));
    expect(clock(), matches(RegExp(r'^\d\d:\d\d · $')));
    // Minimizing and expanding keeps the call's start.
    final since = session.liveSince;
    expect(since, isNotNull);
    await tester.pumpWidget(panelHost(session, reduced: true, compact: true));
    await tester.pumpWidget(panelHost(session, reduced: true));
    expect(session.liveSince, since);
    expect(find.text('实时字幕'), findsNothing);
    expect(find.textContaining('文字会显示在这里'), findsNothing);
    // Voice settings cannot change a running call.
    expect(find.byTooltip('语音设置'), findsNothing);
    await tester.tap(find.byTooltip('挂断'));
    await tester.pump();
    // The timer goes with the call.
    expect(find.byKey(const ValueKey('voice-clock')), findsNothing);
    expect(session.liveSince, isNull);
    expect(find.byTooltip('语音设置'), findsOneWidget);
  });

  testWidgets('the pet is bigger and plays who is speaking', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = PanelSession();
    addTearDown(session.dispose);
    const clips = (
      listening: 'assets/personas/mallow.webp',
      speaking: 'assets/personas/pip.webp',
    );
    await tester.pumpWidget(panelHost(session, clips: clips, onDevice: true));
    await tester.pump(const Duration(milliseconds: 300));
    // As painted, after the stage fits portrait and aura in.
    expect(
      tester.getRect(find.byType(PetAvatar).first).width,
      greaterThanOrEqualTo(200),
    );
    expect(find.byKey(const ValueKey('voice-clip-idle')), findsOneWidget);
    expect(find.byKey(const ValueKey('home.onDevice')), findsOneWidget);
    expect(find.text('NearSide'), findsOneWidget);
    session
      ..userSpeaking = true
      ..notifyListeners();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(ValueKey('voice-clip:${clips.listening}')),
      findsOneWidget,
    );
    session
      ..userSpeaking = false
      ..playing = true
      ..phase = 'speaking'
      ..notifyListeners();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(ValueKey('voice-clip:${clips.speaking}')),
      findsOneWidget,
    );
    // Reduced motion keeps the still portrait.
    await tester.pumpWidget(panelHost(session, clips: clips, reduced: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ValueKey('voice-clip:${clips.speaking}')), findsNothing);
    expect(find.byKey(const ValueKey('home.onDevice')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('waves follow your voice and the glow follows NearSide', (
    tester,
  ) async {
    final session = PanelSession();
    addTearDown(session.dispose);
    await tester.pumpWidget(panelHost(session));
    await tester.pump(const Duration(milliseconds: 100));
    dynamic aura() => tester
        .widget<CustomPaint>(find.byKey(const ValueKey('voice-pet-rings')))
        .painter;
    expect(aura().waves, isNull);
    expect(aura().glow, isNull);
    session
      ..userSpeaking = true
      ..notifyListeners();
    await tester.pump(const Duration(milliseconds: 400));
    expect(aura().waves, isNotNull);
    session
      ..userSpeaking = false
      ..playing = true
      ..phase = 'speaking'
      ..notifyListeners();
    await tester.pump(const Duration(milliseconds: 400));
    expect(aura().waves, isNull);
    expect(aura().glow, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('real levels reach visual and reduced motion stops ticker', (
    tester,
  ) async {
    final session = PanelSession()..userSpeaking = true;
    addTearDown(session.dispose);
    await tester.pumpWidget(panelHost(session));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.hasRunningAnimations, isTrue);
    session.level.value = .27;
    await tester.pump();
    expect(
      tester.widget<VoicePetVisual>(find.byType(VoicePetVisual)).inputLevel,
      .27,
    );
    await tester.pumpWidget(panelHost(session, reduced: true));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('task shows human progress and stop without technical details', (
    tester,
  ) async {
    final primary = AgentCoreHost(
      store: ConversationStore(MemoryPersistence()),
      settings: ModelSettings(),
    );
    final worker =
        AgentCoreHost(
            store: ConversationStore(MemoryPersistence()),
            settings: ModelSettings(),
          )
          ..activeTool = 'file_write'
          ..draft = '正在整理内容';
    final bridge = VoiceDelegateBridge(primary: primary, worker: worker)
      ..id = 'synthetic-task';
    final session = PanelSession(delegates: bridge);
    addTearDown(session.dispose);
    addTearDown(bridge.dispose);
    addTearDown(primary.dispose);
    await tester.pumpWidget(panelHost(session));
    await tester.ensureVisible(find.byKey(const ValueKey('voice-task')));
    expect(find.text('正在编写文件'), findsOneWidget);
    expect(find.textContaining('file_write'), findsNothing);
    await tester.tap(find.text('正在编写文件'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('file_write'), findsNothing);
    expect(find.text('正在整理内容'), findsNothing);
    expect(find.text('停止任务'), findsOneWidget);
  });
}
