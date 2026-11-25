import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/space/client_state.dart';
import 'space_client_test.dart' show MemorySpacePersistence;

class _FailingDisk extends MemorySpacePersistence {
  bool fail = false;
  @override
  Future<void> write(String next) async {
    if (fail) throw StateError('disk failure');
    await super.write(next);
  }
}

void main() {
  test(
    'the opening stays on this phone across restarts and snapshots',
    () async {
      final disk = MemorySpacePersistence();
      final state = SpaceClientState(disk);
      await state.open();
      await state.setOpening({
        'opening': {
          'intro': 'Hi',
          'topics': [
            {'id': 'one', 'text': 'First'},
          ],
        },
        'before': 'turn-1',
      });
      final reopened = SpaceClientState(disk);
      await reopened.open();
      expect(reopened.opening?['before'], 'turn-1');
      await reopened.apply({
        'v': 1,
        'type': 'snapshot',
        'snapshot': {'schema_version': 1, 'revision': 1, 'opening': 'ignored'},
      });
      expect(reopened.opening?['before'], 'turn-1');
      expect(reopened.snapshot.containsKey('opening'), isFalse);
      // Never part of what this phone sends.
      expect(reopened.pending, isEmpty);
      expect(reopened.messages, isEmpty);
    },
  );

  test('a topic that could not be saved is not kept', () async {
    final disk = _FailingDisk(), state = SpaceClientState(disk);
    await state.open();
    await state.setOpening({'index': 0});
    disk.fail = true;
    await expectLater(state.setOpening({'index': 1}), throwsStateError);
    expect(state.opening, {'index': 0});
  });
}
