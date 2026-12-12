import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/theme.dart';

void main() {
  Future<void> pump(
    WidgetTester tester,
    PetAvatarStore avatar, {
    bool calling = false,
    bool callAvailable = true,
    bool callVisible = true,
    VoidCallback? onSettings,
    VoidCallback? onCall,
    Widget? speaker,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      home: Scaffold(
        appBar: NovaHomeHeader(
          avatar: avatar,
          leading: SettingsKey(onPressed: onSettings ?? () {}),
          onCall: onCall ?? () {},
          calling: calling,
          callAvailable: callAvailable,
          callVisible: callVisible,
          speaker: speaker,
        ),
      ),
    ),
  );

  for (final width in [320.0, 430.0]) {
    testWidgets('the speaker key sits right of the call key at $width pt', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final avatar = PetAvatarStore();
      addTearDown(avatar.dispose);
      var muted = 0;
      await pump(
        tester,
        avatar,
        speaker: HeaderKey(
          key: const ValueKey('home.speaker'),
          icon: Icons.volume_up,
          tooltip: 'Mute read-aloud',
          onPressed: () => muted++,
        ),
      );
      final pet = tester.getRect(find.byKey(const ValueKey('home-pet')));
      final call = tester.getRect(find.byKey(const ValueKey('home.call')));
      final speaker = tester.getRect(
        find.byKey(const ValueKey('home.speaker')),
      );
      expect(speaker.left, greaterThanOrEqualTo(call.right));
      expect(call.left, greaterThan(pet.right));
      expect(speaker.right, lessThanOrEqualTo(width - 16 + .5));
      expect(speaker.size, const Size(44, 44));
      await tester.tap(find.byKey(const ValueKey('home.speaker')));
      expect(muted, 1);
    });

    testWidgets('settings left, pet centred, call right at $width pt', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      final avatar = PetAvatarStore();
      addTearDown(avatar.dispose);
      var settings = 0, call = 0;
      await pump(
        tester,
        avatar,
        onSettings: () => settings++,
        onCall: () => call++,
      );
      final pet = tester.getRect(find.byKey(const ValueKey('home-pet')));
      final left = tester.getRect(find.byKey(const ValueKey('home.settings')));
      final right = tester.getRect(find.byKey(const ValueKey('home.call')));
      expect(pet.center.dx, closeTo(width / 2, .5));
      expect(left.right, lessThan(pet.left));
      expect(right.left, greaterThan(pet.right));
      expect(left.size, const Size(44, 44));
      await tester.tap(find.byKey(const ValueKey('home.settings')));
      await tester.tap(find.byKey(const ValueKey('home.call')));
      expect((settings, call), (1, 1));
      expect(find.text('NearSide'), findsOneWidget);
      expect(find.textContaining('独立运行'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a call in progress rings the pet and leads back', (
    tester,
  ) async {
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    Color ring() {
      final box = tester.widget<AnimatedContainer>(
        find.ancestor(
          of: find.byKey(const ValueKey('home-pet')),
          matching: find.byType(AnimatedContainer),
        ),
      );
      return ((box.decoration! as BoxDecoration).border! as Border).top.color;
    }

    await pump(tester, avatar);
    expect(ring(), Colors.transparent);
    expect(find.byTooltip('给 NearSide 打电话'), findsOneWidget);
    var back = 0;
    await pump(
      tester,
      avatar,
      calling: true,
      callAvailable: false,
      onCall: () => back++,
    );
    await tester.pumpAndSettle();
    expect(ring(), Nova.voice);
    await tester.tap(find.byTooltip('回到通话'));
    expect(back, 1);
  });

  testWidgets('an unavailable call is greyed, a hidden one gone', (
    tester,
  ) async {
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    var call = 0;
    await pump(tester, avatar, callAvailable: false, onCall: () => call++);
    await tester.tap(find.byKey(const ValueKey('home.call')));
    expect(call, 0);
    await pump(tester, avatar, callVisible: false);
    expect(find.byKey(const ValueKey('home.call')), findsNothing);
  });

  testWidgets('the handset is mirrored, the in-call glyph is not', (
    tester,
  ) async {
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    double flipX() => tester
        .widget<Transform>(
          find.descendant(
            of: find.byKey(const ValueKey('home.call')),
            matching: find.byType(Transform),
          ),
        )
        .transform
        .entry(0, 0);
    await pump(tester, avatar);
    expect(flipX(), -1);
    await pump(tester, avatar, calling: true);
    expect(flipX(), 1);
  });

  testWidgets('a mint dot says the chat runs on this phone, and explains '
      'itself', (tester) async {
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    final onDevice = ValueNotifier(false);
    addTearDown(onDevice.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          appBar: NovaHomeHeader(
            avatar: avatar,
            onCall: () {},
            onDevice: onDevice,
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('home.onDevice')), findsNothing);
    onDevice.value = true;
    await tester.pump();
    expect(find.byKey(const ValueKey('home.onDevice')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('正在用这台手机上的模型')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('home.onDevice')));
    await tester.pump();
    expect(find.text('正在用这台手机上的模型'), findsOneWidget);
  });

  for (final width in [320.0, 375.0]) {
    for (final speaker in [false, true]) {
      testWidgets('the folded on-device pill fits at $width pt'
          '${speaker ? ' beside the speaker key' : ''}', (tester) async {
        tester.view.physicalSize = Size(width, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final avatar = PetAvatarStore();
        addTearDown(avatar.dispose);
        final folded = ValueNotifier(true), onDevice = ValueNotifier(true);
        addTearDown(folded.dispose);
        addTearDown(onDevice.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: novaTheme(),
            home: Scaffold(
              appBar: NovaHomeHeader(
                avatar: avatar,
                collapsed: folded,
                onDevice: onDevice,
                leading: SettingsKey(onPressed: () {}),
                onCall: () {},
                speaker: speaker
                    ? HeaderKey(
                        key: const ValueKey('home.speaker'),
                        icon: Icons.volume_up,
                        tooltip: 'Mute read-aloud',
                        onPressed: () {},
                      )
                    : null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('home.pill')), findsOneWidget);
        expect(tester.takeException(), isNull);
        final pill = tester.getRect(find.byKey(const ValueKey('home.pill')));
        final call = tester.getRect(find.byKey(const ValueKey('home.call')));
        expect(pill.right, lessThanOrEqualTo(call.left + .5));
        // With one key on the right there is room for the label.
        if (!speaker) {
          expect(find.byKey(const ValueKey('home.onDevice')), findsOneWidget);
        }
      });
    }
  }

  for (final width in [320.0, 375.0, 396.0, 402.0]) {
    for (final speaker in [false, true]) {
      testWidgets('the folded English on-device pill fits at $width pt'
          '${speaker ? ' beside the speaker key' : ''}', (tester) async {
        tester.view.physicalSize = Size(width, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final avatar = PetAvatarStore();
        addTearDown(avatar.dispose);
        final folded = ValueNotifier(true), onDevice = ValueNotifier(true);
        addTearDown(folded.dispose);
        addTearDown(onDevice.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: novaTheme(),
            home: Scaffold(
              appBar: NovaHomeHeader(
                avatar: avatar,
                collapsed: folded,
                onDevice: onDevice,
                language: 'en',
                leading: SettingsKey(onPressed: () {}, language: 'en'),
                onCall: () {},
                speaker: speaker
                    ? HeaderKey(
                        key: const ValueKey('home.speaker'),
                        icon: Icons.volume_up,
                        tooltip: 'Mute read-aloud',
                        onPressed: () {},
                      )
                    : null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final pill = tester.getRect(find.byKey(const ValueKey('home.pill')));
        final call = tester.getRect(find.byKey(const ValueKey('home.call')));
        expect(pill.right, lessThanOrEqualTo(call.left + .5));
        final dot = find.byKey(const ValueKey('home.onDevice'));
        // The widest phone with one key on the right has room for the label.
        if (width == 402 && !speaker) expect(dot, findsOneWidget);
        if (dot.evaluate().isNotEmpty) {
          final rect = tester.getRect(dot);
          // Whole, not squashed into the pill's height.
          expect(rect.height, 18);
          expect(rect.top, greaterThanOrEqualTo(pill.top));
          expect(rect.bottom, lessThanOrEqualTo(pill.bottom));
          expect(rect.right, lessThanOrEqualTo(pill.right + .5));
        }
      });
    }
  }
}
