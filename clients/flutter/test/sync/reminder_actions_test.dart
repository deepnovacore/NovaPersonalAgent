import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/schedule_wake.dart';
import 'package:nova_mobile/sync/reminder_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final due = DateTime.utc(2026, 12, 8, 7);
  final row = {
    'id': 'a',
    'version': 3,
    'status': 'open',
    'remind_at': '2026-12-08T15:00:00+08:00',
  };
  ReminderAction done(String todo) =>
      (todo: todo, action: 'done', at: DateTime.now(), due: due, until: null);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a press is written once and then cleared', () async {
    final writes = <String>[];
    var taken = [done('a')];
    final inbox = ReminderActionInbox(
      take: () async {
        final out = taken;
        taken = [];
        return out;
      },
    );
    expect(
      await inbox.drain(
        row: (_) => row,
        write: (update, opId) async => writes.add(update['status'] as String),
      ),
      isTrue,
    );
    expect(writes, ['done']);
    await inbox.drain(row: (_) => row, write: (_, _) async => writes.add('x'));
    expect(writes, ['done']);
  });

  test('life not ready: the press waits, saved, for the next drain', () async {
    var taken = [done('a')];
    final inbox = ReminderActionInbox(
      take: () async {
        final out = taken;
        taken = [];
        return out;
      },
    );
    expect(
      await inbox.drain(
        row: (_) => row,
        write: (_, _) async => throw StateError('local_host_required'),
      ),
      isFalse,
    );
    final writes = <Map>[];
    expect(
      await inbox.drain(
        row: (_) => row,
        write: (update, _) async => writes.add(update),
      ),
      isTrue,
    );
    expect(writes.single['status'], 'done');
  });

  test('a todo of another Space waits; a conflict is dropped', () async {
    var taken = [done('elsewhere'), done('a')];
    final inbox = ReminderActionInbox(
      take: () async {
        final out = taken;
        taken = [];
        return out;
      },
    );
    var calls = 0;
    await inbox.drain(
      row: (todo) => todo == 'a' ? row : null,
      write: (_, _) async {
        calls++;
        throw StateError('version_conflict');
      },
    );
    expect(calls, 1);
    // Opened in the Space that holds it, the waiting press applies.
    final writes = <String>[];
    await inbox.drain(
      row: (todo) => todo == 'elsewhere' ? {...row, 'id': todo} : null,
      write: (update, _) async => writes.add(update['id'] as String),
    );
    expect(writes, ['elsewhere']);
  });

  test('undo of a done this device did not write changes nothing', () async {
    var taken = <ReminderAction>[
      (
        todo: 'a',
        action: 'undo_done',
        at: DateTime.now(),
        due: due,
        until: null,
      ),
    ];
    final inbox = ReminderActionInbox(
      take: () async {
        final out = taken;
        taken = [];
        return out;
      },
    );
    final writes = <Map>[];
    await inbox.drain(
      row: (_) => {...row, 'status': 'done'},
      write: (update, _) async => writes.add(update),
    );
    expect(writes, isEmpty);
  });
}
