import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/failed_send.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/experience/experience_reveal.dart';
import 'package:nova_mobile/experience/onboarding.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'support/memory_space_persistence.dart';
import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

void main() {
  testWidgets(
    'persona selection allows optional redemption with existing Spaces',
    (tester) async {
      final catalog = SpaceCatalog(persistence: MemorySpacePersistence());
      await catalog.add(
        const SpaceRecord(
          id: 'existing',
          name: 'Existing',
          mode: SpaceMode.standalone,
        ),
      );
      FlutterSecureStorage.setMockInitialValues({});
      ExperienceReveal.reset();
      await tester.pumpWidget(
        MaterialApp(
          home: ExperienceChooser(catalog: catalog, language: 'en'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sample people'), findsOneWidget);
      // Hidden until revealed on this phone.
      expect(find.text('Experience code'), findsNothing);
      ExperienceReveal.revealed.value = true;
      await tester.pump();
      expect(find.text('Experience code'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('Settings shows the experience code row by state', () {
    ExperienceCodeRow row({
      bool? enrolled,
      bool paused = false,
      bool revealed = false,
    }) => ExperienceCodeRow.of(
      canUse: true,
      enrolled: enrolled,
      paused: paused,
      revealed: revealed,
    );
    // Never revealed and nothing redeemed: no row, top or bottom.
    expect(row(enrolled: false), ExperienceCodeRow.hidden);
    expect(row(), ExperienceCodeRow.hidden);
    // Revealed: the way in leads.
    expect(row(enrolled: false, revealed: true), ExperienceCodeRow.redeem);
    // A code redeemed before the entry was hidden keeps its row.
    expect(row(enrolled: true), ExperienceCodeRow.active);
    expect(row(enrolled: true, revealed: true), ExperienceCodeRow.active);
    // Paused reads as paused, revealed or not.
    expect(row(enrolled: true, paused: true), ExperienceCodeRow.paused);
    // A build without experience codes never shows one.
    expect(
      ExperienceCodeRow.of(
        canUse: false,
        enrolled: true,
        paused: false,
        revealed: true,
      ),
      ExperienceCodeRow.hidden,
    );
  });

  testWidgets(
    'no-model error offers redeeming a code only where the way in shows',
    (tester) async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      await store.ensureMain();
      final host = AgentCoreHost(store: store, settings: FixtureSettings())
        ..error = 'experience_enrollment_required';
      var redeem = 0, choose = 0;
      Future<void> pump({required bool shown}) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalChatPanel(
              host: host,
              conversationId: ConversationStore.mainId,
              onChooseModel: () => choose++,
              onExperienceCode: shown ? () => redeem++ : null,
            ),
          ),
        ),
      );
      // Not revealed: the error points at setting up a model.
      await pump(shown: false);
      await tester.pumpAndSettle();
      expect(find.text('兑换体验码'), findsNothing);
      await tester.tap(find.text('配置密钥'));
      expect(choose, 1);
      // Revealed (or redeemed before): redeeming is offered too.
      await pump(shown: true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('兑换体验码'));
      expect(redeem, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    },
  );

  testWidgets('missing model error offers the explicit model chooser', (
    tester,
  ) async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    await store.ensureMain();
    final host = AgentCoreHost(store: store, settings: FixtureSettings())
      ..error = 'model_settings_required';
    var selected = 0, local = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: ConversationStore.mainId,
            onChooseModel: () => selected++,
            onLocalModels: () => local++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有可用的模型，去设置里添加一个。'), findsOneWidget);
    await tester.tap(find.text('配置密钥'));
    expect(selected, 1);
    await tester.tap(find.text('用本地模型'));
    expect(local, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });

  testWidgets('with no model the three ways out share one line', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    await store.ensureMain();
    final host = AgentCoreHost(store: store, settings: FixtureSettings())
      ..error = 'experience_enrollment_required';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: ConversationStore.mainId,
            onChooseModel: () {},
            onLocalModels: () {},
            onExperienceCode: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final text = tester.getRect(find.byKey(const ValueKey('chat.error.text')));
    final rows = [
      for (final label in ['兑换体验码', '配置密钥', '用本地模型'])
        tester.getCenter(find.text(label)).dy,
    ];
    expect(rows.toSet(), hasLength(1));
    expect(rows.first, greaterThan(text.bottom));
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });

  for (final persona in [false, true]) {
    testWidgets(
      'experience setup and custom models are available in either Space: $persona',
      (tester) async {
        final store = ConversationStore(MemoryPersistence());
        await store.open();
        await store.ensureMain();
        FlutterSecureStorage.setMockInitialValues({});
        final host = AgentCoreHost(
          store: store,
          settings: ModelSettings(headless: true),
          experienceModel: () async =>
              throw const AgentFailure('experience_enrollment_required'),
        );
        var picked = 0, redeemed = 0;
        final key = GlobalKey<LocalChatPanelState>();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LocalChatPanel(
                key: key,
                host: host,
                conversationId: ConversationStore.mainId,
                onModelSettings: () => picked++,
                onChooseModel: () => picked++,
                onExperienceCode: () => redeemed++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('体验服务'), findsNothing);
        expect(find.byTooltip('对话方式'), findsNothing);
        key.currentState!.prefill('保留这条草稿');
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        // Never reached the chat: kept there to resend once set up.
        expect(key.currentState!.input.text, isEmpty);
        expect(find.widgetWithText(FailedSend, '保留这条草稿'), findsOneWidget);
        expect(
          store.conversation(ConversationStore.mainId)['messages'],
          isEmpty,
        );
        await tester.tap(find.text('兑换体验码'));
        await tester.tap(find.text('配置密钥'));
        expect(redeemed, 1);
        expect(picked, 1);
        key.currentState!.prefill('');
        await tester.pumpAndSettle();
        // Calling NearSide lives in the header, not the composer.
        expect(find.byTooltip('实时语音'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        host.dispose();
      },
    );
  }
}
