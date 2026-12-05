import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

class _Say extends ModelClient {
  _Say(this.text);
  final String text;
  final prompts = <List<Map<String, dynamic>>>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    prompts.add(messages);
    yield {'content': text};
  }
}

Future<String> _reply(String text, [_Say? model]) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  model ??= _Say(text);
  final host = AgentCoreHost(
    store: store,
    settings: FixtureSettings(),
    clientFactory: () => model!,
  );
  addTearDown(host.dispose);
  await host.send(id, '你好');
  return [
    for (final m in store.conversation(id)['messages'] as List)
      if (m['role'] == 'assistant') m['content'] as String,
  ].single;
}

void main() {
  test('stage directions are stripped before the reply is stored', () async {
    expect(await _reply('（凑近了些，语气变得有点神秘）\n其实哦，周五（11/29）有会'), '其实哦，周五（11/29）有会');
    expect(await _reply('(smiles) Sure.'), 'Sure.');
  });

  test('a reply that was only a stage direction stays visible', () async {
    expect(await _reply('（笑了笑）'), '（笑了笑）');
  });

  test('the base prompt asks for no parenthetical actions', () async {
    final model = _Say('好的');
    await _reply('好的', model);
    final system = model.prompts.single.first['content'] as String;
    expect(system, contains('parenthetical actions'));
  });
}
