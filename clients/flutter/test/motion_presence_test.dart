import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/motion.dart';

Widget _host(Widget child, {bool reduced = false}) => MediaQuery(
  data: MediaQueryData(disableAnimations: reduced),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: Align(alignment: Alignment.topLeft, child: child),
  ),
);

Widget _row(bool visible, {bool animateIn = true}) => Column(
  mainAxisSize: MainAxisSize.min,
  children: [
    NovaPresence(
      visible: visible,
      animateIn: animateIn,
      child: const SizedBox(key: ValueKey('row'), width: 100, height: 40),
    ),
    const SizedBox(key: ValueKey('below'), width: 100, height: 10),
  ],
);

double _below(WidgetTester t) =>
    t.getTopLeft(find.byKey(const ValueKey('below'))).dy;

void main() {
  testWidgets('NovaPresence opens its height, then closes and leaves', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_row(true)));
    expect(_below(tester), 0);
    await tester.pump(NovaMotion.base ~/ 2);
    final mid = _below(tester);
    expect(mid, greaterThan(0));
    expect(mid, lessThan(40));
    await tester.pumpAndSettle();
    expect(_below(tester), 40);

    await tester.pumpWidget(_host(_row(false)));
    await tester.pump(NovaMotion.base ~/ 4);
    // Fading first: the height has not started to close.
    expect(_below(tester), closeTo(40, 1));
    await tester.pumpAndSettle();
    expect(_below(tester), 0);
    expect(find.byKey(const ValueKey('row')), findsNothing);
  });

  testWidgets('NovaPresence is simply there when it need not arrive', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_row(true, animateIn: false)));
    expect(_below(tester), 40);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('NovaPresence keeps its child mounted as it settles', (
    tester,
  ) async {
    final key = GlobalKey();
    Widget build(bool v) => _host(
      NovaPresence(
        visible: v,
        child: SizedBox(key: key, width: 10, height: 10),
      ),
    );
    await tester.pumpWidget(build(true));
    final element = key.currentContext;
    await tester.pumpAndSettle();
    expect(identical(key.currentContext, element), isTrue);
  });

  testWidgets('Under Reduce Motion the height snaps and only fades', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_row(true), reduced: true));
    expect(_below(tester), 40);
    await tester.pumpAndSettle();
    await tester.pumpWidget(_host(_row(false), reduced: true));
    await tester.pump(const Duration(milliseconds: 10));
    expect(_below(tester), 40);
    await tester.pumpAndSettle();
    expect(_below(tester), 0);
  });

  testWidgets('novaScrollTo animates, and jumps under Reduce Motion', (
    tester,
  ) async {
    final controller = ScrollController();
    Widget list({bool reduced = false}) => _host(
      SizedBox(
        height: 100,
        child: ListView(
          controller: controller,
          children: [for (var i = 0; i < 20; i++) const SizedBox(height: 50)],
        ),
      ),
      reduced: reduced,
    );
    await tester.pumpWidget(list());
    final context = tester.element(find.byType(ListView));
    novaScrollTo(context, controller, 300);
    await tester.pump();
    await tester.pump(NovaMotion.base ~/ 2);
    expect(controller.offset, inExclusiveRange(0, 300));
    await tester.pumpAndSettle();
    expect(controller.offset, 300);

    await tester.pumpWidget(list(reduced: true));
    novaScrollTo(tester.element(find.byType(ListView)), controller, 99999);
    expect(controller.offset, controller.position.maxScrollExtent);
  });

  testWidgets('NovaChevron turns rather than swapping', (tester) async {
    await tester.pumpWidget(_host(const NovaChevron(open: false)));
    await tester.pumpWidget(_host(const NovaChevron(open: true)));
    await tester.pump(NovaMotion.quick ~/ 2);
    final turns = tester.widget<RotationTransition>(
      find.byType(RotationTransition),
    );
    expect(turns.turns.value, inExclusiveRange(0, .5));
    await tester.pumpAndSettle();
    expect(find.byType(Icon), findsOneWidget);
  });

  testWidgets('iOS Reduce Motion reaches MediaQuery.disableAnimations', (
    tester,
  ) async {
    bool? seen;
    Widget app() => MediaQuery(
      data: const MediaQueryData(),
      child: NovaReduceMotion(
        child: Builder(
          builder: (context) {
            seen = NovaMotion.of(context).reduced;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pumpWidget(app());
    expect(seen, isFalse);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    expect(seen, isTrue);
  });
}
