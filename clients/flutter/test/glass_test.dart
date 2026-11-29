import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/ui/glass.dart';
import 'package:nova_mobile/ui/home_header.dart';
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

  testWidgets('bubbles are real glass with their tail corner on iOS 26', (
    tester,
  ) async {
    debugNovaGlass = true;
    await tester.pumpWidget(
      page(
        NovaBubble(
          color: Nova.wash,
          tint: novaUserGlass,
          borderRadius: novaUserBubbleRadius,
          child: const Text('hello'),
        ),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsOneWidget);
    expect(created.single['corners'], [
      NovaRadius.bubble,
      NovaRadius.bubble,
      NovaRadius.bubble,
      6.0,
    ]);
    expect(created.single['tint'], novaUserGlass.toARGB32());
    expect(find.text('hello'), findsOneWidget);
  });

  testWidgets('elsewhere a bubble is the flat fill', (tester) async {
    debugNovaGlass = false;
    await tester.pumpWidget(
      page(
        NovaBubble(
          color: Nova.wash,
          borderRadius: novaUserBubbleRadius,
          child: const Text('hello'),
        ),
      ),
    );
    expect(find.byType(NovaGlassSurface), findsNothing);
    final box = tester.widget<DecoratedBox>(
      find
          .ancestor(of: find.text('hello'), matching: find.byType(DecoratedBox))
          .first,
    );
    expect((box.decoration as BoxDecoration).color, Nova.wash);
  });
}
