import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/call/call_records.dart';
import 'package:nova_mobile/call/call_task.dart';

import 'local_life_test.dart' show MemoryLifePersistence;

class _FlakyRead extends MemoryLifePersistence {
  bool readFails = false;
  @override
  Future<String?> read() async {
    if (readFails) throw StateError('keystore locked');
    return super.read();
  }
}

CallRecord _record(String id, {DateTime? at}) => CallRecord(
  id: id,
  incoming: id.isEmpty,
  startedAt: at ?? DateTime(2026, 11, 25, 9),
  status: CallStatus.completed,
  number: '+15555550100',
  result: 'done $id',
);

void main() {
  test('an outcome is cut to size and keeps only spoken lines', () {
    final record = CallRecord.fromOutcome(
      CallOutcome(
        CallStatus.completed,
        connectedMs: 61400,
        result: 'r' * 900,
        transcript: [
          CallCaption(true, '您好'),
          CallCaption(false, '  '),
          for (var i = 0; i < 80; i++) CallCaption(false, 'x' * 400),
        ],
      ),
      incoming: false,
      endedAt: DateTime(2026, 11, 25, 10, 1, 1),
      callee: '小店',
    );
    expect(record.connectedSeconds, 61);
    expect(record.startedAt, DateTime(2026, 11, 25, 9, 59, 59, 600));
    expect(record.result, hasLength(CallRecord.maxResult));
    expect(record.transcript.first, (true, '您好'));
    expect(record.transcript.length, lessThan(CallRecord.maxLines));
    expect(record.transcript.last.$2, hasLength(CallRecord.maxLine));
  });

  test('records survive a reopen, newest first, bounded', () async {
    final disk = MemoryLifePersistence();
    final store = CallRecordStore(disk, limit: 3);
    for (final id in ['a', 'b', 'c', 'd']) {
      await store.add(_record(id));
    }
    expect(store.records.map((r) => r.id), ['d', 'c', 'b']);
    final again = CallRecordStore(disk, limit: 3);
    await again.open();
    expect(again.records.map((r) => r.id), ['d', 'c', 'b']);
    expect(again.records.first.result, 'done d');
    expect(again.records.first.number, '+15555550100');
    expect(jsonDecode(disk.value!)['schema_version'], 1);
  });

  test('delete one, clear all', () async {
    final disk = MemoryLifePersistence();
    final store = CallRecordStore(disk);
    await store.add(_record('a'));
    await store.add(_record('b'));
    await store.remove('a');
    expect(store.records.map((r) => r.id), ['b']);
    await store.clear();
    expect(store.records, isEmpty);
    final again = CallRecordStore(disk);
    await again.open();
    expect(again.records, isEmpty);
  });

  test('a failed rewrite keeps the records it could not remove', () async {
    final disk = MemoryLifePersistence();
    final store = CallRecordStore(disk);
    await store.add(_record('a'));
    disk.fail = true;
    await expectLater(store.remove('a'), throwsStateError);
    await expectLater(store.clear(), throwsStateError);
    expect(store.records.map((r) => r.id), ['a']);
    disk.fail = false;
    await store.remove('a');
    expect(store.records, isEmpty);
  });

  test('an unreadable log opens empty and skips foreign rows', () async {
    final disk = MemoryLifePersistence()..value = '{nope';
    final store = CallRecordStore(disk);
    await store.open();
    expect(store.loaded, isTrue);
    expect(store.records, isEmpty);
    disk.value = jsonEncode({
      'records': [
        7,
        {'id': 'x'},
        _record('ok').toJson(),
      ],
    });
    final mixed = CallRecordStore(disk);
    await mixed.open();
    expect(mixed.records.map((r) => r.id), ['ok']);
  });

  test('a log the keystore cannot read now is never overwritten', () async {
    final disk = _FlakyRead();
    await CallRecordStore(disk).add(_record('old'));
    disk.readFails = true;
    final store = CallRecordStore(disk);
    await store.open();
    expect(store.damaged, isTrue);
    await expectLater(store.add(_record('new')), throwsStateError);
    expect(disk.value, contains('old'));
    // Once it reads again, the new record joins the old ones.
    disk.readFails = false;
    await store.add(_record('new'));
    expect(store.records.map((r) => r.id), ['new', 'old']);
  });
}
