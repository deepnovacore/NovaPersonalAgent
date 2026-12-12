import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/appearance.dart';
import 'package:nova_mobile/ui/theme.dart';

void main() {
  tearDown(() {
    Nova.tint = NovaTint.nova;
    Nova.dark = false;
    NovaAppearance.accent.value = NovaTint.nova;
  });

  test('the accent is NearSide blue until one is chosen', () {
    expect(NovaAppearance.accent.value, NovaTint.nova);
    expect(NovaTint.parse('auto'), isNull);
    expect(NovaTint.parse('rose'), NovaTint.rose);
  });

  test('NearSide blue is unchanged; only accent tokens follow the tint', () {
    expect(Nova.accent, const Color(0xff2f62de));
    expect(Nova.wash, const Color(0xffe4edfe));
    final ok = Nova.ok, red = Nova.red;
    Nova.tint = NovaTint.mallow;
    expect(Nova.accent, const Color(0xff6e679e));
    expect(Nova.accentInk, const Color(0xff575080));
    expect(Nova.ok, ok);
    expect(Nova.red, red);
    Nova.dark = true;
    expect(Nova.accent, const Color(0xffa9a3d9));
    expect(
      novaTheme(Brightness.light, NovaTint.sprig).colorScheme.primary,
      const Color(0xff4f7a55),
    );
    // novaTheme leaves the global palette as it found it.
    expect(Nova.tint, NovaTint.mallow);
    expect(Nova.dark, isTrue);
  });

  test('every tint clears 4.5:1 where it is used', () {
    double contrast(Color a, Color b) {
      final la = a.computeLuminance(), lb = b.computeLuminance();
      return (la > lb ? la + .05 : lb + .05) / (la > lb ? lb + .05 : la + .05);
    }

    const page = Color(0xffffffff), cell = Color(0xfff3f5f8);
    const night = Color(0xff0f1216), onNight = Color(0xff0b1220);
    for (final tint in NovaTint.values) {
      final accent = Color(tint.accent), dark = Color(tint.darkAccent);
      expect(
        contrast(accent, page),
        greaterThanOrEqualTo(4.5),
        reason: '$tint',
      );
      expect(
        contrast(accent, cell),
        greaterThanOrEqualTo(4.5),
        reason: '$tint',
      );
      expect(
        contrast(Color(tint.ink), Color(tint.wash)),
        greaterThanOrEqualTo(4.5),
        reason: '$tint',
      );
      expect(contrast(dark, night), greaterThanOrEqualTo(4.5), reason: '$tint');
      expect(
        contrast(onNight, dark),
        greaterThanOrEqualTo(4.5),
        reason: '$tint',
      );
      final wash = Color.alphaBlend(Color(tint.darkWash), night);
      expect(
        contrast(Color(tint.darkInk), wash),
        greaterThanOrEqualTo(4.5),
        reason: '$tint',
      );
    }
  });

  testWidgets('the picker keeps the chosen swatch', (tester) async {
    NovaTint? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showModalBottomSheet(
              context: context,
              isScrollControlled: true,
              builder: (_) =>
                  const AccentPicker(language: 'zh', selected: NovaTint.slate),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('跟随形象'), findsNothing);
    expect(find.text('NearSide 蓝'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('accent.sprig')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('accent.done')));
    await tester.pumpAndSettle();
    expect(result, NovaTint.sprig);

    // Dismissed: nothing changes.
    result = null;
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });
}
