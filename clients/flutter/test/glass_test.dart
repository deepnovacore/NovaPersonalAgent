import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/assistant_home_page.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/glass.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'package:nova_mobile/ui/home_tab_bar.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/theme.dart';

enum _Section { one, two }

void main() {
  final created = <Map<Object?, Object?>>[];

  setUp(() {
    created.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
          if (call.method == 'create') {
            final args = call.arguments as Map<Object?, Object?>;
            created.add(
              const StandardMessageCodec().decodeMessage(
                    ByteData.sublistView(args['params']! as Uint8List),
                  )
                  as Map<Object?, Object?>,
            );
          }
          return null;
        });
  });

  tearDown(() {
    debugNovaGlass = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, null);
  });

  Widget page(Widget child) => MaterialApp(
    theme: novaTheme(),
    home: Scaffold(body: Center(child: child)),
  );

  // 12-09: on iOS, Flutter content painted after a native view goes into an
  // overlay bounded by everything it overlaps (flow/view_slicer.cc), and is
  // cut out of the base layer for every later layer. A page sliding over
  // another page's glass then lost all its content behind its own glass
  // back key. Only the topmost page may keep native glass.
  testWidgets('a page with a route above it keeps no native glass', (
    tester,
  ) async {
    debugNovaGlass = true;
    final navigator = GlobalKey<NavigatorState>();
    Widget glass(String key) => NovaGlass(
      key: ValueKey(key),
      fallback: const BoxDecoration(),
      child: const SizedBox.square(dimension: 44),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        navigatorKey: navigator,
        home: Scaffold(body: Center(child: glass('below'))),
      ),
    );
    bool native(String key) => tester.any(
      find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(UiKitView),
      ),
    );
    expect(native('below'), isTrue);

    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(body: Center(child: glass('above'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // Mid-transition both pages paint; only the incoming one is native.
    expect(native('below'), isFalse);
    expect(native('above'), isTrue);
    await tester.pumpAndSettle();

    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(native('above'), isFalse);
    expect(native('below'), isTrue);
    await tester.pumpAndSettle();
    expect(native('below'), isTrue);
  });

  testWidgets('header keys and segments sit on glass and still answer', (
    tester,
  ) async {
    debugNovaGlass = true;
    var pressed = 0;
    var section = _Section.one;
    await tester.pumpWidget(
      page(
        StatefulBuilder(
          builder: (context, setState) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              HeaderKey(
                icon: LucideIcons.menu,
                tooltip: 'Menu',
                onPressed: () => pressed++,
              ),
              HeaderKey(
                icon: LucideIcons.phone,
                tooltip: 'Call',
                color: Nova.voice,
                filled: true,
                onPressed: () {},
              ),
              SizedBox(
                width: 200,
                child: NovaPillSegments(
                  index: section.index,
                  labels: [for (final value in _Section.values) value.name],
                  glass: true,
                  onChanged: (i) =>
                      setState(() => section = _Section.values[i]),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsNWidgets(3));
    // A capsule for the keys, the call key tinted, a 10 pt track.
    expect(created.map((p) => p['radius']), [-1.0, -1.0, 10.0]);
    expect(created[0]['tint'], isNull);
    expect(created[1]['tint'], Nova.voice.toARGB32());

    await tester.tap(find.byTooltip('Menu'));
    expect(pressed, 1);
    await tester.tap(find.text('two'));
    await tester.pumpAndSettle();
    expect(section, _Section.two);
  });

  testWidgets('segments in content keep their opaque track', (tester) async {
    debugNovaGlass = true;
    await tester.pumpWidget(
      page(
        SizedBox(
          width: 200,
          child: NovaPillSegments(
            index: 0,
            labels: const ['a', 'b'],
            onChanged: (_) {},
          ),
        ),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsNothing);
  });

  testWidgets('works key and ideas pill float on glass and still answer', (
    tester,
  ) async {
    debugNovaGlass = true;
    var works = 0, ideas = 0;
    await tester.pumpWidget(
      page(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            WorksKey(onPressed: () => works++),
            IdeasPill(count: 2, onPressed: () => ideas++),
          ],
        ),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsNWidgets(2));
    expect(created.map((p) => p['radius']), [-1.0, -1.0]);
    await tester.tap(find.byKey(const ValueKey('tasks.works')));
    await tester.tap(find.byKey(const ValueKey('goals.ideas')));
    expect((works, ideas), (1, 1));
  });

  testWidgets('elsewhere the header key keeps its opaque circle', (
    tester,
  ) async {
    debugNovaGlass = false;
    await tester.pumpWidget(
      page(
        HeaderKey(icon: LucideIcons.menu, tooltip: 'Menu', onPressed: () {}),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsNothing);
    expect(created, isEmpty);
  });

  testWidgets(
    'a change before the native view exists reaches it once it does',
    (tester) async {
      debugNovaGlass = true;
      final updates = <Map<Object?, Object?>>[];
      // The engine is still making the view until this completes.
      final made = Completer<void>();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      // Answer the view's own channel, whatever id the engine gives it.
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final args = call.arguments as Map<Object?, Object?>;
          created.add(
            const StandardMessageCodec().decodeMessage(
                  ByteData.sublistView(args['params']! as Uint8List),
                )
                as Map<Object?, Object?>,
          );
          final channel = MethodChannel('nova/glass/${args['id']}');
          messenger.setMockMethodCallHandler(channel, (update) async {
            if (update.method == 'update') {
              updates.add(update.arguments as Map<Object?, Object?>);
            }
            return null;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          await made.future;
        }
        return null;
      });
      Widget bar(int selected) => page(
        SizedBox(
          width: 300,
          height: 60,
          child: NovaGlass(
            fallback: const BoxDecoration(),
            keys: 5,
            selected: selected,
            child: const SizedBox.expand(),
          ),
        ),
      );
      // Created with the first key; the second is chosen in the same frame
      // the view is still being made.
      await tester.pumpWidget(bar(0));
      await tester.pumpWidget(bar(1));
      expect(updates, isEmpty);
      made.complete();
      await tester.pumpAndSettle();
      expect(created.single['selected'], 0);
      expect(updates.last['selected'], 1);
    },
  );

  testWidgets('the glass moves on the same spring as Flutter', (tester) async {
    debugNovaGlass = true;
    await tester.pumpWidget(
      page(const NovaGlass(fallback: BoxDecoration(), child: Text('hello'))),
    );
    final spring = springForUIKit(NovaMotion.glass);
    expect(created.single['spring'], [spring.response, spring.bounce]);
    // stiffness 300, ratio .72: a period of about .36 s, bounce .28.
    expect(spring.response, closeTo(.363, .001));
    expect(spring.bounce, closeTo(.28, .001));
  });

  testWidgets('a glass key swells while pressed and springs back', (
    tester,
  ) async {
    debugNovaGlass = true;
    var pressed = 0;
    await tester.pumpWidget(
      page(
        HeaderKey(
          icon: LucideIcons.menu,
          tooltip: 'Menu',
          onPressed: () => pressed++,
        ),
      ),
    );
    double scale() => tester
        .widget<Transform>(
          find
              .descendant(
                of: find.byType(NovaPressScale),
                matching: find.byType(Transform),
              )
              .first,
        )
        .transform
        .getMaxScaleOnAxis();
    expect(scale(), 1);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HeaderKey)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(scale(), closeTo(1.1, .001));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(scale(), closeTo(1, .001));
    expect(pressed, 1);
  });

  testWidgets('under Reduce Motion a glass key stays still', (tester) async {
    debugNovaGlass = true;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: page(
          HeaderKey(icon: LucideIcons.menu, tooltip: 'Menu', onPressed: () {}),
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HeaderKey)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final transform = tester.widget<Transform>(
      find
          .descendant(
            of: find.byType(NovaPressScale),
            matching: find.byType(Transform),
          )
          .first,
    );
    expect(transform.transform.getMaxScaleOnAxis(), 1);
    await gesture.up();
  });

  testWidgets('the send key is NearSide-blue glass that buds out of the pill', (
    tester,
  ) async {
    debugNovaGlass = true;
    var sent = 0;
    Widget key(bool visible) => page(
      ComposerSendKey(
        visible: visible,
        child: ComposerSendGlass(
          child: IconButton.filled(
            tooltip: 'Send',
            onPressed: () => sent++,
            icon: const Icon(LucideIcons.arrowUp),
          ),
        ),
      ),
    );
    await tester.pumpWidget(key(false));
    expect(find.byTooltip('Send'), findsNothing);
    await tester.pumpWidget(key(true));
    await tester.pump(const Duration(milliseconds: 40));
    // On its way: smaller than at rest, already tappable.
    final growing = tester
        .widget<ScaleTransition>(
          find
              .ancestor(
                of: find.byTooltip('Send'),
                matching: find.byType(ScaleTransition),
              )
              .first,
        )
        .scale
        .value;
    expect(growing, lessThan(1));
    await tester.pumpAndSettle();
    expect(created.last['tint'], Nova.accent.toARGB32());
    await tester.tap(find.byTooltip('Send'));
    expect(sent, 1);
  });

  testWidgets('elsewhere the send key keeps its solid fill', (tester) async {
    debugNovaGlass = false;
    await tester.pumpWidget(
      page(
        ComposerSendGlass(
          child: IconButton.filled(
            tooltip: 'Send',
            onPressed: () {},
            icon: const Icon(LucideIcons.arrowUp),
          ),
        ),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsNothing);
    expect(created, isEmpty);
  });

  test('a spring curve starts at rest and settles at one', () {
    final curve = NovaSpringCurve(NovaMotion.release);
    expect(curve.transform(0), 0);
    expect(curve.transform(1), closeTo(1, .003));
    expect(curve.transform(.5), greaterThan(.9));
    expect(
      springDuration(NovaMotion.release).inMilliseconds,
      inInclusiveRange(300, 450),
    );
  });

  testWidgets('folded, the pet sits in a glass pill', (tester) async {
    debugNovaGlass = true;
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    final folded = ValueNotifier(true);
    addTearDown(folded.dispose);
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          appBar: NovaHomeHeader(
            avatar: avatar,
            collapsed: folded,
            onAvatar: () => tapped++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pill = find.byKey(const ValueKey('home.pill'));
    expect(
      find.descendant(of: pill, matching: find.byType(NovaGlassSurface)),
      findsOneWidget,
    );
    await tester.tap(pill);
    expect(tapped, 1);
  });

  testWidgets('a notice floats on glass with a monochrome action', (
    tester,
  ) async {
    debugNovaGlass = true;
    var acted = 0;
    await tester.pumpWidget(
      page(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => NovaFloatingNotice.show(
              context,
              title: 'Forgot it',
              actionLabel: 'Undo',
              onAction: () => acted++,
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(NovaFloatingNotice.key),
        matching: find.byType(NovaGlassSurface),
      ),
      findsOneWidget,
    );
    expect(tester.widget<Text>(find.text('Undo')).style!.color, Nova.text);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(acted, 1);
  });

  testWidgets('a short sheet floats on glass; a tall one turns opaque', (
    tester,
  ) async {
    debugNovaGlass = true;
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> open(double height) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        page(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showNovaSheet<void>(
                context,
                isScrollControlled: true,
                builder: (_) => SizedBox(height: height),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    double opacity() => tester
        .widget<AnimatedOpacity>(
          find.descendant(
            of: find.byType(NovaGlassSheet),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;

    await open(200);
    expect(find.byType(NovaGlassSheet), findsOneWidget);
    expect(opacity(), 0);
    // Inset from the screen's edges, like the system's floating sheets.
    expect(tester.getTopLeft(find.byType(NovaGlassSurface)).dx, 8);

    await open(700);
    expect(opacity(), 1);
    expect(tester.getTopLeft(find.byType(NovaGlassSurface)).dx, 0);
  });

  testWidgets('a sheet with a colour of its own keeps it', (tester) async {
    debugNovaGlass = true;
    await tester.pumpWidget(
      page(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showNovaSheet<void>(
              context,
              backgroundColor: const Color(0xFF0F151D),
              builder: (_) => const SizedBox(height: 120),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(NovaGlassSheet), findsNothing);
  });

  testWidgets('a pushed page bar is glass keys and a bare title', (
    tester,
  ) async {
    debugNovaGlass = true;
    var searched = 0;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: novaTheme(),
        home: const Scaffold(),
      ),
    );
    // The back key shows only where the route can pop, so push the page.
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: NovaNavBar(
            title: 'Works',
            trailing: HeaderKey(
              icon: LucideIcons.search,
              tooltip: 'Search',
              onPressed: () => searched++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NovaGlassSurface), findsNWidgets(2));
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(
      find.ancestor(of: find.text('Works'), matching: find.byType(NovaGlass)),
      findsNothing,
    );
    await tester.tap(find.byTooltip('Search'));
    expect(searched, 1);
  });

  testWidgets('the FAB is the one tinted glass and is faint when unusable', (
    tester,
  ) async {
    debugNovaGlass = true;
    var made = 0;
    await tester.pumpWidget(
      page(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlassFab(
              tooltip: 'New goal',
              icon: LucideIcons.plus,
              onPressed: () => made++,
            ),
            const GlassFab(
              tooltip: 'Not yet',
              icon: LucideIcons.plus,
              onPressed: null,
            ),
          ],
        ),
      ),
    );
    expect(created[0]['tint'], Nova.accent.toARGB32());
    expect(created[1]['tint'], Nova.accent.withValues(alpha: .25).toARGB32());
    expect(tester.getSize(find.byType(GlassFab).first), const Size(56, 56));
    await tester.tap(find.byTooltip('New goal'));
    expect(made, 1);
  });

  testWidgets('in RTL the droplet goes under the mirrored slot', (
    tester,
  ) async {
    debugNovaGlass = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            bottomNavigationBar: BottomAppBarTabs(
              tab: HomeTab.timeline,
              language: 'en',
              onTap: (_) {},
            ),
          ),
        ),
      ),
    );
    final bar = created.singleWhere((p) => p['count'] == 5);
    expect(bar['selected'], HomeTab.values.length - 1);
  });

  testWidgets('a glass sheet grabber dismisses for VoiceOver', (tester) async {
    debugNovaGlass = true;
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      page(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showNovaSheet<void>(
              context,
              showDragHandle: true,
              builder: (_) => const SizedBox(height: 120),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(NovaGlassSheet), findsOneWidget);
    final label = MaterialLocalizations.of(
      tester.element(find.byType(NovaGlassSheet)),
    ).modalBarrierDismissLabel;
    tester.semantics.tap(find.semantics.byLabel(label));
    await tester.pumpAndSettle();
    expect(find.byType(NovaGlassSheet), findsNothing);
    handle.dispose();
  });

  testWidgets('the works glyph keeps its 22 pt size', (tester) async {
    for (final glass in [true, false]) {
      debugNovaGlass = glass;
      await tester.pumpWidget(page(WorksKey(onPressed: () {})));
      expect(
        tester.getSize(
          find
              .descendant(
                of: find.byType(WorksKey),
                matching: find.byType(CustomPaint),
              )
              .last,
        ),
        const Size(22, 22),
      );
    }
  });
}
