import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/replay.dart' show Json;
import 'package:nova_mobile/sync/op_log.dart';
import 'package:nova_mobile/sync/work_log.dart';

import '../support/sync_fake_hub.dart';

// 16-work-log-spec.md on the phone: the shared vectors, and two devices on the
// in-process hub. Mirrors runtime/test/work-log.test.ts.

Json _task(String id, String executor) => {
  'type': 'task.create',
  'task': id,
  'executor': executor,
  'spec': {'tool': 'files.read'},
  'expires': '2026-12-03T09:00:00.000Z',
};

LoggedOp _op(Json op, String from, {bool own = false}) =>
    (op: op, from: from, own: own);

/// Plain JSON, so maps compare by value.
Object? _plain(Object? v) => jsonDecode(jsonEncode(v));

class _Device {
  _Device(this.hub, Keyring keys, this.name) : model = WorkModel(name) {
    log = OpLog.open(
      name: 'work',
      space: hub.space,
      model: model,
      options: OpLogOptions(
        identity: FakeIdentity(name, keys),
        save: (_) {},
        maxEntryBytes: hub.maxEntryBytes,
      ),
    );
  }
  final FakeHub hub;
  final String name;
  final WorkModel model;
  late final OpLog log;
  Future<void> round() => log.sync(hub.as(name));
}

void main() {
  test(
    'shared vectors: every key ends with the expected winner and state',
    () async {
      final vectors =
          jsonDecode(
                File(
                  '../../tests/fixtures/work-log/v1/vectors.json',
                ).readAsStringSync(),
              )
              as Json;
      final scenarios = vectors['scenarios'] as List;
      expect(scenarios.length, greaterThanOrEqualTo(10));
      for (final s in scenarios.cast<Json>()) {
        final model = WorkModel('z');
        await model.apply([
          for (final o in (s['ops'] as List).cast<Json>())
            _op(o['op'] as Json, o['from'] as String),
        ]);
        expect(
          _plain(model.snapshot()['items']),
          s['items'],
          reason: s['name'] as String,
        );
      }
    },
  );

  test(
    'standing: pending until read back, then won; lost when the claim took no effect',
    () async {
      final model = WorkModel('e');
      await model.apply([_op(_task('t1', 'e'), 'p')]);
      expect(model.write({'type': 'task.claim', 'task': 't1'}), isTrue);
      var c = model.claim(taskKey('t1'));
      expect((c.winner, c.standing), (null, ClaimStanding.pending));
      final [claim] = await model.changes();
      await model.apply([_op(claim, 'e', own: true)]);
      c = model.claim(taskKey('t1'));
      expect((c.winner, c.standing), ('e', ClaimStanding.won));

      final other = WorkModel('x');
      await other.apply([_op(_task('t2', 'e'), 'p')]);
      other.write({'type': 'task.claim', 'task': 't2'});
      final [mine] = await other.changes();
      await other.apply([_op(mine, 'x', own: true)]);
      c = other.claim(taskKey('t2'));
      expect((c.winner, c.standing), (null, ClaimStanding.lost));
      expect(other.write({'type': 'task.claim'}), isFalse);
    },
  );

  test(
    'two devices claim the same scheduled run: both name the first one in hub order',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final a = _Device(hub, keys, 'a'), b = _Device(hub, keys, 'b');
      const slot = '2026-12-03T08:00:00.000Z';
      final key = scheduleKey('briefing', slot);
      a.model.write({
        'type': 'schedule.claim',
        'schedule': 'briefing',
        'slot': slot,
      });
      b.model.write({
        'type': 'schedule.claim',
        'schedule': 'briefing',
        'slot': slot,
      });
      await b.round();
      await a.round();
      await b.round();
      var c = a.model.claim(key);
      expect((c.winner, c.standing), ('b', ClaimStanding.lost));
      c = b.model.claim(key);
      expect((c.winner, c.standing), ('b', ClaimStanding.won));
      expect(_plain(a.model.snapshot()), _plain(b.model.snapshot()));
    },
  );

  test(
    'a claim written offline arrives after another device won: lost',
    () async {
      final hub = FakeHub('space-1'), keys = Keyring();
      final a = _Device(hub, keys, 'a'), b = _Device(hub, keys, 'b');
      final key = credentialKey('gmail', 4);
      const claim = {
        'type': 'credential.refresh.claim',
        'credential': 'gmail',
        'generation': 4,
      };
      a.model.write(claim);
      b.model.write(claim);
      await a.round();
      var c = a.model.claim(key);
      expect((c.winner, c.standing), ('a', ClaimStanding.won));
      await b.round();
      c = b.model.claim(key);
      expect((c.winner, c.standing), ('a', ClaimStanding.lost));
      await b.round();
      c = b.model.claim(key);
      expect((c.winner, c.standing), ('a', ClaimStanding.lost));
    },
  );

  test(
    'retention: the 1001st finished item drops the earliest; snapshot and restore agree',
    () async {
      Json refresh(int g) => {
        'type': 'credential.refresh.claim',
        'credential': 'c',
        'generation': g,
      };
      final model = WorkModel('z');
      await model.apply([
        for (var i = 0; i <= workKeepFinished; i++) _op(refresh(i), 'a'),
        _op(_task('open-one', 'e'), 'p'),
      ]);
      var items = model.snapshot()['items'] as Map;
      expect(items[credentialKey('c', 0)], isNull);
      expect(items[credentialKey('c', 1)], isNotNull);
      expect(items[credentialKey('c', workKeepFinished)], isNotNull);
      expect(items[taskKey('open-one')], isNotNull);
      expect(items.length, workKeepFinished + 1);

      final copy = WorkModel('y');
      await copy.restore(_plain(model.snapshot()) as Json);
      expect(_plain(copy.snapshot()), _plain(model.snapshot()));
      await model.apply([_op(refresh(5000), 'a')]);
      await copy.apply([_op(refresh(5000), 'a')]);
      expect(_plain(copy.snapshot()), _plain(model.snapshot()));
      items = model.snapshot()['items'] as Map;
      expect(items[credentialKey('c', 1)], isNull);
    },
  );

  test(
    'standings stay true across restore, pruning and a second attempt',
    () async {
      final model = WorkModel('a');
      model.write({
        'type': 'credential.refresh.claim',
        'credential': 'gmail',
        'generation': 1,
      });
      final [claim] = await model.changes();
      await model.apply([_op(claim, 'a', own: true)]);
      expect(
        model.claim(credentialKey('gmail', 1)).standing,
        ClaimStanding.won,
      );
      await model.restore({'items': <String, dynamic>{}, 'finished': 1001});
      var c = model.claim(credentialKey('gmail', 1));
      expect((c.winner, c.standing), (null, null));

      Json refresh(int g) => {
        'type': 'credential.refresh.claim',
        'credential': 'c',
        'generation': g,
      };
      final late = WorkModel('a');
      late.write(refresh(0));
      final [mine] = await late.changes();
      await late.apply([
        for (var i = 0; i <= workKeepFinished; i++) _op(refresh(i), 'b'),
      ]);
      c = late.claim(credentialKey('c', 0));
      expect((c.winner, c.standing), (null, ClaimStanding.pending));
      await late.apply([_op(mine, 'a', own: true)]);
      c = late.claim(credentialKey('c', 0));
      expect((c.winner, c.standing), ('a', ClaimStanding.won));

      final retry = WorkModel('a');
      await retry.apply([_op(_task('t', 'b'), 'p')]);
      retry.write({'type': 'task.claim', 'task': 't'});
      final [first] = await retry.changes();
      await retry.apply([_op(first, 'a', own: true)]);
      expect(retry.claim(taskKey('t')).standing, ClaimStanding.lost);
      await retry.apply([
        _op({'type': 'task.reassign', 'task': 't', 'executor': 'a'}, 'p'),
      ]);
      var told = 0;
      retry.subscribe(() => told += 1);
      retry.write({'type': 'task.claim', 'task': 't'});
      expect(retry.claim(taskKey('t')).standing, ClaimStanding.pending);
      expect(told, 1);

      final again = WorkModel('a');
      final g2 = {
        'type': 'credential.refresh.claim',
        'credential': 'g',
        'generation': 2,
      };
      again.write(g2);
      final [won] = await again.changes();
      await again.apply([_op(won, 'a', own: true)]);
      again.write(g2);
      expect((again.state['claims'] as Map)[credentialKey('g', 2)], 'won');
    },
  );

  test('JSON 1.0 is the same generation as 1, as on the desktop', () async {
    final model = WorkModel('z');
    await model.apply([
      _op({
        'type': 'credential.refresh.claim',
        'credential': 'g',
        'generation': 1.0,
      }, 'a'),
      _op({
        'type': 'credential.refresh.claim',
        'credential': 'g',
        'generation': 1,
      }, 'b'),
    ]);
    expect(model.claim(credentialKey('g', 1)).winner, 'a');
    expect(model.items.length, 1);
  });

  test(
    'an op too large for one record is refused; a queued op survives a restart',
    () async {
      final model = WorkModel('a');
      expect(
        model.write({
          ..._task('big', 'e'),
          'spec': {'text': 'x' * (100 * 1024)},
        }),
        isFalse,
      );
      expect(model.state['unsent'], isEmpty);

      final hub = FakeHub('space-1'), keys = Keyring();
      Json? saved;
      final options = OpLogOptions(
        identity: FakeIdentity('a', keys),
        save: (f) => saved = _plain(f) as Json,
        maxEntryBytes: hub.maxEntryBytes,
      );
      final before = WorkModel('a');
      final log = OpLog.open(
        name: 'work',
        space: hub.space,
        model: before,
        options: options,
      );
      var saving = Future<void>.value();
      before.onWrite = () => saving = log.persist();
      // Written while a round is running: saved once the round is done.
      final round = log.sync(hub.as('a'));
      const slot = '2026-12-03T08:00:00.000Z';
      before.write({
        'type': 'schedule.claim',
        'schedule': 'briefing',
        'slot': slot,
      });
      await round;
      await saving;
      expect(saved, isNotNull);
      final after = WorkModel('a', state: saved!['model'] as Json);
      final again = OpLog.open(
        name: 'work',
        space: hub.space,
        model: after,
        options: options,
        file: saved,
      );
      await again.sync(hub.as('a'));
      final c = after.claim(scheduleKey('briefing', slot));
      expect((c.winner, c.standing), ('a', ClaimStanding.won));
    },
  );

  test('own claims a restored snapshot already holds settle: won if held '
      'here, else lost; a claim sent again still waits', () async {
    final model = WorkModel('mac');
    final lost = {'type': 'task.claim', 'task': 'gone'};
    final again = {
      'type': 'schedule.claim',
      'schedule': 's',
      'slot': '2026-12-04T08:00:00.000Z',
    };
    expect(model.write(lost), isTrue);
    expect(model.write(again), isTrue);
    expect(model.claim(taskKey('gone')).standing, ClaimStanding.pending);
    await model.changes();
    expect(model.write(again), isTrue);
    model.settled([
      {...lost, 'n': 1},
      {...again, 'n': 2},
    ]);
    expect(model.claim(taskKey('gone')).standing, ClaimStanding.lost);
    expect(
      model.claim(scheduleKey('s', '2026-12-04T08:00:00.000Z')).standing,
      ClaimStanding.pending,
    );
  });

  test('a state saved before edits were counted seeds the count from what '
      'is still on its way, once; read back clears it', () async {
    Json define(String schedule) => {
      'type': 'schedule.define',
      'schedule': schedule,
      'def': {'v': 1},
    };
    Json open(WorkModel model, List<Json> pending) {
      final file = <String, dynamic>{
        'v': 1,
        'log': 'work',
        'space': 'space-1',
        'cursor': 0,
        't': 0,
        'n': pending.length,
        'applied': <String, dynamic>{},
        'outbox': <dynamic>[
          {
            't': 1,
            'entry': null,
            'ops': [
              {...define('b'), 'n': 1},
            ],
            'sent': true,
          },
        ],
        'pending': [
          for (final (i, op) in pending.indexed) {...op, 'n': i + 2},
        ],
        'compact': false,
      };
      OpLog.open(
        name: 'work',
        space: 'space-1',
        model: model,
        options: OpLogOptions(
          identity: FakeIdentity('iphone', Keyring()),
          save: (_) {},
        ),
        file: file,
      );
      return file;
    }

    // Saved before the count: queued (unsent), pending and outbox all count.
    final legacy = WorkModel(
      'iphone',
      state: {
        'items': <String, dynamic>{},
        'finished': 0,
        'unsent': [define('c')],
        'claims': <String, dynamic>{},
      },
    );
    open(legacy, [define('a')]);
    for (final s in ['a', 'b', 'c']) {
      expect(legacy.editPending(definitionKey(s)), isTrue, reason: s);
    }
    await legacy.apply([_op(define('a'), 'iphone', own: true)]);
    expect(legacy.editPending(definitionKey('a')), isFalse);
    // A state that already counts is not seeded again.
    final counted = WorkModel(
      'iphone',
      state: {..._plain(legacy.state) as Json},
    );
    open(counted, [define('a')]);
    expect(counted.editPending(definitionKey('a')), isFalse);
  });
}
