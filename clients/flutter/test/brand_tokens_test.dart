import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/theme.dart';

/// `#rrggbb`, or `#rrggbbaa` when the colour is translucent (the CSS form).
String _hex(Color color) {
  final argb = color.toARGB32();
  String part(int value) => value.toRadixString(16).padLeft(2, '0');
  final rgb = '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  final alpha = argb >>> 24;
  return alpha == 0xFF ? rgb : '$rgb${part(alpha)}';
}

void main() {
  final contract =
      jsonDecode(
            File(
              '../../tests/fixtures/personal-agent/v1/contract/brand-tokens.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  // The desktop client checks the same contract against its CSS tokens, so the
  // two clients share one palette and one set of radii.
  final palette = <String, Color Function()>{
    'page': () => Nova.page,
    'cell': () => Nova.cell,
    'sheetCell': () => Nova.sheetCell,
    'inset': () => Nova.inset,
    'separator': () => Nova.separator,
    'text': () => Nova.text,
    'secondary': () => Nova.secondary,
    'tertiary': () => Nova.tertiary,
    'accent': () => Nova.accent,
    'accentPressed': () => Nova.accentPressed,
    'onAccent': () => Nova.onAccent,
    'wash': () => Nova.wash,
    'accentInk': () => Nova.accentInk,
    'voice': () => Nova.voice,
    'star': () => Nova.star,
    'amber': () => Nova.amber,
    'ok': () => Nova.ok,
    'red': () => Nova.red,
    'groundCool': () => Nova.groundCool,
    'groundWarm': () => Nova.groundWarm,
  };

  test('NearSide colours equal the shared brand contract in both schemes', () {
    final colors = contract['color'] as Map<String, dynamic>;
    expect(palette.keys.toSet(), colors.keys.toSet());
    final previous = Nova.dark, previousTint = Nova.tint;
    Nova.tint = NovaTint.nova;
    try {
      for (final (mode, dark) in [('light', false), ('dark', true)]) {
        Nova.dark = dark;
        for (final MapEntry(:key, :value) in colors.entries) {
          expect(_hex(palette[key]!()), value[mode], reason: '$key.$mode');
        }
      }
    } finally {
      Nova.dark = previous;
      Nova.tint = previousTint;
    }
  });

  test('NovaRadius equals the shared brand contract', () {
    final radius = contract['radius'] as Map<String, dynamic>;
    expect(radius['control']['value'], NovaRadius.control);
    expect(radius['panel']['value'], NovaRadius.panel);
    expect(radius['bubble']['value'], NovaRadius.bubble);
    expect(radius['sheet']['value'], NovaRadius.sheet);
  });
}
