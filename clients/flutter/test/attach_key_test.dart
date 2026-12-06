import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/agent_core/vision_support.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'agent_host_capabilities_test.dart' show authorConfiguration;
import 'chat_images_test.dart' show ModelOf;

ToolRunner _tools({bool workspace = true}) => ToolRunner(
  registry: ToolRegistry(
    snapshot: () => {},
    mutate: (_, {required operationId}) async => {},
    hasConflict: () => false,
    fetch: (_) async => {},
    workspace: workspace ? AgentWorkspace(Directory('/unused')) : null,
  ),
  journal: ToolJournal(MemoryPersistence()),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    VisionCapabilityCache.resetForTest();
  });

  Future<AgentCoreHost> pump(
    WidgetTester tester, {
    String? model = 'gpt-4o',
    bool trial = false,
    bool inCall = false,
    bool workspace = true,
    VoidCallback? onChooseModel,
  }) async {
    final store = ConversationStore(MemoryPersistence());
    await tester.runAsync(store.open);
    final id = (await tester.runAsync(store.create))!;
    final host = AgentCoreHost(
      store: store,
      settings: ModelOf(model),
      experienceModel: trial ? authorConfiguration : null,
      tools: _tools(workspace: workspace),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalChatPanel(
            host: host,
            conversationId: id,
            onChooseModel: onChooseModel,
            onVoiceText: inCall ? (_) async {} : null,
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    return host;
  }

  double opacityOf(WidgetTester tester) => tester
      .widget<AnimatedOpacity>(
        find.ancestor(
          of: find.byIcon(LucideIcons.plus),
          matching: find.byType(AnimatedOpacity),
        ),
      )
      .opacity;

  Future<void> done(WidgetTester tester, AgentCoreHost host) async {
    NovaFloatingNotice.dismiss();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    host.dispose();
  }

  testWidgets('a model that reads images: the key opens the full menu', (
    tester,
  ) async {
    final host = await pump(tester);
    expect(opacityOf(tester), 1);
    expect(find.bySemanticsLabel('添加图片或文件'), findsOneWidget);
    expect(find.byType(Tooltip), findsNothing);
    await tester.tap(find.byKey(const ValueKey('attach-menu')));
    await tester.pumpAndSettle();
    for (final key in ['attach-camera', 'attach-photos', 'attach-file']) {
      expect(
        tester.widget<ListTile>(find.byKey(ValueKey(key))).enabled,
        isTrue,
        reason: key,
      );
    }
    expect(find.text('当前模型看不懂图片'), findsNothing);
    await done(tester, host);
  });

  testWidgets('a text-only model: photos greyed with why, files as ever', (
    tester,
  ) async {
    final host = await pump(tester, model: 'deepseek-chat');
    expect(opacityOf(tester), 1);
    await tester.tap(find.byKey(const ValueKey('attach-menu')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('attach-camera')))
          .enabled,
      isFalse,
    );
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('attach-photos')))
          .enabled,
      isFalse,
    );
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('attach-file')))
          .enabled,
      isTrue,
    );
    expect(find.text('当前模型看不懂图片'), findsNWidgets(2));
    await done(tester, host);
  });

  testWidgets('an unknown model keeps photos open', (tester) async {
    final host = await pump(tester, model: 'some-new-model');
    await tester.tap(find.byKey(const ValueKey('attach-menu')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('attach-photos')))
          .enabled,
      isTrue,
    );
    expect(find.text('当前模型看不懂图片'), findsNothing);
    await done(tester, host);
  });

  testWidgets('the trial model: faint key, notice with a way to switch', (
    tester,
  ) async {
    var chose = 0;
    final host = await pump(
      tester,
      model: null,
      trial: true,
      onChooseModel: () => chose++,
    );
    expect(find.byKey(const ValueKey('attach-trial')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(opacityOf(tester), 0.38);
    await tester.tap(find.byIcon(LucideIcons.plus));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('体验模型暂时不能发图片和文件'), findsOneWidget);
    expect(find.text('换成你自己的模型就能发。'), findsOneWidget);
    await tester.tap(find.text('去换模型'));
    await tester.pump(const Duration(seconds: 1));
    expect(chose, 1);
    // No menu opened.
    expect(find.text('文件'), findsNothing);
    await done(tester, host);
  });

  testWidgets('the trial notice has no button when nothing can switch', (
    tester,
  ) async {
    final host = await pump(tester, model: null, trial: true);
    await tester.tap(find.byIcon(LucideIcons.plus));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('体验模型暂时不能发图片和文件'), findsOneWidget);
    expect(find.text('去换模型'), findsNothing);
    await done(tester, host);
  });

  testWidgets('in a call: faint key that says why', (tester) async {
    final host = await pump(tester, inCall: true);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('attach-in-call')), findsOneWidget);
    expect(opacityOf(tester), 0.38);
    expect(find.bySemanticsLabel('通话中暂不支持附件'), findsOneWidget);
    await tester.tap(find.byIcon(LucideIcons.plus));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('通话中暂不支持附件，挂断后可上传。'), findsOneWidget);
    await done(tester, host);
  });

  testWidgets('no workspace: faint key that says why, no button', (
    tester,
  ) async {
    final host = await pump(tester, workspace: false, onChooseModel: () {});
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('attach-no-workspace')), findsOneWidget);
    expect(opacityOf(tester), 0.38);
    await tester.tap(find.byIcon(LucideIcons.plus));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('还没有地方存文件'), findsOneWidget);
    expect(find.text('打开后就能发图片和文件。'), findsOneWidget);
    expect(find.byKey(NovaFloatingNotice.actionKey), findsNothing);
    await done(tester, host);
  });

  testWidgets('a screen reader opens the menu, or hears why not, from the '
      'key itself', (tester) async {
    final semantics = tester.ensureSemantics();
    var host = await pump(tester);
    final node = tester.getSemantics(find.bySemanticsLabel('添加图片或文件'));
    expect(
      node,
      matchesSemantics(
        label: '添加图片或文件',
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    tester.semantics.tap(find.semantics.byLabel('添加图片或文件'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('attach-file')), findsOneWidget);
    await done(tester, host);

    host = await pump(tester, inCall: true);
    await tester.pumpAndSettle();
    tester.semantics.tap(find.semantics.byLabel('通话中暂不支持附件'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('通话中暂不支持附件，挂断后可上传。'), findsOneWidget);
    await done(tester, host);
    semantics.dispose();
  });

  testWidgets('the fade between states takes NovaMotion.quick', (tester) async {
    final host = await pump(tester, inCall: true);
    final fade = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.byIcon(LucideIcons.plus),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(fade.duration, const Duration(milliseconds: 160));
    await done(tester, host);
  });
}
