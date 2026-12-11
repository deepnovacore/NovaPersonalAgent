import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/keyboard_dismiss.dart';

void main() {
  Future<(FocusNode, List<String>)> pump(WidgetTester tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final taps = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => NovaKeyboardDismiss(child: child!),
        home: Scaffold(
          body: Column(
            children: [
              // A field that never puts the keyboard away by itself.
              TextField(focusNode: focus, onTapOutside: (_) {}),
              TextButton(
                onPressed: () => taps.add('button'),
                child: const Text('Send'),
              ),
              GestureDetector(
                onLongPress: () => taps.add('long'),
                child: const SizedBox(height: 80, child: Text('message')),
              ),
              Expanded(child: ListView(children: const [SizedBox(height: 40)])),
            ],
          ),
        ),
      ),
    );
    return (focus, taps);
  }

  testWidgets(
    'a tap on empty space puts the keyboard away',
    (tester) async {
      final (focus, _) = await pump(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      tester.testTextInput.enterText('half a sentence');
      await tester.tapAt(const Offset(200, 500));
      await tester.pump();
      expect(focus.hasFocus, isFalse);
      // A message that only answers a long press lets a short tap through.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.tap(find.text('message'));
      await tester.pump();
      expect(focus.hasFocus, isFalse);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'a button keeps the keyboard and still answers',
    (tester) async {
      final (focus, taps) = await pump(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.tap(find.text('Send'));
      await tester.pump();
      expect(taps, ['button']);
      expect(focus.hasFocus, isTrue);
      // And the field itself keeps it.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(focus.hasFocus, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'a computer keeps the caret on a click elsewhere',
    (tester) async {
      final (focus, _) = await pump(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.tapAt(const Offset(200, 500));
      await tester.pump();
      expect(focus.hasFocus, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'with no field focused it stays out of the arena',
    (tester) async {
      await pump(tester);
      expect(
        tester
            .widget<GestureDetector>(
              find
                  .descendant(
                    of: find.byType(NovaKeyboardDismiss),
                    matching: find.byType(GestureDetector),
                  )
                  .first,
            )
            .onTap,
        isNull,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('focus that is not a text field stays', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => NovaKeyboardDismiss(child: child!),
        home: Focus(focusNode: node, child: const SizedBox.expand()),
      ),
    );
    node.requestFocus();
    await tester.pump();
    await tester.tapAt(const Offset(100, 100));
    await tester.pump();
    expect(node.hasFocus, isTrue);
    expect(defaultTargetPlatform, TargetPlatform.android);
  });
}
