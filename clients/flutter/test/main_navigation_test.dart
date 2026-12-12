import 'package:flutter/material.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'phone_voice_app_test.dart' show openChat;
import 'support/mobile_navigation.dart';

Future<void> tab(WidgetTester tester, String label) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
  await tester.tap(homeTab(label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'todo action opens one task draft and discuss preserves NearSide text',
    (tester) async {
      final repo = LocalLife(MemoryLifePersistence());
      await repo.open();
      await repo.mutate({
        'op': 'create',
        'kind': 'todo',
        'title': 'Prepare review',
        'note': 'Keep evidence',
      });
      final fixture = await openChat(
        tester,
        lifeHost: LifeHost(repository: repo),
      );
      await tab(tester, 'Days');
      await tester.tap(find.byTooltip('Work on this'));
      await tester.pumpAndSettle();
      final task = tester
          .widget<LocalChatPanel>(find.byType(LocalChatPanel))
          .conversationId;
      expect(task, isNot('chat:main'));
      expect(fixture.host.store.conversation(task)['messages'], isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        contains('Keep evidence'),
      );
      await tester.enterText(find.byType(TextField), 'My edited task draft');
      await tab(tester, 'Days');
      await tester.tap(find.text('Prepare review'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Work on this'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<LocalChatPanel>(find.byType(LocalChatPanel))
            .conversationId,
        task,
      );
      expect(find.text('My edited task draft'), findsOneWidget);
      expect(fixture.host.store.conversations, hasLength(2));
      await tab(tester, 'Days');
      await tester.tap(find.text('Prepare review'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discuss in chat'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<LocalChatPanel>(find.byType(LocalChatPanel))
            .conversationId,
        'chat:main',
      );
      final text = tester
          .widget<TextField>(find.byType(TextField))
          .controller!
          .text;
      expect(text, contains('Keep this unsent draft'));
      expect(text, contains('Prepare review'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'every tab root carries the assistant; each keeps only its own keys',
    (tester) async {
      final repo = LocalLife(MemoryLifePersistence());
      await repo.open();
      await openChat(tester, lifeHost: LifeHost(repository: repo));
      Finder key(String id) => find.byKey(ValueKey(id));
      void header({
        required bool settings,
        bool works = false,
        bool call = false,
      }) {
        expect(find.byType(AppBar), findsNothing);
        expect(find.byType(NovaHomeHeader), findsOneWidget);
        expect(key('home.avatar'), findsOneWidget);
        expect(key('home.settings'), settings ? findsOneWidget : findsNothing);
        expect(key('home.call'), call ? findsOneWidget : findsNothing);
        expect(key('tasks.works'), works ? findsOneWidget : findsNothing);
        expect(key('tasks.all'), works ? findsOneWidget : findsNothing);
        expect(key('tasks.schedules'), works ? findsOneWidget : findsNothing);
      }

      header(settings: true, call: true);
      await tab(tester, 'Tasks');
      header(settings: false, works: true);
      expect(find.text('All'), findsOneWidget);
      expect(find.text('Scheduled'), findsOneWidget);
      await tab(tester, 'Days');
      header(settings: false);
      await tab(tester, 'Goals');
      header(settings: false);
      // No sections any more: the Goals tab is its goals.
      expect(find.text('To-dos'), findsNothing);
      await tab(tester, 'Me');
      header(settings: true);
      await tab(tester, 'NearSide');
      header(settings: true, call: true);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Settings › Connectors opens the connectors page', (
    tester,
  ) async {
    await openChat(tester);
    await tab(tester, 'Me');
    await openSettings(tester);
    await tester.pumpAndSettle();
    await scrollSettingsTo(tester, 'Connectors');
    await tester.tap(find.text('Connectors'));
    await tester.pumpAndSettle();
    expect(find.text('Services'), findsOneWidget);
    expect(find.text('Feishu / Lark'), findsOneWidget);
    expect(find.text('Add an MCP server'), findsOneWidget);
    // This test host manages no OS permissions, so no system rows show.
    expect(find.text('Calendar'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'NearSide is durable home; task drafts and Me destinations stay separate',
    (tester) async {
      final fixture = await openChat(tester);
      expect(
        tester
            .widget<LocalChatPanel>(find.byType(LocalChatPanel))
            .conversationId,
        'chat:main',
      );
      expect(find.text('New chat'), findsNothing);
      await tab(tester, 'Tasks');
      await tester.tap(find.widgetWithText(FilledButton, 'New task'));
      await tester.pumpAndSettle();
      final task = tester
          .widget<LocalChatPanel>(find.byType(LocalChatPanel))
          .conversationId;
      expect(task, isNot('chat:main'));
      await tester.enterText(find.byType(TextField), 'Task draft');
      await tab(tester, 'NearSide');
      expect(find.text('Keep this unsent draft'), findsOneWidget);
      await tab(tester, 'Tasks');
      expect(find.text('Task draft'), findsOneWidget);
      await tester.tap(find.byTooltip('All tasks'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'New task'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<LocalChatPanel>(find.byType(LocalChatPanel))
            .conversationId,
        task,
      );
      expect(fixture.host.store.conversations, hasLength(2));
      await tab(tester, 'Me');
      expect(find.byKey(const ValueKey('knowledge-card')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('my-overview.news')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('News'), findsOneWidget);
      expect(find.byKey(const ValueKey('home.settings')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('empty goals offer directions that open the chat', (
    tester,
  ) async {
    final repo = LocalLife(MemoryLifePersistence());
    await repo.open();
    await openChat(tester, lifeHost: LifeHost(repository: repo));
    await tab(tester, 'Goals');
    expect(find.text('No goals yet'), findsOneWidget);
    expect(find.text('Write one myself'), findsOneWidget);
    // No ideas yet: the pill is there, uncounted.
    expect(find.byKey(const ValueKey('goals.ideas')), findsOneWidget);
    await tester.tap(find.text('Health'));
    await tester.pumpAndSettle();
    // Prefilled in the NearSide chat, not sent.
    expect(find.byType(NovaHomeHeader), findsOneWidget);
    final panel = find.byType(LocalChatPanel);
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: panel, matching: find.byType(TextField)),
          )
          .controller!
          .text,
      contains(
        'I want to set a health goal: run three times a week for the next two months. Put the runs in my calendar on Monday and ask me on Sunday how many I did',
      ),
    );
    expect(
      tester
          .widget<LocalChatPanel>(panel)
          .host
          .store
          .conversation('chat:main')['messages'],
      everyElement(
        isNot(containsPair('content', contains('I want to set a goal'))),
      ),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a new goal leaves one example in the chat, unsent', (
    tester,
  ) async {
    final repo = LocalLife(MemoryLifePersistence());
    await repo.open();
    await openChat(tester, lifeHost: LifeHost(repository: repo));
    String composer() => tester
        .widget<TextField>(
          find.descendant(
            of: find.byType(LocalChatPanel),
            matching: find.byType(TextField),
          ),
        )
        .controller!
        .text;
    // The fixture leaves an unsent draft; nothing replaces it.
    final kept = composer();
    expect(kept, isNotEmpty);
    await tab(tester, 'Goals');
    await tester.ensureVisible(find.text('Write one myself'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Write one myself'));
    await tester.pumpAndSettle();
    final first = composer();
    expect(first, startsWith('$kept\n\nHelp me set a goal: '));
    await tab(tester, 'Goals');
    await tester.ensureVisible(find.text('Write one myself'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Write one myself'));
    await tester.pumpAndSettle();
    // An untouched example is swapped, never stacked or repeated.
    final second = composer();
    expect(second, startsWith('$kept\n\nHelp me set a goal: '));
    expect(second, isNot(first));
    expect('\n\n'.allMatches(second), hasLength(1));
    // What the user wrote stays; the example goes after it.
    await tester.enterText(
      find.descendant(
        of: find.byType(LocalChatPanel),
        matching: find.byType(TextField),
      ),
      'my own words',
    );
    await tab(tester, 'Goals');
    await tester.ensureVisible(find.text('Write one myself'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Write one myself'));
    await tester.pumpAndSettle();
    expect(composer(), startsWith('my own words\n\nHelp me set a goal: '));
    final panel = tester.widget<LocalChatPanel>(find.byType(LocalChatPanel));
    expect(
      panel.host.store.conversation('chat:main')['messages'],
      everyElement(isNot(containsPair('role', 'user'))),
    );
    expect(repo.life['goals'], isEmpty);
    expect(repo.life['ideas'], isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'settings ends with clearing the chat; data and advanced is gone',
    (tester) async {
      await openChat(tester);
      await openSettings(tester);
      await tester.pumpAndSettle();
      await scrollSettingsTo(tester, 'Clear main conversation');
      expect(find.text('Clear main conversation'), findsOneWidget);
      // Last: nothing below it but its footer.
      final clear = tester.getTopLeft(find.text('Clear main conversation')).dy;
      for (final label in ['Devices', 'Language']) {
        final row = find.text(label);
        if (row.evaluate().isNotEmpty) {
          expect(tester.getTopLeft(row).dy, lessThan(clear));
        }
      }
      expect(find.text('Activity'), findsNothing);
      expect(find.text('Local data'), findsNothing);
      expect(find.text('Data and advanced'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
