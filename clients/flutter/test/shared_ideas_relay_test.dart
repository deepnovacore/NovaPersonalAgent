import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nova_mobile/generic/shared_ideas.dart';
import 'package:nova_mobile/space/client_controller.dart';
import 'package:nova_mobile/space/space_root.dart';
import 'package:nova_mobile/ui/goals_page.dart';
import 'package:nova_mobile/ui/home_tab_bar.dart';
import 'package:nova_mobile/ui/shared_idea_suggestions.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/theme.dart';

import 'support/space_client_fixture.dart';

class _TopicRelay extends SpaceClientController {
  _TopicRelay(SpaceClientController fixture)
    : super(fixture.state, fixture.transport);

  final sent = <(String, String)>[];
  final release = Completer<void>();

  @override
  Future<String> sendChat(
    String text, {
    String conversationId = 'chat:main',
  }) async {
    sent.add((conversationId, text));
    await release.future;
    await state.beginChat(
      'topic-send',
      text,
      1,
      conversationId: conversationId,
    );
    return 'topic-send';
  }
}

void main() {
  testWidgets(
    'Ideas sends one topic back to main chat without clearing its draft',
    (tester) async {
      SharedPreferences.setMockInitialValues({'language': 'zh'});
      const text = '怎么泡一杯好茶？';
      final state = seededState();
      state.snapshot['conversations'] = [
        {'id': 'chat:main', 'kind': 'chat', 'mode': 'chat'},
      ];
      state.messages
        ..clear()
        ..add({
          'role': 'assistant',
          'origin': 'proactive',
          'text': '你好，我是 Nova。',
        });
      final relay = _TopicRelay(await fakeController(tester, state));
      final ideas = SharedIdeas(
        read: (language) async {
          expect(language, 'zh');
          return '{"version":1,"language":"zh","topics":[{"id":"tea","text":"$text"},{"id":"walk","text":"去散步"}]}';
        },
      );
      await tester.pumpWidget(
        SharedIdeasScope(
          notifier: ideas,
          child: MaterialApp(
            theme: novaTheme(),
            home: SpaceClientScreen(
              space: spaceRecord,
              onSwitchSpace: () {},
              open: (_) async => relay,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final line = find.byKey(const ValueKey('nova-opening:tea'));
      final other = find.byKey(const ValueKey('nova-opening:walk'));
      final next = find.byKey(const ValueKey('nova-opening-next'));
      // One topic at a time, whichever the catalogue put first.
      expect(line.evaluate().length + other.evaluate().length, 1);
      final shown = line.evaluate().isNotEmpty;
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(line.evaluate().isNotEmpty, !shown);
      // The choice is this phone's own state.
      expect((state.opening?['opening'] as Map)['index'], 1);
      if (shown) {
        await tester.tap(next);
        await tester.pumpAndSettle();
      }
      expect(line, findsOneWidget);
      // After the Host's own proactive greeting.
      expect(
        tester.getTopLeft(line).dy,
        greaterThan(tester.getTopLeft(find.text('你好，我是 Nova。')).dy),
      );

      await tester.enterText(find.byType(TextField), '没发出去的草稿');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(find.text('目标').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('想法'));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('shared-idea:tea'));
      await tester.ensureVisible(card);
      final repeat = tester.widget<NovaTile>(card).onTap!;
      await tester.tap(card);
      repeat();
      await tester.pumpAndSettle();
      expect(relay.sent, [('chat:main', text)]);
      relay.release.complete();
      await tester.pumpAndSettle();

      // Sending from the tab lands on the chat; the root page is still there.
      expect(find.byType(GoalsPage), findsNothing);
      expect(find.byType(BottomAppBarTabs), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '没发出去的草稿',
      );
      // Once in the opening, now plain text, and once as the user's message.
      expect(find.text(text), findsNWidgets(2));
      expect(find.byKey(const ValueKey('nova-opening-send')), findsNothing);
      expect(next, findsNothing);
      await tester.pumpWidget(const SizedBox());
      ideas.dispose();
    },
  );
}
