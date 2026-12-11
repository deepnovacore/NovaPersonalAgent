import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/ui/nova_notice.dart';

final _exit = NovaMotion.exit(NovaMotion.base);

Future<BuildContext> _host(WidgetTester tester, {bool reduced = false}) async {
  late BuildContext ctx;
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    ),
  );
  return ctx;
}

double _top(WidgetTester tester, String text) =>
    tester.getTopLeft(find.text(text)).dy;

double _opacity(WidgetTester tester, String text) => tester
    .widget<Opacity>(
      find.ancestor(of: find.text(text), matching: find.byType(Opacity)).first,
    )
    .opacity;

Duration _ms(int ms) => Duration(milliseconds: ms);

/// Rests the finger before lifting it, so the release carries no speed.
Future<void> _holdStill(TestGesture gesture) async {
  for (final ms in [340, 360, 380, 400]) {
    await gesture.moveBy(Offset.zero, timeStamp: _ms(ms));
  }
}

Future<void> _settle(WidgetTester tester) async {
  NovaFloatingNotice.dismiss();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a replaced notice fades out upward while the new one arrives', (
    tester,
  ) async {
    final ctx = await _host(tester);
    NovaFloatingNotice.show(ctx, title: 'first');
    await tester.pumpAndSettle();
    final rest = _top(tester, 'first');
    NovaFloatingNotice.show(ctx, title: 'second');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    // Both are on screen together: no gap between them.
    expect(find.text('first'), findsOneWidget);
    expect(find.text('second'), findsOneWidget);
    // Only the new one is "the" notice; the old one is on its way out.
    expect(find.byKey(NovaFloatingNotice.key), findsOneWidget);
    expect(find.byKey(NovaFloatingNotice.leavingKey), findsOneWidget);
    expect(_top(tester, 'first'), lessThan(rest));
    expect(_opacity(tester, 'first'), lessThan(1));
    await tester.pump(_exit);
    expect(find.text('first'), findsNothing);
    expect(find.text('second'), findsOneWidget);
    await _settle(tester);
  });

  testWidgets('a third notice in a row takes the oldest away at once', (
    tester,
  ) async {
    final ctx = await _host(tester);
    NovaFloatingNotice.show(ctx, title: 'one');
    await tester.pumpAndSettle();
    NovaFloatingNotice.show(ctx, title: 'two');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    NovaFloatingNotice.show(ctx, title: 'three');
    await tester.pump();
    expect(find.text('one'), findsNothing);
    expect(find.text('two'), findsOneWidget);
    expect(find.text('three'), findsOneWidget);
    await _settle(tester);
  });

  testWidgets('a short pull springs back over time, not in one frame', (
    tester,
  ) async {
    final ctx = await _host(tester);
    NovaFloatingNotice.show(ctx, title: 'pull');
    await tester.pumpAndSettle();
    final rest = _top(tester, 'pull');
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('pull')),
    );
    await gesture.moveBy(const Offset(0, -20), timeStamp: _ms(16));
    await gesture.moveBy(const Offset(0, -1), timeStamp: _ms(32));
    await tester.pump();
    final pulled = _top(tester, 'pull');
    expect(pulled, lessThan(rest));
    // Held still before letting go: no fling, under the threshold.
    await tester.pump(const Duration(milliseconds: 300));
    await _holdStill(gesture);
    await gesture.up(timeStamp: _ms(400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final next = _top(tester, 'pull');
    expect(next, greaterThan(pulled));
    expect(next, lessThan(rest));
    await tester.pumpAndSettle();
    expect(_top(tester, 'pull'), closeTo(rest, .5));
    expect(find.byKey(NovaFloatingNotice.key), findsOneWidget);
    await _settle(tester);
  });

  testWidgets('a fling carries it off and it goes', (tester) async {
    final ctx = await _host(tester);
    NovaFloatingNotice.show(ctx, title: 'fling');
    await tester.pumpAndSettle();
    final rest = _top(tester, 'fling');
    await tester.fling(find.text('fling'), const Offset(0, -60), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_top(tester, 'fling'), lessThan(rest - 30));
    await tester.pumpAndSettle();
    expect(find.text('fling'), findsNothing);
  });

  testWidgets('holding it pauses the countdown; letting go restarts it', (
    tester,
  ) async {
    final ctx = await _host(tester);
    NovaFloatingNotice.show(ctx, title: 'held');
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('held')),
    );
    await gesture.moveBy(const Offset(0, -20), timeStamp: _ms(16));
    await tester.pump();
    // Far past its four seconds, still held.
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('held'), findsOneWidget);
    await _holdStill(gesture);
    await gesture.up(timeStamp: _ms(400));
    // A fresh four seconds from the release.
    await tester.pump(const Duration(milliseconds: 3800));
    expect(find.byKey(NovaFloatingNotice.key), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('held'), findsNothing);
  });

  testWidgets('under Reduce Motion it only fades: arriving, replaced, pulled', (
    tester,
  ) async {
    final ctx = await _host(tester, reduced: true);
    NovaFloatingNotice.show(ctx, title: 'calm');
    await tester.pump();
    final rest = _top(tester, 'calm');
    await tester.pump(const Duration(milliseconds: 60));
    expect(_top(tester, 'calm'), rest);
    expect(_opacity(tester, 'calm'), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(_top(tester, 'calm'), rest);
    // Pulled, it does not follow the finger and does not spring.
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('calm')),
    );
    await gesture.moveBy(const Offset(0, -20), timeStamp: _ms(16));
    await gesture.moveBy(const Offset(0, -1), timeStamp: _ms(32));
    await tester.pump();
    expect(_top(tester, 'calm'), rest);
    await tester.pump(const Duration(milliseconds: 300));
    await _holdStill(gesture);
    await gesture.up(timeStamp: _ms(400));
    await tester.pump();
    expect(_top(tester, 'calm'), rest);
    // Replaced, the old one fades where it is.
    NovaFloatingNotice.show(ctx, title: 'next');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.text('calm'), findsOneWidget);
    expect(_top(tester, 'calm'), rest);
    expect(_top(tester, 'next'), rest);
    expect(_opacity(tester, 'calm'), lessThan(1));
    await _settle(tester);
  });

  testWidgets('the undo hairline steps on the token, and cuts under Reduce '
      'Motion', (tester) async {
    for (final reduced in [false, true]) {
      final ctx = await _host(tester, reduced: reduced);
      NovaFloatingNotice.show(ctx, title: 'undo', actionLabel: 'Undo');
      await tester.pump();
      final bar = tester.widget<AnimatedFractionallySizedBox>(
        find.byKey(const ValueKey('nova.notice.countdown')),
      );
      expect(bar.duration, reduced ? Duration.zero : NovaMotion.page);
      await _settle(tester);
    }
  });

  testWidgets('only an error notice plays the error haptic', (tester) async {
    final played = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('nova/haptics'),
      (call) async {
        played.add(call.method);
        return null;
      },
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final ctx = await _host(tester);
      NovaFloatingNotice.show(ctx, title: 'w', tone: NovaNoticeTone.warning);
      await tester.pump();
      NovaFloatingNotice.show(ctx, title: 'i');
      await tester.pump();
      expect(played, isEmpty);
      NovaFloatingNotice.show(ctx, title: 'e', tone: NovaNoticeTone.error);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(played, ['error']);
      await _settle(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a notice torn down with its overlay mid-replacement still '
      'closes', (tester) async {
    final ctx = await _host(tester);
    var closed = 0;
    NovaFloatingNotice.show(ctx, title: 'a', onClosed: () => closed++);
    await tester.pumpAndSettle();
    NovaFloatingNotice.show(ctx, title: 'b', onClosed: () => closed++);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    expect(closed, 2);
    // A later notice starts clean.
    final again = await _host(tester);
    NovaFloatingNotice.show(again, title: 'c');
    await tester.pump();
    expect(find.text('c'), findsOneWidget);
    await _settle(tester);
  });
}
