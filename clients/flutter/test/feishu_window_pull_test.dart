import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/connectors/feishu/api.dart';
import 'package:nova_mobile/connectors/feishu/auth.dart';
import 'package:nova_mobile/connectors/feishu/collection.dart';
import 'package:nova_mobile/connectors/feishu/ingest.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

// 12-12: a read pulls only its window of the chosen chats, with no cooldown;
// background collection and its cursors stay as they were.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 12, 12, 9);
  final since = now.subtract(const Duration(days: 2));

  Future<(FeishuCollection, SourceStore)> open(
    Future<FeishuResponse> Function(Uri uri) answer, {
    List<String> chosen = const ['a', 'b'],
    bool all = false,
    bool Function()? pullsHere,
  }) async {
    final auth = FeishuAuth(
      MemoryLifePersistence()
        ..value = jsonEncode({
          'version': 1,
          'generation': 1,
          'app': {
            'brand': 'feishu',
            'app_id': 'cli_fixture',
            'secret': 'synthetic',
          },
          'identity': {'open_id': 'person'},
          'credential': {
            'access_token': 'synthetic',
            'expires_at': now
                .add(const Duration(days: 1))
                .millisecondsSinceEpoch,
          },
        }),
      FeishuApi(transport: (m, u, h, b) => answer(u)),
      now: () => now,
    );
    await auth.open();
    final sources = SourceStore(MemoryLifePersistence(), now: () => now);
    await sources.bind(auth.identityKey, auth.generation);
    if (all) {
      for (final id in chosen) {
        await sources.select(
          id,
          DateTime.utc(1970),
          requireAllAccessible: true,
        );
      }
    } else {
      await sources.setAllAccessible(false);
      for (final id in chosen) {
        await sources.select(id, DateTime.utc(1970));
      }
    }
    final collection = FeishuCollection(
      FeishuIngest(auth, sources, now: () => now),
      pullsHere: pullsHere ?? () => true,
    );
    addTearDown(() {
      collection.dispose();
      sources.dispose();
      auth.dispose();
    });
    return (collection, sources);
  }

  FeishuResponse page(String chat, {bool more = false}) => FeishuResponse(200, {
    'code': 0,
    'data': {
      'items': [
        {
          'message_id': 'm-$chat-${more ? 1 : 2}',
          'chat_id': chat,
          'create_time':
              '${now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch}',
          'msg_type': 'text',
          'body': {
            'content': jsonEncode({'text': 'hi $chat'}),
          },
          'sender': {
            'id': 'ou_other',
            'id_type': 'open_id',
            'sender_type': 'user',
          },
        },
      ],
      'has_more': more,
      if (more) 'page_token': 'next',
    },
  });

  test('pulls only the window of the chosen chats, every time, without '
      'touching the collection cursors', () async {
    final asked = <Uri>[];
    final (collection, sources) = await open((uri) async {
      asked.add(uri);
      final chat = uri.queryParameters['container_id']!;
      return page(
        chat,
        more: chat == 'a' && uri.queryParameters['page_token'] == null,
      );
    });
    final before = {
      for (final id in sources.sources) id: sources.checkpoint(id),
    };
    expect(await collection.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'fresh',
    });
    expect(asked.map((u) => u.queryParameters['container_id']), [
      'a',
      'a',
      'b',
    ]);
    expect(
      asked.first.queryParameters['start_time'],
      '${since.millisecondsSinceEpoch ~/ 1000}',
    );
    expect(
      asked.first.queryParameters['end_time'],
      '${now.millisecondsSinceEpoch ~/ 1000}',
    );
    expect(asked[1].queryParameters['page_token'], 'next');
    expect(sources.messageCounts.byChat, {'a': 2, 'b': 1});
    expect({
      for (final id in sources.sources) id: sources.checkpoint(id),
    }, before);
    // No cooldown: asked again at once, it pulls again.
    await collection.pullWindow(since, now);
    expect(asked, hasLength(6));
  });

  test('the same window asked twice while it runs is pulled once', () async {
    final gate = Completer<void>();
    var calls = 0;
    final (collection, _) = await open((uri) async {
      calls++;
      await gate.future;
      return page(uri.queryParameters['container_id']!);
    }, chosen: const ['a']);
    final first = collection.pullWindow(since, now),
        second = collection.pullWindow(since, now),
        other = collection.pullWindow(
          since.subtract(const Duration(days: 1)),
          now,
        );
    gate.complete();
    expect(await first, {'provider': 'feishu', 'status': 'fresh'});
    expect(await second, {'provider': 'feishu', 'status': 'fresh'});
    await other;
    // One for the shared window, one for the other window.
    expect(calls, 2);
  });

  test('a rate limit leaves the window partial with its code; a missing '
      'scope makes it unavailable; neither throws', () async {
    final (limited, _) = await open(
      (uri) async => const FeishuResponse(400, {'code': 99991400, 'msg': 'x'}),
    );
    expect(await limited.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'partial',
      'code': 'rate_limited',
      'chats_left_out': 2,
    });
    final (refused, _) = await open(
      (uri) async => const FeishuResponse(400, {'code': 99991672, 'msg': 'x'}),
    );
    expect(await refused.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'unavailable',
      'code': 'missing_scopes',
    });
  });

  test('with chosen chats and none chosen, nothing is pulled', () async {
    var calls = 0;
    final (collection, _) = await open((uri) async {
      calls++;
      return page('a');
    }, chosen: const []);
    expect(await collection.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'unavailable',
      'code': 'no_chats_chosen',
    });
    expect(calls, 0);
  });

  test('the end rounds up to the next whole second', () async {
    final asked = <Uri>[];
    final (collection, _) = await open((uri) async {
      asked.add(uri);
      return page(uri.queryParameters['container_id']!);
    }, chosen: const ['a']);
    await collection.pullWindow(
      since,
      now.subtract(const Duration(milliseconds: 100)),
    );
    expect(
      asked.single.queryParameters['end_time'],
      '${now.millisecondsSinceEpoch ~/ 1000}',
    );
  });

  test('with every chat allowed, a chat joined since the last scan is read '
      'too', () async {
    final read = <String>[];
    final (collection, sources) = await open(
      (uri) async {
        if (uri.path.endsWith('/chats')) {
          return const FeishuResponse(200, {
            'code': 0,
            'data': {
              'items': [
                {'chat_id': 'a', 'name': 'A'},
                {'chat_id': 'new', 'name': 'New'},
              ],
              'has_more': false,
            },
          });
        }
        read.add(uri.queryParameters['container_id']!);
        return page(uri.queryParameters['container_id']!);
      },
      chosen: const ['a'],
      all: true,
    );
    expect(await collection.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'fresh',
    });
    expect(read..sort(), ['a', 'new']);
    expect(sources.sources..sort(), ['a', 'new']);
  });

  test(
    'a page token seen before leaves that chat out instead of looping',
    () async {
      var calls = 0;
      final (collection, _) = await open((uri) async {
        calls++;
        final token = uri.queryParameters['page_token'];
        return FeishuResponse(200, {
          'code': 0,
          'data': {
            'items': const [],
            'has_more': true,
            'page_token': token == 'A' ? 'B' : 'A',
          },
        });
      }, chosen: const ['a']);
      expect(await collection.pullWindow(since, now), {
        'provider': 'feishu',
        'status': 'partial',
        'code': 'chats_unreadable',
        'chats_left_out': 1,
      });
      expect(calls, 3);
    },
  );

  test('a computer taking Feishu over stops the pull between pages', () async {
    var here = true, calls = 0;
    final (collection, _) = await open((uri) async {
      calls++;
      here = false;
      return page(uri.queryParameters['container_id']!, more: true);
    }, pullsHere: () => here);
    expect(await collection.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'partial',
      'code': 'feishu_elsewhere',
      'chats_left_out': 2,
    });
    expect(calls, 1);
  });

  test('a rate limit counts the chats already left out too', () async {
    final (collection, _) = await open((uri) async {
      final chat = uri.queryParameters['container_id'];
      return FeishuResponse(400, {
        'code': chat == 'a' ? 230002 : 99991400,
        'msg': 'x',
      });
    }, chosen: const ['a', 'b', 'c']);
    expect(await collection.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'partial',
      'code': 'rate_limited',
      'chats_left_out': 3,
    });
  });

  test('an older reply does not undo what a newer one stored, and a newer '
      'one that was not stored does not hold an older one back', () async {
    final disk = MemoryLifePersistence();
    final sources = SourceStore(disk, now: () => now);
    addTearDown(sources.dispose);
    await sources.bind('feishu:app:person', 1);
    await sources.setAllAccessible(false);
    await sources.select('a', DateTime.utc(1970));
    final scope = sources.checkpoint('a')['scope_revision'] as int;
    Map<String, dynamic> message({bool deleted = false}) => {
      'message_id': 'm1',
      'chat_id': 'a',
      'create_time':
          '${now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch}',
      'msg_type': 'text',
      'deleted': deleted,
      'body': {
        'content': jsonEncode({'text': 'hi'}),
      },
    };
    Future<void> store(Map<String, dynamic> raw, int request) =>
        sources.ingestWindow(
          'a',
          [raw],
          expectedIdentity: sources.identity,
          expectedGeneration: 1,
          expectedScopeRevision: scope,
          request: request,
        );
    final older = sources.nextRequest(),
        failing = sources.nextRequest(),
        newer = sources.nextRequest(),
        oldest = 0;
    // The newest reply cannot be stored: it holds nothing back.
    disk.fail = true;
    await expectLater(store(message(deleted: true), failing), throwsStateError);
    disk.fail = false;
    await store(message(), older);
    expect(sources.messageCounts.byStatus, {'available': 1});
    // A newer reply is stored; one asked before it is then ignored.
    await store(message(deleted: true), newer);
    await store(message(), oldest);
    expect(sources.messageCounts.byStatus, {'deleted': 1});
  });

  test('a chat removed before its turn is skipped; one whose range changed '
      'mid-pull is left out, not read with its old start', () async {
    late SourceStore store;
    final asked = <String>[];
    final (collection, sources) = await open((uri) async {
      final chat = uri.queryParameters['container_id']!;
      asked.add(chat);
      if (chat == 'a') {
        // While a's page is in flight: b is removed, c's range changes.
        await store.remove('b');
        await store.select(
          'c',
          now.subtract(const Duration(days: 1)),
          updateRange: true,
        );
      }
      return page(chat);
    }, chosen: const ['a', 'b', 'c']);
    store = sources;
    expect(await collection.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'partial',
      'code': 'chats_unreadable',
      'chats_left_out': 1,
    });
    expect(asked, ['a', 'c']);
    expect(sources.messageCounts.byChat, {'a': 1});
  });

  test('a rate limit does not count a chat removed meanwhile', () async {
    late SourceStore store;
    final (collection, sources) = await open((uri) async {
      await store.remove('b');
      return const FeishuResponse(400, {'code': 99991400, 'msg': 'x'});
    }, chosen: const ['a', 'b', 'c']);
    store = sources;
    expect(await collection.pullWindow(since, now), {
      'provider': 'feishu',
      'status': 'partial',
      'code': 'rate_limited',
      'chats_left_out': 2,
    });
  });

  test(
    'the same window with another chat chosen meanwhile is a new pull',
    () async {
      final gate = Completer<void>();
      final asked = <String>[];
      final (collection, sources) = await open((uri) async {
        asked.add(uri.queryParameters['container_id']!);
        await gate.future;
        return page(uri.queryParameters['container_id']!);
      }, chosen: const ['a']);
      final first = collection.pullWindow(since, now);
      await sources.select('b', DateTime.utc(1970));
      final second = collection.pullWindow(since, now);
      gate.complete();
      await first;
      await second;
      expect(asked..sort(), ['a', 'a', 'b']);
    },
  );
}
