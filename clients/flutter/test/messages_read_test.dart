import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/source_store.dart';

import 'local_life_test.dart' show MemoryLifePersistence;
import 'package:nova_mobile/context/messages_read.dart';
import 'package:nova_mobile/sync/device_calls.dart';

// `messages.read` (board connector-read-1211): routed to the computer when
// this phone does not hold the messages, and plain about why it cannot read.

void main() {
  final now = DateTime.utc(2026, 12, 11, 10);

  test('without a local copy it asks the computer, naming the model', () async {
    Map<String, dynamic>? sent;
    final result = await readConnectedMessages(
      args: {},
      provider: 'https://api.example.com/v1|m1',
      local: null,
      remote: (params) async {
        sent = params;
        return {
          'messages': [
            {'at': '2026-12-10T09:00:00.000Z', 'text': '周报草稿'},
          ],
          'next_cursor': null,
          'coverage': {'complete': true},
        };
      },
      now: () => now,
    );
    expect(sent!['recipient'], 'https://api.example.com/v1|m1');
    expect(sent!['before'], now.toIso8601String());
    expect(
      sent!['since'],
      now.subtract(const Duration(days: 7)).toIso8601String(),
    );
    expect(result['available'], true);
    expect((result['messages'] as List).single['text'], '周报草稿');
  });

  test('an offline computer is said plainly, not "no way to read"', () async {
    final result = await readConnectedMessages(
      args: {},
      provider: 'p|m',
      local: null,
      remote: (_) async => throw const DeviceCallError('offline'),
      now: () => now,
    );
    expect(result['available'], false);
    expect(result['reason'], 'device_offline');
    expect(result['message'], contains('电脑不在线'));
  });

  test('a computer with no model of its own refuses, and says what to do '
      '(another model on the phone is no reason to)', () async {
    final result = await readConnectedMessages(
      args: {},
      provider: 'p|m',
      local: null,
      remote: (_) async => throw const DeviceCallError('not_authorized'),
      now: () => now,
    );
    expect(result['reason'], 'not_authorized');
    expect(result['message'], contains('电脑上设置模型'));
    expect(result['message'], isNot(contains('相同的模型')));
  });

  test('a scheduled read tells the computer nobody asked just now', () async {
    final sent = <Map<String, dynamic>>[];
    Future<Object?> remote(Map<String, dynamic> params) async {
      sent.add(params);
      return {'messages': const [], 'next_cursor': null};
    }

    await readConnectedMessages(
      args: {},
      provider: 'p|m',
      local: null,
      remote: remote,
      interactive: false,
      now: () => now,
    );
    await readConnectedMessages(
      args: {},
      provider: 'p|m',
      local: null,
      remote: remote,
      now: () => now,
    );
    expect(sent.map((p) => p['interactive']), [false, true]);
  });

  test('every source: this phone\'s Feishu, then the phone chats the computer '
      'keeps', () async {
    final store = SourceStore(MemoryLifePersistence(), now: () => now);
    await store.bind('self', 1);
    await store.select('c', now.subtract(const Duration(days: 3)));
    await store.grantProcessing('p|m', 'profile', true);
    final sent = <Map<String, dynamic>>[];
    Future<Object?> remote(Map<String, dynamic> params) async {
      sent.add(params);
      return params['cursor'] == null
          ? {
              'messages': [
                {'text': '手机对话'},
              ],
              'next_cursor': 'k1',
              'coverage': {'complete': false},
            }
          : {
              'messages': const [],
              'next_cursor': null,
              'coverage': {'complete': true},
            };
    }

    final local = await readConnectedMessages(
      args: {},
      provider: 'p|m',
      local: store,
      remote: remote,
      now: () => now,
    );
    expect(sent, isEmpty);
    expect(local['next_cursor'], 'R:');
    expect((local['coverage'] as Map)['complete'], isFalse);
    final phone = await readConnectedMessages(
      args: {'cursor': local['next_cursor']},
      provider: 'p|m',
      local: store,
      remote: remote,
      now: () => now,
    );
    expect(sent.single['source'], 'phone');
    expect((phone['messages'] as List).single['text'], '手机对话');
    expect(phone['next_cursor'], 'R:k1');
    final last = await readConnectedMessages(
      args: {'cursor': phone['next_cursor']},
      provider: 'p|m',
      local: store,
      remote: remote,
      now: () => now,
    );
    expect(sent.last['cursor'], 'k1');
    expect(last['next_cursor'], isNull);
    expect((last['coverage'] as Map)['complete'], isTrue);
  });

  test('no source anywhere, no model, or a window over 31 days', () async {
    expect(
      (await readConnectedMessages(
        args: {},
        provider: 'p|m',
        local: null,
        remote: null,
      ))['reason'],
      'no_source',
    );
    expect(
      (await readConnectedMessages(
        args: {},
        provider: null,
        local: null,
        remote: null,
      ))['reason'],
      'model_settings_required',
    );
    expect(
      (await readConnectedMessages(
        args: {'since': '2026-10-01T00:00:00Z'},
        provider: 'p|m',
        local: null,
        remote: (_) async => {},
        now: () => now,
      ))['reason'],
      'invalid_window',
    );
  });

  test('a scheduled run reads since it last completed, else one period', () {
    final weekly = {'kind': 'weekly'}, daily = {'kind': 'daily'};
    expect(
      scheduledMessagesWindow(weekly, null, now).since,
      now.subtract(const Duration(days: 7)),
    );
    expect(
      scheduledMessagesWindow(daily, null, now).since,
      now.subtract(const Duration(days: 1)),
    );
    final last = now.subtract(const Duration(days: 9));
    expect(scheduledMessagesWindow(weekly, last, now).since, last);
    // Never more than 31 days.
    expect(
      scheduledMessagesWindow(
        weekly,
        now.subtract(const Duration(days: 200)),
        now,
      ).since,
      now.subtract(const Duration(days: 31)),
    );
  });

  test('a pull that fell short keeps every later page incomplete, and a '
      'merged read survives Feishu moving to the computer', () async {
    final store = SourceStore(MemoryLifePersistence(), now: () => now);
    await store.bind('self', 1);
    await store.select('c', now.subtract(const Duration(days: 3)));
    await store.grantProcessing('p|m', 'profile', true);
    final sent = <Map<String, dynamic>>[];
    Future<Object?> remote(Map<String, dynamic> params) async {
      sent.add(params);
      return {
        'messages': const [],
        'next_cursor': null,
        'coverage': {'complete': true},
      };
    }

    final first = await readConnectedMessages(
      args: {},
      provider: 'p|m',
      local: store,
      remote: remote,
      pull: (_, _) async => {'provider': 'feishu', 'status': 'partial'},
      now: () => now,
    );
    expect(first['next_cursor'], '~R:');
    final last = await readConnectedMessages(
      args: {'cursor': first['next_cursor']},
      provider: 'p|m',
      local: store,
      remote: remote,
      now: () => now,
    );
    expect(sent.single['source'], 'phone');
    expect(
      (last['coverage'] as Map)['complete'],
      isFalse,
      reason: 'the computer\'s part is complete; the Feishu pull was not',
    );
    // The computer took Feishu over meanwhile: no local copy any more.
    final moved = await readConnectedMessages(
      args: {'cursor': 'R:'},
      provider: 'p|m',
      local: null,
      remote: remote,
      now: () => now,
    );
    expect(moved['available'], isTrue);
    expect(sent.last['cursor'], isNull);
    expect(
      sent.last['source'],
      'phone',
      reason: 'the Feishu part was read already; it must not come again',
    );
    // Later pages of the computer's part keep both the limit and the prefix.
    final paged = await readConnectedMessages(
      args: {'cursor': '~R:k1'},
      provider: 'p|m',
      local: null,
      remote: (params) async {
        sent.add(params);
        return {
          'messages': const [],
          'next_cursor': 'k2',
          'coverage': {'complete': false},
        };
      },
      now: () => now,
    );
    expect(sent.last['source'], 'phone');
    expect(sent.last['cursor'], 'k1');
    expect(paged['next_cursor'], '~R:k2');
  });

  test(
    'a cursor from the other device is stale, never a fresh start',
    () async {
      final store = SourceStore(MemoryLifePersistence(), now: () => now);
      await store.bind('self', 1);
      await store.select('c', now.subtract(const Duration(days: 3)));
      await store.grantProcessing('p|m', 'profile', true);
      var asked = 0;
      Future<Object?> remote(Map<String, dynamic> params) async {
        asked++;
        return {
          'messages': [
            {'text': '电脑上的飞书'},
          ],
          'next_cursor': 'eyJhZnRlciI6eyJhdCI6MX19',
          'coverage': {'complete': false},
        };
      }

      // The computer served page one; Feishu collection then moved here.
      final first = await readConnectedMessages(
        args: {'source': 'feishu'},
        provider: 'p|m',
        local: null,
        remote: remote,
        now: () => now,
      );
      for (final cursor in [
        first['next_cursor'],
        '~${first['next_cursor']}',
        '12',
        'L:x',
        'L:0x10',
        'L:+1',
        'L: 1',
        'L:1 ',
        'L:-1',
        12,
        ['L:1'],
      ]) {
        final next = await readConnectedMessages(
          args: {'source': 'feishu', 'cursor': cursor},
          provider: 'p|m',
          local: store,
          remote: remote,
          now: () => now,
        );
        expect(next['available'], isFalse, reason: '$cursor');
        expect(next['reason'], 'cursor_stale', reason: '$cursor');
      }
      expect(asked, 1);
      // And the other way: this phone's position means nothing on the computer.
      final moved = await readConnectedMessages(
        args: {'source': 'feishu', 'cursor': 'L:3'},
        provider: 'p|m',
        local: null,
        remote: remote,
        now: () => now,
      );
      expect(moved['reason'], 'cursor_stale');
      expect(asked, 1);
    },
  );

  test('local pages go on from where the last one stopped', () async {
    final store = SourceStore(MemoryLifePersistence(), now: () => now);
    await store.bind('self', 1);
    await store.select('c', now.subtract(const Duration(days: 3)));
    await store.grantProcessing('p|m', 'profile', true);
    final scope = store.checkpoint('c')['scope_revision'] as int;
    for (var batch = 0; batch < 5; batch++) {
      await store.ingestWindow(
        'c',
        [
          for (var i = batch * 50; i < batch * 50 + 50; i++)
            {
              'message_id': 'm$i',
              'create_time':
                  '${now.subtract(Duration(minutes: 300 - i)).millisecondsSinceEpoch}',
              'msg_type': 'text',
              'body': {'content': '{"text":"第$i条"}'},
            },
        ],
        expectedIdentity: 'self',
        expectedGeneration: 1,
        expectedScopeRevision: scope,
        request: store.nextRequest(),
      );
    }
    final texts = <String>[];
    Object? cursor;
    var pages = 0;
    do {
      final read = await readConnectedMessages(
        args: {'source': 'feishu', 'cursor': ?cursor},
        provider: 'p|m',
        local: store,
        remote: null,
        now: () => now,
      );
      texts.addAll([for (final m in read['messages']) m['text'] as String]);
      cursor = read['next_cursor'];
      pages++;
    } while (cursor != null);
    expect(pages, 2);
    expect(texts, [for (var i = 0; i < 250; i++) '第$i条']);
  });

  test('a local read pulls first and says when the pull fell short', () async {
    final store = SourceStore(MemoryLifePersistence(), now: () => now);
    await store.bind('self', 1);
    await store.select('c', now.subtract(const Duration(days: 3)));
    await store.grantProcessing('p|m', 'profile', true);
    var pulls = 0;
    Future<Map<String, dynamic>> pull(String status) async {
      pulls++;
      return {'provider': 'feishu', 'status': status};
    }

    final windows = <(DateTime, DateTime)>[];
    final fresh = await readConnectedMessages(
      args: {'source': 'feishu'},
      provider: 'p|m',
      local: store,
      remote: null,
      pull: (since, before) {
        windows.add((since, before));
        return pull('fresh');
      },
      now: () => now,
    );
    expect(pulls, 1);
    // Only the read's window is pulled.
    expect(windows, [
      (now.toUtc().subtract(const Duration(days: 7)), now.toUtc()),
    ]);
    expect((fresh['coverage'] as Map)['fetch'], [
      {'provider': 'feishu', 'status': 'fresh'},
    ]);
    expect((fresh['coverage'] as Map)['complete'], isTrue);

    final partial = await readConnectedMessages(
      args: {},
      provider: 'p|m',
      local: store,
      remote: null,
      pull: (_, _) => pull('partial'),
      now: () => now,
    );
    expect((partial['coverage'] as Map)['complete'], isFalse);

    // A next page reads on without pulling again.
    await readConnectedMessages(
      args: {'cursor': '200'},
      provider: 'p|m',
      local: store,
      remote: null,
      pull: (_, _) => pull('fresh'),
      now: () => now,
    );
    expect(pulls, 2);
  });

  test('chat names are kept by the store, bounded, and dropped with the '
      'account', () async {
    final store = SourceStore(MemoryLifePersistence(), now: () => now);
    await store.bind('self', 1);
    await store.rememberChatNames([
      {'chat_id': 'oc_1', 'name': '项目群'},
      {'chat_id': 'oc_2', 'name': ' '},
      {'chat_id': 3, 'name': 'bad'},
    ]);
    expect(store.chatName('oc_1'), '项目群');
    expect(store.chatName('oc_2'), isNull);
    await store.bind('other', 1);
    expect(store.chatName('oc_1'), isNull);
  });

  test('a local read names chats as the user sees them, never by id', () async {
    final store = SourceStore(MemoryLifePersistence(), now: () => now);
    await store.bind('self', 1);
    for (final chat in ['oc_named', 'oc_unnamed']) {
      await store.select(chat, now.subtract(const Duration(days: 3)));
      await store.ingestPage(
        store.fence(chat),
        [
          for (final (id, sender) in [
            ('${chat}_1', 'self'),
            ('${chat}_2', 'ou_peer'),
          ])
            {
              'message_id': id,
              'sender': {'id_type': 'open_id', 'id': sender},
              'create_time':
                  '${now.subtract(const Duration(days: 1)).millisecondsSinceEpoch}',
              'msg_type': 'text',
              'body': {'content': '{"text":"hi"}'},
            },
        ],
        nextPage: null,
        windowEnd: now,
      );
    }
    await store.grantProcessing('p|m', 'profile', true);
    final read = await readConnectedMessages(
      args: {},
      provider: 'p|m',
      local: store,
      remote: null,
      chatName: (id) => id == 'oc_named' ? '  直播项目群 ' : null,
      now: () => now,
    );
    final messages = (read['messages'] as List).cast<Map>();
    expect(messages, hasLength(4));
    final named = messages.where((m) => m['conversation'] == '直播项目群');
    expect(named, hasLength(2));
    final other = messages.where((m) => m['conversation'] != '直播项目群');
    expect(
      other.map((m) => m['conversation']).toSet().single,
      matches(RegExp(r'^c[0-9a-f]{8}$')),
    );
    for (final m in messages) {
      expect('${m['sender']}', isNot(contains('ou_')));
      expect(m['sender'] == 'me', m['from_me']);
    }
  });
}
