import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/pet_clip.dart';
import 'package:nova_mobile/voice/phone_voice_panel.dart';

Widget _visual(PetAvatarStore store, String status, {bool reduced = false}) =>
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Scaffold(
          body: VoicePetVisual(
            petAvatar: store,
            status: status,
            inputLevel: 0,
            isUserSpeaking: false,
            isPlaying: false,
          ),
        ),
      ),
    );

String? _clip(WidgetTester tester) {
  final clips = tester.widgetList<PetClip>(find.byType(PetClip)).toList();
  return clips.isEmpty ? null : clips.single.asset;
}

void main() {
  testWidgets('the default pet loops while connecting, then plays the star '
      'once on connect', (tester) async {
    final store = PetAvatarStore();
    await tester.pumpWidget(_visual(store, 'idle'));
    expect(_clip(tester), isNull);

    await tester.pumpWidget(_visual(store, 'connecting'));
    expect(_clip(tester), PetClips.connecting);
    final clip = tester.widget<PetClip>(find.byType(PetClip));
    expect(clip.loop, isTrue);

    await tester.pumpWidget(_visual(store, 'listening'));
    expect(_clip(tester), PetClips.connected);
    expect(tester.widget<PetClip>(find.byType(PetClip)).loop, isFalse);

    // The clip's end returns the call to the still portrait.
    tester.widget<PetClip>(find.byType(PetClip)).onDone!();
    await tester.pump();
    expect(_clip(tester), isNull);
    expect(find.byType(PetAvatar), findsOneWidget);
  });

  testWidgets(
    'the star clip is not restarted by speech and ends with the call',
    (tester) async {
      final store = PetAvatarStore();
      Future<String?> clip(String status) async {
        await tester.pumpWidget(_visual(store, status));
        await tester.pump();
        return _clip(tester);
      }

      expect(await clip('connecting'), PetClips.connecting);
      final state = tester.state(find.byType(PetClip));
      for (final status in ['listening', 'speaking', 'thinking', 'listening']) {
        expect(await clip(status), PetClips.connected, reason: status);
        expect(tester.state(find.byType(PetClip)), same(state), reason: status);
      }
      expect(await clip('idle'), isNull);
      expect(await clip('listening'), isNull);
      expect(await clip('connecting'), PetClips.connecting);
      expect(await clip('muted'), isNull);
      expect(await clip('listening'), isNull);
    },
  );

  testWidgets('reduced motion keeps the pet still', (tester) async {
    final store = PetAvatarStore();
    await tester.pumpWidget(_visual(store, 'connecting', reduced: true));
    expect(_clip(tester), isNull);
    expect(find.byType(PetAvatar), findsOneWidget);
  });

  testWidgets('the clip shows its placeholder until a frame decodes', (
    tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: PetClip(
          asset: 'assets/pets/anim/missing.webp',
          placeholder: Text('still'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('still'), findsOneWidget);
  });
}
