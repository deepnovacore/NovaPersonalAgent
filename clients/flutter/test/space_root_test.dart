import 'package:flutter/cupertino.dart';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nova_mobile/space/native_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/space/space_leave.dart';
import 'package:nova_mobile/space/space_root.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'support/memory_space_persistence.dart';
import 'experience_test.dart' show fixture;
import 'package:nova_mobile/experience/persona.dart';
import 'package:nova_mobile/persona/persona.dart' show PersonaStore;

class SlowCatalog extends SpaceCatalog {
  SlowCatalog() : super(persistence: MemorySpacePersistence());
  final release = Completer<void>();
  int adds = 0;
  @override
  Future<void> add(SpaceRecord space) async {
    adds++;
    await release.future;
    await super.add(space);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'language': 'zh',
      'nova.get_started_done': true,
    });
    SpaceNativeScope.resetForTesting();
    FlutterSecureStorage.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SpaceNativeScope.channel, (_) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => Directory.systemTemp.path,
        );
  });
  tearDown(() => SpaceStorage.active = null);
  testWidgets('Space deletion takes effect with undo and survives reopening', (
    tester,
  ) async {
    final disk = MemorySpacePersistence();
    final catalog = SpaceCatalog(persistence: disk);
    const space = SpaceRecord(
      id: 'delete-me',
      name: '测试空间',
      mode: SpaceMode.standalone,
    );
    await catalog.open();
    await catalog.add(space);
    await catalog.select(null);
    // Shared with another device; the hub cannot be reached at first.
    final previousCount = spaceDeviceCount, previousLeave = leaveDeletedSpace;
    addTearDown(() {
      spaceDeviceCount = previousCount;
      leaveDeletedSpace = previousLeave;
    });
    spaceDeviceCount = (_) async => 2;
    final leaves = <String>[];
    var online = false;
    leaveDeletedSpace = (space) async {
      leaves.add(space.id);
      return online;
    };
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          standalonePageBuilder: (_, _) => const SizedBox(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> delete() async {
      await tester.tap(find.byTooltip('管理空间'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除空间'));
      await tester.pumpAndSettle();
    }

    // Gone at once; undo inside the window brings it back untouched.
    await delete();
    expect(find.text(space.name), findsNothing);
    expect(find.textContaining('这部手机已离开'), findsOneWidget);
    await tester.tap(find.byKey(NovaFloatingNotice.actionKey));
    await tester.pumpAndSettle();
    expect(find.text(space.name), findsOneWidget);
    // Undone inside the window: nobody was told anything.
    expect(leaves, isEmpty);

    await delete();
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(find.text(space.name), findsNothing);
    expect(find.text('新建空间'), findsOneWidget);
    // Past the window this phone leaves the member chain; offline, it stays
    // queued.
    expect(leaves, [space.id]);
    await tester.pumpWidget(const SizedBox());
    catalog.dispose();

    final reopened = SpaceCatalog(persistence: disk);
    await reopened.open();
    expect(reopened.spaces, isEmpty);
    expect(reopened.retired.single.id, space.id);

    // The next start sends it again.
    online = true;
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: reopened,
          standalonePageBuilder: (_, _) => const SizedBox(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(leaves, [space.id, space.id]);
    await tester.pumpWidget(const SizedBox());
    reopened.dispose();
  });

  testWidgets('Space chooser and creation use the selected language only', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'language': 'en',
      'nova.get_started_done': true,
    });
    final catalog = SpaceCatalog(persistence: MemorySpacePersistence());
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          standalonePageBuilder: (_, _) => const Text('Local runtime'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('New Space'), findsOneWidget);
    expect(find.text('新建空间'), findsNothing);
    await tester.tap(find.text('New Space'));
    await tester.pumpAndSettle();
    // A new Space on this phone starts by meeting its assistant.
    expect(find.text('NearSide'), findsWidgets);
    expect(find.text('Start'), findsOneWidget);
    expect(find.text('Scan to join'), findsOneWidget);
    // No Spaces yet: nothing to warn about carrying over.
    expect(find.textContaining('A new Space starts'), findsNothing);
    expect(find.text('新建空间不会带入旧空间的数据。'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final failure in [
    'malformed manifest',
    'missing asset',
    'hash mismatch',
  ]) {
    for (final selectedExperience in [false, true]) {
      testWidgets(
        '$failure only disables experience, selected experience: $selectedExperience',
        (tester) async {
          final bundle = fixture();
          await ExperiencePersona.loadManifest(bundle: bundle);
          if (failure == 'malformed manifest') {
            bundle.files['assets/experience/manifest.json'] =
                Uint8List.fromList(utf8.encode('{broken'));
          } else if (failure == 'missing asset') {
            bundle.files.remove('assets/experience/sample.png');
          } else {
            bundle.files['assets/experience/sample.png'] = Uint8List.fromList([
              9,
            ]);
          }
          rootBundle.clear();
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMessageHandler('flutter/assets', (message) async {
            final key = utf8.decode(message!.buffer.asUint8List());
            final bytes = bundle.files[key];
            return bytes == null ? null : ByteData.sublistView(bytes);
          });
          addTearDown(() {
            messenger.setMockMessageHandler('flutter/assets', null);
            rootBundle.clear();
            ExperiencePersona.choices = const [];
          });
          const normal = SpaceRecord(
            id: 'normal',
            name: 'My Space',
            mode: SpaceMode.standalone,
          );
          final experience = SpaceRecord(
            id: 'sample-space',
            name: 'Sample Space',
            mode: SpaceMode.standalone,
            personaId: 'sample',
            experienceSeededAt: DateTime.utc(2026),
          );
          final disk = MemorySpacePersistence()
            ..value = jsonEncode({
              'selected': selectedExperience ? experience.id : normal.id,
              'spaces': [normal.toJson(), experience.toJson()],
            });
          final catalog = SpaceCatalog(persistence: disk);
          var experienceStarts = 0;
          await tester.pumpWidget(
            MaterialApp(
              home: SpaceRoot(
                catalog: catalog,
                standalonePageBuilder: (space, _) {
                  if (space.personaId != null) experienceStarts++;
                  return Text('Opened ${space.id}');
                },
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (!selectedExperience) {
            expect(find.text('Opened normal'), findsOneWidget);
            expect(catalog.selectedId, normal.id);
            await catalog.select(null);
            await tester.pumpAndSettle();
          }
          expect(experienceStarts, 0);
          expect(ExperiencePersona.choices, isEmpty);
          // Samples are reached from 「NearSide 的样子」, never from here.
          expect(find.textContaining('体验空间'), findsNothing);
          expect(find.text('My Space'), findsOneWidget);
          expect(catalog.spaces, hasLength(2));
          await tester.pumpWidget(const SizedBox.shrink());
          catalog.dispose();
        },
      );
    }
  }
  testWidgets('Leaving a Space asks only while something would be cut short', (
    tester,
  ) async {
    final space = SpaceRecord(
      id: 'busy',
      name: 'Mine',
      mode: SpaceMode.standalone,
    );
    final catalog = SpaceCatalog(
      persistence: MemorySpacePersistence()
        ..value = jsonEncode({
          'selected': space.id,
          'spaces': [space.toJson()],
        }),
    );
    String? loss;
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          standalonePageBuilder: (_, onSwitch) => Builder(
            builder: (context) => TextButton(
              onPressed: () {
                SpaceLeaveScope.read(context)!.add(() => loss);
                onSwitch();
              },
              child: const Text('switch'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    loss = 'the call ends';
    await tester.tap(find.text('switch'));
    await tester.pumpAndSettle();
    expect(find.text('the call ends'), findsOneWidget);
    // The sheet's cancel stays; its one action leaves.
    await tester.tap(find.byType(CupertinoActionSheetAction).last);
    await tester.pumpAndSettle();
    expect(catalog.selectedId, space.id);
    await tester.tap(find.text('switch'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CupertinoActionSheetAction).first);
    await tester.pumpAndSettle();
    expect(catalog.selectedId, isNull);
    loss = null;
    await catalog.select(space.id);
    await tester.pumpAndSettle();
    await tester.tap(find.text('switch'));
    await tester.pumpAndSettle();
    expect(catalog.selectedId, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    catalog.dispose();
  });
  testWidgets('the chooser shows how many devices share a synced Space', (
    tester,
  ) async {
    final synced = SpaceRecord(
      id: 'home',
      name: 'Home',
      mode: SpaceMode.standalone,
    );
    final local = SpaceRecord(
      id: 'work',
      name: 'Work',
      mode: SpaceMode.standalone,
    );
    final previous = spaceDeviceCount;
    spaceDeviceCount = (id) async => id == synced.id ? 3 : null;
    addTearDown(() => spaceDeviceCount = previous);
    final catalog = SpaceCatalog(
      persistence: MemorySpacePersistence()
        ..value = jsonEncode({
          'spaces': [synced.toJson(), local.toJson()],
        }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          standalonePageBuilder: (_, _) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('3 台设备'), findsOneWidget);
    expect(find.textContaining('台设备'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    catalog.dispose();
  });
  testWidgets('the Space chooser reached by switching offers the way back', (
    tester,
  ) async {
    final space = SpaceRecord(
      id: 'mine',
      name: 'Mine',
      mode: SpaceMode.standalone,
    );
    final catalog = SpaceCatalog(
      persistence: MemorySpacePersistence()
        ..value = jsonEncode({
          'selected': space.id,
          'spaces': [space.toJson()],
        }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          standalonePageBuilder: (_, onSwitch) =>
              TextButton(onPressed: onSwitch, child: const Text('switch')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    const back = ValueKey('space.chooser.back');
    await tester.tap(find.text('switch'));
    await tester.pumpAndSettle();
    expect(catalog.selectedId, isNull);
    expect(find.byKey(back), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);
    await tester.tap(find.byKey(back));
    await tester.pumpAndSettle();
    expect(catalog.selectedId, space.id);
    expect(find.text('switch'), findsOneWidget);
    // The system back gesture does the same.
    await tester.tap(find.text('switch'));
    await tester.pumpAndSettle();
    expect(find.byKey(back), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(catalog.selectedId, space.id);
    await tester.pumpWidget(const SizedBox.shrink());
    catalog.dispose();
  });
  testWidgets('no back button on first launch or once the Space is gone', (
    tester,
  ) async {
    final space = SpaceRecord(
      id: 'mine',
      name: 'Mine',
      mode: SpaceMode.standalone,
    );
    final catalog = SpaceCatalog(
      persistence: MemorySpacePersistence()
        ..value = jsonEncode({
          'selected': space.id,
          'spaces': [space.toJson()],
        }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          standalonePageBuilder: (_, onSwitch) =>
              TextButton(onPressed: onSwitch, child: const Text('switch')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('switch'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('space.chooser.back')), findsOneWidget);
    await catalog.removeSpace(space.id);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('space.chooser.back')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    catalog.dispose();

    final fresh = SpaceCatalog(persistence: MemorySpacePersistence());
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: fresh,
          standalonePageBuilder: (_, _) => const SizedBox(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('space.chooser.back')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    fresh.dispose();
  });
  testWidgets(
    'Create Space page paints an opaque background over the transparent theme',
    (tester) async {
      // The app theme leaves scaffolds transparent; a pushed page without its
      // own background lets the Space list show through the iOS slide.
      final catalog = SlowCatalog();
      await tester.pumpWidget(
        MaterialApp(
          theme: novaTheme(),
          home: SpaceRoot(
            catalog: catalog,
            standalonePageBuilder: (_, _) => const Text('Local'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建空间'));
      await tester.pumpAndSettle();
      // NovaPage paints its ground around a transparent scaffold.
      final ground = tester
          .widgetList<DecoratedBox>(
            find.ancestor(
              of: find.text('开始'),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((box) => box.decoration)
          .whereType<BoxDecoration>()
          .lastWhere((d) => d.gradient != null || d.color != null);
      final colors = ground.gradient?.colors ?? [ground.color!];
      expect(colors.every((c) => c.a == 1), isTrue);
    },
  );
  testWidgets('a new Space takes the assistant met on its page', (
    tester,
  ) async {
    // Made in the real zone, so its write queue runs inside runAsync below.
    final persona = (await tester.runAsync(() async => PersonaStore()))!;
    PersonaStore.debugShared = persona;
    addTearDown(() => PersonaStore.debugShared = null);
    final catalog = SpaceCatalog(persistence: MemorySpacePersistence());
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          standalonePageBuilder: (_, _) => const Text('Local'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建空间'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('getstarted.preset.pip')));
    await tester.pumpAndSettle();
    expect(find.text('啾！有事直接说'), findsOneWidget);
    // The assistant is shared, and the page says so once it is changed.
    expect(find.text('换了助手，所有空间都会跟着换'), findsOneWidget);
    await tester.runAsync(() async {
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '开始'))
          .onPressed!();
      for (var i = 0; i < 500 && persona.persona.preset != 'pip'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    // The Space that opens next may still be loading; only the writes matter.
    await tester.pump(const Duration(milliseconds: 500));
    expect(catalog.spaces.single.name, '我的空间');
    expect(persona.persona.preset, 'pip');
    expect(persona.persona.name, '啾啾');
  });
  testWidgets(
    'Space creation ignores a second tap while persistence is pending',
    (tester) async {
      final catalog = SlowCatalog();
      await tester.pumpWidget(
        MaterialApp(
          home: SpaceRoot(
            catalog: catalog,
            standalonePageBuilder: (_, _) => const Text('Local'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建空间'));
      await tester.pumpAndSettle();
      // No name sheet: the assistant page makes the Space directly.
      final submit = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '开始'))
          .onPressed!;
      submit();
      submit();
      await tester.pump();
      await tester.pump();
      expect(catalog.adds, 1);
      catalog.release.complete();
      await tester.pumpAndSettle();
      expect(catalog.spaces, hasLength(1));
    },
  );
  test(
    'opening a catalog twice never duplicates its persisted Spaces',
    () async {
      const record = SpaceRecord(
        id: 'client',
        name: 'Remote',
        mode: SpaceMode.client,
      );
      final disk = MemorySpacePersistence()
        ..value = jsonEncode({
          'selected': record.id,
          'spaces': [record.toJson()],
        });
      final catalog = SpaceCatalog(persistence: disk);
      await Future.wait([catalog.open(), catalog.open()]);
      await catalog.open();
      expect(catalog.spaces.map((space) => space.id), ['client']);
    },
  );
  testWidgets(
    'unconfigured install asks user to choose a Space before starting runtime',
    (tester) async {
      var starts = 0;
      final catalog = SpaceCatalog(persistence: MemorySpacePersistence());
      await tester.pumpWidget(
        MaterialApp(
          home: SpaceRoot(
            catalog: catalog,
            standalonePageBuilder: (_, _) {
              starts++;
              return const Text('Local runtime');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(starts, 0);
      expect(find.text('新建空间'), findsOneWidget);
    },
  );
  testWidgets(
    'a Space stored in the retired client mode shows the upgrade guide',
    (tester) async {
      var starts = 0;
      final catalog = _clientCatalog();
      await tester.pumpWidget(
        MaterialApp(
          home: SpaceRoot(
            catalog: catalog,
            standalonePageBuilder: (_, _) {
              starts++;
              return const Text('Local runtime');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(starts, 0);
      expect(find.text('现在手机不用依赖电脑了'), findsOneWidget);
      expect(SpaceStorage.allowsLocalRuntime, false);
    },
  );
  testWidgets('the guide’s scan joins a new Space and drops the old one', (
    tester,
  ) async {
    final catalog = _clientCatalog();
    final joins = <String>[];
    var joined = false;
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          joinSpace:
              (
                context, {
                required language,
                required localSpace,
                required directory,
              }) async {
                joins.add(localSpace);
                return joined ? Object() : null;
              },
          standalonePageBuilder: (_, _) => const Text('Local runtime'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Cancelled: nothing changes.
    await tester.tap(find.byKey(const ValueKey('space.upgrade.scan')));
    await _settle(tester);
    expect(joins, hasLength(1));
    expect(catalog.spaces.single.id, 'client');
    joined = true;
    await tester.tap(find.byKey(const ValueKey('space.upgrade.scan')));
    await _settle(tester);
    expect(joins, hasLength(2));
    expect(catalog.spaces.single.id, joins.last);
    expect(catalog.spaces.single.mode, SpaceMode.standalone);
    expect(catalog.selectedId, joins.last);
  });
  testWidgets('the guide’s second choice makes a standalone Space instead', (
    tester,
  ) async {
    final catalog = _clientCatalog();
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          standalonePageBuilder: (_, _) => const Text('Local runtime'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('space.upgrade.standalone')));
    await _settle(tester);
    expect(catalog.spaces.single.mode, SpaceMode.standalone);
    expect(catalog.selectedId, catalog.spaces.single.id);
    expect(find.text('Local runtime'), findsOneWidget);
  });
  testWidgets('New Space offers scan to join next to Start', (tester) async {
    final catalog = SpaceCatalog(persistence: MemorySpacePersistence());
    String? joinedInto;
    await tester.pumpWidget(
      MaterialApp(
        home: SpaceRoot(
          catalog: catalog,
          joinSpace:
              (
                context, {
                required language,
                required localSpace,
                required directory,
              }) async {
                joinedInto = localSpace;
                return Object();
              },
          standalonePageBuilder: (_, _) => const Text('Local runtime'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建空间'));
    await tester.pumpAndSettle();
    expect(find.text('开始'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('getstarted.join')));
    await _settle(tester);
    expect(catalog.spaces.single.id, joinedInto);
    expect(catalog.spaces.single.mode, SpaceMode.standalone);
  });
  test(
    'catalog preserves immutable modes and scoped keys across async switch',
    () async {
      final disk = MemorySpacePersistence();
      final catalog = SpaceCatalog(persistence: disk);
      await catalog.open();
      const one = SpaceRecord(id: 'one', name: 'A', mode: SpaceMode.standalone);
      const two = SpaceRecord(id: 'two', name: 'B', mode: SpaceMode.client);
      await catalog.add(one);
      final scoped = SpaceStorage.runScoped(one, () async {
        await Future<void>.delayed(Duration.zero);
        return SpaceStorage.secureKey('key');
      });
      await catalog.add(two);
      expect(await scoped, 'key.space.one');
      expect(SpaceStorage.secureKey('key'), 'key.space.two');
      final restored = SpaceCatalog(persistence: disk);
      await restored.open();
      expect(restored.spaces.map((s) => s.mode), [
        SpaceMode.standalone,
        SpaceMode.client,
      ]);
      expect(restored.selected!.id, 'two');
    },
  );
}

SpaceCatalog _clientCatalog() {
  const record = SpaceRecord(
    id: 'client',
    name: 'Remote',
    mode: SpaceMode.client,
    remoteSpace: 'remote',
  );
  return SpaceCatalog(
    persistence: MemorySpacePersistence()
      ..value = jsonEncode({
        'selected': record.id,
        'spaces': [record.toJson()],
      }),
  );
}

/// Lets real file IO and fake-async platform calls interleave until the
/// flow under test is done.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}
