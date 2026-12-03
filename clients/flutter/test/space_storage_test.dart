import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'support/memory_space_persistence.dart';

void main() {
  test('failed removal leaves the selected Space and disk untouched', () async {
    final disk = _FailingPersistence();
    const space = SpaceRecord(
      id: 'keep',
      name: 'Keep',
      mode: SpaceMode.standalone,
    );
    disk.value = jsonEncode({
      'selected': space.id,
      'spaces': [space.toJson()],
    });
    final catalog = SpaceCatalog(persistence: disk);
    await catalog.open();
    await expectLater(catalog.removeSpace(space.id), throwsStateError);
    expect(catalog.selectedId, space.id);
    expect(catalog.spaces.single.id, space.id);
    expect(catalog.retired, isEmpty);
    expect(jsonDecode(disk.value!)['selected'], space.id);
    catalog.dispose();
  });
  test('removal waits for an in-flight add to persist', () async {
    final disk = _BlockingPersistence();
    final catalog = SpaceCatalog(persistence: disk);
    await catalog.open();
    const space = SpaceRecord(
      id: 'queued',
      name: 'Queued',
      mode: SpaceMode.standalone,
    );
    final adding = catalog.add(space);
    await disk.started.future;
    final removing = catalog.removeSpace(space.id);
    expect(catalog.spaces, isEmpty);
    disk.release.complete();
    await adding;
    expect((await removing).single.id, space.id);
    final reopened = SpaceCatalog(persistence: disk);
    await reopened.open();
    expect(reopened.spaces, isEmpty);
    expect(reopened.retired.single.id, space.id);
    catalog.dispose();
    reopened.dispose();
  });
  test(
    'a catalog written before the upgrade still parses client Spaces',
    () async {
      final disk = MemorySpacePersistence()
        ..value = jsonEncode({
          'v': 1,
          'selected': 'old',
          'spaces': [
            {
              'id': 'old',
              'name': 'My computer',
              'mode': 'client',
              'remote_space': 's',
              'relay': 'https://relay.example',
            },
          ],
        });
      final catalog = SpaceCatalog(persistence: disk);
      await catalog.open();
      expect(catalog.spaces.single.mode, SpaceMode.client);
      expect((await catalog.removeSpace('old')).single.id, 'old');
      expect(catalog.spaces, isEmpty);
      catalog.dispose();
      SpaceStorage.active = null;
    },
  );
}

class _FailingPersistence extends MemorySpacePersistence {
  @override
  Future<void> write(String value) async =>
      throw StateError('disk unavailable');
}

class _BlockingPersistence extends MemorySpacePersistence {
  final started = Completer<void>(), release = Completer<void>();
  @override
  Future<void> write(String value) async {
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    await super.write(value);
  }
}
