import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/glass.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'package:nova_mobile/ui/motion.dart';
import 'package:nova_mobile/ui/nova_drawer.dart';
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
              NovaSegments<_Section>(
                values: _Section.values,
                selected: section,
                label: (value) => value.name,
                onSelect: (value) => setState(() => section = value),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsNWidgets(3));
    // A capsule for the keys, the call key tinted, a 9 pt track.
    expect(created.map((p) => p['radius']), [-1.0, -1.0, 9.0]);
    expect(created[0]['tint'], isNull);
    expect(created[1]['tint'], Nova.voice.toARGB32());

    await tester.tap(find.byTooltip('Menu'));
    expect(pressed, 1);
    await tester.tap(find.text('two'));
    await tester.pumpAndSettle();
    expect(section, _Section.two);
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

  testWidgets('the drawer floats on glass and its rows still answer', (
    tester,
  ) async {
    debugNovaGlass = true;
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final avatar = PetAvatarStore();
    addTearDown(avatar.dispose);
    final scaffold = GlobalKey<ScaffoldState>();
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          key: scaffold,
          drawer: NovaDrawer(
            avatar: avatar,
            title: 'NovaCore',
            items: [
              NovaDrawerItem(
                id: 'new_task',
                icon: LucideIcons.squarePen,
                label: '新任务',
                onTap: () => opened++,
              ),
            ],
            onSettings: () {},
          ),
          body: const SizedBox.expand(),
        ),
      ),
    );
    scaffold.currentState!.openDrawer();
    await tester.pumpAndSettle();
    expect(find.byType(NovaGlassSurface), findsOneWidget);
    expect(created.single['radius'], 32.0);
    // Inset from the screen's edge, like the system's floating sidebars.
    expect(tester.getTopLeft(find.byType(NovaGlassSurface)).dx, greaterThan(0));
    await tester.tap(find.text('新任务'));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  testWidgets('per-corner radii reach the native glass', (tester) async {
    debugNovaGlass = true;
    await tester.pumpWidget(
      page(
        const NovaGlass(
          fallback: BoxDecoration(),
          corners: BorderRadius.only(
            topLeft: Radius.circular(24),
            topRight: Radius.circular(24),
          ),
          child: Text('hello'),
        ),
      ),
    );
    expect(created.single['corners'], [24.0, 24.0, 0.0, 0.0]);
    expect(find.text('hello'), findsOneWidget);
  });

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

  testWidgets('the send key is Nova-blue glass that buds out of the pill', (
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
}
