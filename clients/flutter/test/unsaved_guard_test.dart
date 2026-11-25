import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/local_dialog.dart';

void main() {
  Future<void> open(
    WidgetTester tester,
    Future<void> Function(BuildContext) show,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => show(context),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> tapOutside(WidgetTester tester) async {
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  }

  for (final sheet in [false, true]) {
    final kind = sheet ? 'sheet' : 'dialog';
    Future<void> show(BuildContext context) async {
      if (sheet) {
        await editTextSheet(context, language: 'zh', title: 'form');
        return;
      }
      final field = TextEditingController();
      await showLocalDialog<void>(
        context: context,
        dirty: editedSince([field]),
        builder: (context) => AlertDialog(
          title: const Text('form'),
          content: TextField(controller: field),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ],
        ),
      );
      field.dispose();
    }

    testWidgets('an untouched $kind closes on a tap outside', (tester) async {
      await open(tester, show);
      await tapOutside(tester);
      expect(find.text('form'), findsNothing);
    });

    testWidgets('an edited $kind asks before it closes', (tester) async {
      await open(tester, show);
      await tester.enterText(find.byType(TextField), 'typed');
      await tapOutside(tester);
      expect(find.text('还没保存'), findsOneWidget);
      await tester.tap(find.text('继续编辑'));
      await tester.pumpAndSettle();
      expect(find.text('typed'), findsOneWidget);
      // The system back gesture is guarded the same way.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('放弃修改'));
      await tester.pumpAndSettle();
      expect(find.text('form'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Cancel closes an edited $kind at once', (tester) async {
      await open(tester, show);
      await tester.enterText(find.byType(TextField), 'typed');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('form'), findsNothing);
      expect(find.text('还没保存'), findsNothing);
    });
  }
}
