import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ledger/ledger_life.dart' as ledger;
import 'package:nova_mobile/ledger/primitives.dart' show fingerprint;
import 'package:nova_mobile/personal/life_reducer.dart' as legacy;

// 09-ledger-spec.md §9: the same life inputs go to the legacy reduceLife and to
// the ledger's life rules (by=model, so expected_version is honoured). Results
// and states must match except for timestamps and the §5.5 deltas, which have
// their own tests at the bottom.

const _at = '2026-12-02T08:00:00.000Z';

Object? _plain(Object? value) => jsonDecode(jsonEncode(value));

/// Drops created_at/updated_at everywhere and the legacy inner `receipts`.
Object? _comparable(Object? value) {
  if (value is Map) {
    return {
      for (final e in value.entries)
        if (e.key != 'created_at' &&
            e.key != 'updated_at' &&
            e.key != 'receipts')
          e.key: _comparable(e.value),
    };
  }
  if (value is List) return value.map(_comparable).toList();
  return value;
}

class _Outcome {
  _Outcome.ok(this.result) : reason = null;
  _Outcome.refused(this.reason) : result = null;
  final Map<String, dynamic>? result;
  final String? reason;
  bool get ok => reason == null;
}

class _Parity {
  Map<String, dynamic> legacyState = legacy.emptyLife();
  Map<String, dynamic> ledgerState = {
    'todos': <dynamic>[],
    'ideas': <dynamic>[],
    'goals': <dynamic>[],
    'profile': <String, dynamic>{'about': '', 'version': 0},
  };
  var _n = 0;

  /// Runs [input] through both reducers, asserts they agree, and returns the
  /// shared outcome. [ok] states what the case is meant to exercise.
  _Outcome step(Map<String, dynamic> input, {required bool ok, String? label}) {
    _n += 1;
    final request = 'req-$_n';
    final why = '${label ?? ''} ${jsonEncode(input)}';

    _Outcome legacyOutcome;
    try {
      final out = legacy.reduceLife(
        legacyState,
        _plain(input) as Map<String, dynamic>,
        request,
      );
      legacyState = out.state;
      legacyOutcome = _Outcome.ok(out.result);
    } on StateError catch (error) {
      legacyOutcome = _Outcome.refused(error.message);
    } on Error catch (error) {
      // Legacy refuses some inputs by a failing cast rather than a StateError.
      legacyOutcome = _Outcome.refused('TypeError: $error');
    }

    _Outcome ledgerOutcome;
    final next = _plain(ledgerState) as Map<String, dynamic>;
    try {
      final result = ledger.reduceLife(
        next,
        _plain(input) as Map<String, dynamic>,
        ledger.LifeContext(request: request, at: _at, byUser: false),
      );
      ledgerState = next;
      ledgerOutcome = _Outcome.ok(result);
    } on ledger.Rejected catch (error) {
      ledgerOutcome = _Outcome.refused(error.reason);
    }

    expect(
      legacyOutcome.ok,
      ok,
      reason: 'legacy: $why -> ${legacyOutcome.reason}',
    );
    expect(
      ledgerOutcome.ok,
      ok,
      reason: 'ledger: $why -> ${ledgerOutcome.reason}',
    );
    if (ok) {
      expect(
        ledgerOutcome.result,
        legacyOutcome.result,
        reason: 'result: $why',
      );
    } else if (!legacyOutcome.reason!.startsWith('TypeError')) {
      // Where legacy names a reason, the ledger names the same one.
      expect(
        ledgerOutcome.reason,
        legacyOutcome.reason,
        reason: 'reason: $why',
      );
    }
    expect(
      _comparable(ledgerState),
      _comparable(legacyState),
      reason: 'state: $why',
    );
    return ledgerOutcome;
  }

  String id(_Outcome outcome) => outcome.result!['id'] as String;
}

void main() {
  test('creates of every kind, with and without optional fields', () {
    final p = _Parity();
    final goal = p.id(
      p.step({'op': 'create', 'kind': 'goal', 'title': 'Goal'}, ok: true),
    );
    p.step({
      'op': 'create',
      'kind': 'goal',
      'title': '　 Full goal \t',
      'note': 'n',
      'importance': 'high',
      'success_criteria': 'done when done',
    }, ok: true);
    p.step({'op': 'create', 'kind': 'todo', 'title': 'Buy milk'}, ok: true);
    p.step({
      'op': 'create',
      'kind': 'todo',
      'title': '  Full todo  ',
      'note': 'note',
      'importance': 'normal',
      'due': '2026-12-31',
      'goal_id': goal,
      'success_criteria': '',
    }, ok: true);
    p.step({
      'op': 'create',
      'kind': 'todo',
      'title': 'Nulls',
      'due': null,
      'goal_id': null,
    }, ok: true);
    p.step({
      'op': 'create',
      'kind': 'todo',
      'title': 'Hand in the report',
      'remind_at': '2026-12-08T15:00:00+08:00',
    }, ok: true);
    p.step({
      'op': 'create',
      'kind': 'todo',
      'title': 'No reminder',
      'remind_at': null,
    }, ok: true);
    p.step({'op': 'create', 'kind': 'idea', 'title': 'Idea'}, ok: true);
    p.step({
      'op': 'create',
      'kind': 'idea',
      'title': 'Full idea',
      'note': 'n',
      'importance': 'high',
      'goal_id': goal,
    }, ok: true);
    p.step(
      {'op': 'create', 'kind': 'todo', 'title': '\u{1F600}' * 100},
      ok: true,
      label: '200 code units',
    );
    p.step({
      'op': 'create',
      'kind': 'todo',
      'title': 'x' * 200,
      'note': 'y' * 4000,
    }, ok: true);
    p.step({
      'op': 'create',
      'kind': 'goal',
      'title': 'g',
      'success_criteria': 'z' * 2000,
    }, ok: true);
  });

  test('updates of every field and every status transition', () {
    final p = _Parity();
    final goal = p.id(
      p.step({'op': 'create', 'kind': 'goal', 'title': 'Goal'}, ok: true),
    );
    final goal2 = p.id(
      p.step({'op': 'create', 'kind': 'goal', 'title': 'Goal 2'}, ok: true),
    );
    final todo = p.id(
      p.step({'op': 'create', 'kind': 'todo', 'title': 'Todo'}, ok: true),
    );
    final idea = p.id(
      p.step({'op': 'create', 'kind': 'idea', 'title': 'Idea'}, ok: true),
    );
    var todoVersion = 1, ideaVersion = 1, goalVersion = 1;

    void todoUpdate(Map<String, dynamic> fields) {
      p.step({
        'op': 'update',
        'kind': 'todo',
        'id': todo,
        'expected_version': todoVersion,
        ...fields,
      }, ok: true);
      todoVersion += 1;
    }

    todoUpdate({'title': '  Renamed  '});
    todoUpdate({'note': 'a note'});
    todoUpdate({'importance': 'high'});
    todoUpdate({'importance': 'normal'});
    todoUpdate({'due': '2024-02-29'});
    todoUpdate({'due': null});
    todoUpdate({'remind_at': '2026-12-08T15:00:00+08:00'});
    todoUpdate({'remind_at': '2026-12-08T07:00:00Z'});
    todoUpdate({'remind_at': null});
    todoUpdate({'goal_id': goal});
    todoUpdate({'goal_id': goal2});
    todoUpdate({'goal_id': null});
    for (final status in [
      'doing',
      'waiting',
      'done',
      'open',
      'cancelled',
      'open',
    ]) {
      todoUpdate({'status': status});
    }
    todoUpdate({
      'title': 'T',
      'note': '',
      'importance': 'high',
      'status': 'done',
      'due': '2027-01-01',
      'goal_id': goal,
    });
    todoUpdate({});

    void ideaUpdate(Map<String, dynamic> fields) {
      p.step({
        'op': 'update',
        'kind': 'idea',
        'id': idea,
        'expected_version': ideaVersion,
        ...fields,
      }, ok: true);
      ideaVersion += 1;
    }

    ideaUpdate({'title': 'Idea 2', 'note': 'n', 'importance': 'high'});
    ideaUpdate({'goal_id': goal});
    ideaUpdate({'status': 'archived'});
    ideaUpdate({'status': 'active'});

    void goalUpdate(Map<String, dynamic> fields) {
      p.step({
        'op': 'update',
        'kind': 'goal',
        'id': goal,
        'expected_version': goalVersion,
        ...fields,
      }, ok: true);
      goalVersion += 1;
    }

    goalUpdate({
      'title': 'Goal!',
      'note': 'n',
      'importance': 'high',
      'success_criteria': 'measurable',
    });
    for (final status in ['paused', 'completed', 'active', 'archived']) {
      goalUpdate({'status': status});
    }
    // An archived goal may stay linked on update but cannot be newly linked.
    todoUpdate({'title': 'still linked', 'goal_id': goal});
    p.step({
      'op': 'create',
      'kind': 'todo',
      'title': 'new link',
      'goal_id': goal,
    }, ok: false);
    p.step({
      'op': 'update',
      'kind': 'idea',
      'id': idea,
      'expected_version': ideaVersion,
      'goal_id': goal,
    }, ok: true);
    ideaVersion += 1;

    // Stale and unknown.
    p.step({
      'op': 'update',
      'kind': 'todo',
      'id': todo,
      'expected_version': todoVersion - 1,
      'title': 'x',
    }, ok: false);
    p.step(
      {'op': 'update', 'kind': 'todo', 'id': todo, 'title': 'x'},
      ok: false,
      label: 'no version',
    );
    p.step({
      'op': 'update',
      'kind': 'todo',
      'id': 'missing',
      'expected_version': 1,
      'title': 'x',
    }, ok: false);
    p.step({
      'op': 'update',
      'kind': 'idea',
      'id': todo,
      'expected_version': todoVersion,
      'title': 'x',
    }, ok: false);
  });

  test('convert to todo and goal, repeated, archived and stale', () {
    final p = _Parity();
    final goal = p.id(
      p.step({'op': 'create', 'kind': 'goal', 'title': 'Goal'}, ok: true),
    );
    final idea = p.id(
      p.step({
        'op': 'create',
        'kind': 'idea',
        'title': 'Write',
        'note': 'about',
        'importance': 'high',
        'goal_id': goal,
      }, ok: true),
    );
    p.step(
      {'op': 'convert', 'id': idea, 'target': 'todo', 'expected_version': 2},
      ok: false,
      label: 'stale',
    );
    final created = p.step({
      'op': 'convert',
      'id': idea,
      'target': 'todo',
      'expected_version': 1,
    }, ok: true);
    expect(created.result!['created'], isTrue);
    final again = p.step({
      'op': 'convert',
      'id': idea,
      'target': 'todo',
      'expected_version': 99,
    }, ok: true);
    expect(again.result!.containsKey('created'), isFalse);
    p.step({
      'op': 'convert',
      'id': idea,
      'target': 'goal',
      'expected_version': 1,
    }, ok: true);
    p.step(
      {'op': 'convert', 'id': idea, 'target': 'goal'},
      ok: true,
      label: 'repeat to goal',
    );
    p.step({
      'op': 'convert',
      'id': idea,
      'target': 'idea',
      'expected_version': 1,
    }, ok: false);
    p.step({
      'op': 'convert',
      'id': 'missing',
      'target': 'todo',
      'expected_version': 1,
    }, ok: false);
    p.step({
      'op': 'convert',
      'id': idea,
      'target': 'todo',
      'expected_version': 1,
      'kind': 'idea',
    }, ok: false);
    final archived = p.id(
      p.step({'op': 'create', 'kind': 'idea', 'title': 'Old'}, ok: true),
    );
    p.step({
      'op': 'update',
      'kind': 'idea',
      'id': archived,
      'expected_version': 1,
      'status': 'archived',
    }, ok: true);
    p.step({
      'op': 'convert',
      'id': archived,
      'target': 'todo',
      'expected_version': 2,
    }, ok: false);
    p.step(
      {
        'op': 'convert',
        'id': archived,
        'target': 'goal',
        'expected_version': 1,
      },
      ok: false,
      label: 'stale',
    );
  });

  test('undo_create allowed and refused', () {
    final p = _Parity();
    final todo = p.id(
      p.step({'op': 'create', 'kind': 'todo', 'title': 'Undo me'}, ok: true),
    );
    p.step({
      'op': 'undo_create',
      'kind': 'todo',
      'id': todo,
      'expected_version': 1,
    }, ok: true);
    final edited = p.id(
      p.step({'op': 'create', 'kind': 'todo', 'title': 'Edited'}, ok: true),
    );
    p.step({
      'op': 'update',
      'kind': 'todo',
      'id': edited,
      'expected_version': 1,
      'title': 'E',
    }, ok: true);
    p.step({
      'op': 'undo_create',
      'kind': 'todo',
      'id': edited,
      'expected_version': 2,
    }, ok: false);
    final noKind = p.id(
      p.step({'op': 'create', 'kind': 'todo', 'title': 'No kind'}, ok: true),
    );
    p.step(
      {'op': 'undo_create', 'id': noKind, 'expected_version': 1},
      ok: true,
      label: 'kind defaults to todo',
    );
    final goal = p.id(
      p.step({'op': 'create', 'kind': 'goal', 'title': 'Linked'}, ok: true),
    );
    final idea = p.id(
      p.step({
        'op': 'create',
        'kind': 'idea',
        'title': 'I',
        'goal_id': goal,
      }, ok: true),
    );
    p.step({
      'op': 'undo_create',
      'kind': 'goal',
      'id': goal,
      'expected_version': 1,
    }, ok: false);
    p.step({
      'op': 'undo_create',
      'kind': 'idea',
      'id': idea,
      'expected_version': 1,
    }, ok: false);
    p.step({
      'op': 'update',
      'kind': 'idea',
      'id': idea,
      'expected_version': 1,
      'goal_id': null,
    }, ok: true);
    p.step({
      'op': 'undo_create',
      'kind': 'goal',
      'id': goal,
      'expected_version': 1,
    }, ok: true);
    p.step({
      'op': 'undo_create',
      'kind': 'todo',
      'id': 'missing',
      'expected_version': 1,
    }, ok: false);
    p.step({
      'op': 'undo_create',
      'kind': 'todo',
      'id': edited,
      'expected_version': 1,
      'title': 'x',
    }, ok: false);
  });

  test('profile', () {
    final p = _Parity();
    final first = p.step({
      'op': 'profile',
      'about': 'me',
      'expected_version': 0,
    }, ok: true);
    expect(first.result, {'id': 'profile', 'version': 1});
    p.step({
      'op': 'profile',
      'about': 'stale',
      'expected_version': 0,
    }, ok: false);
    p.step({
      'op': 'profile',
      'about': 'a' * 5000,
      'expected_version': 1,
    }, ok: true);
    p.step({
      'op': 'profile',
      'about': 'a' * 5001,
      'expected_version': 2,
    }, ok: false);
    p.step(
      {'op': 'profile', 'expected_version': 2},
      ok: false,
      label: 'no about',
    );
    p.step({'op': 'profile', 'about': 3, 'expected_version': 2}, ok: false);
    p.step({'op': 'profile', 'about': '', 'expected_version': 2}, ok: true);
  });

  test('every validation failure is refused by both', () {
    final p = _Parity();
    final goal = p.id(
      p.step({'op': 'create', 'kind': 'goal', 'title': 'Goal'}, ok: true),
    );
    final todo = p.id(
      p.step({'op': 'create', 'kind': 'todo', 'title': 'Todo'}, ok: true),
    );
    final idea = p.id(
      p.step({'op': 'create', 'kind': 'idea', 'title': 'Idea'}, ok: true),
    );
    final refused = <Map<String, dynamic>>[
      {'kind': 'todo', 'title': 'no op'},
      {'op': 'delete', 'kind': 'todo', 'id': todo},
      {'op': 7},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'extra': 1},
      {'op': 'create', 'kind': 'todo'},
      {'op': 'create', 'kind': 'todo', 'title': ''},
      {'op': 'create', 'kind': 'todo', 'title': ' \t\n　 '},
      {'op': 'create', 'kind': 'todo', 'title': 'x' * 201},
      {'op': 'create', 'kind': 'todo', 'title': '\u{1F600}' * 101},
      {'op': 'create', 'kind': 'todo', 'title': 5},
      {'op': 'create', 'kind': 'todo', 'title': null},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'note': 'y' * 4001},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'note': 5},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'note': null},
      {
        'op': 'create',
        'kind': 'goal',
        'title': 'x',
        'success_criteria': 'z' * 2001,
      },
      {'op': 'create', 'kind': 'goal', 'title': 'x', 'success_criteria': 1},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'importance': 'low'},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'importance': null},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'due': '2026-02-30'},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'due': '2026-2-01'},
      {
        'op': 'create',
        'kind': 'todo',
        'title': 'x',
        'due': '2026-12-02T00:00:00Z',
      },
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'due': '2023-02-29'},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'due': 20261202},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'remind_at': '2026-12-08'},
      {
        'op': 'create',
        'kind': 'todo',
        'title': 'x',
        'remind_at': '2026-12-08T15:00+08:00',
      },
      {
        'op': 'create',
        'kind': 'todo',
        'title': 'x',
        'remind_at': '2026-12-08T24:00:00Z',
      },
      {
        'op': 'create',
        'kind': 'todo',
        'title': 'x',
        'remind_at': '2026-02-30T08:00:00Z',
      },
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'remind_at': 1},
      {
        'op': 'create',
        'kind': 'todo',
        'title': 'x',
        'remind_at': '2026-12-08T15:00:00+99:99',
      },
      {'op': 'create', 'kind': 'idea', 'title': 'x', 'remind_at': null},
      {'op': 'create', 'kind': 'goal', 'title': 'x', 'remind_at': null},
      {
        'op': 'create',
        'kind': 'idea',
        'title': 'x',
        'remind_at': '2026-12-08T15:00:00Z',
      },
      {'op': 'create', 'kind': 'task', 'title': 'x'},
      {'op': 'create', 'title': 'x'},
      {'op': 'create', 'kind': 3, 'title': 'x'},
      {'op': 'create', 'kind': 'idea', 'title': 'x', 'due': '2026-12-31'},
      {'op': 'create', 'kind': 'goal', 'title': 'x', 'due': '2026-12-31'},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'success_criteria': 'c'},
      {'op': 'create', 'kind': 'idea', 'title': 'x', 'success_criteria': 'c'},
      {'op': 'create', 'kind': 'goal', 'title': 'x', 'goal_id': goal},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'goal_id': 'missing'},
      {'op': 'create', 'kind': 'todo', 'title': 'x', 'goal_id': todo},
      {
        'op': 'update',
        'kind': 'todo',
        'id': todo,
        'expected_version': 1,
        'status': 'active',
      },
      {
        'op': 'update',
        'kind': 'idea',
        'id': idea,
        'expected_version': 1,
        'status': 'done',
      },
      {
        'op': 'update',
        'kind': 'goal',
        'id': goal,
        'expected_version': 1,
        'status': 'open',
      },
      {
        'op': 'update',
        'kind': 'todo',
        'id': todo,
        'expected_version': 1,
        'status': null,
      },
      {
        'op': 'update',
        'kind': 'idea',
        'id': idea,
        'expected_version': 1,
        'due': null,
      },
      {
        'op': 'update',
        'kind': 'todo',
        'id': todo,
        'expected_version': 1,
        'success_criteria': '',
      },
      {
        'op': 'update',
        'kind': 'goal',
        'id': goal,
        'expected_version': 1,
        'goal_id': null,
      },
      {'op': 'update', 'id': todo, 'expected_version': 1, 'title': 'x'},
      {
        'op': 'update',
        'kind': 'todo',
        'id': todo,
        'expected_version': 1,
        'title': '',
      },
      {
        'op': 'update',
        'kind': 'todo',
        'id': todo,
        'expected_version': 1,
        'created_at': _at,
      },
      {
        'op': 'update',
        'kind': 'todo',
        'id': 5,
        'expected_version': 1,
        'goal_id': goal,
      },
      {
        'op': 'convert',
        'id': idea,
        'target': 'todo',
        'expected_version': 1,
        'title': 'x',
      },
      {'op': 'undo_create', 'kind': 'idea', 'id': idea, 'expected_version': 1},
      {'op': 'profile', 'about': 'x', 'expected_version': 1},
      {'op': 'profile', 'about': 'x', 'expected_version': 0, 'kind': 'todo'},
    ];
    for (final input in refused) {
      p.step(input, ok: false);
    }
  });

  test('capacity: 200 goals and 1000 todos and ideas', () {
    final p = _Parity();
    for (var i = 0; i < 200; i += 1) {
      p.step({'op': 'create', 'kind': 'goal', 'title': 'g$i'}, ok: true);
    }
    p.step({
      'op': 'create',
      'kind': 'goal',
      'title': 'one too many',
    }, ok: false);
    for (var i = 0; i < 1000; i += 1) {
      p.step({'op': 'create', 'kind': 'todo', 'title': 't$i'}, ok: true);
    }
    p.step({
      'op': 'create',
      'kind': 'todo',
      'title': 'one too many',
    }, ok: false);
    for (var i = 0; i < 1000; i += 1) {
      p.step({'op': 'create', 'kind': 'idea', 'title': 'i$i'}, ok: true);
    }
    p.step({
      'op': 'create',
      'kind': 'idea',
      'title': 'one too many',
    }, ok: false);
  });

  test('fingerprint equals lifeFingerprint on integer-only inputs', () {
    final inputs = <Object?>[
      null,
      true,
      0,
      -1,
      9007199254740991,
      -9007199254740991,
      '',
      'plain',
      '\u0000\u001f"\\/\u007f \u{1F600}',
      <dynamic>[],
      <String, dynamic>{},
      [
        1,
        [
          2,
          [3, <String, dynamic>{}],
        ],
      ],
      {
        'b': 1,
        'a': 2,
        'B': 3,
        '': 4,
        '！': 5,
        '\u{1F600}': 6,
        'é': 7,
        '10': 8,
        '2': 9,
      },
      {
        'z': {
          'y': [
            {'x': null, 'w': false},
          ],
        },
        'a': 'b',
      },
      {
        'op': 'create',
        'kind': 'todo',
        'title': 'Buy milk',
        'due': '2026-12-31',
        'goal_id': null,
      },
      {
        'op': 'update',
        'kind': 'goal',
        'id': 'abc',
        'expected_version': 3,
        'status': 'paused',
      },
      {'op': 'profile', 'about': '喜欢绿茶', 'expected_version': 0},
    ];
    for (final input in inputs) {
      expect(
        fingerprint(input),
        legacy.lifeFingerprint(input),
        reason: jsonEncode(input),
      );
    }
  });

  // ---- §5.5 deltas: the two sides are expected to differ here ----

  group('§5.5 deltas', () {
    Map<String, dynamic> emptyLedger() => {
      'todos': <dynamic>[],
      'ideas': <dynamic>[],
      'goals': <dynamic>[],
      'profile': <String, dynamic>{'about': '', 'version': 0},
    };
    Map<String, dynamic> run(
      Map<String, dynamic> state,
      Map<String, dynamic> input,
      String request,
    ) => ledger.reduceLife(
      state,
      input,
      ledger.LifeContext(request: request, at: _at, byUser: false),
    );

    test(
      'trim uses the §2 whitespace set (legacy String.trim also strips U+0085)',
      () {
        final input = {
          'op': 'create',
          'kind': 'todo',
          'title': '\u0085x\u0085',
        };
        final old = legacy.reduceLife(legacy.emptyLife(), input, 'r1');
        expect(((old.state['todos'] as List).single as Map)['title'], 'x');
        final state = emptyLedger();
        run(state, Map.of(input), 'r1');
        expect(
          ((state['todos'] as List).single as Map)['title'],
          '\u0085x\u0085',
        );
      },
    );

    test(
      'undo_create ignores the request version and needs current version 1',
      () {
        final created = legacy.reduceLife(legacy.emptyLife(), {
          'op': 'create',
          'kind': 'todo',
          'title': 'x',
        }, 'r1');
        final id = created.result['id'];
        final input = {
          'op': 'undo_create',
          'kind': 'todo',
          'id': id,
          'expected_version': 7,
        };
        expect(
          () => legacy.reduceLife(created.state, input, 'r2'),
          throwsStateError,
        );
        final state = emptyLedger();
        run(state, {'op': 'create', 'kind': 'todo', 'title': 'x'}, 'r1');
        run(state, Map.of(input), 'r2');
        expect(state['todos'], isEmpty);
      },
    );

    test('timestamps come from the op, not the clock', () {
      final state = emptyLedger();
      run(state, {'op': 'create', 'kind': 'todo', 'title': 'x'}, 'r1');
      final row = (state['todos'] as List).single as Map;
      expect(row['created_at'], _at);
      expect(row['updated_at'], _at);
    });
  });
}
