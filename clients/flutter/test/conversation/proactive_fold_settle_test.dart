import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/proactive_message_view.dart';
import 'package:nova_mobile/ui/motion.dart';

const _style = TextStyle(fontSize: 16, height: 1.6);

Widget _fold({required bool settle, bool reduced = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: Scaffold(
      body: SingleChildScrollView(
        child: ProactiveFold(
          key: const ValueKey('fold'),
          onOpen: () {},
          style: _style,
          language: 'zh',
          settle: () => settle,
          card: (text, more) => text,
          child: Text(
            List.generate(30, (i) => 'line $i').join('\n'),
            style: _style,
          ),
        ),
      ),
    ),
  ),
);

double _height(WidgetTester t) =>
    t.getSize(find.byKey(const ValueKey('fold'))).height;

void main() {
  testWidgets('a reply that just streamed folds from its full height', (
    tester,
  ) async {
    await tester.pumpWidget(_fold(settle: true));
    final whole = _height(tester);
    expect(whole, greaterThan(16 * 1.6 * 20));
    await tester.pump();
    await tester.pump(NovaMotion.base ~/ 3);
    final mid = _height(tester);
    expect(mid, lessThan(whole));
    await tester.pumpAndSettle();
    expect(_height(tester), lessThan(mid));
    expect(find.text('查看更多'), findsOneWidget);
  });

  testWidgets('one built from history is folded from its first frame', (
    tester,
  ) async {
    await tester.pumpWidget(_fold(settle: false));
    final first = _height(tester);
    await tester.pumpAndSettle();
    // Only the key is added below the cut; the text never moves.
    expect(_height(tester), greaterThan(first));
    expect(first, closeTo(16 * 1.6 * proactiveFoldLines, 1));
  });

  testWidgets('under Reduce Motion it folds at once', (tester) async {
    await tester.pumpWidget(_fold(settle: true, reduced: true));
    await tester.pump();
    await tester.pump();
    final settled = _height(tester);
    await tester.pumpAndSettle();
    expect(_height(tester), closeTo(settled, 40));
  });
}
