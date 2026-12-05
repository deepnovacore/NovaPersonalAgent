// 15 §Q16: a delegated run asks the Space before any write; forgetting a
// memory is one, though memory tools skip the journal.
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/personal/life_reducer.dart';
import 'package:nova_mobile/space/space_storage.dart';

import 'agent_core_test.dart' show MemoryPersistence;

void main() {
  Future<(LocalMemoryStore, ToolRunner, String)> setUpRun({
    required bool delegated,
  }) async {
    final memory = LocalMemoryStore(MemoryPersistence());
    await memory.open();
    addTearDown(memory.close);
    final entry = await memory.save(
      kind: 'fact',
      text: 'tea',
      quote: 'tea',
      userUtterance: 'Remember: tea',
    );
    final registry = ToolRegistry(
      snapshot: emptyLife,
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      localMemory: memory,
      spaceMode: SpaceMode.standalone,
    )..delegatedRun = delegated;
    return (
      memory,
      ToolRunner(journal: ToolJournal(MemoryPersistence()), registry: registry),
      entry.id,
    );
  }

  test('a delegated run asks before forgetting and keeps it on a no', () async {
    final (memory, runner, id) = await setUpRun(delegated: true);
    var asked = 0;
    final result = await runner.run(
      turnId: 't',
      callId: 'c',
      name: 'memory_forget',
      arguments: {'id': id},
      approve: (_) async {
        asked++;
        return false;
      },
    );
    expect(asked, 1);
    expect(result['status'], 'denied');
    expect(memory.active.map((e) => e.id), contains(id));
  });

  test('the person\'s own run forgets without asking', () async {
    final (memory, runner, id) = await setUpRun(delegated: false);
    await runner.run(
      turnId: 't',
      callId: 'c',
      name: 'memory_forget',
      arguments: {'id': id},
      approve: (_) async => fail('not asked'),
    );
    expect(memory.active.map((e) => e.id), isNot(contains(id)));
  });
}
