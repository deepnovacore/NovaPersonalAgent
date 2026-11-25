import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/personal/personal_store.dart';
import 'package:nova_mobile/space/client_state.dart';
import 'package:nova_mobile/space/personal_adapter.dart';
import 'package:nova_mobile/space/schedule_contract.dart';
import 'package:nova_mobile/ui/scheduled_tasks_page.dart';
import 'package:nova_mobile/ui/workbench_page.dart';

import 'space_client_test.dart' show MemorySpacePersistence;

// The same fixtures runtime/test/space-schedules.test.ts reads.
final _root = Directory(
  '../../tests/fixtures/personal-agent/v1/contract/space-schedules',
);
Map<String, dynamic> _fixture(String path) =>
    jsonDecode(File('${_root.path}/$path').readAsStringSync())
        as Map<String, dynamic>;
List<File> _fixtures(String dir) =>
    Directory('${_root.path}/$dir')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

bool _accepted(File file) {
  final name = file.uri.pathSegments.last;
  final value = jsonDecode(file.readAsStringSync());
  if (name.startsWith('snapshot-')) {
    try {
      parseSpaceSchedules(value);
      return true;
    } on FormatException {
      return false;
    }
  }
  final kind = name.startsWith('mutate-')
      ? 'schedule.mutate'
      : name.startsWith('adopt-')
      ? 'schedule.adopt_result'
      : throw StateError('unclassified fixture $name');
  return value is Map &&
      value['v'] == 1 &&
      value['type'] == 'intent' &&
      value['kind'] == kind &&
      scheduleIntentValid(kind, value['input']);
}

/// The first run without the native calendar bridge.
class _Clock extends ScheduleClock {
  @override
  Future<Map<String, dynamic>?> next(
    Map<String, dynamic> rule,
    DateTime after,
  ) async => {
    'scheduled_at': '2026-12-01T01:00:00.000Z',
    'local_date': '2026-12-01',
    'local_time': rule['time'],
    'slot_key': 'slot',
  };
}

Map<String, dynamic> _snapshot(int revision, Map<String, dynamic> schedules) =>
    {
      'schema_version': 1,
      'revision': revision,
      'owner': true,
      'capabilities': {'schedules': true},
      'schedules': schedules,
    };

final _input = (_fixture('valid/mutate-create.json')['input'] as Map)['input'];

/// A paired phone whose Host answers through [host]: it receives each queued
/// intent once it is "sent" and returns the business events to apply.
Future<({SpaceClientState state, RemotePersonalAdapter adapter})> _space({
  List<Map<String, dynamic>> Function(Map<String, dynamic> intent)? host,
  bool send = true,
  Duration timeout = const Duration(milliseconds: 200),
  Map<String, dynamic>? snapshot,
}) async {
  final state = SpaceClientState(MemorySpacePersistence());
  await state.open();
  await state.apply({
    'v': 1,
    'type': 'snapshot',
    'snapshot': snapshot ?? _snapshot(1, _fixture('valid/snapshot-full.json')),
  });
  final adapter = RemotePersonalAdapter(
    state,
    receiptTimeout: timeout,
    onSync: () async {
      for (final op in List<Map<String, dynamic>>.from(state.pending)) {
        if (op['status'] != 'pending' || !send) continue;
        op['envelope'] = {'epoch': 1};
        for (final event in host?.call(state.wireIntent(op)) ?? const []) {
          await state.apply(event);
        }
      }
    },
  );
  addTearDown(() {
    adapter.dispose();
    state.dispose();
  });
  return (state: state, adapter: adapter);
}

Map<String, dynamic> _receipt(
  Map<String, dynamic> intent,
  String status, {
  Object? result,
  String? error,
}) => {
  'v': 1,
  'type': 'receipt',
  'op_id': intent['op_id'],
  'status': status,
  'result': ?result,
  'error': ?error,
};

Matcher _code(String code) =>
    throwsA(isA<PersonalCommandError>().having((e) => e.code, 'code', code));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('shared fixtures: valid shapes are accepted, invalid ones refused', () {
    final valid = _fixtures('valid'), invalid = _fixtures('invalid');
    expect(valid.length, greaterThanOrEqualTo(12));
    expect(invalid.length, greaterThanOrEqualTo(25));
    for (final file in valid) {
      expect(_accepted(file), isTrue, reason: file.path);
    }
    for (final file in invalid) {
      expect(_accepted(file), isFalse, reason: file.path);
    }
  });

  test(
    'the owner snapshot becomes the pages\' schedules; others get none',
    () async {
      final owner = await _space();
      final view = owner.adapter.store.snapshot!;
      expect(view.object('capabilities')['schedules'], isTrue);
      expect(
        (view.object('schedules')['items'] as List).map((row) => row['id']),
        ['sch-1', 'sch-2', 'sch-3'],
      );
      expect(view.object('settings')['timezone'], 'Asia/Shanghai');

      final full = _fixture('valid/snapshot-full.json');
      for (final snapshot in [
        {..._snapshot(1, full), 'owner': false},
        {
          ..._snapshot(1, full),
          'capabilities': {'schedules': false},
        },
        _snapshot(1, _fixture('invalid/snapshot-item-leaks-authority.json')),
        {'schema_version': 1, 'revision': 1, 'owner': true},
      ]) {
        final other = await _space(snapshot: snapshot);
        expect(
          other.adapter.store.snapshot!.object('capabilities')['schedules'],
          isFalse,
          reason: '$snapshot',
        );
      }
      final guest = await _space(
        snapshot: {..._snapshot(1, full), 'owner': false},
      );
      expect(guest.adapter.store.snapshot!.object('schedules'), isEmpty);
    },
  );

  test(
    'a change resolves with the Host result once its receipt arrives',
    () async {
      final intents = <Map<String, dynamic>>[];
      final space = await _space(
        host: (intent) {
          intents.add(intent);
          return [
            _receipt(
              intent,
              'accepted',
              result: {'id': 'sch-9', 'revision': 1},
            ),
          ];
        },
      );
      final result = await space.adapter.store.commandWithRequestId(
        'schedules.create',
        {'input': _input},
        'request-1',
      );
      expect(result, {'id': 'sch-9', 'revision': 1});
      expect(intents.single['op_id'], 'request-1');
      expect(intents.single['kind'], 'schedule.mutate');
      expect(intents.single['input'], {'op': 'create', 'input': _input});
      expect(intents.single.containsKey('expires_at'), isFalse);
      expect(space.state.pending, isEmpty);

      await space.adapter.store.commandWithRequestId('schedules.run_now', {
        'id': 'sch-1',
        'expected_revision': 2,
      }, 'request-2');
      expect(intents.last['input'], {
        'op': 'run_now',
        'id': 'sch-1',
        'expected_revision': 2,
      });
      expect(intents.last['expires_at'], isA<int>());

      await space.adapter.store.commandWithRequestId('schedules.adopt_result', {
        'run_id': 'run-1',
        'kind': 'todo',
        'title': 'Ship',
        'note': '',
      }, 'request-3');
      expect(intents.last['kind'], 'schedule.adopt_result');
      expect(intents.last['input']['run_id'], 'run-1');
    },
  );

  test('a refusal surfaces the Host code and leaves nothing queued', () async {
    var error = 'stale_schedule', status = 'rejected', asked = 0;
    final space = await _space(
      host: (intent) {
        asked++;
        return [_receipt(intent, status, error: error)];
      },
    );
    Future<Object?> pause(String id) =>
        space.adapter.store.commandWithRequestId('schedules.pause', {
          'id': 'sch-1',
          'expected_revision': 1,
        }, id);
    await expectLater(pause('a'), _code('stale_schedule'));
    // The same request again is answered from its receipt, not sent again.
    await expectLater(pause('a'), _code('stale_schedule'));
    expect(asked, 1);
    expect(space.state.pending, isEmpty);
    error = 'owner_required';
    await expectLater(pause('b'), _code('owner_required'));
    status = 'conflict';
    error = 'version_conflict';
    await expectLater(pause('c'), _code('version_conflict'));
    expect(space.state.pending, isEmpty);
    expect(space.state.completedOperations, isEmpty);
  });

  test(
    'refused before sending: not the owner, malformed, or unsupported',
    () async {
      final sent = <Map<String, dynamic>>[];
      final space = await _space(
        host: (intent) {
          sent.add(intent);
          return [];
        },
      );
      final store = space.adapter.store;
      await expectLater(
        store.command('schedules.create', {
          'input': {..._input as Map, 'acceptance': []},
        }),
        _code('invalid_params'),
      );
      await expectLater(
        store.command('schedules.create', {
          'input': {
            ..._input as Map,
            'goal': '目' * 16000,
            'acceptance': [for (var i = 0; i < 64; i++) '验' * 2000],
          },
        }),
        _code('schedule_too_large'),
      );
      await expectLater(
        store.command('schedules.open_result', {'run_id': 'run-1'}),
        _code('computer_only'),
      );
      await expectLater(
        store.command('tasks.run'),
        throwsA(
          isA<PersonalCommandError>().having(
            (e) => e.code,
            'readable text',
            anyOf(contains('电脑'), contains('computer')),
          ),
        ),
      );
      final guest = await _space(
        snapshot: {
          ..._snapshot(1, _fixture('valid/snapshot-full.json')),
          'owner': false,
        },
      );
      await expectLater(
        guest.adapter.store.command('schedules.delete', {
          'id': 'sch-1',
          'expected_revision': 2,
        }),
        _code('owner_required'),
      );
      expect(sent, isEmpty);
      expect(space.state.pending, isEmpty);
      expect(guest.state.pending, isEmpty);
    },
  );

  test(
    'no receipt in time: unsent is dropped, sent stays and a retry joins it',
    () async {
      final params = {'id': 'sch-1', 'expected_revision': 2};
      // Never sent (no link): nothing may run later behind the user's back.
      final unsent = await _space(send: false);
      await expectLater(
        unsent.adapter.store.commandWithRequestId(
          'schedules.delete',
          params,
          'r',
        ),
        _code('schedule_not_sent'),
      );
      expect(unsent.state.pending, isEmpty);

      // A link already known to be down fails at once, without queueing.
      for (var i = 0; i < 3; i++) {
        unsent.state.markFailure('offline');
      }
      expect(unsent.state.linkStatus(), SpaceLinkStatus.disconnected);
      final watch = Stopwatch()..start();
      await expectLater(
        unsent.adapter.store.commandWithRequestId(
          'schedules.delete',
          params,
          'r2',
        ),
        _code('schedule_not_sent'),
      );
      expect(watch.elapsedMilliseconds, lessThan(150));
      expect(unsent.state.pending, isEmpty);

      // Sent but unanswered: the outcome is unknown, so it is neither reported
      // as done nor dropped; the same request later gets the Host's answer.
      var answer = false;
      final intents = <Map<String, dynamic>>[];
      final sent = await _space(
        host: (intent) {
          intents.add(intent);
          return answer
              ? [
                  _receipt(
                    intent,
                    'accepted',
                    result: {'id': 'sch-1', 'revision': 3},
                  ),
                ]
              : [];
        },
      );
      await expectLater(
        sent.adapter.store.commandWithRequestId(
          'schedules.delete',
          params,
          'r',
        ),
        _code('schedule_unconfirmed'),
      );
      expect(sent.state.pending.single['op_id'], 'r');
      answer = true;
      expect(
        await sent.adapter.store.commandWithRequestId(
          'schedules.delete',
          params,
          'r',
        ),
        {'id': 'sch-1', 'revision': 3},
      );
      expect(sent.state.pending, isEmpty);
      expect(intents.map((intent) => intent['op_id']).toSet(), {'r'});
      // A receipt that arrived while nobody waited is still the answer.
      expect(
        await sent.adapter.store.commandWithRequestId(
          'schedules.delete',
          params,
          'r',
        ),
        {'id': 'sch-1', 'revision': 3},
      );
      expect(intents, hasLength(2));
    },
  );

  testWidgets(
    'the page renders from the snapshot and opens a new rule by its receipt id',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final full = _fixture('valid/snapshot-full.json');
      late final ({SpaceClientState state, RemotePersonalAdapter adapter})
      space;
      final intents = <Map<String, dynamic>>[];
      await tester.runAsync(() async {
        space = await _space(
          host: (intent) {
            intents.add(intent);
            final input = (intent['input'] as Map)['input'] as Map;
            return [
              _receipt(
                intent,
                'accepted',
                result: {'id': 'sch-new', 'revision': 1},
              ),
              {
                'v': 1,
                'type': 'snapshot',
                'snapshot': _snapshot(2, {
                  ...full,
                  'items': [
                    ...full['items'] as List,
                    {
                      ...input,
                      'id': 'sch-new',
                      'revision': 1,
                      'enabled': true,
                      'next_slot': null,
                      'missed_count': 0,
                      'dst_gap_count': 0,
                    },
                  ],
                  'runs': {...full['runs'] as Map, 'sch-new': []},
                }),
              },
            ];
          },
        );
      });
      final store = space.adapter.store;
      await tester.pumpWidget(
        MaterialApp(
          home: WorkbenchPage(store: store, page: 0, onSettings: () {}),
        ),
      );
      expect(find.text('Scheduled tasks'), findsOneWidget);
      await tester.pumpWidget(
        MaterialApp(
          home: ScheduledTasksPage(store: store, clock: _Clock()),
        ),
      );
      await tester.pump();
      // List and presets, with no command sent.
      expect(find.text('Morning review'), findsNWidgets(2));
      expect(find.text('One-off check'), findsOneWidget);
      expect(find.text('Ran once · finished'), findsOneWidget);
      expect(find.text('Review today.'), findsOneWidget);
      expect(intents, isEmpty);

      await tester.tap(find.text('Create schedule'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Task name'),
        'Evening wrap-up',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'What should Nova do?'),
        'Summarize what changed today.',
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(
        find.textContaining('First run: 2026-12-01 09:00'),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('Save schedule'));
      await tester.runAsync(() async {
        await tester.tap(find.text('Save schedule'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      // The receipt's id selected the detail; the snapshot filled it in.
      expect(intents.single['kind'], 'schedule.mutate');
      expect((intents.single['input'] as Map)['op'], 'create');
      expect(find.text('Evening wrap-up'), findsOneWidget);
      expect(find.text('Summarize what changed today.'), findsOneWidget);
      expect(find.text('All schedules'), findsOneWidget);
      expect(find.text('Pause schedule'), findsOneWidget);
    },
  );

  testWidgets(
    'with the computer away, list, detail and history stay readable and a change fails clearly',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      late final ({SpaceClientState state, RemotePersonalAdapter adapter})
      space;
      await tester.runAsync(() async {
        space = await _space(
          send: false,
          timeout: const Duration(milliseconds: 60),
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: ScheduledTasksPage(
            store: space.adapter.store,
            initialId: 'sch-1',
            clock: _Clock(),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Morning review'), findsOneWidget);
      expect(
        find.text('List the three things that matter most today.'),
        findsOneWidget,
      );
      expect(find.text('1. Ship the release notes.'), findsOneWidget);
      expect(find.text('Preparing result…'), findsOneWidget);
      expect(find.text('Save as an item'), findsOneWidget);
      // Nothing here can be served by a phone snapshot.
      expect(find.text('View task'), findsNothing);
      expect(find.text('Discuss result'), findsNothing);
      // A run is active, so another cannot start.
      expect(
        tester
            .widget<OutlinedButton>(
              find.ancestor(
                of: find.text('Run now'),
                matching: find.bySubtype<OutlinedButton>(),
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('Pause schedule'));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('Not sent'), findsOneWidget);
      expect(find.text('Pause schedule'), findsOneWidget);
      expect(space.state.pending, isEmpty);

      // A rule too large to carry whole can be read and paused, not edited.
      await tester.tap(find.text('All schedules'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('View').last);
      await tester.pumpAndSettle();
      expect(find.text('Long weekly brief'), findsOneWidget);
      expect(find.text('Excerpt of a long report…'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.ancestor(
                of: find.text('Edit'),
                matching: find.bySubtype<OutlinedButton>(),
              ),
            )
            .onPressed,
        isNull,
      );
    },
  );
}
