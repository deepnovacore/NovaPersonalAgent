import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_presets.dart';
import 'package:nova_mobile/ui/provider_logo.dart';

void main() {
  test('every model preset has a bundled logo that exists', () {
    // Presets whose artwork has not been through publication review yet show
    // their first letter (docs/ASSET_PUBLICATION.md).
    const awaitingArtwork = {'agnes-cn', 'agnes-global'};
    for (final preset in modelPresets) {
      if (awaitingArtwork.contains(preset.id)) {
        expect(ProviderLogo.assetFor(preset.id), isNull, reason: preset.id);
        continue;
      }
      final asset = ProviderLogo.assetFor(preset.id);
      expect(asset, isNotNull, reason: preset.id);
      expect(File(asset!).existsSync(), isTrue, reason: asset);
    }
    for (final file in providerLogoFiles.values.toSet()) {
      expect(File('assets/providers/$file.png').existsSync(), isTrue);
    }
  });

  testWidgets('a known provider shows its logo', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: ProviderLogo('kimi-coding')),
      ),
    );
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      (image.image as AssetImage).assetName,
      'assets/providers/moonshot.png',
    );
  });

  testWidgets('an unknown provider falls back to its first letter', (
    tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: ProviderLogo(null, name: 'acme proxy')),
      ),
    );
    expect(find.byType(Image), findsNothing);
    expect(find.text('A'), findsOneWidget);
  });

  testWidgets('a bundled logo keeps its hairline on top of the artwork', (
    tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: ProviderLogo('openai')),
      ),
    );
    final box = tester.widget<DecoratedBox>(
      find
          .ancestor(of: find.byType(Image), matching: find.byType(DecoratedBox))
          .last,
    );
    expect(box.position, DecorationPosition.foreground);
    final shape = (box.decoration as ShapeDecoration).shape;
    expect((shape as OutlinedBorder).side.style, BorderStyle.solid);
  });

  testWidgets('the fallback letter keeps a whole grapheme', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: ProviderLogo(null, name: '👩‍💻 lab')),
      ),
    );
    expect(find.text('👩‍💻'), findsOneWidget);
  });

  test('every bundled logo is declared in pubspec.yaml', () {
    // The assets are listed file by file, so a new mark must be added there
    // too or Image.asset fails at run time.
    final pubspec = File('pubspec.yaml').readAsStringSync();
    for (final file in providerLogoFiles.values.toSet()) {
      expect(
        pubspec,
        contains('- assets/providers/$file.png'),
        reason: '$file.png is not declared',
      );
      expect(File('assets/providers/$file.png').existsSync(), isTrue);
    }
  });
}
