import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/local_evidence_sources.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;

void main() {
  late LocalMemoryStore store;
  setUp(() async {
    store = LocalMemoryStore(MemoryPersistence());
    await store.open();
    addTearDown(() => store.close());
  });

  test('yields user-saved memories but not observed ones', () async {
    final mine = await store.save(
      kind: 'preference',
      text: 'likes green tea',
      quote: 'tea',
      userUtterance: 'remember I like tea',
    );
    await store.saveObserved(
      text: '手冲咖啡',
      quote: '周末练手冲咖啡',
      source: 'local:chat:1',
    );
    final source = MemoryEvidenceSource(() => store);
    final records = await source.read(DateTime(2000), DateTime(2100));
    expect(records.map((r) => r['text']), ['likes green tea']);
    expect(records.single['evidence_id'], 'local:memory:${mine.id}');
    expect(source.byIds([records.single['evidence_id']]), hasLength(1));
    expect(source.byIds(['local:memory:unknown']), isEmpty);
  });

  test('observed memories do not count against the limit', () async {
    for (var i = 0; i < 3; i++) {
      await store.save(
        kind: 'fact',
        text: 'mine $i',
        quote: 'q',
        userUtterance: 'q',
      );
      await store.saveObserved(text: 'seen $i', quote: 'q', source: 's$i');
    }
    final source = MemoryEvidenceSource(() => store, limit: 2);
    final records = await source.read(DateTime(2000), DateTime(2100));
    expect(records.map((r) => r['text']), ['mine 1', 'mine 2']);
  });

  test('a store with only observed memories yields nothing', () async {
    await store.saveObserved(text: 'seen', quote: 'q', source: 's');
    expect(
      await MemoryEvidenceSource(
        () => store,
      ).read(DateTime(2000), DateTime(2100)),
      isEmpty,
    );
  });
}
