import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/timeline_brief.dart';
import 'package:nova_mobile/ui/timeline_palette.dart';

String _hex(Color? color) => color == null
    ? 'null'
    : '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

void main() {
  final palette =
      jsonDecode(
            File(
              '../../tests/fixtures/personal-agent/v1/contract/kind-tone-palette.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  test('kind colours equal the shared contract palette', () {
    final kinds = palette['kind'] as Map<String, dynamic>;
    expect(timelineKindPalette.keys.toSet(), kinds.keys.toSet());
    expect(timelineKindPalette.keys.toSet(), timelineCardKinds);
    for (final MapEntry(:key, :value) in kinds.entries) {
      final local = timelineKindPalette[key]!;
      for (final (mode, colors) in [
        ('light', local.light),
        ('dark', local.dark),
      ]) {
        final expected = value[mode] as Map<String, dynamic>;
        expect(_hex(colors.accent), expected['accent'], reason: '$key.$mode');
        expect(_hex(colors.wash), expected['wash'], reason: '$key.$mode');
      }
    }
  });

  test('tone colours equal the shared contract palette', () {
    final tones = palette['tone'] as Map<String, dynamic>;
    expect(timelineTonePalette.keys.toSet(), tones.keys.toSet());
    expect(timelineTonePalette.keys.toSet(), timelineFactTones);
    for (final MapEntry(:key, :value) in tones.entries) {
      final local = timelineTonePalette[key]!;
      expect(_hex(local.light), '${value['light']}', reason: '$key.light');
      expect(_hex(local.dark), '${value['dark']}', reason: '$key.dark');
    }
  });

  test('unknown and legacy kinds read as insight', () {
    expect(timelineKind(null), 'insight');
    expect(timelineKind('other'), 'insight');
    expect(timelineKind('deadline'), 'deadline');
  });

  test('every coloured tone has a screen-reader name', () {
    expect(timelineToneLabels.keys.toSet(), {
      for (final MapEntry(:key, :value) in timelineTonePalette.entries)
        if (value.light != null) key,
    });
  });
}
