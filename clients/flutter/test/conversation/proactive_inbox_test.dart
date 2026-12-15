import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/scheduled_agent_runner.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/proactive_envelope.dart';
import 'package:nova_mobile/conversation/proactive_inbox.dart';
import 'package:nova_mobile/sync/background_owner.dart';
import 'package:nova_mobile/ui/reason_copy.dart';

import '../agent_core_test.dart' show MemoryPersistence;

class _GatedPersistence extends MemoryPersistence {
  Completer<void>? gate;
  @override
  Future<void> write(String data) async {
    await gate?.future;
    await super.write(data);
  }
}

class _FailingPersistence extends MemoryPersistence {
  bool fail = false;
  @override
  Future<void> write(String data) async {
    if (fail) throw const FileSystemException('disk full');
    await super.write(data);
  }
}

Map<String, dynamic> _run(
  String id,
  String status, {
  String? reason,
  Map<String, dynamic> extra = const {},
}) => {
  'run_id': id,
  'schedule_id': 's1',
  'status': status,
  'reason': ?reason,
  'definition': {'title': '晨报'},
  ...extra,
};

List _messages(ConversationStore store) =>
    (store.conversations.firstWhere(
          (c) => c['id'] == ConversationStore.mainId,
        )['messages']
        as List);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ConversationStore store;
  late Directory dir;
  late ScheduledResultsInbox inbox;
  setUp(() async {
    store = ConversationStore(MemoryPersistence());
    await store.open();
    await store.ensureMain();
    dir = Directory.systemTemp.createTempSync('inbox');
    inbox = ScheduledResultsInbox(
      File('${dir.path}/proactive-delivered-v1.json'),
    );
  });
  tearDown(() {
    BackgroundGate.reset();
    dir.deleteSync(recursive: true);
  });

  test('delivering the same id twice keeps one message', () async {
    final envelope = {
      'v': 1,
      'kind': 'brief',
      'source': {'type': 'goal', 'id': 'g'},
      'admission': 'gated',
      'urgency': 'low',
    };
    for (var i = 0; i < 2; i++) {
      await deliverProactive(store, id: 'x', text: 'hi', envelope: envelope);
    }
    expect(_messages(store).where((m) => m['id'] == 'x'), hasLength(1));
  });

  test(
    'a voiced answer replaces the bubble; a failed voice keeps the answer',
    () async {
      final seen = <(String, String, String?)>[];
      final voiced = ScheduledResultsInbox(
        File('${dir.path}/voiced.json'),
        voice: (title, answer, goal, recent, readsMessages) async {
          seen.add((title, answer, goal));
          return answer.contains('b') ? null : '早呀，今天的晨报来啦';
        },
      );
      Future<String> result(String id) async => '答案 $id';
      await voiced.sync(store, const [], result);
      await voiced.sync(store, [
        _run('a', 'completed'),
        _run('b', 'completed'),
      ], result);
      final rows = {for (final m in _messages(store)) m['id']: m['content']};
      expect(rows['scheduled-result:a'], '早呀，今天的晨报来啦');
      expect(rows['scheduled-result:b'], '晨报\n答案 b');
      expect(seen.first, ('晨报', '答案 a', null));
    },
  );

  test(
    'the first sync only records history; later runs are imported',
    () async {
      Future<String> result(String id) async => '答案 $id';
      await inbox.sync(store, [_run('old', 'completed')], result);
      expect(
        _messages(store).where((m) => m['id'] == 'scheduled-result:old'),
        isEmpty,
      );
      await inbox.sync(store, [
        _run('old', 'completed'),
        _run('new', 'completed'),
      ], result);
      final rows = _messages(store).where((m) => m['id'] != null).toList();
      expect(rows.map((m) => m['id']), ['scheduled-result:new']);
      // A fresh inbox on the same file imports nothing twice.
      final again = ScheduledResultsInbox(
        File('${dir.path}/proactive-delivered-v1.json'),
      );
      await again.sync(store, [_run('new', 'completed')], result);
      expect(
        _messages(store).where((m) => m['id'] == 'scheduled-result:new'),
        hasLength(1),
      );
    },
  );

  test('the first sync still imports a run that ended within the window; '
      'an older one is only recorded', () async {
    final now = DateTime.utc(2026, 12, 6, 9);
    final inbox = ScheduledResultsInbox(
      File('${dir.path}/proactive-delivered-v1.json'),
      now: () => now,
    );
    Map<String, dynamic> at(String id, DateTime claimed) => {
      ..._run(id, 'completed'),
      'claimed_at': claimed.toIso8601String(),
    };
    Future<String> result(String id) async => '答案 $id';
    final runs = [
      at('stale', now.subtract(const Duration(hours: 25))),
      at('fresh', now.subtract(const Duration(minutes: 3))),
      _run('undated', 'completed'),
    ];
    await inbox.sync(store, runs, result);
    final ids = _messages(store).map((m) => m['id']).where((id) => id != null);
    expect(ids, ['scheduled-result:fresh']);
    // The others are recorded, not left for the next pass.
    await inbox.sync(store, runs, result);
    expect(_messages(store).map((m) => m['id']).where((id) => id != null), [
      'scheduled-result:fresh',
    ]);
  });

  test('a first sync interrupted while importing leaves the history it '
      'skipped recorded; the next pass imports only the recent runs', () async {
    final now = DateTime.utc(2026, 12, 6, 9);
    final persistence = _FailingPersistence();
    final store = ConversationStore(persistence);
    await store.open();
    await store.ensureMain();
    final file = File('${dir.path}/proactive-delivered-v1.json');
    Map<String, dynamic> at(String id, DateTime claimed) => {
      ..._run(id, 'completed'),
      'claimed_at': claimed.toIso8601String(),
    };
    Future<String> result(String id) async => '答案 $id';
    // The old run comes after the recent one the write fails on.
    final runs = [
      at('fresh', now.subtract(const Duration(minutes: 3))),
      at('stale', now.subtract(const Duration(hours: 25))),
    ];
    persistence.fail = true;
    await expectLater(
      ScheduledResultsInbox(file, now: () => now).sync(store, runs, result),
      throwsA(isA<FileSystemException>()),
    );
    persistence.fail = false;
    // A later process, past the window for both.
    final later = now.add(const Duration(days: 2));
    await ScheduledResultsInbox(
      file,
      now: () => later,
    ).sync(store, runs, result);
    expect(_messages(store).map((m) => m['id']).where((id) => id != null), [
      'scheduled-result:fresh',
    ]);
  });

  test('a run without its schedule id is recorded and skipped, not written '
      'without an envelope', () async {
    Future<String> result(String id) async => '答案 $id';
    await inbox.sync(store, const [], result);
    final orphan = {..._run('orphan', 'completed')}..remove('schedule_id');
    await inbox.sync(store, [orphan, _run('fine', 'completed')], result);
    final ids = _messages(store).map((m) => m['id']).where((id) => id != null);
    expect(ids, ['scheduled-result:fine']);
    expect(
      File('${dir.path}/proactive-delivered-v1.json').readAsStringSync(),
      contains('scheduled-result:orphan'),
    );
  });

  test('a run that cannot be told is recorded and skipped without blocking '
      'the runs after it', () async {
    Future<String> result(String id) async => '答案 $id';
    await inbox.sync(store, const [], result);
    final broken = {..._run('broken', 'completed')}..remove('definition');
    await inbox.sync(store, [broken, _run('fine', 'completed')], result);
    final ids = _messages(store).map((m) => m['id']).where((id) => id != null);
    expect(ids, ['scheduled-result:fine']);
    final saved = File(
      '${dir.path}/proactive-delivered-v1.json',
    ).readAsStringSync();
    expect(saved, contains('scheduled-result:broken'));
  });

  test('a completed run whose result is gone is told as unknown', () async {
    Future<String?> result(String id) async => null;
    await inbox.sync(store, const [], result);
    await inbox.sync(store, [_run('gone', 'completed')], result);
    final row =
        _messages(store).firstWhere((m) => m['id'] == 'scheduled-result:gone')
            as Map;
    expect(row['proactive']['kind'], 'task_outcome');
    expect(
      row['content'],
      scheduleOutcomeMessage({'title': '晨报'}, 'outcome_unknown'),
    );
  });

  test('runs settled elsewhere or cancelled are skipped', () async {
    Future<String> result(String id) async => 'r';
    await inbox.sync(store, const [], result);
    await inbox.sync(store, [
      _run('a', 'skipped', reason: 'ran_elsewhere'),
      _run('b', 'cancelled'),
    ], result);
    expect(_messages(store).where((m) => m['id'] != null), isEmpty);
  });

  test('a 「立即执行」 run stays on its page: no main-conversation message, '
      'and its notice points at none; a scheduled one is unchanged', () async {
    Future<String> result(String id) async => '答案 $id';
    await inbox.sync(store, const [], result);
    await inbox.sync(store, [
      {..._run('manual', 'completed'), 'trigger': 'manual'},
      {..._run('manual-failed', 'failed'), 'trigger': 'manual'},
      _run('scheduled', 'completed'),
    ], result);
    final ids = _messages(store).map((m) => m['id']).where((id) => id != null);
    expect(ids, ['scheduled-result:scheduled']);
    expect(scheduleNoticeMessage('manual', 'completed', manual: true), isNull);
    expect(scheduleNoticeMessage('manual', 'failed', manual: true), isNull);
    expect(
      scheduleNoticeMessage('scheduled', 'completed'),
      'scheduled-result:scheduled',
    );
    expect(scheduleRunManual({'trigger': 'manual'}), isTrue);
    expect(scheduleRunManual(_run('scheduled', 'completed')), isFalse);
  });

  test('bodies and envelopes', () async {
    Future<String> result(String id) async => '今天没有变化';
    await inbox.sync(store, const [], result);
    await inbox.sync(store, [
      _run('ok', 'completed'),
      _run('bad', 'failed'),
      _run('gone', 'missed'),
    ], result);
    Map byId(String id) =>
        _messages(store).firstWhere(
              (m) =>
                  m['id'] ==
                  '${id == 'ok' ? 'scheduled-result' : 'scheduled-outcome'}:$id',
            )
            as Map;
    expect(byId('ok')['content'], '晨报\n今天没有变化');
    expect(byId('bad')['content'], contains('晨报'));
    // In the app it says why, not where to look (feedback 12-12 ⑤).
    for (final id in ['bad', 'gone']) {
      expect(byId(id)['content'], isNot(contains('NearSide')));
    }
    expect(byId('ok')['proactive']['kind'], 'task_result');
    expect(byId('bad')['proactive']['kind'], 'task_outcome');
    expect(byId('gone')['proactive']['kind'], 'task_outcome');
    for (final id in ['ok', 'bad', 'gone']) {
      final envelope = byId(id)['proactive'];
      expect(validProactiveEnvelope(envelope), isTrue);
      expect(envelope['source'], {
        'type': 'schedule',
        'id': 's1',
        'title': '晨报',
      });
      expect(envelope['admission'], 'exempt');
      expect(envelope['urgency'], 'normal');
    }
  });

  test('a failed run says its reason in the chat', () async {
    Future<String> result(String id) async => 'r';
    await inbox.sync(store, const [], result);
    await inbox.sync(store, [
      _run('bad', 'failed', reason: 'task_not_completed'),
    ], result);
    final row =
        _messages(store).firstWhere((m) => m['id'] == 'scheduled-outcome:bad')
            as Map;
    expect(
      row['content'],
      scheduleOutcomeMessage(
        {'title': '晨报'},
        'failed',
        reason: 'task_not_completed',
      ),
    );
    expect(row['content'], contains('\n'));
    expect(row['content'], isNot(contains('task_not_completed')));
    expect(row['content'], isNot(contains('NearSide')));
  });

  test('a failed run says its code\'s words and who ran it, never the '
      'stored detail', () async {
    Future<String> result(String id) async => 'r';
    await inbox.sync(store, const [], result);
    await inbox.sync(store, [
      _run(
        'odd',
        'failed',
        reason: 'brand_new_code',
        extra: {
          'reason_detail': 'FormatException: {"secret": 1}',
          'took_over': true,
        },
      ),
      _run(
        'known',
        'failed',
        reason: 'tool_failed',
        extra: {'reason_detail': '日历未授权'},
      ),
    ], result);
    String content(String id) =>
        (_messages(store).firstWhere((m) => m['id'] == 'scheduled-outcome:$id')
                as Map)['content']
            as String;
    // The chat syncs and reaches the model: the detail stays on the run.
    expect(content('odd'), isNot(contains('FormatException')));
    expect(content('odd'), isNot(contains('secret')));
    // Nothing else to go on: the code itself, so the run can be traced.
    expect(content('odd'), contains('brand_new_code'));
    // Whoever was meant to run it, this phone says it took over.
    expect(content('odd'), contains('This phone took over and ran it.'));
    expect(content('odd'), isNot(contains('computer')));
    expect(content('known'), contains('This step did not complete'));
    expect(content('known'), isNot(contains('日历未授权')));
    expect(content('known'), isNot(contains('took over')));
  });

  test('every code a scheduled run can end with has words', () {
    for (final code in [
      'task_not_completed',
      'provider_authorization_changed',
      'interrupted',
      'background_expired',
      'local_chat_failed',
      'conversation_save_failed',
      'experience_gateway_unavailable',
      'tool_blocked',
      'model_settings_required',
    ]) {
      expect(hasReasonCopy(code), isTrue, reason: code);
    }
  });

  test('a missed slot of a shared Space is left to its log', () async {
    BackgroundGate.shared = () => true;
    Future<String> result(String id) async => 'r';
    await inbox.sync(store, const [], result);
    await inbox.sync(store, [_run('gone', 'missed')], result);
    expect(_messages(store).where((m) => m['id'] != null), isEmpty);
  });

  test('an unreadable result is told as unknown and does not block the '
      'runs after it', () async {
    var reads = 0;
    Future<String> result(String id) async {
      reads++;
      if (id == 'broken') throw const FormatException('corrupt results');
      return '答案 $id';
    }

    await inbox.sync(store, const [], result);
    await inbox.sync(store, [
      _run('broken', 'completed'),
      _run('fine', 'completed'),
    ], result);
    Map byId(String id) =>
        _messages(store).firstWhere((m) => m['id'] == id) as Map;
    final broken = byId('scheduled-result:broken');
    expect(broken['proactive']['kind'], 'task_outcome');
    expect(validProactiveEnvelope(broken['proactive']), isTrue);
    expect(
      broken['content'],
      scheduleOutcomeMessage({'title': '晨报'}, 'outcome_unknown'),
    );
    expect(byId('scheduled-result:fine')['content'], '晨报\n答案 fine');
    // Recorded: the next pass does not read it again.
    reads = 0;
    await inbox.sync(store, [
      _run('broken', 'completed'),
      _run('fine', 'completed'),
    ], result);
    expect(reads, 0);
    expect(
      _messages(store).where((m) => m['id'] == 'scheduled-result:broken'),
      hasLength(1),
    );
  });

  test('a delivery and a sync write of the same id, interleaved, leave one '
      'message', () async {
    final persistence = _GatedPersistence();
    final store = ConversationStore(persistence);
    await store.open();
    final conversation = await store.create();
    final envelope = {
      'v': 1,
      'kind': 'task_result',
      'source': {'type': 'schedule', 'id': 's1'},
      'admission': 'exempt',
      'urgency': 'normal',
    };
    // The sync's write is queued and still persisting...
    persistence.gate = Completer<void>();
    final synced = store.syncEdit((rows) {
      (rows.firstWhere((r) => r['id'] == conversation)['messages'] as List)
          .add({
            'id': 'scheduled-result:r1',
            'role': 'assistant',
            'content': 'from the sync',
            'proactive': envelope,
            'time': DateTime.now().toUtc().toIso8601String(),
          });
    });
    await Future<void>.delayed(Duration.zero);
    // ...when the local delivery checks the committed snapshot.
    final delivered = deliverProactive(
      store,
      id: 'scheduled-result:r1',
      text: 'delivered here',
      envelope: envelope,
      conversation: conversation,
    );
    await Future<void>.delayed(Duration.zero);
    persistence.gate!.complete();
    await Future.wait([synced, delivered]);
    final rows = (store.conversation(conversation)['messages'] as List)
        .where((m) => m['id'] == 'scheduled-result:r1')
        .toList();
    expect(rows, hasLength(1));
    expect(rows.single['content'], 'from the sync');
  });

  test('the background engine never reaches the conversation store', () {
    // Only the app's engine builds the inbox; the headless entry and the
    // runner it opens do not know it.
    for (final path in [
      'lib/main.dart',
      'lib/agent_core/scheduled_agent_runner.dart',
    ]) {
      expect(
        File(path).readAsStringSync(),
        isNot(contains('proactive_inbox')),
        reason: path,
      );
    }
  });
}
