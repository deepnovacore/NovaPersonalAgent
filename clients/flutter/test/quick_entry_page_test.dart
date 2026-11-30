import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/quick_entry_page.dart';

void main() {
  testWidgets(
    '分享到 NearSide is numbered steps and nothing else',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: QuickEntryPage()));
      expect(find.text('分享到 NearSide'), findsOneWidget);
      for (final n in ['1', '2', '3', '4']) {
        expect(find.text(n), findsAtLeastNWidgets(1));
      }
      expect(find.textContaining('点「更多」'), findsOneWidget);
      expect(find.textContaining('轻点背面'), findsOneWidget);
      // No paragraphs around the steps.
      expect(find.textContaining('操作按钮'), findsNothing);
      expect(find.textContaining('不用设置'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
