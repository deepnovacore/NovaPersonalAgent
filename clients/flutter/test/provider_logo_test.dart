import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_presets.dart';
import 'package:nova_mobile/ui/provider_logo.dart';

void main() {
  test('every model preset has a bundled logo that exists', () {
    for (final preset in modelPresets) {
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
}
