import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/persona/persona.dart'
    show activeAssistantName, defaultAssistantName;
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/voice/avatar/avatar_call_page.dart';
import 'package:nova_mobile/voice/avatar/avatar_contract.dart';
import 'package:nova_mobile/voice/avatar/avatar_look_sheet.dart';
import 'package:nova_mobile/voice/avatar/avatar_service.dart';
import 'package:nova_mobile/voice/phone_voice_panel.dart';

import '../../phone_voice_panel_test.dart' show PanelSession;

const _a = AvatarCharacter(id: 'look-a', names: {'zh': '形象 A', 'en': 'Look A'});
const _b = AvatarCharacter(id: 'look-b', names: {'en': 'Look B'});

Widget _panel(PanelSession session, {VoidCallback? onLook, bool dot = false}) =>
    MaterialApp(
      theme: novaTheme(),
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            disableAnimations: true,
          ),
          child: PhoneVoicePanel(
            session: session,
            petAvatar: PetAvatarStore(),
            onSettings: () {},
            onStart: () {},
            onLook: onLook,
            lookDot: dot,
          ),
        ),
      ),
    );

class _State implements AvatarCallState {
  @override
  AvatarLook get look => const AvatarLook(name: 'Look A');
  @override
  final ValueNotifier<AvatarCallPhase> phase = ValueNotifier(
    AvatarCallPhase.connecting,
  );
  @override
  final mode = ValueNotifier<AvatarCallMode>((avatar: null, voice: null));
  @override
  final turns = ValueNotifier<List<AvatarTurn>>(const []);
  @override
  final elapsed = ValueNotifier(Duration.zero);
  @override
  final ValueNotifier<bool> micMuted = ValueNotifier(false);
  @override
  final userCameraOn = ValueNotifier(false);
  @override
  final ValueNotifier<bool> novaVideoOn = ValueNotifier(true);
  @override
  final matting = ValueNotifier(const AvatarMattingState());
  @override
  final mattingRequested = ValueNotifier(false);
  @override
  final stats = ValueNotifier<AvatarSyncStats?>(null);
  int hangUps = 0;
  @override
  void setMattingEnabled(bool enabled) {}
  @override
  void setMicMuted(bool muted) => micMuted.value = muted;
  @override
  void setUserCamera(bool on) {}
  @override
  void setNovaVideo(bool on) => novaVideoOn.value = on;
  @override
  Future<void> hangUp() async => hangUps++;
}

void main() {
  testWidgets('no look button without an avatar on offer', (tester) async {
    final session = PanelSession();
    addTearDown(session.dispose);
    await tester.pumpWidget(_panel(session));
    expect(find.byKey(const ValueKey('call-look-button')), findsNothing);
    expect(find.byKey(const ValueKey('call-look-dot')), findsNothing);
  });

  testWidgets('the look button carries the one-time dot', (tester) async {
    final session = PanelSession();
    addTearDown(session.dispose);
    var opened = 0;
    await tester.pumpWidget(_panel(session, onLook: () => opened++, dot: true));
    expect(find.byKey(const ValueKey('call-look-dot')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('call-look-button')));
    expect(opened, 1);
    await tester.pumpWidget(_panel(session, onLook: () {}));
    expect(find.byKey(const ValueKey('call-look-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('call-look-dot')), findsNothing);
  });

  testWidgets('the sheet offers voice first and applies a tap', (tester) async {
    AvatarLookChoice? choice;
    var asked = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              asked = true;
              choice = await showAvatarLookSheet(
                context,
                characters: const [_a, _b],
                selected: null,
                petAvatar: PetAvatarStore(),
                language: 'zh',
                portrait: (_) async => null,
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(asked, isTrue);
    expect(find.text('通话形象'), findsOneWidget);
    expect(find.text('语音'), findsOneWidget);
    expect(find.text('形象 A'), findsOneWidget);
    // Falls back to the other language's name.
    expect(find.text('Look B'), findsOneWidget);
    final voice = tester.getTopLeft(
      find.byKey(const ValueKey('avatar-look-voice')),
    );
    final first = tester.getTopLeft(
      find.byKey(const ValueKey('avatar-look-look-a')),
    );
    expect(voice.dx, lessThan(first.dx));
    await tester.tap(find.byKey(const ValueKey('avatar-look-look-a')));
    await tester.pumpAndSettle();
    expect(choice?.id, 'look-a');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('avatar-look-voice')));
    await tester.pumpAndSettle();
    expect(choice, isNotNull);
    expect(choice!.id, isNull);
  });

  testWidgets('the avatar call page speaks the app language', (tester) async {
    final state = _State();
    var looks = 0, ended = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AvatarCallPage(
          state: state,
          language: 'en',
          onLook: () => looks++,
          onHangUp: () => ended++,
        ),
      ),
    );
    expect(find.text('Look A'), findsOneWidget);
    expect(find.text('Preparing avatar…'), findsOneWidget);
    expect(find.text('Avatar video'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('avatar-look-button')));
    expect(looks, 1);
    await tester.tap(find.byTooltip('Avatar video'));
    expect(state.novaVideoOn.value, isFalse);
    await tester.tap(find.byTooltip('End'));
    await tester.pump();
    expect(state.hangUps, 1);
    expect(ended, 1);
    state.phase.value = AvatarCallPhase.recovering;
    await tester.pump();
    expect(find.text('Video reconnecting · voice continues'), findsOneWidget);
  });

  testWidgets('the assistant bubble is labelled with the assistant name', (
    tester,
  ) async {
    addTearDown(() => activeAssistantName = defaultAssistantName);
    final state = _State();
    (state.turns as ValueNotifier<List<AvatarTurn>>).value = const [
      AvatarTurn(id: 'a', role: AvatarTurnRole.nova, text: 'hi', isFinal: true),
    ];
    Future<void> show() => tester.pumpWidget(
      MaterialApp(
        home: AvatarCallPage(
          key: UniqueKey(),
          state: state,
          language: 'en',
          onLook: () {},
          onHangUp: () {},
        ),
      ),
    );
    await show();
    expect(find.text('NearSide'), findsWidgets);
    activeAssistantName = 'Nova';
    await show();
    expect(find.text('NearSide'), findsWidgets);
    activeAssistantName = '芽芽';
    await show();
    expect(find.text('芽芽'), findsOneWidget);
    expect(find.text('NEARSIDE'), findsNothing);
  });

  testWidgets('framing shows with a character and switches in place', (
    tester,
  ) async {
    final zoom = ValueNotifier(false);
    addTearDown(zoom.dispose);
    final picked = <bool>[];
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAvatarLookSheet(
              context,
              characters: const [_a],
              selected: selected,
              petAvatar: PetAvatarStore(),
              language: 'zh',
              portrait: (_) async => null,
              zoom: zoom,
              onZoom: (value) {
                picked.add(value);
                zoom.value = value;
              },
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    // Voice has no video to frame.
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('avatar-look-framing')), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    selected = 'look-a';
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('avatar-look-framing')), findsOneWidget);
    await tester.tap(find.text('放大'));
    await tester.pumpAndSettle();
    expect(picked, [true]);
    // The sheet stays open for another change.
    expect(find.text('通话形象'), findsOneWidget);
    final segmented = tester.widget<SegmentedButton<bool>>(
      find.byKey(const ValueKey('avatar-look-framing')),
    );
    expect(segmented.selected, {true});
  });

  testWidgets('the native video is whole by default and enlarges in place', (
    tester,
  ) async {
    final state = _VideoState();
    final zoom = ValueNotifier(false);
    addTearDown(zoom.dispose);
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            disableAnimations: true,
          ),
          child: AvatarCallPage(state: state, zoom: zoom),
        ),
      ),
    );
    state.phase.value = AvatarCallPhase.live;
    await tester.pumpAndSettle();
    final video = find.byKey(const ValueKey('bot-video'));
    final whole = tester.getRect(video);
    expect(whole.width, 390);
    expect(whole.height, 390);
    expect(whole.left, 0);
    final view = tester.state(video);

    zoom.value = true;
    await tester.pumpAndSettle();
    final closer = tester.getRect(video);
    expect(closer.width, closeTo(390 * kAvatarZoom, .01));
    expect(closer.center.dx, closeTo(195, .01));
    // Moved, not rebuilt: the native view survives the switch.
    expect(tester.state(video), same(view));
  });
}

class _VideoState extends _State implements AvatarVideoSurface {
  @override
  final videoReady = ValueNotifier(true);
  @override
  Widget buildVideo() => const _BotVideo(key: ValueKey('bot-video'));
}

class _BotVideo extends StatefulWidget {
  const _BotVideo({super.key});
  @override
  State<_BotVideo> createState() => _BotVideoState();
}

class _BotVideoState extends State<_BotVideo> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
