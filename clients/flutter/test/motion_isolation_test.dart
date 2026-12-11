import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/chat_activity.dart';
import 'package:nova_mobile/ui/virtual_screen_pip.dart';

// A 1x1 PNG.
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

void main() {
  testWidgets('progress details open with the arrow turned', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatActivity(
            label: 'Working',
            language: 'en',
            startedAt: DateTime.now(),
            details: const Text('step one'),
          ),
        ),
      ),
    );
    expect(find.byIcon(LucideIcons.chevronDown), findsOneWidget);
    expect(find.text('step one'), findsNothing);
    await tester.tap(find.text('Working'));
    await tester.pump();
    // The header arrow turns (never swaps), and the open panel carries its
    // own fold key.
    expect(find.byIcon(LucideIcons.chevronDown), findsOneWidget);
    expect(find.byIcon(LucideIcons.chevronUp), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 250));
    final turned = tester.widget<RotationTransition>(
      find.ancestor(
        of: find.byIcon(LucideIcons.chevronDown),
        matching: find.byType(RotationTransition),
      ),
    );
    expect(turned.turns.value, .5);
    expect(find.text('Hide'), findsOneWidget);
    expect(find.text('step one'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Working'));
    await tester.pump();
    expect(find.text('step one'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a preview frame decodes near the size it is shown at', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    Future<int?> decodedFor(double width) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(width: width, height: 200, child: pipFrame(_pixel)),
          ),
        ),
      );
      final provider = tester.widget<Image>(find.byType(Image)).image;
      return (provider as ResizeImage).width;
    }

    // 110 pt and 120 pt at 2x share one decode size; a large window gets more.
    expect(await decodedFor(110), 256);
    expect(await decodedFor(120), 256);
    expect(await decodedFor(300), 768);
  });
}
