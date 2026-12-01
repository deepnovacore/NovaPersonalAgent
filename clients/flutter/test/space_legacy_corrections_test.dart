import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/space/client_state.dart';
import 'space_client_test.dart' show MemorySpacePersistence;

/// Queue entries written by the parent version, which still let the user
/// send profile corrections to the Host.
Map<String, dynamic> _correction(
  String id, {
  String status = 'pending',
  bool sealed = false,
}) => {
  'v': 1,
  'type': 'intent',
  'op_id': id,
  'kind': 'source.input',
  'input': {'kind': 'correction', 'key': 'work', 'value': '虚构的纠正内容'},
  'created_at': 1,
  'status': status,
  if (sealed) 'envelope': {'ciphertext': 'sealed-$id'},
};

void main() {
  test(
    'every legacy correction is removed with its text and envelope, and never resent',
    () async {
      final disk = MemorySpacePersistence()
        ..value = jsonEncode({
          'v': 1,
          'snapshot': {},
          'pending': [
            _correction('unsent'),
            // Sealed before the old client exited: it may have reached the
            // Host already.
            _correction('sealed', sealed: true),
            _correction('retrying', status: 'conflict', sealed: true),
            _correction('refused', status: 'rejected'),
            {
              'v': 1,
              'type': 'intent',
              'op_id': 'after',
              'kind': 'todo.create',
              'input': {'title': '虚构待办'},
              'created_at': 2,
              'status': 'pending',
              'depends_on': ['sealed'],
            },
            {
              'v': 1,
              'type': 'intent',
              'op_id': 'other',
              'kind': 'todo.create',
              'input': {'title': '另一个虚构待办'},
              'created_at': 3,
              'status': 'pending',
            },
          ],
        });
      final state = SpaceClientState(disk);
      await state.open();
      expect(disk.value, isNot(contains('虚构的纠正内容')));
      expect(disk.value, isNot(contains('sealed-')));
      expect([for (final p in state.pending) p['op_id']], ['after', 'other']);
      // An operation that depended on a removed correction is not sent.
      final after = state.pending.firstWhere((p) => p['op_id'] == 'after');
      expect(after['status'], 'rejected');
      expect(state.pending.last['status'], 'pending');
      // Possibly delivered corrections keep only their id, so a late Host
      // receipt is recognised and nothing is sent again.
      expect(state.completedOperations, containsAll(['sealed', 'retrying']));
      expect(state.completedOperations, isNot(contains('unsent')));
    },
  );
}
