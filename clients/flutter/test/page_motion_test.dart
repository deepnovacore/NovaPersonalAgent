import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/ui/motion.dart';

const _list = ValueKey('list'), _chat = ValueKey('chat');

Widget _push({
  required bool open,
  bool reduced = false,
  bool animated = true,
  VoidCallback? onBack,
  VoidCallback? onChatTap,
  Widget? under,
  Widget? over,
}) => MediaQuery(
  data: MediaQueryData(size: const Size(800, 600), disableAnimations: reduced),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: TaskPushStack(
      open: open,
      animated: animated,
      onBack: onBack,
      under: under ?? const ColoredBox(key: _list, color: Color(0xff00ff00)),
      over:
          over ??
          GestureDetector(
            onTap: onChatTap,
            child: const ColoredBox(key: _chat, color: Color(0xff0000ff)),
          ),
    ),
  ),
);

double _dim(WidgetTester tester) => tester
    .widget<ColoredBox>(find.byKey(const ValueKey('task-push.dim')))
    .color
    .a;

class _Counter extends StatefulWidget {
  const _Counter({super.key});
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  testWidgets('opening a task slides it over the list, both in view', (
    tester,
  ) async {
    await tester.pumpWidget(_push(open: false));
    expect(find.byKey(_chat), findsNothing);
    await tester.pumpWidget(_push(open: true));
    await tester.pump(NovaMotion.page * .3);
    // Mid-push: the list backs off left, the task comes in from the right.
    final list = tester.getTopLeft(find.byKey(_list)).dx;
    final chat = tester.getTopLeft(find.byKey(_chat)).dx;
    expect(list, lessThan(0));
    expect(list, greaterThan(-800 / 3));
    expect(chat, greaterThan(0));
    expect(chat, lessThan(800));
    expect(_dim(tester), greaterThan(0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(_chat)).dx, 0);
    // At rest the list is offstage, its state kept.
    expect(find.byKey(_list), findsNothing);
    expect(find.byKey(_list, skipOffstage: false), findsOneWidget);

    // Closing runs back, faster than it came.
    await tester.pumpWidget(_push(open: false));
    await tester.pump(NovaMotion.exit(NovaMotion.page) * .5);
    expect(tester.getTopLeft(find.byKey(_chat)).dx, greaterThan(0));
    await tester.pump(NovaMotion.exit(NovaMotion.page) * .6);
    await tester.pump();
    expect(find.byKey(_chat), findsNothing);
    expect(tester.getTopLeft(find.byKey(_list)).dx, 0);
  });

  testWidgets('under Reduce Motion the pages only crossfade', (tester) async {
    await tester.pumpWidget(_push(open: false, reduced: true));
    await tester.pumpWidget(_push(open: true, reduced: true));
    await tester.pump(NovaMotion.page * .4);
    expect(tester.getTopLeft(find.byKey(_list)).dx, 0);
    expect(tester.getTopLeft(find.byKey(_chat)).dx, 0);
    final fades = tester
        .widgetList<Opacity>(
          find.ancestor(of: find.byKey(_chat), matching: find.byType(Opacity)),
        )
        .map((o) => o.opacity);
    expect(fades.any((o) => o > 0 && o < 1), isTrue);
    expect(_dim(tester), 0);
    await tester.pumpAndSettle();
    expect(find.byKey(_list), findsNothing);
  });

  testWidgets('a swipe from the edge follows the finger and decides on '
      'release', (tester) async {
    var backs = 0;
    await tester.pumpWidget(_push(open: true, onBack: () => backs++));
    // A short, slow drag: the task follows, then springs back.
    final gesture = await tester.startGesture(const Offset(5, 300));
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(const Offset(160, 0));
    await tester.pump();
    final dragged = tester.getTopLeft(find.byKey(_chat)).dx;
    expect(dragged, greaterThan(150));
    expect(find.byKey(_list), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(backs, 0);
    expect(tester.getTopLeft(find.byKey(_chat)).dx, 0);

    // Past halfway it goes back to the list.
    await tester.dragFrom(const Offset(5, 300), const Offset(600, 0));
    await tester.pumpAndSettle();
    expect(backs, 1);

    // A quick flick goes back even from a short distance.
    await tester.flingFrom(const Offset(5, 300), const Offset(120, 0), 1500);
    await tester.pumpAndSettle();
    expect(backs, 2);
  });

  testWidgets('a full call opens out of the call bar and folds back', (
    tester,
  ) async {
    Widget reveal(bool open) => MediaQuery(
      data: const MediaQueryData(size: Size(800, 600)),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: CallReveal(
          origin: () => const Rect.fromLTWH(0, 40, 800, 64),
          under: const ColoredBox(key: _list, color: Color(0xff00ff00)),
          call: open
              ? const ColoredBox(key: _chat, color: Color(0xff0000ff))
              : null,
        ),
      ),
    );
    final clip = find.byKey(const ValueKey('call-reveal.clip'));
    Rect clipRect() => (tester.renderObject(clip) as RenderClipRRect).clipper!
        .getClip(const Size(800, 600))
        .outerRect;

    await tester.pumpWidget(reveal(false));
    await tester.pumpWidget(reveal(true));
    await tester.pump(NovaMotion.page * .25);
    // Opening: a frame between the bar and the screen, the app still
    // beneath it, the call's page not yet fully in.
    final mid = clipRect();
    expect(mid.top, greaterThan(0));
    expect(mid.top, lessThan(40));
    expect(mid.height, greaterThan(64));
    expect(mid.height, lessThan(600));
    expect(find.byKey(_list), findsOneWidget);
    await tester.pumpAndSettle();
    // At rest nothing clips; the page was never remounted on the way.
    expect(tester.widget<ClipRRect>(clip).clipBehavior, Clip.none);
    // Covered: only now does the app beneath go offstage.
    expect(find.byKey(_list), findsNothing);

    await tester.pumpWidget(reveal(false));
    // The app is back at once, under the call folding away.
    expect(find.byKey(_list), findsOneWidget);
    await tester.pump(NovaMotion.exit(NovaMotion.page) * .5);
    expect(clipRect().height, lessThan(600));
    expect(clipRect().height, greaterThan(64));
    await tester.pumpAndSettle();
    expect(find.byKey(_chat), findsNothing);
  });

  testWidgets('under Reduce Motion a full call only fades', (tester) async {
    Widget reveal(bool open) => MediaQuery(
      data: const MediaQueryData(size: Size(800, 600), disableAnimations: true),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: CallReveal(
          under: const SizedBox.expand(key: _list),
          call: open ? const SizedBox.expand(key: _chat) : null,
        ),
      ),
    );
    await tester.pumpWidget(reveal(false));
    await tester.pumpWidget(reveal(true));
    await tester.pump(NovaMotion.page * .5);
    expect(
      tester
          .widget<ClipRRect>(find.byKey(const ValueKey('call-reveal.clip')))
          .clipBehavior,
      Clip.none,
    );
    expect(
      tester.getRect(find.byKey(_chat)),
      const Rect.fromLTWH(0, 0, 800, 600),
    );
    final fade = tester.widget<Opacity>(
      find
          .ancestor(of: find.byKey(_chat), matching: find.byType(Opacity))
          .first,
    );
    expect(fade.opacity, inExclusiveRange(0, 1));
  });

  testWidgets('a spring that settles a hair short still leaves the task '
      'tappable', (tester) async {
    var taps = 0, backs = 0;
    await tester.pumpWidget(
      _push(open: true, onBack: () => backs++, onChatTap: () => taps++),
    );
    // A short, slow drag of a few points, let go.
    final gesture = await tester.startGesture(const Offset(5, 300));
    await gesture.moveBy(const Offset(20, 0));
    await gesture.moveBy(const Offset(8, 0));
    await tester.pump(const Duration(milliseconds: 500));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(backs, 0);
    expect(tester.getTopLeft(find.byKey(_chat)).dx, 0);
    await tester.tapAt(const Offset(400, 300));
    expect(taps, 1);
  });

  testWidgets('switching tab mid swipe-back puts the chat back on top', (
    tester,
  ) async {
    var backs = 0;
    await tester.pumpWidget(_push(open: true, onBack: () => backs++));
    await tester.dragFrom(const Offset(5, 300), const Offset(600, 0));
    await tester.pump(const Duration(milliseconds: 16));
    // The NearSide tab: the same page, open and not sliding.
    await tester.pumpWidget(_push(open: true, animated: false));
    await tester.pumpAndSettle();
    expect(backs, 0);
    expect(tester.getTopLeft(find.byKey(_chat)).dx, 0);
    expect(find.byKey(_list), findsNothing);
  });

  testWidgets('catching a spring with a new drag cancels its way back', (
    tester,
  ) async {
    var backs = 0;
    await tester.pumpWidget(_push(open: true, onBack: () => backs++));
    await tester.dragFrom(const Offset(5, 300), const Offset(500, 0));
    await tester.pump(const Duration(milliseconds: 16));
    final x = tester.getTopLeft(find.byKey(_chat)).dx;
    expect(x, greaterThan(0));
    // Caught mid-flight from the screen's edge and pushed back open.
    final gesture = await tester.startGesture(const Offset(5, 300));
    await gesture.moveBy(const Offset(-40, 0));
    await gesture.moveBy(Offset(-x, 0));
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(backs, 0);
    expect(tester.getTopLeft(find.byKey(_chat)).dx, 0);
  });

  testWidgets('closing slides out the page that was open, and the list '
      'keeps its state', (tester) async {
    const listKey = GlobalObjectKey('list-state');
    Widget page(bool open, Widget over) => _push(
      open: open,
      under: const _Counter(key: listKey),
      over: over,
    );
    await tester.pumpWidget(page(false, const SizedBox(key: _chat)));
    final state = listKey.currentState;
    await tester.pumpWidget(page(true, const SizedBox(key: _chat)));
    await tester.pumpAndSettle();
    // Closed, the slot's page becomes another (the NearSide chat): the task
    // still slides out, not the page that replaced it.
    await tester.pumpWidget(page(false, const SizedBox(key: ValueKey('nova'))));
    await tester.pump(NovaMotion.exit(NovaMotion.page) * .4);
    expect(find.byKey(_chat), findsOneWidget);
    expect(find.byKey(const ValueKey('nova')), findsNothing);
    await tester.pumpAndSettle();
    expect(listKey.currentState, same(state));
  });
}
