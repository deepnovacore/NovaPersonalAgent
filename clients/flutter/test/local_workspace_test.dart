import 'support/mobile_navigation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/fake_audio.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

Future<void> mount(WidgetTester tester, LocalLife repo) async {
  FlutterSecureStorage.setMockInitialValues({});
  SharedPreferences.setMockInitialValues({});
  final audioConfig = (
    audio: FakeAudio(),
    requestMicrophone: () async => false,
  );

  await tester.pumpWidget(
    NovaApp(
      audio: audioConfig.audio,
      requestMicrophone: audioConfig.requestMicrophone,

      preferences: Preferences(await SharedPreferences.getInstance()),
      lifeHost: LifeHost(repository: repo),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

/// The shell keeps a progress animation running; pump past a transition.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  testWidgets('profile reads phone data without a computer', (tester) async {
    final repo = LocalLife(MemoryLifePersistence());
    await repo.open();
    await repo.mutate({
      'op': 'profile',
      'about': 'A phone-owned profile',
      'expected_version': 0,
    });
    await mount(tester, repo);
    await tester.tap(find.text('Me'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('knowledge-card')));
    await tester.pumpAndSettle();
    expect(find.text('A phone-owned profile'), findsOneWidget);
    expect(find.textContaining('Reconnect to make changes'), findsNothing);
    // The profile is generated only; there is no manual edit entry.
    expect(find.text('Edit'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'local workspace shows editable todos without connecting a host',
    (tester) async {
      final repo = LocalLife(MemoryLifePersistence());
      await repo.open();
      await repo.mutate({
        'op': 'create',
        'kind': 'todo',
        'title': 'Read locally',
      });
      await mount(tester, repo);
      await tester.tap(homeTab('Days'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Read locally').hitTestable(), findsOneWidget);
      expect(find.byTooltip('本机空间'), findsNothing);
      expect(find.textContaining('1 项待同步'), findsNothing);
      await openLibrary(tester, 'Goals');
      expect(find.text('No goals yet'), findsOneWidget);
    },
  );
  testWidgets(
    'tabs and settings retain one local store across foreground changes',
    (tester) async {
      final repo = LocalLife(MemoryLifePersistence());
      await repo.open();
      for (final kind in ['todo', 'idea', 'goal']) {
        await repo.mutate({
          'op': 'create',
          'kind': kind,
          'title': 'Local $kind',
        });
      }
      await mount(tester, repo);
      final host = tester.widget<NovaApp>(find.byType(NovaApp)).lifeHost!;
      final store = host.store;
      await tester.tap(homeTab('Days'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Local todo').hitTestable(), findsOneWidget);
      expect(identical(host.store, store), isTrue);
      await openLibrary(tester, 'Goals');
      expect(find.text('Local goal').hitTestable(), findsOneWidget);
      expect(identical(host.store, store), isTrue);
      await tester.tap(find.byKey(const ValueKey('goals.ideas')));
      await settle(tester);
      expect(find.text('Local idea').hitTestable(), findsOneWidget);
      expect(identical(host.store, store), isTrue);
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);
      await openSettingsItem(tester, 'Devices');
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(identical(host.store, store), isTrue);
      expect(host.snapshot()['todos'], hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('the ideas pill is always there and counts ideas; one tap '
      'makes a goal', (tester) async {
    final repo = LocalLife(MemoryLifePersistence());
    await repo.open();
    await mount(tester, repo);
    await openLibrary(tester, 'Goals');
    expect(find.byKey(const ValueKey('goals.ideas')), findsOneWidget);
    expect(find.bySemanticsLabel('Ideas'), findsOneWidget);

    await repo.mutate({
      'op': 'create',
      'kind': 'idea',
      'title': 'Learn pottery',
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('goals.ideas')), findsOneWidget);
    expect(find.bySemanticsLabel('1 ideas'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('goals.ideas')));
    await settle(tester);
    expect(find.text('Learn pottery'), findsOneWidget);
    await tester.tap(find.byTooltip('Make it a goal'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final goals = repo.life['goals'] as List;
    expect(goals, hasLength(1));
    final idea = (repo.life['ideas'] as List).single as Map;
    expect((goals.single as Map)['idea_id'], idea['id']);
    expect((goals.single as Map)['title'], 'Learn pottery');
    expect(find.textContaining('Now a goal'), findsOneWidget);
    // Nothing left to decide: the sheet says so and the pill stays, uncounted.
    expect(find.text('No ideas left'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await settle(tester);
    expect(find.bySemanticsLabel('Ideas'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('undo from the ideas sheet still works after it closes, and '
      'says so when the goal changed elsewhere', (tester) async {
    final repo = LocalLife(MemoryLifePersistence());
    await repo.open();
    for (final title in ['Learn pottery', 'Run a 10k']) {
      await repo.mutate({'op': 'create', 'kind': 'idea', 'title': title});
    }
    await mount(tester, repo);
    await openLibrary(tester, 'Goals');
    Future<void> makeGoal(String title) async {
      await tester.tap(find.byKey(const ValueKey('goals.ideas')));
      await settle(tester);
      await tester.tap(
        find.descendant(
          of: find
              .ancestor(of: find.text(title), matching: find.byType(Row))
              .first,
          matching: find.byTooltip('Make it a goal'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Close the sheet; the notice stays on the root overlay.
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);
      expect(find.byTooltip('Make it a goal'), findsNothing);
    }

    await makeGoal('Learn pottery');
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      (repo.life['goals'] as List).where(
        (g) => (g as Map)['status'] != 'deleted' && g['deleted'] != true,
      ),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 7));

    await makeGoal('Run a 10k');
    final goal = (repo.life['goals'] as List).cast<Map>().firstWhere(
      (g) => g['title'] == 'Run a 10k',
    );
    await repo.mutate({
      'op': 'update',
      'kind': 'goal',
      'id': goal['id'],
      'expected_version': goal['version'],
      'title': 'Run a half marathon',
    });
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text("It changed elsewhere; couldn't undo"), findsOneWidget);
    expect(
      (repo.life['goals'] as List).cast<Map>().any(
        (g) => g['title'] == 'Run a half marathon',
      ),
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
  });
}
