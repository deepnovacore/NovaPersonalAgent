import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/experience/experience_session.dart';
import 'package:nova_mobile/experience/experience_voice.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/ui/trial_status_card.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

const _enrolled = {
  'novacore.experience.installation.v1':
      'sssssssssssssssssssssssssssssssssssssssssss',
  'novacore.experience.tester.v1': 'tester_sample',
};

Uint8List _grant() => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'tester_id': 'tester_sample',
      'token': 't' * 43,
      'expires_at': DateTime.now()
          .add(const Duration(minutes: 5))
          .millisecondsSinceEpoch,
    }),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({..._enrolled}));

  group('a paused trial', () {
    late int requests;
    late ExperienceSession session;
    setUp(() {
      requests = 0;
      session = ExperienceSession(
        request: (uri, body, bearer) async {
          requests++;
          if (uri.path.endsWith('/redeem')) {
            return Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'tester_id': 'tester_sample',
                  'expires_at': DateTime.now()
                      .add(const Duration(days: 3))
                      .millisecondsSinceEpoch,
                }),
              ),
            );
          }
          return _grant();
        },
      );
      addTearDown(session.dispose);
    });

    test('sends nothing through the gateway and keeps the code', () async {
      var heard = 0;
      final listening = ExperienceSession.changed.listen((_) => heard++);
      addTearDown(listening.cancel);
      expect(await session.active(), isTrue);
      expect(await session.modelIfEnrolled(), isNotNull);
      expect(requests, 1);

      await session.pause();
      expect(await session.enrolled(), isTrue);
      expect(await session.paused(), isTrue);
      expect(await session.active(), isFalse);
      // Scheduled runs fall back to nothing; the chat says why.
      expect(await session.modelIfEnrolled(), isNull);
      await expectLater(
        session.model(),
        throwsA(
          isA<AgentFailure>().having(
            (e) => e.code,
            'code',
            'experience_paused',
          ),
        ),
      );
      // Voice falls through to the phone's own, as with no code at all.
      for (final slot in VoiceSlot.values) {
        expect(await experienceVoice(session, slot), isNull);
      }
      // A cached token is not used either.
      expect(requests, 1);
      // Whether the code is still honoured may still be checked.
      expect(await session.resumeInvite(), 'tester_sample');
      expect(requests, 2);

      await session.resume();
      expect(await session.active(), isTrue);
      expect(await session.modelIfEnrolled(), isNotNull);
      await pumpEventQueue();
      expect(heard, 2);
    });

    test('ends when a code is redeemed', () async {
      await session.pause();
      await session.redeem('ABCD-2345');
      expect(await session.paused(), isFalse);
      expect(await session.active(), isTrue);
    });
  });

  group('TrialStatusCard', () {
    Future<Map<String, int>> pump(
      WidgetTester tester, {
      (String, String)? inUse,
      bool paused = false,
      bool busy = false,
    }) async {
      final taps = <String, int>{};
      void tap(String name) => taps[name] = (taps[name] ?? 0) + 1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TrialStatusCard(
              language: 'zh',
              inUse: inUse,
              paused: paused,
              busy: busy,
              onRevert: () => tap('revert'),
              onPause: () => tap('pause'),
              onResume: () => tap('resume'),
              onAddKey: () => tap('addKey'),
            ),
          ),
        ),
      );
      return taps;
    }

    testWidgets('on the trial: says where it goes and pauses', (tester) async {
      final taps = await pump(tester);
      expect(find.text('对话内容会经过 NearSide 网关。'), findsOneWidget);
      expect(find.byKey(const ValueKey('modelServices.revert')), findsNothing);
      await tester.tap(find.text('停用体验模型'));
      expect(taps, {'pause': 1});
    });

    testWidgets('paused with no model: add a key or resume', (tester) async {
      final taps = await pump(tester, paused: true);
      expect(find.text('还没有可用的模型'), findsOneWidget);
      expect(find.text('体验模型已停用，额度和天数都还在。'), findsOneWidget);
      expect(find.text('停用体验模型'), findsNothing);
      await tester.tap(find.text('配置密钥'));
      await tester.tap(find.text('恢复体验模型'));
      expect(taps, {'addKey': 1, 'resume': 1});
    });

    testWidgets('own model: the trial is a fallback with a link', (
      tester,
    ) async {
      var taps = await pump(tester, inUse: ('DeepSeek', 'deepseek-v4'));
      expect(find.text('DeepSeek · deepseek-v4'), findsOneWidget);
      expect(find.text('体验额度作语音和定时任务的备用'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('modelServices.pause')));
      await tester.tap(find.text('改回体验模型'));
      expect(taps, {'pause': 1, 'revert': 1});

      taps = await pump(
        tester,
        inUse: ('DeepSeek', 'deepseek-v4'),
        paused: true,
      );
      expect(find.text('体验额度已停用'), findsOneWidget);
      // Back to a paused trial would be back to nothing.
      expect(find.text('改回体验模型'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('modelServices.resume')));
      expect(taps, {'resume': 1});
    });

    testWidgets('locked while a reply is under way', (tester) async {
      final taps = await pump(tester, busy: true);
      await tester.tap(find.text('停用体验模型'));
      expect(taps, isEmpty);
    });
  });

  testWidgets('pausing takes effect at once and Undo puts it back', (
    tester,
  ) async {
    final session = ExperienceSession(request: (_, _, _) async => _grant());
    addTearDown(session.dispose);
    late BuildContext page;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            page = context;
            return const SizedBox();
          },
        ),
      ),
    );
    late bool ok;
    await tester.runAsync(() async {
      ok = await setTrialPaused(page, session, pause: true, language: 'zh');
    });
    expect(ok, isTrue);
    await tester.pump();
    expect(find.text('已停用体验模型'), findsOneWidget);
    expect(await tester.runAsync(session.paused), isTrue);
    await tester.tap(find.byKey(NovaFloatingNotice.actionKey));
    await tester.runAsync(pumpEventQueue);
    expect(await tester.runAsync(session.paused), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a send refused for the pause offers to resume', (tester) async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    await store.ensureMain();
    final host = AgentCoreHost(store: store, settings: FixtureSettings())
      ..error = 'experience_paused';
    var resumed = 0, chose = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: ConversationStore.mainId,
            onChooseModel: () => chose++,
            onExperienceCode: () {},
            onResumeExperience: () => resumed++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('体验模型已停用，还没有可用的模型。'), findsOneWidget);
    // Not 「兑换体验码」: the code is still here.
    expect(find.text('兑换体验码'), findsNothing);
    await tester.tap(find.text('配置密钥'));
    await tester.tap(find.byKey(const ValueKey('chat.error.resumeTrial')));
    expect((chose, resumed), (1, 1));
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });
}
