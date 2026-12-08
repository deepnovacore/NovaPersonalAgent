import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent/local_agent.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/ui/theme.dart';

class _Native implements LocalAgent {
  @override
  Future<dynamic> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {}
}

Future<ModelSettings> _withOwnModel() async {
  final settings = ModelSettings(native: _Native());
  await settings.save(
    endpoint: 'https://api.deepseek.com',
    model: 'deepseek-chat',
    key: 'saved-secret',
    protocol: ModelProtocol.chatCompletions,
  );
  return settings;
}

Future<void> _pump(
  WidgetTester tester,
  Future<void> Function(BuildContext) on,
) => tester.pumpWidget(
  MaterialApp(
    theme: novaTheme(),
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => on(context),
          child: const Text('Revert'),
        ),
      ),
    ),
  ),
);

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SpaceStorage.active = null;
  });

  testWidgets('switches at once, says so, and Undo brings the model back', (
    tester,
  ) async {
    final settings = await tester.runAsync(_withOwnModel);
    var changes = 0;
    await _pump(
      tester,
      (context) => revertToTrialModel(
        context,
        settings!,
        language: 'en',
        onChanged: () => changes++,
      ),
    );
    await tester.tap(find.text('Revert'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(await tester.runAsync(settings!.hasConversationSelection), isFalse);
    expect(find.text('Back on the trial model'), findsOneWidget);
    expect(changes, 1);
    await tester.tap(find.text('Undo'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(await tester.runAsync(settings.hasConversationSelection), isTrue);
    expect(changes, 2);
    await tester.pumpAndSettle(const Duration(seconds: 7));
  });

  testWidgets('nothing chosen: no Undo is offered', (tester) async {
    final settings = ModelSettings(native: _Native(), headless: true);
    await _pump(
      tester,
      (context) => revertToTrialModel(context, settings, language: 'en'),
    );
    await tester.tap(find.text('Revert'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.text('Back on the trial model'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 7));
  });

  testWidgets('Undo after another pick leaves the new pick alone', (
    tester,
  ) async {
    final settings = await tester.runAsync(_withOwnModel);
    await _pump(
      tester,
      (context) => revertToTrialModel(context, settings!, language: 'en'),
    );
    await tester.tap(find.text('Revert'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.runAsync(
      () => settings!.save(
        endpoint: 'https://api.openai.com/v1',
        model: 'gpt-test',
        key: 'other-secret',
        protocol: ModelProtocol.chatCompletions,
      ),
    );
    await tester.tap(find.text('Undo'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(
      find.text('You already picked another model, so nothing was undone.'),
      findsOneWidget,
    );
    final draft = await tester.runAsync(settings!.readConversationDraft);
    expect(draft!['model'], 'gpt-test');
    await tester.pumpAndSettle(const Duration(seconds: 7));
  });
}
