import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/ledger.dart';
import 'package:nova_mobile/ledger/primitives.dart' show textHash;
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/memory/local_memory_tools.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'agent_core_test.dart' show MemoryPersistence;

void main() {
  late LocalMemoryStore store;
  late MemoryPersistence persistence;
  setUp(() async {
    persistence = MemoryPersistence();
    store = LocalMemoryStore(persistence);
    await store.open();
    addTearDown(() => store.close());
  });
  Future<LocalMemoryEntry> save(String text, {String kind = 'fact'}) =>
      store.save(
        kind: kind,
        text: text,
        quote: text,
        userUtterance: 'Remember: $text',
      );

  test('the user adds and corrects memories by hand', () async {
    final own = await store.addManual('  回复尽量简短  ', kind: 'preference');
    expect(own.text, '回复尽量简短');
    expect(own.quote, '回复尽量简短');
    expect(own.origin, isNull);
    expect(() => store.addManual('   '), throwsA(isA<LocalMemoryFailure>()));
    expect(
      () => store.addManual('x' * 201),
      throwsA(isA<LocalMemoryFailure>()),
    );

    var fenced = 0;
    store.addForgetListener(() => fenced++);
    final edited = await store.update(own.id, '回复简短，先说结论');
    expect(edited.id, own.id);
    expect(edited.createdAt, own.createdAt);
    expect(edited.quote, '回复简短，先说结论', reason: 'own words are the quote');
    expect(store.active.single.text, '回复简短，先说结论');
    expect(fenced, 1, reason: 'the old wording is revoked');
    expect(store.recall('尽量'), isEmpty);
    // The old wording leaves the ledger: the edit redacts the earlier put.
    expect(persistence.value, isNot(contains('回复尽量简短')));

    // A corrected observation belongs to the user from now on.
    final seen = await store.saveObserved(
      text: '住在杭州',
      quote: '我在杭州',
      source: 'msg-1',
    );
    final mine = await store.update(seen!.id, '住在杭州西湖区');
    expect(mine.origin, isNull);
    expect(mine.source, 'msg-1', reason: 'the source survives the edit');
    expect(mine.quote, '我在杭州');
    expect(mine.createdAt, seen.createdAt);
    expect(persistence.value, isNot(contains('"text":"住在杭州"')));
    expect(await store.retireObserved({'msg-1'}), 0);

    await store.forget(own.id);
    expect(
      () => store.update(own.id, 'again'),
      throwsA(isA<LocalMemoryFailure>()),
    );
    expect(
      LocalMemoryEntry.fromJson(store.active.single.toJson()).text,
      '住在杭州西湖区',
    );
  });

  test(
    'save recall forget erase quote and survive atomic file restart',
    () async {
      final directory = await Directory.systemTemp.createTemp('local-memory-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/local_memory.json');
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      final entry = await save('I prefer green tea', kind: 'preference');
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      expect(store.recall('GREEN tea').single.id, entry.id);
      await store.forget(entry.id);
      expect(store.recall('tea'), isEmpty);
      expect(store.summary(), isEmpty);
      // The ledger file: the forget redacted the earlier put (§6).
      final raw = await file.readAsString();
      expect(raw, isNot(contains('green tea')));
      final data = jsonDecode(raw);
      // The put, its forget, and the forgotten fence on the name's key (§8).
      expect(data['ops'].map((op) => op['type']), [
        'entry.put',
        'entry.forget',
        'entry.put',
        'entry.forget',
      ]);
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      expect(store.recall('tea'), isEmpty);
      await store.forget(entry.id); // Tombstones remain idempotent.
      expect(await File('${file.path}.pending').exists(), isFalse);
    },
  );

  test(
    'FileLifePersistence removes its pending snapshot on rename failure',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'memory-write-failure-',
      );
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/local_memory.json');
      await Directory(
        file.path,
      ).create(); // Writing succeeds, atomic rename fails.
      await expectLater(
        FileLifePersistence(file).write('private secret'),
        throwsA(isA<FileSystemException>()),
      );
      expect(await root.list().where((f) => f is File).toList(), isEmpty);
    },
  );

  test(
    'restart and forget purge only exact ledger crash-leftover snapshots',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'memory-crash-pending-',
      );
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/local_memory.json');
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      const secret = 'private orchid secret';
      final entry = await save(secret);
      final snapshot = await file.readAsString();
      await store.close();
      const uuid = '01234567-89ab-4cde-8fab-0123456789ab';
      final pending = File('${file.path}.$uuid.pending');
      await pending.writeAsString(snapshot); // Simulate death before rename.
      final unrelated = [
        File('${file.path}.pending'),
        File('${file.path}.not-a-uuid.pending'),
        File('${file.path}.$uuid.pending.keep'),
        File('${root.path}/other.json.$uuid.pending'),
      ];
      for (final other in unrelated) {
        await other.writeAsString('unrelated');
      }
      final target = File('${root.path}/sentinel');
      await target.writeAsString('unrelated');
      final link = Link(
        '${file.path}.11234567-89ab-4cde-8fab-0123456789ab.pending',
      );
      await link.create(target.path);
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      expect(await pending.exists(), false);
      // Also purge crash leftovers on forget, including idempotent forget.
      await pending.writeAsString(snapshot);
      await store.forget(entry.id);
      expect(await pending.exists(), false);
      await pending.writeAsString(snapshot);
      await store.forget(entry.id);
      expect(await pending.exists(), false);
      expect(await link.exists(), true);
      for (final other in unrelated) {
        expect(await other.readAsString(), 'unrelated');
      }
      await for (final entity in root.list(followLinks: false)) {
        if (entity is File) {
          expect(await entity.readAsString(), isNot(contains(secret)));
        }
      }
    },
  );

  test(
    'open and every forget purge only this Space orphan result files',
    () async {
      final root = await Directory.systemTemp.createTemp('memory-transfers-');
      addTearDown(() => root.delete(recursive: true));
      final space = Directory('${root.path}/spaces/one');
      final transfers = Directory('${space.path}/ModelTransfers');
      await transfers.create(recursive: true);
      final other = File('${root.path}/spaces/two/ModelTransfers/other.result');
      await other.parent.create(recursive: true);
      await other.writeAsString('other Space');
      final result = File('${transfers.path}/orphan.result');
      final request = File('${transfers.path}/active.request');
      await request.writeAsString('active request');
      await result.writeAsString('sensitive orphan');
      await store.close();
      store = LocalMemoryStore(
        FileLifePersistence(File('${space.path}/local_memory.json')),
      );
      await store.open();
      expect(await result.exists(), false);
      expect(await request.exists(), true);
      expect(await other.exists(), true);
      final entry = await save('tea');
      await result.writeAsString('another sensitive orphan');
      await store.forget(entry.id);
      expect(await result.exists(), false);
      // An already-forgotten id still purges newly orphaned results.
      await result.writeAsString('late orphan');
      await store.forget(entry.id);
      expect(await result.exists(), false);
      expect(store.recoveryCleanupError, isNull);
    },
  );

  test(
    'orphan cleanup failure is diagnostic and never prevents forget',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'memory-transfer-failure-',
      );
      addTearDown(() => root.delete(recursive: true));
      await File(
        '${root.path}/ModelTransfers',
      ).writeAsString('not a directory');
      await store.close();
      store = LocalMemoryStore(
        FileLifePersistence(File('${root.path}/local_memory.json')),
      );
      await store.open();
      expect(store.available, true);
      expect(store.recoveryCleanupError, 'memory_recovery_cleanup_failed');
      final entry = await save('tea');
      final result = await executeLocalMemoryTool(store, 'memory_forget', {
        'id': entry.id,
      }, userUtterance: null);
      expect(result['status'], 'committed');
      expect(result['warning'], 'memory_recovery_cleanup_failed');
      expect(store.recall('tea'), isEmpty);
    },
  );

  test('quote requires exact current utterance and fails closed', () async {
    for (final utterance in <String?>[
      null,
      '',
      'tool returned green tea',
      'TEA',
    ]) {
      final result = await executeLocalMemoryTool(store, 'memory_remember', {
        'kind': 'preference',
        'text': 'tea',
        'quote': 'I like tea',
      }, userUtterance: utterance);
      expect(result['error'], 'invalid_source_quote');
    }
    final result = await executeLocalMemoryTool(store, 'memory_remember', {
      'kind': 'fact',
      'text': 'tea',
      'quote': '',
    }, userUtterance: 'tea');
    expect(result['error'], 'invalid_source_quote');
    expect(store.summary(), isEmpty);
  });

  test(
    '200 active entries refuse rather than evict; forgetting frees capacity',
    () async {
      for (var i = 0; i < 200; i++) {
        await save('entry $i');
      }
      await expectLater(
        save('entry overflow'),
        throwsA(
          isA<LocalMemoryFailure>().having(
            (e) => e.code,
            'code',
            'memory_full',
          ),
        ),
      );
      expect(store.recall('entry', limit: 300), hasLength(200));
      await store.forget(store.recall('entry').first.id);
      await save('entry replacement');
      expect(store.recall('entry', limit: 300), hasLength(200));
    },
  );

  test(
    'text bound, kind validation and conservative normalized overlap',
    () async {
      await expectLater(save('x' * 201), throwsA(isA<LocalMemoryFailure>()));
      await expectLater(
        save('tea', kind: 'trait'),
        throwsA(isA<LocalMemoryFailure>()),
      );
      await save('Tea and 咖啡');
      expect(store.recall('ＴＥＡ other words here'), hasLength(1));
      expect(store.recall('tea other words here extra'), isEmpty);
      expect(store.recall('咖啡'), hasLength(1));
      expect(store.recall('x'), isEmpty);
    },
  );

  test('bounded data summary puts newest preferences before facts', () async {
    await save('old preference', kind: 'preference');
    await save('new <preference>', kind: 'preference');
    await save('newest fact');
    final summary = store.summary();
    expect(summary.length, lessThanOrEqualTo(600));
    expect(summary, isNot(contains('<')));
    final items = jsonDecode(summary) as List;
    expect(items.map((e) => e['text']), [
      'new <preference>',
      'old preference',
      'newest fact',
    ]);
    expect(store.summary(maxChars: 50).length, lessThanOrEqualTo(50));
    expect(store.summary(maxChars: 1), '');
  });

  test('corrupt file stays unavailable and preserves original bytes', () async {
    final directory = await Directory.systemTemp.createTemp(
      'corrupt-local-memory-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/local_memory.json');
    for (final raw in ['{broken', '{"schema_version":1,"entries":[{}]}']) {
      await file.writeAsString(raw);
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      expect(store.summary(), isEmpty);
      await expectLater(save('new memory'), throwsA(isA<LocalMemoryFailure>()));
      expect(await file.readAsString(), raw);
      expect(await File('${file.path}.pending').exists(), isFalse);
      expect((await directory.list().toList()), hasLength(1));
      for (final name in [
        'memory_remember',
        'memory_recall',
        'memory_forget',
      ]) {
        final args = switch (name) {
          'memory_remember' => {'kind': 'fact', 'text': 'tea', 'quote': 'tea'},
          'memory_recall' => {'query': 'tea'},
          _ => {'id': 'missing'},
        };
        expect(
          (await executeLocalMemoryTool(
            store,
            name,
            args,
            userUtterance: 'tea',
          ))['error'],
          'memory_unavailable',
        );
      }
      expect(await file.readAsString(), raw);
    }
  });

  test(
    'only explicit reset quarantines exact corrupt bytes before replacement',
    () async {
      final directory = await Directory.systemTemp.createTemp('memory-reset-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/local_memory.json');
      final bytes = [0xff, 0xfe, 123, 0];
      await file.writeAsBytes(bytes);
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      expect(store.available, false);
      expect(await file.readAsBytes(), bytes);
      await store.resetUnavailable();
      final copies = await directory
          .list()
          .where((f) => f.path.contains('.corrupt-'))
          .toList();
      expect(copies, hasLength(1));
      expect(await File(copies.single.path).readAsBytes(), bytes);
      await save('new memory');
      expect(store.recall('memory'), hasLength(1));
    },
  );

  test(
    'close drains a started write and rejects later saves and reads',
    () async {
      final blocking = _BlockingPersistence();
      await store.close();
      store = LocalMemoryStore(blocking);
      await store.open();
      final saving = save('tea');
      await blocking.started.future;
      final closing = store.close();
      expect(store.available, false);
      blocking.release.complete();
      await saving;
      await closing;
      final original = await blocking.read();
      expect(store.recall('tea'), isEmpty);
      await expectLater(save('other'), throwsA(isA<LocalMemoryFailure>()));
      await expectLater(store.forget('id'), throwsA(isA<LocalMemoryFailure>()));
      expect(await blocking.read(), original);
      final reopened = LocalMemoryStore(blocking);
      await reopened.open();
      expect(reopened.recall('tea'), hasLength(1));
    },
  );

  test('forget waits for all live consumer fences before confirming', () async {
    final entry = await save('tea');
    final started = Completer<void>(), release = Completer<void>();
    store.addForgetListener(() async {
      started.complete();
      await release.future;
    });
    var completed = false;
    final forgetting = store.forget(entry.id).then((_) => completed = true);
    await started.future;
    expect(store.recall('tea'), isEmpty);
    expect(completed, false);
    release.complete();
    await forgetting;
    expect(completed, true);
  });

  test(
    'hung forget listener times out without blocking writes or retirement',
    () async {
      final entry = await save('tea');
      final started = Completer<void>();
      final hung = Completer<void>();
      var otherFenced = false;
      store.addForgetListener(() {
        started.complete();
        return hung.future;
      });
      store.addForgetListener(() => otherFenced = true);
      final forgetting = executeLocalMemoryTool(store, 'memory_forget', {
        'id': entry.id,
      }, userUtterance: null);
      await started.future;
      final saving = save('new tea');
      final result = await forgetting.timeout(const Duration(seconds: 6));
      expect(result['status'], 'committed');
      expect(result['invalidation_warning'], 'memory_invalidation_timeout');
      expect(otherFenced, true);
      final next = await saving;
      await store.close();
      final reopened = LocalMemoryStore(persistence);
      await reopened.open().timeout(const Duration(seconds: 1));
      await reopened.forget(next.id);
      expect(reopened.summary(), isEmpty);
      hung.complete();
    },
  );

  test(
    'throwing forget listener reports a text-free committed diagnostic',
    () async {
      final entry = await save('tea');
      var fenced = false;
      store.addForgetListener(() => throw StateError('private secret'));
      store.addForgetListener(() => fenced = true);
      final result = await executeLocalMemoryTool(store, 'memory_forget', {
        'id': entry.id,
      }, userUtterance: null);
      expect(result['status'], 'committed');
      expect(result['invalidation_warning'], 'memory_invalidation_failed');
      expect(jsonEncode(result), isNot(contains('private secret')));
      expect(fenced, true);
    },
  );

  test(
    'second live owner cannot purge or overwrite a mid-rename save',
    () async {
      final root = await Directory.systemTemp.createTemp('memory-live-owner-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/local_memory.json');
      final blocking = _BeforeRenamePersistence(file);
      await store.close();
      store = LocalMemoryStore(blocking);
      await store.open();
      final saving = save('first tea');
      await blocking.started.future;
      expect(await blocking.pending!.exists(), true);
      final second = LocalMemoryStore(
        FileLifePersistence(File('${root.path}/./local_memory.json')),
      );
      await second.open();
      expect(second.available, false);
      await expectLater(
        second.resetUnavailable(),
        throwsA(isA<LocalMemoryFailure>()),
      );
      expect(
        (await executeLocalMemoryTool(second, 'memory_remember', {
          'kind': 'fact',
          'text': 'other tea',
          'quote': 'tea',
        }, userUtterance: 'tea'))['error'],
        'memory_unavailable',
      );
      // Even closing a rejected store must not retire the real owner.
      await second.close();
      final third = LocalMemoryStore(FileLifePersistence(file));
      await third.open();
      expect(third.available, false);
      await third.close();
      expect(await blocking.pending!.exists(), true);
      blocking.release.complete();
      await saving; // Real atomic rename must still succeed.
      await save('second tea');
      await store.close();
      final reopened = LocalMemoryStore(FileLifePersistence(file));
      await reopened.open();
      addTearDown(reopened.close);
      expect(reopened.recall('tea').map((e) => e.text), [
        'second tea',
        'first tea',
      ]);
    },
  );

  for (final aliasKind in ['symlink', 'case']) {
    test(
      '$aliasKind alias cannot own ledger or delete mid-rename pending file',
      () async {
        final root = await Directory.systemTemp.createTemp('memory-alias-');
        addTearDown(() => root.delete(recursive: true));
        final real = await Directory('${root.path}/RealSpace').create();
        final alias = Directory(
          '${root.path}/${aliasKind == 'symlink' ? 'SpaceAlias' : 'realspace'}',
        );
        if (aliasKind == 'symlink') {
          await Link(alias.path).create(real.path);
        } else if (!await alias.exists() ||
            !await FileSystemEntity.identical(real.path, alias.path)) {
          markTestSkipped(
            'Temporary filesystem is case-sensitive; no case alias exists.',
          );
          return;
        }
        final file = File('${real.path}/new/sub/local_memory.json');
        final aliasedFile = File('${alias.path}/new/sub/local_memory.json');
        final blocking = _BeforeRenamePersistence(file);
        await store.close();
        store = LocalMemoryStore(blocking);
        await store
            .open(); // The ledger and its immediate parents do not exist yet.
        final saving = save('alias tea');
        addTearDown(() async {
          if (!blocking.release.isCompleted) blocking.release.complete();
          await saving;
        });
        await blocking.started.future;
        final second = LocalMemoryStore(FileLifePersistence(aliasedFile));
        await second.open();
        expect(second.available, false);
        await second.close();
        // Lower-level cleanup must also protect a writer registered via an alias.
        await FileLifePersistence(aliasedFile).purgeAbandonedPendingFiles();
        expect(await blocking.pending!.exists(), true);
        blocking.release.complete();
        await saving;
        await store.close();
        final reopened = LocalMemoryStore(FileLifePersistence(aliasedFile));
        await reopened.open();
        addTearDown(reopened.close);
        expect(reopened.available, true);
        expect(reopened.recall('tea').single.text, 'alias tea');
      },
    );
  }

  test('pending cleanup never removes a registered in-process write', () async {
    final root = await Directory.systemTemp.createTemp(
      'memory-active-pending-',
    );
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/local_memory.json');
    final blocking = _BeforeRenamePersistence(file);
    final writing = blocking.write('snapshot');
    await blocking.started.future;
    // Defensive lower-level protection, even for a different persistence object.
    await FileLifePersistence(file).purgeAbandonedPendingFiles();
    expect(await blocking.pending!.exists(), true);
    blocking.release.complete();
    await writing;
    expect(await file.readAsString(), 'snapshot');
  });

  test('reopen same path waits for retired writer before reading', () async {
    final directory = await Directory.systemTemp.createTemp(
      'memory-retirement-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/local_memory.json');
    final blocking = _BlockingFilePersistence(file);
    store = LocalMemoryStore(blocking);
    await store.open();
    final saving = save('first tea');
    await blocking.started.future;
    final closing = store.close(); // UI disposal does not await this future.
    final reopened = LocalMemoryStore(FileLifePersistence(File(file.path)));
    var opened = false;
    final opening = reopened.open().then((_) => opened = true);
    await Future<void>.delayed(Duration.zero);
    expect(opened, false);
    blocking.release.complete();
    await Future.wait([saving, closing, opening]);
    await reopened.save(
      kind: 'fact',
      text: 'second tea',
      quote: 'tea',
      userUtterance: 'tea',
    );
    await reopened.close();
    final finalStore = LocalMemoryStore(FileLifePersistence(file));
    await finalStore.open();
    expect(finalStore.recall('tea').map((e) => e.text), [
      'second tea',
      'first tea',
    ]);
    expect(
      await directory.list().where((f) => f.path.endsWith('.pending')).toList(),
      isEmpty,
    );
  });

  test(
    'recall JSON budget drops oldest whole entries, omitting quotes',
    () async {
      for (var i = 0; i < 5; i++) {
        await store.save(
          kind: 'fact',
          text: 'tea $i${'\u0001' * 195}',
          quote: 'q' * 1000,
          userUtterance: 'q' * 1000,
        );
      }
      final result = await executeLocalMemoryTool(store, 'memory_recall', {
        'query': 'tea',
      }, userUtterance: null);
      expect(jsonEncode(result).length, lessThanOrEqualTo(2800));
      expect(result['truncated'], true);
      final entries = result['entries'] as List;
      expect(entries, isNotEmpty);
      expect(entries.first['text'], startsWith('tea 4'));
      expect(entries.every((e) => !(e as Map).containsKey('quote')), true);
    },
  );

  test('unknown schema and unreadable file fail closed', () async {
    await persistence.write('{"schema_version":2,"entries":[]}');
    await store.close();
    store = LocalMemoryStore(persistence);
    await store.open();
    await expectLater(save('tea'), throwsA(isA<LocalMemoryFailure>()));
    final unavailable = LocalMemoryStore(_FailingPersistence());
    await unavailable.open();
    expect(unavailable.recall('tea'), isEmpty);
    expect(
      (await executeLocalMemoryTool(unavailable, 'memory_remember', {
        'kind': 'fact',
        'text': 'tea',
        'quote': 'tea',
      }, userUtterance: 'tea'))['error'],
      'memory_unavailable',
    );
  });

  test('failed write never reports committed or publishes memory', () async {
    final unavailable = LocalMemoryStore(_FailingPersistence(readable: true));
    await unavailable.open();
    expect(
      (await executeLocalMemoryTool(unavailable, 'memory_remember', {
        'kind': 'fact',
        'text': 'tea',
        'quote': 'tea',
      }, userUtterance: 'tea'))['status'],
      'rejected',
    );
    expect(unavailable.recall('tea'), isEmpty);
  });

  test('concurrent saves serialize without losing entries', () async {
    await Future.wait(List.generate(20, (i) => save('entry $i')));
    await store.close();
    final reopened = LocalMemoryStore(persistence);
    await reopened.open();
    addTearDown(reopened.close);
    expect(reopened.recall('entry', limit: 50), hasLength(20));
  });

  test('a seeded persona keeps its own createdAt across reopen', () async {
    final directory = await Directory.systemTemp.createTemp('local-persona-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/local_memory.json');
    await store.close();
    store = LocalMemoryStore(FileLifePersistence(file));
    await store.open();
    final anchor = DateTime.parse('2026-10-01T08:30:00+08:00');
    final precise = DateTime.utc(2026, 9, 30, 1, 2, 3, 4, 5);
    await store.seedPersona([
      LocalMemoryEntry(
        id: 'persona:nova:rain',
        kind: 'fact',
        text: 'NearSide likes rain',
        quote: 'I like rain',
        createdAt: anchor,
      ),
      LocalMemoryEntry(
        id: 'persona:nova:tea',
        kind: 'preference',
        text: 'NearSide likes tea',
        quote: 'I like tea',
        createdAt: precise,
      ),
    ]);
    await store.close();
    store = LocalMemoryStore(FileLifePersistence(file));
    await store.open();
    final seeded = {for (final e in store.active) e.id: e.createdAt};
    expect(seeded['persona:nova:rain'], anchor.toUtc());
    expect(seeded['persona:nova:tea'], precise);
  });

  group('observed memories', () {
    const observed = LocalMemoryEntry.observedOrigin;

    /// Whether an extraction commit in the private ledger receipted [ref].
    bool receipted(String ref) =>
        (jsonDecode(persistence.value!)['ops'] as List).any(
          (op) =>
              op['type'] == 'extract.commit' &&
              (op['body']['sources'] as List).any((s) => s['ref'] == ref),
        );

    Map<String, dynamic> json({Map<String, dynamic> extra = const {}}) => {
      'id': 'a',
      'kind': 'fact',
      'text': 't',
      'quote': 'q',
      'createdAt': '2026-01-01T00:00:00Z',
      'forgottenAt': null,
      ...extra,
    };

    test('toJson omits origin and source when null, fromJson reads them', () {
      final plain = LocalMemoryEntry.fromJson(json());
      expect(plain.origin, isNull);
      expect(plain.source, isNull);
      expect(plain.toJson().containsKey('origin'), isFalse);
      expect(plain.toJson().containsKey('source'), isFalse);
      final entry = LocalMemoryEntry.fromJson(
        json(extra: {'origin': observed, 'source': 'local:chat:1'}),
      );
      expect(entry.origin, observed);
      expect(entry.source, 'local:chat:1');
      expect(entry.toJson()['origin'], observed);
      expect(entry.toJson()['source'], 'local:chat:1');
    });

    test('fromJson rejects another origin or a source over 512 chars', () {
      expect(
        () => LocalMemoryEntry.fromJson(json(extra: {'origin': 'user'})),
        throwsFormatException,
      );
      expect(
        () => LocalMemoryEntry.fromJson(
          json(extra: {'origin': observed, 'source': 'x' * 513}),
        ),
        throwsFormatException,
      );
      expect(
        LocalMemoryEntry.fromJson(
          json(extra: {'origin': observed, 'source': 'x' * 512}),
        ).source,
        hasLength(512),
      );
    });

    test('a ledger written without the fields still loads', () async {
      final legacy = MemoryPersistence()
        ..value = jsonEncode({
          'schema_version': 1,
          'entries': [json()],
        });
      final reopened = LocalMemoryStore(legacy);
      await reopened.open();
      addTearDown(reopened.close);
      expect(reopened.available, isTrue);
      expect(reopened.active.single.origin, isNull);
    });

    test('saveObserved saves a fact with origin and source', () async {
      final entry = await store.saveObserved(
        text: '手冲咖啡',
        quote: '周末都在家练手冲咖啡',
        source: 'local:chat:1',
      );
      expect(entry, isNotNull);
      expect(entry!.kind, 'fact');
      expect(entry.origin, observed);
      expect(entry.source, 'local:chat:1');
      expect(store.active.single.id, entry.id);
      expect(store.recall('手冲').single.id, entry.id);
    });

    test('saveObserved declines duplicates after normalisation', () async {
      expect(
        await store.saveObserved(text: 'Rust Dev', quote: 'q', source: 's'),
        isNotNull,
      );
      expect(
        await store.saveObserved(text: 'rust dev', quote: 'q', source: 's2'),
        isNull,
      );
      expect(
        await store.saveObserved(
          text: 'ＲＵＳＴ\u3000ＤＥＶ',
          quote: 'q',
          source: 's3',
        ),
        isNull,
      );
      // Also against a memory the user saved.
      await save('green tea');
      expect(
        await store.saveObserved(text: 'GREEN TEA', quote: 'q', source: 's'),
        isNull,
      );
      expect(store.active, hasLength(2));
    });

    test('saveObserved declines empty, over-long and unavailable', () async {
      expect(
        await store.saveObserved(text: ' ', quote: 'q', source: 's'),
        isNull,
      );
      expect(
        await store.saveObserved(text: 't', quote: ' ', source: 's'),
        isNull,
      );
      expect(
        await store.saveObserved(text: '字' * 201, quote: 'q', source: 's'),
        isNull,
      );
      expect(
        await store.saveObserved(text: '字' * 200, quote: 'q', source: 's'),
        isNotNull,
      );
      final unreadable = LocalMemoryStore(MemoryPersistence());
      addTearDown(unreadable.close);
      expect(
        await unreadable.saveObserved(text: 't', quote: 'q', source: 's'),
        isNull,
      );
      await store.close();
      expect(
        await store.saveObserved(text: 'late', quote: 'q', source: 's'),
        isNull,
      );
    });

    test('observe reports a tri-state and never throws', () async {
      expect(
        await store.observe(text: 'a', quote: 'q', source: 's'),
        ObservedSave.saved,
      );
      expect(
        await store.observe(text: 'A', quote: 'q', source: 's2'),
        ObservedSave.duplicate,
      );
      expect(
        await store.observe(text: ' ', quote: 'q', source: 's'),
        ObservedSave.invalid,
      );
      await store.close();
      expect(
        await store.observe(text: 'late', quote: 'q', source: 's'),
        ObservedSave.failed,
      );
    });

    // §8: model-written memories are no longer capped or evicted.
    test('observed entries are not capped and nothing is evicted', () async {
      final retired = <int>[];
      store.addRetireListener(() => retired.add(1));
      for (var i = 0; i < 50; i++) {
        await store.saveObserved(text: 'item $i', quote: 'q', source: 's$i');
      }
      expect(store.active, hasLength(50));
      expect(retired, isEmpty);
      expect(
        await store.observe(text: 'item 50', quote: 'q', source: 's50'),
        ObservedSave.saved,
      );
      expect(store.active, hasLength(51));
      expect(store.active.first.text, 'item 0');
      expect(store.active.last.text, 'item 50');
      expect(retired, isEmpty);
    });

    test('explicit saves ignore how many observed memories exist', () async {
      for (var i = 0; i < 50; i++) {
        await store.saveObserved(text: 'item $i', quote: 'q', source: 's$i');
      }
      for (var i = 0; i < 200; i++) {
        await save('mine $i');
      }
      await expectLater(
        save('one too many'),
        throwsA(
          isA<LocalMemoryFailure>().having(
            (e) => e.code,
            'code',
            'memory_full',
          ),
        ),
      );
      // Observed entries are not crowded out by the full explicit set.
      expect(
        await store.observe(text: 'still fine', quote: 'q', source: 'x'),
        ObservedSave.saved,
      );
      expect(store.active.where((e) => e.origin == observed), hasLength(51));
    });

    test('recall and summary put explicit memories before observed', () async {
      await store.saveObserved(text: 'tea noticed', quote: 'q', source: 's1');
      await save('tea explicit');
      await store.saveObserved(text: 'tea noticed 2', quote: 'q', source: 's2');
      expect(store.recall('tea').map((e) => e.text), [
        'tea explicit',
        'tea noticed 2',
        'tea noticed',
      ]);
      expect(jsonDecode(store.summary()).map((e) => e['text']).toList(), [
        'tea explicit',
        'tea noticed 2',
        'tea noticed',
      ]);
    });

    test(
      'retireObserved is silent: no forget listeners, no transfer fence',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final calls = <String>[];
        const channel = MethodChannel('nova/space_scope');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );
        final directory = await Directory.systemTemp.createTemp(
          'local-silent-',
        );
        addTearDown(() => directory.delete(recursive: true));
        await store.close();
        store = LocalMemoryStore(
          FileLifePersistence(File('${directory.path}/local_memory.json')),
        );
        await store.open();
        var forgets = 0, retires = 0;
        store.addForgetListener(() => forgets++);
        store.addRetireListener(() => retires++);
        await store.saveObserved(text: 'alpha', quote: 'q', source: 's1');
        await store.saveObserved(text: 'beta', quote: 'q', source: 's1');
        calls.clear();
        expect(await store.retireObserved({'s1'}), 2);
        expect(forgets, 0);
        expect(retires, 1);
        expect(calls, isEmpty);
        expect(store.active, isEmpty);
        // An explicit forget still fences.
        final mine = await save('mine');
        await store.forget(mine.id);
        expect(forgets, 1);
        expect(calls, ['invalidateModelTransfers']);
      },
    );

    test('an observed memory survives reopen from disk', () async {
      final directory = await Directory.systemTemp.createTemp(
        'local-observed-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/local_memory.json');
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      await store.saveObserved(
        text: '后端开发',
        quote: '我做后端开发',
        source: 'local:c:1',
      );
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      final entry = store.active.single;
      expect(entry.origin, observed);
      expect(entry.source, 'local:c:1');
      expect(entry.quote, '我做后端开发');
    });

    test(
      'retireObserved forgets only observed entries of those sources',
      () async {
        final a = await store.saveObserved(
          text: 'alpha',
          quote: 'q',
          source: 's1',
        );
        await store.saveObserved(text: 'beta', quote: 'q', source: 's2');
        await store.saveObserved(text: 'gamma', quote: 'q', source: 's1');
        final mine = await store.save(
          kind: 'fact',
          text: 'delta',
          quote: 's1',
          userUtterance: 's1',
        );
        expect(mine.source, isNull);
        expect(await store.retireObserved({'s1'}), 2);
        expect(store.active.map((e) => e.text), ['beta', 'delta']);
        expect(await store.retireObserved({'s1'}), 0);
        expect(await store.retireObserved({}), 0);
        expect(store.recall('alpha'), isEmpty);
        expect(a, isNotNull);
      },
    );

    test('retired observed entries stay invisible; none are evicted', () async {
      final directory = await Directory.systemTemp.createTemp(
        'local-observed-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/local_memory.json');
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      final alpha = await store.saveObserved(
        text: 'alpha',
        quote: 'quote',
        source: 's1',
      );
      expect(await store.retireObserved({'s1'}), 1);
      for (var i = 0; i < 51; i++) {
        await store.saveObserved(text: 'item $i', quote: 'q', source: 'e$i');
      }
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      expect(store.active, hasLength(51));
      expect(store.active.any((e) => e.text == 'alpha'), isFalse);
      expect(store.recall('alpha'), isEmpty);
      await expectLater(store.forget(alpha!.id), throwsA(anything));
      // A retired entry may be written again.
      expect(
        await store.observe(text: 'alpha', quote: 'again', source: 's9'),
        ObservedSave.saved,
      );
      expect(store.active.singleWhere((e) => e.id == alpha.id).quote, 'again');
    });

    test('a legacy v1 file migrates with every row, tombstones too', () async {
      final directory = await Directory.systemTemp.createTemp(
        'local-observed-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/local_memory.json');
      await file.writeAsString(
        jsonEncode({
          'schema_version': 1,
          'entries': [
            {
              'id': 'old',
              'kind': 'fact',
              'text': '',
              'quote': '',
              'createdAt': '2026-11-01T00:00:00Z',
              'forgottenAt': '2026-11-02T00:00:00Z',
              'origin': 'observed',
              'source': 's1',
            },
            {
              'id': 'mine',
              'kind': 'fact',
              'text': '',
              'quote': '',
              'createdAt': '2026-11-01T00:00:00Z',
              'forgottenAt': '2026-11-02T00:00:00Z',
            },
          ],
        }),
      );
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      expect(store.available, isTrue);
      expect(store.active, isEmpty);
      final data = jsonDecode(await file.readAsString());
      expect(data['ops'].single['type'], 'import');
      final rows = data['ops'].single['body']['memory'] as List;
      expect(rows.map((e) => e['id']), ['old', 'mine']);
      expect(rows.map((e) => e['deleted']), ['user', 'user']);
      // Both tombstones are kept: forgetting them again is idempotent.
      await store.forget('old');
      await store.forget('mine');
    });
    test('a forgotten observed memory stays refused after restart', () async {
      final directory = await Directory.systemTemp.createTemp(
        'local-observed-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/local_memory.json');
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      final entry = await store.saveObserved(
        text: '手冲咖啡',
        quote: '周末练手冲咖啡',
        source: 's1',
      );
      await store.forget(entry!.id);
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      expect(await file.readAsString(), isNot(contains('手冲咖啡')));
      expect(
        await store.observe(text: '手冲咖啡', quote: 'again', source: 's2'),
        ObservedSave.duplicate,
      );
      expect(store.active, isEmpty);
      await store.forget(entry.id); // The tombstone is still there.
    });

    test('a re-observation under the same key writes nothing', () async {
      final first = await store.saveObserved(
        text: 'rust dev',
        quote: 'q1',
        source: 's1',
      );
      final ops = (jsonDecode(persistence.value!)['ops'] as List).length;
      // Differs from every live text after normalisation, same §2 fold key.
      expect(
        await store.observe(text: 'Rust  Dev', quote: 'q2', source: 's2'),
        ObservedSave.duplicate,
      );
      expect(jsonDecode(persistence.value!)['ops'], hasLength(ops));
      final entry = store.active.single;
      expect(entry.id, first!.id);
      expect(entry.text, 'rust dev');
      expect(entry.quote, 'q1');
      expect(entry.source, 's1');
    });

    test(
      'observeBatch commits one extraction with a receipt per source',
      () async {
        final long = '我周末都在家练手冲咖啡${'。' * 700}';
        final results = await store.observeBatch(
          sources: [(ref: 'm1', text: long), (ref: 'm2', text: '没什么')],
          items: [
            (text: '手冲咖啡', quote: '周末都在家练手冲咖啡', sources: ['m1']),
            (text: '手冲 咖啡', quote: 'q', sources: ['m1']),
            (text: '手冲咖啡 ', quote: 'q', sources: ['m2']),
            (text: 'x', quote: 'q', sources: ['elsewhere']),
            (text: ' ', quote: 'q', sources: ['m2']),
          ],
        );
        expect(results, [
          ObservedSave.saved,
          ObservedSave.saved,
          ObservedSave.duplicate,
          ObservedSave.invalid,
          ObservedSave.invalid,
        ]);
        expect(receipted('m1'), isTrue);
        expect(receipted('m2'), isTrue);
        expect(receipted('elsewhere'), isFalse);
        final ops = jsonDecode(persistence.value!)['ops'] as List;
        final commit = ops.single;
        expect(commit['type'], 'extract.commit');
        expect(commit['by'], 'model');
        expect(commit['body']['sources'], [
          {'ref': 'm1', 'hash': textHash(LocalMemoryStore.privateSpace, long)},
          {'ref': 'm2', 'hash': textHash(LocalMemoryStore.privateSpace, '没什么')},
        ]);
        expect(commit['body']['puts'], hasLength(2));
        final saved = store.active.first;
        expect(saved.origin, observed);
        expect(saved.source, 'm1');
        expect(saved.quote, '周末都在家练手冲咖啡');
        // Receipted sources are done: their items are duplicates, the rest
        // is committed.
        final again = await store.observeBatch(
          sources: [(ref: 'm1', text: long), (ref: 'm3', text: '学古诗词朗诵')],
          items: [
            (text: '早起', quote: 'q', sources: ['m1']),
            (text: '古诗词', quote: '学古诗词朗诵', sources: ['m3']),
          ],
        );
        expect(again, [ObservedSave.duplicate, ObservedSave.saved]);
        final next = jsonDecode(persistence.value!)['ops'] as List;
        expect(next.last['body']['sources'], [
          {
            'ref': 'm3',
            'hash': textHash(LocalMemoryStore.privateSpace, '学古诗词朗诵'),
          },
        ]);
        // A re-read batch whose sources are all receipted: every item is a
        // duplicate and no op is appended.
        expect(
          await store.observeBatch(
            sources: [(ref: 'm3', text: '学古诗词朗诵'), (ref: 'm1', text: long)],
            items: [
              (text: '朗诵', quote: '学古诗词朗诵', sources: ['m3']),
              (text: '新名字', quote: 'q', sources: ['m1']),
            ],
          ),
          [ObservedSave.duplicate, ObservedSave.duplicate],
        );
        expect(jsonDecode(persistence.value!)['ops'], hasLength(2));
      },
    );

    test('observeBatch with no items still leaves receipts', () async {
      expect(
        await store.observeBatch(
          sources: [(ref: 'm1', text: '帮我翻成英文')],
          items: const [],
        ),
        isEmpty,
      );
      expect(receipted('m1'), isTrue);
    });

    test('a forgotten message text blocks a new name for it', () async {
      const said = '我住在杭州西湖边';
      await store.observeBatch(
        sources: [(ref: 'm1', text: said)],
        items: [
          (text: '住在杭州', quote: said, sources: ['m1']),
        ],
      );
      await store.forget(store.active.single.id);
      // The same sentence again, in another message, under another name.
      final results = await store.observeBatch(
        sources: [(ref: 'm2', text: ' $said ')],
        items: [
          (text: '杭州人', quote: said, sources: ['m2']),
        ],
      );
      expect(results, [ObservedSave.duplicate]);
      expect(store.active, isEmpty);
      expect(receipted('m2'), isTrue);
    });

    test(
      'observeBatch is null (nothing committed) when the write fails',
      () async {
        final failing = _FailingPersistence(readable: true);
        final flaky = LocalMemoryStore(failing);
        await flaky.open();
        addTearDown(flaky.close);
        expect(
          await flaky.observeBatch(
            sources: [(ref: 'm1', text: 't')],
            items: [
              (text: 'a', quote: 'q', sources: ['m1']),
              (text: ' ', quote: 'q', sources: ['m1']),
            ],
          ),
          isNull,
        );
        await flaky.close();
        expect(
          await flaky.observeBatch(
            sources: [(ref: 'm1', text: 't')],
            items: [
              (text: 'a', quote: 'q', sources: ['m1']),
            ],
          ),
          isNull,
        );
      },
    );

    test('onLedger shares a ledger it neither opens nor closes', () async {
      final shared = Ledger(MemoryPersistence(), space: 's1');
      await shared.open();
      addTearDown(shared.close);
      final onShared = LocalMemoryStore.onLedger(shared);
      await onShared.open();
      expect(onShared.available, isTrue);
      final entry = await onShared.save(
        kind: 'fact',
        text: 'tea',
        quote: 'tea',
        userUtterance: 'tea',
      );
      expect(shared.entries.containsKey(entry.id), isTrue);
      await expectLater(
        onShared.resetUnavailable(),
        throwsA(isA<LocalMemoryFailure>()),
      );
      await onShared.close();
      expect(onShared.available, isFalse);
      expect(shared.available, isTrue);
      final other = LocalMemoryStore.onLedger(shared);
      await other.open();
      expect(other.recall('tea').single.id, entry.id);
      await shared.close();
      expect(other.available, isFalse);
    });
  });

  group('§8 one dedup rule: same kind, fold-equal text', () {
    test('a preference never makes an observed fact a duplicate', () async {
      await save('rust dev', kind: 'preference');
      expect(
        await store.observe(text: 'Rust Dev', quote: 'q', source: 's1'),
        ObservedSave.saved,
      );
      await save('green tea', kind: 'preference');
      expect(
        await store.observeBatch(
          sources: [(ref: 's2', text: 'green tea')],
          items: [
            (text: 'green tea', quote: 'green tea', sources: ['s2']),
          ],
        ),
        [ObservedSave.saved],
      );
      expect(
        store.active.map((e) => (e.kind, e.text)),
        unorderedEquals([
          ('preference', 'rust dev'),
          ('fact', 'Rust Dev'),
          ('preference', 'green tea'),
          ('fact', 'green tea'),
        ]),
      );
    });

    test('a non-ASCII case difference is a distinct entry', () async {
      expect(
        await store.observe(text: 'Äpfel', quote: 'q', source: 's1'),
        ObservedSave.saved,
      );
      expect(
        await store.observe(text: 'äpfel', quote: 'q', source: 's2'),
        ObservedSave.saved,
      );
      expect(store.active.map((e) => e.text), ['Äpfel', 'äpfel']);
    });
  });

  group('§8 a forgotten name stays forgotten', () {
    List<dynamic> opsOf() => jsonDecode(persistence.value!)['ops'] as List;

    Future<void> expectRefused(String label, int round) async {
      expect(
        await store.observeBatch(
          sources: [(ref: 'b$round', text: '又说了一遍 $round')],
          items: [
            (text: label, quote: '又说了一遍 $round', sources: ['b$round']),
          ],
        ),
        [ObservedSave.duplicate],
      );
      expect(
        await store.observe(text: ' $label ', quote: 'q', source: 'o$round'),
        ObservedSave.duplicate,
      );
      expect(
        await store.saveObserved(text: label, quote: 'q', source: 'v$round'),
        isNull,
      );
      expect(store.active, isEmpty);
      expect(store.recall(label), isEmpty);
      expect(store.summary(), isEmpty);
    }

    test('an explicit memory, forgotten, blocks its label', () async {
      final directory = await Directory.systemTemp.createTemp('local-fence-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/local_memory.json');
      await store.close();
      store = LocalMemoryStore(FileLifePersistence(file));
      await store.open();
      final saved = await store.save(
        kind: 'fact',
        text: 'Allergic to Peanuts',
        quote: 'peanuts',
        userUtterance: 'Remember: peanuts',
      );
      await store.forget(saved.id);
      expect(await file.readAsString(), isNot(contains('Peanuts')));
      for (var round = 0; round < 2; round++) {
        await store.close();
        store = LocalMemoryStore(FileLifePersistence(file));
        await store.open();
        await expectRefused('allergic to peanuts', round);
        expect(await file.readAsString(), isNot(contains('eanuts')));
      }
      // The fence is no explicit memory: the full limit is still free.
      await store.seedPersona([
        for (var i = 0; i < LocalMemoryStore.explicitLimit; i++)
          LocalMemoryEntry(
            id: 'persona:p:$i',
            kind: 'fact',
            text: 'p $i',
            quote: 'p $i',
            createdAt: DateTime.utc(2026),
          ),
      ]);
      expect(store.active, hasLength(LocalMemoryStore.explicitLimit));
    });

    test('an imported legacy explicit row is fenced the same', () async {
      await store.close();
      persistence = MemoryPersistence()
        ..value = jsonEncode({
          'schema_version': 1,
          'entries': [
            {
              'id': 'legacy-1',
              'kind': 'fact',
              'text': 'likes jazz',
              'quote': 'I like jazz',
              'createdAt': '2026-11-01T00:00:00Z',
              'forgottenAt': null,
            },
          ],
        });
      store = LocalMemoryStore(persistence);
      await store.open();
      expect(store.active.single.id, 'legacy-1');
      await store.forget('legacy-1');
      expect(persistence.value, isNot(contains('jazz')));
      await store.close();
      store = LocalMemoryStore(MemoryPersistence()..value = persistence.value);
      await store.open();
      await expectRefused('Likes  Jazz', 0);
    });

    test('a keyed entry needs no fence', () async {
      final entry = await store.saveObserved(
        text: 'tea lover',
        quote: 'q',
        source: 's1',
      );
      final ops = opsOf().length;
      await store.forget(entry!.id);
      expect(opsOf(), hasLength(ops + 1));
    });

    test('a live entry on the keyed id is left alone', () async {
      final model = await store.saveObserved(
        text: 'tea lover',
        quote: 'q',
        source: 's1',
      );
      final explicit = await save('Tea Lover');
      final before = (jsonDecode(persistence.value!)['ops'] as List).length;
      await store.forget(explicit.id);
      expect(opsOf(), hasLength(before + 1));
      expect(store.active.single.id, model!.id);
      expect(store.active.single.text, 'tea lover');
      expect(store.active.single.quote, 'q');
    });

    test('an existing fence is not written again', () async {
      await store.forget((await save('night owl')).id);
      final again = await save('Night  Owl');
      final before = opsOf().length;
      await store.forget(again.id);
      expect(opsOf(), hasLength(before + 1));
      await expectRefused('night owl', 0);
    });

    test('a retired entry on the keyed id becomes the fence', () async {
      await store.saveObserved(text: 'night owl', quote: 'q', source: 's1');
      expect(await store.retireObserved({'s1'}), 1);
      final explicit = await save('night owl');
      final before = opsOf().length;
      await store.forget(explicit.id);
      expect(opsOf(), hasLength(before + 3));
      expect(persistence.value, isNot(contains('night owl')));
      await expectRefused('night owl', 0);
    });
  });
}

class _FailingPersistence implements LifePersistence {
  _FailingPersistence({this.readable = false});
  final bool readable;
  @override
  Future<String?> read() async {
    if (readable) return null;
    throw const FileSystemException('unreadable');
  }

  @override
  Future<void> write(String value) async =>
      throw const FileSystemException('unwritable');
}

class _BlockingPersistence extends MemoryPersistence {
  final started = Completer<void>(), release = Completer<void>();
  @override
  Future<void> write(String value) async {
    started.complete();
    await release.future;
    await super.write(value);
  }
}

class _BlockingFilePersistence extends FileLifePersistence {
  _BlockingFilePersistence(super.file);
  final started = Completer<void>(), release = Completer<void>();
  @override
  Future<void> write(String value) async {
    started.complete();
    await release.future;
    await super.write(value);
  }
}

class _BeforeRenamePersistence extends FileLifePersistence {
  _BeforeRenamePersistence(super.file);
  final started = Completer<void>(), release = Completer<void>();
  File? pending;
  @override
  Future<void> replacePending(File temporary) async {
    pending = temporary;
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    await super.replacePending(temporary);
  }
}
