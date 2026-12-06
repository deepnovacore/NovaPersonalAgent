import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/chat_activity.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/ui/typing_bubble.dart';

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
  testWidgets('NovaSpinner spins, and stands still under Reduce Motion', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const Center(child: NovaSpinner(size: 14, semanticLabel: 'Submitting')),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.getSize(find.byType(NovaSpinner)), const Size.square(14));
    expect(find.bySemanticsLabel('Submitting'), findsOneWidget);
    await tester.pumpWidget(
      _host(
        const Center(child: NovaSpinner(size: 14, semanticLabel: 'Submitting')),
        reduced: true,
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('nova.spinner.still')), findsOneWidget);
    expect(find.bySemanticsLabel('Submitting'), findsOneWidget);
    // Nothing is left ticking.
    expect(tester.hasRunningAnimations, isFalse);
  });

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

  group('NovaPressable', () {
    // Measured from where the box paints, so it holds whatever the
    // transform's representation.
    double scaleOf(WidgetTester tester) =>
        tester
            .getRect(
              find.descendant(
                of: find.byType(NovaPressable),
                matching: find.byType(SizedBox),
              ),
            )
            .width /
        100;

    Widget pressable({bool reduced = false, VoidCallback? onTap}) => _host(
      Center(
        child: NovaPressable(
          onTap: onTap ?? () {},
          semanticLabel: 'Card',
          child: const SizedBox(width: 100, height: 60),
        ),
      ),
      reduced: reduced,
    );

    testWidgets('settles in on press and springs back on release', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(pressable(onTap: () => taps++));
      expect(scaleOf(tester), 1);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(NovaPressable)),
      );
      await tester.pump();
      await tester.pump(NovaMotion.press);
      expect(scaleOf(tester), closeTo(.97, .001));
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      final mid = scaleOf(tester);
      expect(mid, greaterThan(.97));
      expect(mid, lessThan(1));
      await tester.pumpAndSettle();
      expect(scaleOf(tester), closeTo(1, .001));
      expect(taps, 1);
    });

    testWidgets('a drag past the slop cancels the press', (tester) async {
      var taps = 0;
      await tester.pumpWidget(pressable(onTap: () => taps++));
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(NovaPressable)),
      );
      await tester.pump(NovaMotion.press);
      await gesture.moveBy(const Offset(0, 30));
      await tester.pumpAndSettle();
      expect(scaleOf(tester), closeTo(1, .001));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(taps, 0);
    });

    testWidgets('dims instead of scaling under Reduce Motion', (tester) async {
      await tester.pumpWidget(pressable(reduced: true));
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(NovaPressable)),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(NovaPressable),
          matching: find.byType(Transform),
        ),
        findsNothing,
      );
      expect(_opacity(tester), closeTo(.7, .001));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_opacity(tester), closeTo(1, .001));
    });

    testWidgets('reads as a button with its label', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(pressable());
      expect(
        tester.getSemantics(find.byType(NovaPressable)),
        matchesSemantics(
          label: 'Card',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });
  });

  group('NovaCount', () {
    Widget count(num value, {bool reduced = false}) =>
        _host(Center(child: NovaCount(value)), reduced: reduced);

    testWidgets('rolls the old value out and the new one in', (tester) async {
      await tester.pumpWidget(count(3));
      expect(find.text('3'), findsOneWidget);
      final text = tester.widget<Text>(find.text('3'));
      expect(
        text.style!.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );
      await tester.pumpWidget(count(4));
      await tester.pump(NovaMotion.base ~/ 2);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('3'), findsNothing);
      expect(find.text('4'), findsOneWidget);
    });

    testWidgets('changes at once under Reduce Motion', (tester) async {
      await tester.pumpWidget(count(3, reduced: true));
      await tester.pumpWidget(count(4, reduced: true));
      expect(find.text('3'), findsNothing);
      expect(find.text('4'), findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('NovaShake', () {
    double dx(WidgetTester tester) => tester
        .widget<Transform>(
          find.descendant(
            of: find.byType(NovaShake),
            matching: find.byType(Transform),
          ),
        )
        .transform
        .getTranslation()
        .x;

    testWidgets('shakes once sideways and comes to rest', (tester) async {
      final shake = NovaShakeController();
      await tester.pumpWidget(
        _host(NovaShake(controller: shake, child: const SizedBox())),
      );
      shake.shake();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(dx(tester).abs(), greaterThan(0));
      await tester.pumpAndSettle();
      expect(dx(tester), closeTo(0, 1e-6));
    });

    testWidgets('holds still under Reduce Motion', (tester) async {
      final shake = NovaShakeController();
      await tester.pumpWidget(
        _host(
          NovaShake(controller: shake, child: const SizedBox()),
          reduced: true,
        ),
      );
      shake.shake();
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(milliseconds: 40));
      expect(dx(tester), 0);
    });
  });

  test('novaRoute is a Cupertino page route that keeps its settings', () {
    const settings = RouteSettings(name: '/x');
    final route = novaRoute<int>(
      (_) => const SizedBox(),
      fullscreenDialog: true,
      settings: settings,
    );
    expect(route, isA<CupertinoPageRoute<int>>());
    expect((route as CupertinoPageRoute<int>).fullscreenDialog, isTrue);
    expect(route.settings, same(settings));
  });

  testWidgets('showNovaSheet opens and closes on the page rhythm', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showNovaSheet<void>(
              context,
              builder: (_) => const Text('sheet'),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(NovaMotion.page);
    expect(find.text('sheet'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(NovaMotion.exit(NovaMotion.page) ~/ 2);
    expect(find.text('sheet'), findsOneWidget);
    await tester.pump(NovaMotion.exit(NovaMotion.page));
    await tester.pump();
    expect(find.text('sheet'), findsNothing);
  });

  group('loops hold still under Reduce Motion', () {
    Widget reduced(Widget child) => MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Scaffold(body: child),
      ),
    );

    testWidgets('typing dots', (tester) async {
      await tester.pumpWidget(reduced(const TypingBubble(language: 'en')));
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('activity shimmer', (tester) async {
      await tester.pumpWidget(
        reduced(
          ChatActivity(
            label: 'Working',
            language: 'en',
            startedAt: DateTime.now(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a NovaLoop controller', (tester) async {
      await tester.pumpWidget(reduced(const _Looper()));
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('a NovaLoop controller runs without Reduce Motion', (
      tester,
    ) async {
      await tester.pumpWidget(const MaterialApp(home: _Looper()));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pumpWidget(const SizedBox());
    });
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

class _Looper extends StatefulWidget {
  const _Looper();
  @override
  State<_Looper> createState() => _LooperState();
}

class _LooperState extends State<_Looper> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: NovaMotion.loopCalm,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _c.loop(context, reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _c, child: const SizedBox());
}
