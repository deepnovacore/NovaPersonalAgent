import 'package:flutter/material.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/personal/life_host.dart';
import 'local_life_test.dart' show MemoryLifePersistence;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/ui/home_header.dart';
import 'package:nova_mobile/ui/home_tab_bar.dart';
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
    'todo action opens one task draft and discuss preserves Nova text',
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
      await tab(tester, 'Timeline');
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
      await tab(tester, 'Timeline');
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
      await tab(tester, 'Timeline');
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
    'tab roots rely on the bottom bar instead of a duplicate page title',
    (tester) async {
      await openChat(tester);
      await tab(tester, 'Tasks');
      expect(find.text('Tasks'), findsOneWidget);
      expect(find.text('All'), findsOneWidget);
      expect(find.text('Scheduled'), findsOneWidget);
      // The slim bar carries only the drawer key; the bottom bar names the page.
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(NovaPageBar), findsOneWidget);
      expect(find.byKey(const ValueKey('home.menu')), findsOneWidget);
      await tab(tester, 'Timeline');
      expect(find.text('Timeline'), findsOneWidget);
      expect(find.byType(NovaPageBar), findsOneWidget);
      await tab(tester, 'Me');
      expect(find.text('Me'), findsOneWidget);
      expect(find.byType(NovaPageBar), findsOneWidget);
      expect(find.byTooltip('Settings'), findsNothing);
      await tab(tester, 'Nova');
      expect(find.byType(NovaHomeHeader), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('back closes the drawer and keeps the page', (tester) async {
    await openChat(tester);
    await tab(tester, 'Timeline');
    await tester.tap(find.byKey(const ValueKey('home.menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('nova.drawer')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('nova.drawer')), findsNothing);
    expect(
      tester.widget<BottomAppBarTabs>(find.byType(BottomAppBarTabs)).tab,
      HomeTab.timeline,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Abilities expands in place and its Connectors row opens the connectors page',
    (tester) async {
      await openChat(tester);
      await tab(tester, 'Me');
      await tester.tap(find.byKey(const ValueKey('home.menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drawer.abilities')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connectors'));
      await tester.pumpAndSettle();
      expect(find.text('Services'), findsOneWidget);
      expect(find.text('Feishu / Lark'), findsOneWidget);
      expect(find.text('Add an MCP server'), findsOneWidget);
      // This test host manages no OS permissions, so no system rows show.
      expect(find.text('Calendar'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Nova is durable home; task drafts and Me destinations stay separate',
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
      await tab(tester, 'Nova');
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
      expect(find.text('About you'), findsOneWidget);
      expect(find.text('News'), findsOneWidget);
      expect(find.byKey(const ValueKey('home.menu')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('empty goals invite a chat; to-dos and ideas invite a note', (
    tester,
  ) async {
    final repo = LocalLife(MemoryLifePersistence());
    await repo.open();
    await openChat(tester, lifeHost: LifeHost(repository: repo));
    await tab(tester, 'Goals');
    // Heading-sized labels, no segmented control.
    expect(find.byKey(const ValueKey('goals.goals')), findsOneWidget);
    expect(find.text('No goals yet'), findsOneWidget);
    expect(find.text('Write one myself'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('goals.todos')));
    await tester.pumpAndSettle();
    expect(find.text('All clear'), findsOneWidget);
    expect(find.text('Note a to-do'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('goals.ideas')));
    await tester.pumpAndSettle();
    expect(find.text('Note an idea'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('goals.goals')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Health'));
    await tester.pumpAndSettle();
    // Prefilled in the Nova chat, not sent.
    expect(find.byType(NovaHomeHeader), findsOneWidget);
    final panel = find.byType(LocalChatPanel);
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: panel, matching: find.byType(TextField)),
          )
          .controller!
          .text,
      contains('I want to set a goal for Health: '),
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

  testWidgets('new goals and ideas leave one example in the chat, unsent', (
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
    await tester.tap(find.byTooltip('New goal'));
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
    await tester.tap(find.byKey(const ValueKey('goals.ideas')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Note an idea'));
    await tester.pumpAndSettle();
    expect(composer(), startsWith('my own words\n\nNote down an idea: '));
    final panel = tester.widget<LocalChatPanel>(find.byType(LocalChatPanel));
    expect(
      panel.host.store.conversation('chat:main')['messages'],
      everyElement(isNot(containsPair('role', 'user'))),
    );
    expect(repo.life['goals'], isEmpty);
    expect(repo.life['ideas'], isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the drawer leads with time together; tools sit a step below', (
    tester,
  ) async {
    await openChat(tester);
    await openDrawer(tester);
    for (final id in ['call', 'about_you', 'news', 'abilities', 'new_task']) {
      expect(find.byKey(ValueKey('drawer.$id')), findsOneWidget, reason: id);
    }
    for (final id in ['connectors', 'local_schedules', 'tasks']) {
      expect(find.byKey(ValueKey('drawer.$id')), findsNothing, reason: id);
    }
    await tester.tap(find.byKey(const ValueKey('drawer.abilities')));
    await tester.pumpAndSettle();
    // Expanding unfolds the rows in place; the drawer stays open.
    expect(find.byKey(const ValueKey('nova.drawer')), findsOneWidget);
    for (final label in ['Phone schedules', 'Connectors', 'Activity']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    for (final id in ['connectors', 'local_schedules', 'tasks']) {
      expect(find.byKey(ValueKey('drawer.$id')), findsOneWidget, reason: id);
    }
    // A second tap folds them away again.
    await tester.tap(find.byKey(const ValueKey('drawer.abilities')));
    await tester.pumpAndSettle();
    expect(find.text('Connectors'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('drawer.abilities')));
    await tester.pumpAndSettle();
    // A child closes the drawer and opens its destination.
    await tester.tap(find.byKey(const ValueKey('drawer.connectors')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('nova.drawer')), findsNothing);
    expect(find.text('Feishu / Lark'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    // Back from a tool returns to the chat; the drawer opens collapsed.
    await openDrawer(tester);
    expect(find.byKey(const ValueKey('drawer.connectors')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
