import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/typing_bubble.dart';

void main() {
  Widget host(Widget child, {bool reduceMotion = false}) => MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: reduceMotion),
      child: Scaffold(body: child),
    ),
  );

  testWidgets('a long wait adds a quiet line; a tool says what it does', (
    tester,
  ) async {
    await tester.pumpWidget(host(const TypingBubble(language: 'zh')));
    expect(find.byKey(const ValueKey('chat-typing-note')), findsNothing);
    expect(find.bySemanticsLabel('正在回复'), findsOneWidget);
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('还在想，稍等一下'), findsOneWidget);
    await tester.pumpWidget(
      host(const TypingBubble(language: 'zh', tool: '正在读取系统日历')),
    );
    await tester.pump();
    expect(find.text('正在读取系统日历'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('with reduced motion the dots hold still', (tester) async {
    await tester.pumpWidget(
      host(const TypingBubble(language: 'en'), reduceMotion: true),
    );
    // Nothing animates, so the tree settles.
    await tester.pumpAndSettle();
    expect(find.byType(TypingBubble), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
