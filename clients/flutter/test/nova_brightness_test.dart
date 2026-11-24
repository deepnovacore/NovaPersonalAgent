import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/theme.dart';

/// Const, so only an explicit mark rebuilds it when the palette flips.
class _Swatch extends StatelessWidget {
  const _Swatch();
  @override
  Widget build(BuildContext context) => ColoredBox(color: Nova.page);
}

void main() {
  tearDown(() => Nova.dark = false);

  Color shown(WidgetTester tester) => tester
      .widget<ColoredBox>(
        find.descendant(
          of: find.byType(_Swatch),
          matching: find.byType(ColoredBox),
        ),
      )
      .color;

  testWidgets('switching the forced brightness recolors const children', (
    tester,
  ) async {
    Future<void> pump(Brightness brightness) => tester.pumpWidget(
      NovaBrightness(brightness: brightness, child: const _Swatch()),
    );
    await pump(Brightness.light);
    final light = shown(tester);
    await pump(Brightness.dark);
    expect(tester.takeException(), isNull);
    expect(Nova.dark, isTrue);
    expect(shown(tester), isNot(light));
    await pump(Brightness.light);
    expect(shown(tester), light);
  });

  testWidgets('a platform brightness change recolors const children', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(const NovaBrightness(child: _Swatch()));
    final light = shown(tester);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pump();
    expect(shown(tester), isNot(light));
  });
}
