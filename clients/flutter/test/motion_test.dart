import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/motion.dart';

Widget _host(Widget child, {bool reduced = false}) => MediaQuery(
  data: MediaQueryData(disableAnimations: reduced),
  child: Directionality(textDirection: TextDirection.ltr, child: child),
);

double _opacity(WidgetTester tester) {
  final finder = find.byType(Opacity);
  return finder.evaluate().isEmpty
      ? 1
      : tester.widget<Opacity>(finder.first).opacity;
}

void main() {
  testWidgets('NovaEnter rises in once and keeps its child mounted', (
    tester,
  ) async {
    // No GlobalKey: a remount would make a new State, which this catches.
    Widget enter() => _host(const NovaEnter(animate: true, child: _Counter()));
    await tester.pumpWidget(enter());
    expect(_opacity(tester), lessThan(0.2));
    final before = tester.state<_CounterState>(find.byType(_Counter));
    before.count = 7;
    await tester.pump(NovaMotion.base ~/ 2);
    expect(_opacity(tester), inInclusiveRange(0.2, 0.999));
    await tester.pumpAndSettle();
    expect(_opacity(tester), 1);
    // Finishing kept the same element: the very same State survived.
    expect(
      identical(tester.state<_CounterState>(find.byType(_Counter)), before),
      isTrue,
    );
    expect(before.count, 7);

    // A rebuild never replays it.
    await tester.pumpWidget(enter());
    expect(_opacity(tester), 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('NovaEnter without animate starts at rest', (tester) async {
    await tester.pumpWidget(
      _host(const NovaEnter(animate: false, child: Text('hi'))),
    );
    expect(_opacity(tester), 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('Reduce Motion keeps the fade and drops the rise', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const NovaEnter(animate: true, child: Text('hi')), reduced: true),
    );
    await tester.pump(NovaMotion.base ~/ 2);
    final transform = tester.widget<Transform>(find.byType(Transform).first);
    expect(transform.transform.getTranslation().y, 0);
    expect(_opacity(tester), lessThan(1));
  });

  testWidgets('NovaSwitcher slides only without Reduce Motion', (tester) async {
    Future<double> midSwapOffset({required bool reduced}) async {
      await tester.pumpWidget(
        _host(
          const NovaSwitcher(child: Text('a', key: ValueKey('a'))),
          reduced: reduced,
        ),
      );
      await tester.pumpWidget(
        _host(
          const NovaSwitcher(child: Text('b', key: ValueKey('b'))),
          reduced: reduced,
        ),
      );
      await tester.pump(NovaMotion.base ~/ 3);
      final transforms = find.ancestor(
        of: find.text('b'),
        matching: find.byType(Transform),
      );
      final dy = transforms.evaluate().isEmpty
          ? 0.0
          : tester
                .widget<Transform>(transforms.first)
                .transform
                .getTranslation()
                .y;
      await tester.pumpAndSettle();
      return dy;
    }

    expect(await midSwapOffset(reduced: false), greaterThan(0));
    expect(await midSwapOffset(reduced: true), 0);
  });

  testWidgets('a NovaSwitcher child on its way out cannot be tapped', (
    tester,
  ) async {
    var taps = 0;
    Widget sw(bool first) => _host(
      NovaSwitcher(
        style: NovaSwitch.fade,
        child: first
            ? GestureDetector(
                key: const ValueKey('old'),
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const SizedBox.square(dimension: 100),
              )
            : const SizedBox.square(key: ValueKey('new'), dimension: 10),
      ),
    );
    await tester.pumpWidget(sw(true));
    await tester.tap(find.byKey(const ValueKey('old')));
    expect(taps, 1, reason: 'the target is tappable before the swap');
    taps = 0;
    await tester.pumpWidget(sw(false));
    await tester.pump(const Duration(milliseconds: 30));
    await tester.tapAt(
      tester.getTopLeft(find.byKey(const ValueKey('old'))) + const Offset(5, 5),
    );
    expect(taps, 0);
    await tester.pumpAndSettle();
  });

  testWidgets('a claimed arrival plays only on its first mount', (
    tester,
  ) async {
    var claims = 0;
    bool claim() => ++claims == 1;
    Widget enter(bool shown) => _host(
      shown
          ? NovaEnter(claim: claim, child: const Text('reply'))
          : const SizedBox(),
    );
    await tester.pumpWidget(enter(true));
    expect(_opacity(tester), lessThan(0.2));
    await tester.pumpAndSettle();
    // Scrolled away and back: mounted again from the same widget.
    await tester.pumpWidget(enter(false));
    await tester.pumpWidget(enter(true));
    expect(_opacity(tester), 1);
    expect(claims, 2);
  });

  testWidgets('NovaCheck keeps its slot and drops the mark once faded', (
    tester,
  ) async {
    Widget check(bool on) => _host(
      Center(
        child: NovaCheck(on: on, icon: const Icon(Icons.check)),
      ),
    );
    await tester.pumpWidget(check(true));
    expect(find.byIcon(Icons.check), findsOneWidget);
    final slot = tester.getSize(find.byType(NovaCheck));
    await tester.pumpWidget(check(false));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check), findsNothing);
    expect(tester.getSize(find.byType(NovaCheck)), slot);
  });

  testWidgets('NovaFadeIndexedStack fades on a new trigger and keeps state', (
    tester,
  ) async {
    Widget stack(Object trigger, int index) => _host(
      NovaFadeIndexedStack(
        trigger: trigger,
        index: index,
        children: const [Text('one'), Text('two')],
      ),
    );
    await tester.pumpWidget(stack('a', 0));
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1);
    // Same index, another tab: still a visible switch.
    await tester.pumpWidget(stack('b', 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, lessThan(1));
    await tester.pumpAndSettle();
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1);
  });
}

class _Counter extends StatefulWidget {
  const _Counter();
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int count = 0;
  @override
  Widget build(BuildContext context) => Text('$count');
}
