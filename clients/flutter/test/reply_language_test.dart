import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/system_prompt.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

class _Say extends ModelClient {
  final prompts = <List<Map<String, dynamic>>>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    prompts.add(messages);
    yield {'content': 'ok'};
  }
}

List<String> _system(List<Map<String, dynamic>> prompt) => [
  for (final m in prompt)
    if (m['role'] == 'system') m['content'] as String,
];

void main() {
  test(
    'the App language is the reply language, whatever the context is in',
    () {
      final en = responseLanguageInstruction('en');
      expect(en, startsWith('Use English for all user-facing'));
      expect(en, contains('explicitly requests another response language'));
      expect(en, contains('saved memory'));
      expect(en, contains('persona style'));
      expect(
        responseLanguageInstruction('zh'),
        startsWith('Use Simplified Chinese for all user-facing'),
      );
      expect(
        responseLanguageInstruction(null),
        startsWith('Use the user conversation language'),
      );
    },
  );

  test(
    'a turn follows the language it is sent with, and the next turn picks up a switch',
    () async {
      final store = ConversationStore(MemoryPersistence());
      await store.open();
      final id = await store.create();
      final model = _Say();
      final host = AgentCoreHost(
        store: store,
        settings: FixtureSettings(),
        clientFactory: () => model,
      );
      addTearDown(host.dispose);

      // A Chinese-seeded conversation, read with the App in English.
      await host.send(id, '你好', language: 'zh');
      await host.send(
        id,
        'open product hunt and tell me the trends',
        language: 'en',
      );

      expect(
        _system(model.prompts.first),
        contains(responseLanguageInstruction('zh')),
      );
      final second = _system(model.prompts.last);
      expect(second, contains(responseLanguageInstruction('en')));
      expect(
        second.where((s) => s.startsWith('Use Simplified Chinese')),
        isEmpty,
      );
    },
  );

  test('the main chat replies concisely, a task conversation in detail', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    await store.ensureMain();
    final task = await store.create();
    final model = _Say();
    final host = AgentCoreHost(
      store: store,
      settings: FixtureSettings(),
      clientFactory: () => model,
    );
    addTearDown(host.dispose);

    await host.send(ConversationStore.mainId, 'hi', language: 'en');
    await host.send(task, 'plan my trip', language: 'en');

    final concise = replyStyleInstruction(mainChat: true);
    final detailed = replyStyleInstruction(mainChat: false);
    expect(_system(model.prompts.first), contains(concise));
    expect(_system(model.prompts.first), isNot(contains(detailed)));
    expect(_system(model.prompts.last), contains(detailed));
    expect(_system(model.prompts.last), isNot(contains(concise)));
  });
}
