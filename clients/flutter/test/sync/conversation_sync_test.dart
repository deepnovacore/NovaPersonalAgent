import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/conversation_sync.dart';
import 'package:nova_mobile/sync/op_log.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:nova_mobile/sync/task_mode.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/persona/user_name.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/sync_fake_hub.dart';

// 14-conversation-sync-spec.md on the in-process hub.

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String data) async => value = data;
}

class _Settings implements SettingsBinding {
  final values = <String, Object?>{};
  bool failNext = false;
  @override
  Map<String, Object?> read() => Map.of(values);
  @override
  Future<void> write(Map<String, Object?> next) async {
    if (failNext) {
      failNext = false;
      throw StateError('disk full');
    }
    values.addAll(next);
  }
}

final _settingsHubs = <FakeHub, FakeHub>{};

class _Device {
  _Device(this.name, this.hub, this.keys, {this.maxEntryBytes = 64 * 1024});
  final String name;
  final FakeHub hub;
  final Keyring keys;
  final int maxEntryBytes;
  final store = ConversationStore(_Memory());
  final settings = _Settings();
  late final FakeHub settingsHub = _settingsHubs.putIfAbsent(
    hub,
    () => FakeHub(hub.space),
  );
  late final OpLog log, settingsLog;
  Map<String, dynamic>? file;

  Future<_Device> open({bool owner = false, int snapshotEvery = 512}) async {
    await store.open();
    await store.ensureMain();
    final identity = FakeIdentity(name, keys);
    final options = OpLogOptions(
      identity: identity,
      save: (f) => file = jsonDecode(jsonEncode(f)) as Map<String, dynamic>,
      maxEntryBytes: maxEntryBytes,
      owner: owner,
      snapshotEvery: snapshotEvery,
    );
    log = OpLog.open(
      name: 'conversations',
      space: hub.space,
      model: ConversationSyncModel(store, opBudget: options.opBudget),
      options: options,
    );
    settingsLog = OpLog.open(
      name: 'settings',
      space: hub.space,
      model: SettingsSyncModel(
        settings,
        device: name,
        self: DeviceInfo(name: '$name phone', model: 'iPhone'),
      ),
      options: options,
    );
    return this;
  }

  Future<void> round() async {
    await log.sync(hub.as(name));
    await settingsLog.sync(settingsHub.as(name));
  }

  List<String> texts([String id = ConversationStore.mainId]) => [
    for (final m in store.conversation(id)['messages'] as List)
      '${m['role']}:${m['content']}',
  ];
}

Object? _feedbackOf(_Device device, String id) =>
    (device.store.conversation(ConversationStore.mainId)['messages'] as List)
        .firstWhere((m) => m['id'] == id)['feedback'];

Future<(FakeHub, _Device, _Device)> _pair({int max = 64 * 1024}) async {
  final hub = FakeHub('space-1', maxEntryBytes: max);
  final keys = Keyring();
  final a = await _Device('a', hub, keys, maxEntryBytes: max).open(owner: true);
  final b = await _Device('b', hub, keys, maxEntryBytes: max).open();
  return (hub, a, b);
}

void main() {
  test(
    'messages get ids and the store splits into one file per conversation',
    () async {
      final dir = Directory.systemTemp.createTempSync('nova-conv-');
      final index = File('${dir.path}/local-conversations-v1.json');
      index.writeAsStringSync(
        jsonEncode({
          'schema_version': 1,
          'conversations': [
            {
              'id': 'chat:main',
              'backend': 'local',
              'messages': [
                {
                  'role': 'user',
                  'content': 'hi',
                  'time': '2026-01-01T00:00:00Z',
                },
                {
                  'role': 'assistant',
                  'content': 'hello',
                  'time': '2026-01-01T00:00:01Z',
                },
              ],
            },
            {'id': 'task-1', 'backend': 'local', 'messages': <dynamic>[]},
          ],
        }),
      );
      // A file outside the index: a write that never committed.
      final files = DirectoryConversationFiles(Directory('${dir.path}/c'));
      await files.write(
        'ghost',
        '{"id":"ghost","backend":"local","messages":[]}',
      );

      ConversationStore open() =>
          ConversationStore(FileLifePersistence(index), files: files);
      final store = open();
      await store.open();
      final ids = [
        for (final m in store.conversation('chat:main')['messages'] as List)
          m['id'] as String,
      ];
      expect(ids, hasLength(2));
      expect(ids.toSet(), hasLength(2));
      expect(ids.first, matches(RegExp(r'^[A-Za-z0-9_-]+:1$')));
      final saved = jsonDecode(index.readAsStringSync()) as Map;
      expect(saved['schema_version'], 2);
      expect(saved['order'], ['chat:main', 'task-1']);
      expect(saved.containsKey('conversations'), isFalse);
      expect((await files.readAll()).keys.toSet(), {'chat:main', 'task-1'});

      // Only the conversation that changed is written again.
      final before = File(
        '${dir.path}/c/${base64Url.encode(utf8.encode('task-1')).replaceAll('=', '')}.json',
      ).lastModifiedSync();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await store.append('chat:main', {'role': 'user', 'content': 'again'});
      final after = File(
        '${dir.path}/c/${base64Url.encode(utf8.encode('task-1')).replaceAll('=', '')}.json',
      ).lastModifiedSync();
      expect(after, before);

      final reopened = open();
      await reopened.open();
      expect(
        [
          for (final m
              in reopened.conversation('chat:main')['messages'] as List)
            m['id'],
        ],
        [...ids, isA<String>()],
      );
      expect(
        (reopened.conversation('chat:main')['messages'] as List).last['id'],
        endsWith(':3'),
      );
      expect(reopened.conversations.map((r) => r['id']), [
        'chat:main',
        'task-1',
      ]);

      await reopened.syncEdit(
        (rows) => rows.removeWhere((r) => r['id'] == 'task-1'),
      );
      expect((await files.readAll()).keys, ['chat:main']);
    },
  );

  test('talked on one device, the other remembers, and back', () async {
    final (_, a, b) = await _pair();
    final topic = await a.store.create();
    await a.store.setAutoTitle(topic, 'Trip');
    await a.store.append(topic, {'role': 'user', 'content': 'book Kyoto'});
    await a.store.append(topic, {'role': 'assistant', 'content': 'done'});
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'my cat is Mochi',
    });
    await a.round();
    await b.round();
    expect(b.texts(topic), ['user:book Kyoto', 'assistant:done']);
    expect(b.store.conversation(topic)['title'], 'Trip');
    expect(b.texts(), ['user:my cat is Mochi']);

    await b.store.append(ConversationStore.mainId, {
      'role': 'assistant',
      'content': 'Mochi is a nice name',
    });
    await b.round();
    await a.round();
    expect(a.texts(), [
      'user:my cat is Mochi',
      'assistant:Mochi is a nice name',
    ]);
    // Nothing echoes back.
    await a.round();
    await b.round();
    expect(b.texts(), a.texts());
    expect(a.log.hasUnsent || b.log.hasUnsent, isFalse);
  });

  const envelope = {
    'v': 1,
    'kind': 'brief',
    'source': {'type': 'schedule', 'id': 's1', 'title': '晨报'},
    'admission': 'gated',
    'urgency': 'normal',
  };

  test(
    'a proactive envelope travels with its message and is not rewritten',
    () async {
      final (_, a, b) = await _pair();
      await a.store.append(ConversationStore.mainId, {
        'role': 'assistant',
        'content': 'good morning',
        'proactive': envelope,
      });
      await a.round();
      await b.round();
      final got =
          (b.store.conversation(ConversationStore.mainId)['messages'] as List)
                  .single
              as Map;
      expect(got['proactive'], envelope);
      await a.round();
      await b.round();
      expect(a.log.hasUnsent || b.log.hasUnsent, isFalse);

      final snapshot = a.log.model.snapshot();
      final c = await _Device('c', FakeHub('space-1'), Keyring()).open();
      await c.log.model.restore(
        jsonDecode(jsonEncode(snapshot)) as Map<String, dynamic>,
      );
      final restored =
          (c.store.conversation(ConversationStore.mainId)['messages'] as List)
                  .single
              as Map;
      expect(restored['proactive'], envelope);
    },
  );

  test('an invalid envelope is dropped but the message is kept', () {
    final synced = syncedMessage({
      'id': 'm1',
      'role': 'assistant',
      'content': 'hi',
      'time': '2026-12-06T00:00:00Z',
      'proactive': {...envelope, 'extra': 1},
    })!;
    expect(synced.containsKey('proactive'), isFalse);
    final local = localMessage({
      ...synced,
      'proactive': {'v': 2},
    });
    expect(local['content'], 'hi');
    expect(local.containsKey('proactive'), isFalse);
    expect(
      validConversationOp({
        'type': 'message.append',
        'session': 'chat:main',
        'message': {...synced, 'proactive': 'bad'},
      }),
      isTrue,
    );
  });

  test('two devices speaking in one session are ordered by the hub', () async {
    final (hub, a, b) = await _pair();
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'a1',
    });
    await b.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'b1',
    });
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'a2',
    });
    await b.round(); // b1 reaches the hub first
    await a.round(); // a1, a2 after it; a sees b1 before its own
    await b.round();
    expect(a.texts(), ['user:b1', 'user:a1', 'user:a2']);
    expect(b.texts(), a.texts());

    // Interleaved rounds: still identical, and equal to hub order.
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'a3',
    });
    await b.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'b2',
    });
    await a.round();
    await b.round();
    await a.round();
    expect(a.texts(), b.texts());
    expect(a.texts().last, 'user:b2');
    expect(hub.history, hasLength(greaterThanOrEqualTo(4)));
  });

  test(
    'tool results stay next to their call when another device speaks',
    () async {
      final (_, a, b) = await _pair();
      await a.store.append(ConversationStore.mainId, {
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {
            'id': 'call-1',
            'type': 'function',
            'function': {'name': 'weather', 'arguments': '{}'},
          },
        ],
      });
      await a.round();
      await b.round();
      await b.store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': 'hey',
      });
      await b.round();
      await a.store.append(ConversationStore.mainId, {
        'role': 'tool',
        'tool_call_id': 'call-1',
        'content': 'x' * 20000,
      });
      await a.round();
      await b.round();
      await a.round();
      expect(a.texts().map((t) => t.split(':').first), [
        'assistant',
        'tool',
        'user',
      ]);
      expect(
        b.texts(),
        a.texts().map((t) => t.length > 100 ? t.substring(0, 5 + 16000) : t),
      );
      final tool =
          (b.store.conversation(ConversationStore.mainId)['messages']
              as List)[1];
      expect(tool['content'], hasLength(16000));
      expect(tool['tool_call_id'], 'call-1');
    },
  );

  test('a long message crosses several records', () async {
    final (_, a, b) = await _pair(max: 4096);
    final text = List.generate(3000, (i) => '字$i').join();
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': text,
    });
    await a.round();
    await b.round();
    expect(b.texts(), ['user:$text']);
  });

  test(
    'marks, removals and deletes reach the other device; deleted text leaves the hub',
    () async {
      final (hub, a, b) = await _pair();
      final topic = await a.store.create();
      await a.store.append(topic, {'role': 'user', 'content': 'secret plan'});
      await a.store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': 'q',
      });
      await a.store.append(ConversationStore.mainId, {
        'role': 'assistant',
        'content': 'r',
      });
      await a.round();
      await b.round();
      final reply =
          (b.store.conversation(ConversationStore.mainId)['messages'] as List)
              .last;
      await b.store.setFeedback(
        ConversationStore.mainId,
        reply['id'] as String,
        'like',
      );
      await b.round();
      await a.round();
      expect(
        (a.store.conversation(ConversationStore.mainId)['messages'] as List)
            .last['feedback'],
        'like',
      );

      await a.store.truncateForRegeneration(
        ConversationStore.mainId,
        (a.store.conversation(ConversationStore.mainId)['messages'] as List)
                .last['time']
            as String,
      );
      await a.store.syncEdit(
        (rows) => rows.removeWhere((r) => r['id'] == topic),
      );
      await a.round();
      await b.round();
      expect(b.texts(), isEmpty);
      expect(b.store.conversations.any((r) => r['id'] == topic), isFalse);
      // A compacted the log: the deleted text is gone from the hub.
      expect(hub.snapshot, isNotNull);
      expect(hub.plaintext(), isNot(contains('secret plan')));

      // A device joining later starts from the snapshot.
      final c = await _Device('c', hub, a.keys).open();
      await c.round();
      expect(c.store.conversations.any((r) => r['id'] == topic), isFalse);
      expect(c.texts(), isEmpty);
      await b.store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': 'after',
      });
      await b.round();
      await c.round();
      expect(c.texts(), ['user:after']);
    },
  );

  test('a joining device merges its own history after the Space\'s', () async {
    final (hub, a, _) = await _pair();
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'old',
    });
    await a.round();
    final c = _Device('c', hub, a.keys);
    await c.store.open();
    await c.store.ensureMain();
    await c.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'mine',
    });
    await c.open();
    await c.round();
    await a.round();
    expect(c.texts(), ['user:old', 'user:mine']);
    expect(a.texts(), c.texts());
  });

  test(
    'settings: the later write in hub order wins; device-local keys never sync',
    () async {
      final (_, a, b) = await _pair();
      a.settings.values['user_name'] = '小雨';
      a.settings.values['theme'] = 'dark';
      await a.round();
      await b.round();
      expect(b.settings.values['user_name'], '小雨');
      expect(b.settings.values.containsKey('theme'), isFalse);

      b.settings.values['user_name'] = '雨';
      a.settings.values['user_name'] = 'Yu';
      await b.round();
      await a.round();
      await b.round();
      expect(a.settings.values['user_name'], 'Yu');
      expect(b.settings.values['user_name'], 'Yu');
    },
  );

  test('device names and the background owner travel in settings', () async {
    final (_, a, b) = await _pair();
    a.settings.values[backgroundOwnerKey] = 'b';
    a.settings.values[extractionOwnerKey] = 'a';
    // A cannot write B's entry.
    a.settings.values['device.b'] = {'name': 'fake', 'model': 'x'};
    await a.round();
    await b.round();
    await a.round();
    final model = b.settingsLog.model as SettingsSyncModel;
    expect(model.backgroundOwner, 'b');
    expect(model.extractionOwner, 'a');
    expect(model.deviceNames['a']!.name, 'a phone');
    expect(model.deviceNames['b']!.name, 'b phone');
    expect(
      (a.settingsLog.model as SettingsSyncModel).deviceNames['b']!.name,
      'b phone',
    );
  });

  test('a snapshot from before this device changed its own entry is '
      'corrected', () async {
    final settings = _Settings();
    final model = SettingsSyncModel(
      settings,
      device: 'a',
      self: DeviceInfo(name: 'a phone', model: 'iPhone'),
    );
    final first = await model.changes();
    expect(first.map((op) => op['key']), contains('device.a'));
    expect(await model.changes(), isEmpty);
    // The Space's snapshot still holds an older name for this device.
    await model.restore({
      'settings': {
        'device.a': {'name': 'old phone', 'model': 'iPhone'},
      },
    });
    final again = await model.changes();
    expect(again.where((op) => op['key'] == 'device.a').single['value'], {
      'name': 'a phone',
      'model': 'iPhone',
    });
    expect(await model.changes(), isEmpty);
  });

  test('the task mode travels in settings; a value outside the three does '
      'not', () async {
    final (_, a, b) = await _pair();
    a.settings.values[taskModeKey] = 'confirm';
    await a.round();
    await b.round();
    expect(b.settings.values[taskModeKey], 'confirm');
    a.settings.values[taskModeKey] = null;
    await a.round();
    await b.round();
    expect(b.settings.values[taskModeKey], isNull);
    Map<String, Object?> op(Object? value) => {
      'type': 'setting.set',
      'key': taskModeKey,
      'value': value,
    };
    for (final v in ['auto', 'confirm', 'read_only', null]) {
      expect(validSettingOp(op(v)), isTrue, reason: '$v');
    }
    for (final v in [
      'ask',
      'READ_ONLY',
      1,
      true,
      {'mode': 'auto'},
    ]) {
      expect(validSettingOp(op(v)), isFalse, reason: '$v');
    }
    expect(SettingsSyncModel.pushedKey(taskModeKey), isFalse);
  });

  test('a failed apply is read again on the next round', () async {
    final (_, a, b) = await _pair();
    a.settings.values['user_name'] = 'Yu';
    await a.round();
    b.settings.failNext = true;
    await expectLater(b.round(), throwsStateError);
    expect(b.settings.values.containsKey('user_name'), isFalse);
    await b.round();
    expect(b.settings.values['user_name'], 'Yu');
  });

  test('a joining device takes the Space settings over its defaults', () async {
    final (hub, a, _) = await _pair();
    a.settings.values['user_name'] = 'Yu';
    await a.round();
    final c = _Device('c', hub, a.keys);
    c.settings.values['user_name'] = 'default';
    c.settings.values['persona'] = 'calm';
    await c.open();
    await c.round();
    await a.round();
    expect(c.settings.values['user_name'], 'Yu');
    expect(a.settings.values['user_name'], 'Yu');
    // A key the Space did not have yet comes from the new device.
    expect(a.settings.values['persona'], 'calm');
  });

  test('an orphan mark neither creates nor deletes a conversation', () async {
    final (_, _, b) = await _pair();
    await b.round();
    final model = b.log.model;
    await model.apply([
      (
        op: {
          'type': 'message.mark',
          'session': 'ghost',
          'message': 'x:1',
          'set': {'removed': true},
          'n': 1,
          'at': '2026-12-03T00:00:00Z',
        },
        from: 'a',
        own: false,
      ),
    ]);
    expect(b.store.conversations.any((r) => r['id'] == 'ghost'), isFalse);
    expect(
      (await model.changes()).where((op) => op['type'] == 'session.delete'),
      isEmpty,
    );
  });

  test('a mark with feedback that is not a word is not applied', () async {
    final (_, a, b) = await _pair();
    await a.store.append(ConversationStore.mainId, {
      'role': 'assistant',
      'content': 'r',
    });
    await a.round();
    await b.round();
    final reply =
        (b.store.conversation(ConversationStore.mainId)['messages'] as List)
            .last;
    await b.log.model.apply([
      (
        op: {
          'type': 'message.mark',
          'session': ConversationStore.mainId,
          'message': reply['id'],
          'set': {'feedback': true},
          'n': 2,
          'at': '2026-12-03T00:00:00Z',
        },
        from: 'a',
        own: false,
      ),
    ]);
    expect(
      (b.store.conversation(ConversationStore.mainId)['messages'] as List).last
          .containsKey('feedback'),
      isFalse,
    );
  });

  test('a mark whose feedback is neither null nor a string is refused whole, '
      'as on the desktop', () {
    Map<String, dynamic> mark(Map<String, dynamic> set) => {
      'type': 'message.mark',
      'session': ConversationStore.mainId,
      'message': 'p:1',
      'set': set,
    };
    expect(validConversationOp(mark({'feedback': 42})), isFalse);
    expect(
      validConversationOp(mark({'feedback': 42, 'text': 'changed'})),
      isFalse,
    );
    expect(
      validConversationOp(mark({'feedback': true, 'removed': true})),
      isFalse,
    );
    expect(
      validConversationOp(
        mark({
          'feedback': {'v': 'like'},
        }),
      ),
      isFalse,
    );
    expect(validConversationOp(mark({'feedback': null})), isTrue);
    expect(validConversationOp(mark({'feedback': 'meh'})), isTrue);
    expect(
      validConversationOp(mark({'feedback': 'like', 'text': 'changed'})),
      isTrue,
    );
    expect(validConversationOp(mark({'text': 'changed'})), isTrue);
  });

  /// A and B both hold 「有用」 on one reply; B goes away while A takes it
  /// back and the hub compacts past B's cursor. [whileAway] runs on B then.
  Future<(_Device, _Device, String)> feedbackTakenBackWhileAway(
    Future<void> Function(_Device b, String reply) whileAway,
  ) async {
    final hub = FakeHub('space-3');
    final keys = Keyring();
    final a = await _Device('a', hub, keys).open(owner: true, snapshotEvery: 1);
    final b = await _Device('b', hub, keys).open();
    await a.store.append(ConversationStore.mainId, {
      'role': 'assistant',
      'content': 'r',
    });
    await a.round();
    await b.round();
    final reply =
        (a.store.conversation(ConversationStore.mainId)['messages'] as List)
                .last['id']
            as String;
    await a.store.setFeedback(ConversationStore.mainId, reply, 'like');
    await a.round();
    await b.round();
    expect(_feedbackOf(b, reply), 'like');
    await a.store.setFeedback(ConversationStore.mainId, reply, null);
    await a.round();
    for (final text in ['one', 'two', 'three']) {
      await a.store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': text,
      });
      await a.round();
    }
    expect(hub.floorSeq, greaterThan(b.log.cursor));
    await whileAway(b, reply);
    return (a, b, reply);
  }

  test('feedback taken back while a device was away is cleared there by the '
      'snapshot, not sent back', () async {
    final (a, b, reply) = await feedbackTakenBackWhileAway((_, _) async {});
    await b.round();
    expect(_feedbackOf(b, reply), isNull);
    expect(
      (await b.log.model.changes()).where((op) => op['type'] == 'message.mark'),
      isEmpty,
    );
    await a.round();
    expect(_feedbackOf(a, reply), isNull);
  });

  test('feedback changed on the away device before the snapshot is kept and '
      'sent', () async {
    final (a, b, reply) = await feedbackTakenBackWhileAway(
      (b, reply) =>
          b.store.setFeedback(ConversationStore.mainId, reply, 'dislike'),
    );
    await b.round();
    expect(_feedbackOf(b, reply), 'dislike');
    await a.round();
    expect(_feedbackOf(a, reply), 'dislike');
  });

  test('an edit past one record is split and arrives whole', () async {
    final (_, a, b) = await _pair(max: 4096);
    await a.store.append(ConversationStore.mainId, {
      'role': 'assistant',
      'content': 'short',
    });
    await a.round();
    await b.round();
    final text = List.generate(3000, (i) => '字$i').join();
    await a.store.syncEdit((rows) {
      final main = rows.firstWhere((r) => r['id'] == ConversationStore.mainId);
      (main['messages'] as List).last['content'] = text;
    });
    await a.round();
    await b.round();
    expect(b.texts(), ['assistant:$text']);
    expect(a.texts(), ['assistant:$text']);
  });

  test(
    '"use this device\'s settings" writes the device\'s values over the Space\'s',
    () async {
      final (hub, a, _) = await _pair();
      a.settings.values['user_name'] = 'Yu';
      a.settings.values['persona'] = {'style': 'calm'};
      a.settings.values[backgroundOwnerKey] = 'a';
      a.settings.values['quiet_hours'] = {'start': '22:00', 'end': '07:00'};
      await a.round();
      final c = _Device('c', hub, a.keys);
      // Unset here: pushing it would clear the Space's.
      c.settings.values['quiet_hours'] = null;
      c.settings.values['user_name'] = 'Mine';
      // Equal to the Space's: written again all the same.
      c.settings.values['persona'] = {'style': 'calm'};
      c.settings.values[backgroundOwnerKey] = 'auto';
      await c.open();
      final model = c.settingsLog.model as SettingsSyncModel;
      model.pushLocal();
      final before = c.settingsHub.entries.length;
      await c.round();
      expect(model.pushPending, isFalse);
      expect(c.settings.values['user_name'], 'Mine');
      await a.round();
      expect(a.settings.values['user_name'], 'Mine');
      expect(model.backgroundOwner, 'a');
      expect(a.settings.values[backgroundOwnerKey], 'a');
      // FakeIdentity seals base64 of [epoch, ad, plaintext, nonce].
      final sent = [
        for (final item in c.settingsHub.entries.skip(before))
          if (item.entry['from'] == 'c')
            for (final op
                in (jsonDecode(
                          (jsonDecode(
                                    utf8.decode(
                                      base64Decode(
                                        item.entry['body'] as String,
                                      ),
                                    ),
                                  )
                                  as List)[2]
                              as String,
                        )
                        as Map)['ops']
                    as List)
              if (op['type'] == 'setting.set') op['key'],
      ];
      expect(sent, containsAll(['user_name', 'persona']));
      expect(sent, isNot(contains(backgroundOwnerKey)));
      // Unset here, it took the Space's value first: nothing is cleared.
      expect(a.settings.values['quiet_hours'], isNotNull);
      expect(c.settings.values['quiet_hours'], isNotNull);
    },
  );

  test(
    'keeping some settings from this device pushes only those keys',
    () async {
      final (hub, a, _) = await _pair();
      a.settings.values['user_name'] = 'Yu';
      a.settings.values['persona'] = {'style': 'calm'};
      await a.round();
      final c = _Device('c', hub, a.keys);
      c.settings.values['user_name'] = 'Mine';
      c.settings.values['persona'] = {'style': 'bold'};
      await c.open();
      final model = c.settingsLog.model as SettingsSyncModel;
      model.pushLocal(['user_name']);
      expect(model.pushPending, isTrue);
      await c.round();
      expect(model.pushPending, isFalse);
      await a.round();
      // The key kept from here wins; the other takes the Space's value.
      expect(a.settings.values['user_name'], 'Mine');
      expect(c.settings.values['user_name'], 'Mine');
      expect(a.settings.values['persona'], {'style': 'calm'});
      expect(c.settings.values['persona'], {'style': 'calm'});
    },
  );

  test('a malformed snapshot is refused before anything is restored', () async {
    final hub = FakeHub('space-3');
    final keys = Keyring();
    final a = await _Device('a', hub, keys).open(owner: true, snapshotEvery: 1);
    for (final text in ['one', 'two']) {
      await a.store.append(ConversationStore.mainId, {
        'role': 'user',
        'content': text,
      });
      await a.round();
    }
    final good = hub.snapshot!;
    final seq = good['snapshotSeq'] as int;
    final forger = FakeIdentity('a', keys);
    Map<String, dynamic> forged(String text) {
      final head = {
        'v': 1,
        'space': hub.space,
        'snapshotSeq': seq,
        'from': 'a',
        'epoch': keys.epoch,
      };
      final ad = '${hub.space}|a|${keys.epoch}|snapshot-$seq|1';
      final unsigned = {
        ...head,
        'parts': [forger.seal(keys.epoch, ad, text)],
      };
      return {...unsigned, 'sig': forger.signSnapshot(unsigned)};
    }

    final state = a.log.model.snapshot();
    for (final text in [
      '{not json',
      jsonEncode({
        'v': 1,
        'log': 'conversations',
        'seq': seq,
        'applied': ['a'],
        'state': state,
      }),
      jsonEncode({
        'v': 1,
        'log': 'conversations',
        'seq': seq,
        'applied': {'a': 'two'},
        'state': state,
      }),
    ]) {
      hub.snapshot = forged(text);
      final c = await _Device('c', hub, keys).open();
      await expectLater(
        c.log.sync(hub.as('c')),
        throwsA(
          isA<OpLogStop>().having((e) => e.reason, 'reason', 'bad_snapshot'),
        ),
      );
      expect(c.texts(), isEmpty);
      expect(c.log.cursor, 0);
    }
  });

  test('cursor_expired answered with a snapshot not past the cursor is a '
      'reset, not a loop or a rollback', () async {
    final hub = FakeHub('space-2');
    final keys = Keyring();
    final a = await _Device('a', hub, keys).open(owner: true, snapshotEvery: 1);
    final b = await _Device('b', hub, keys).open();
    Future<void> say(String text) => a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': text,
    });
    await say('one');
    await a.round();
    await say('two');
    await a.round();
    await b.round();
    final old = jsonDecode(jsonEncode(hub.snapshot)) as Map<String, dynamic>;
    expect(old['snapshotSeq'], b.log.cursor);
    for (final text in ['three', 'four', 'five']) {
      await say(text);
      await a.round();
    }
    expect(hub.floorSeq, greaterThan(b.log.cursor));
    hub.snapshot = old;
    await expectLater(
      b.log.sync(hub.as('b')),
      throwsA(isA<OpLogStop>().having((e) => e.reason, 'reason', 'hub_reset')),
    );
    expect(b.log.cursor, old['snapshotSeq']);
  });

  test(
    'the phone keeps the assistant name and persona in its own stores',
    () async {
      SharedPreferences.setMockInitialValues({});
      final names = UserNameStore();
      await names.load();
      final persona = PersonaStore();
      await persona.load();
      final binding = PhoneSettingsBinding(names, persona);
      expect(binding.read()['assistant_name'], isNull);
      expect(binding.read()['persona'], isNull);
      await binding.write({
        'user_name': '小雨',
        'assistant_name': '芽芽',
        'persona': {
          'style': 'warm and brief',
          'preset': 'calm',
          'strength': 'standard',
          'scopes': ['chat', 'diary'],
        },
      });
      expect(names.name, '小雨');
      expect(persona.persona.name, '芽芽');
      expect(persona.persona.style, 'warm and brief');
      expect(persona.persona.strength, PersonaStrength.standard);
      expect(persona.persona.scopes, {PersonaScope.chat, PersonaScope.diary});
      expect(binding.read()['persona'], {
        'style': 'warm and brief',
        'preset': 'calm',
        'strength': 'standard',
        'scopes': ['chat', 'diary'],
      });
      // A desktop value carries only style and template: the rest stays.
      await binding.write({
        'persona': {'style': 'plain'},
      });
      expect(persona.persona.style, 'plain');
      expect(persona.persona.name, '芽芽');
      expect(persona.persona.strength, PersonaStrength.standard);
      await binding.write({'assistant_name': null, 'persona': null});
      expect(persona.persona.name, defaultAssistantName);
      expect(binding.read()['persona'], isNull);
    },
  );

  test('a strength change on the default persona reaches the Space, and an '
      'unset persona resets it', () async {
    SharedPreferences.setMockInitialValues({});
    final names = UserNameStore();
    await names.load();
    final persona = PersonaStore();
    await persona.load();
    final binding = PhoneSettingsBinding(names, persona);
    expect(binding.read()['persona'], isNull);
    await persona.updateStrength(strength: PersonaStrength.off);
    expect(binding.read()['persona'], containsPair('strength', 'off'));
    expect(binding.read()['persona'], containsPair('style', ''));
    await binding.write({'persona': null});
    expect(persona.persona.strength, const Persona().strength);
    expect(binding.read()['persona'], isNull);
  });

  test('the phone tolerates what a desktop allows and keeps what it is '
      'not sent', () async {
    SharedPreferences.setMockInitialValues({});
    final names = UserNameStore();
    await names.load();
    final saved = PersonaStore();
    await saved.load();
    await saved.apply(name: '芽芽', style: 'warm', preset: 'sprig');
    // Not loaded yet when the Space's name arrives.
    final persona = PersonaStore();
    final binding = PhoneSettingsBinding(names, persona);
    await names.set('小雨');
    await binding.write({
      'user_name': '${'很长的名字' * 6}🙂',
      'assistant_name': 'Mo',
    });
    expect(names.name, '小雨');
    expect(persona.persona.name, 'Mo');
    expect(persona.persona.style, 'warm');
    expect(persona.persona.preset, 'sprig');
    // A name this phone cannot hold keeps the one it has.
    await binding.write({'assistant_name': '${'x' * 60}!'});
    expect(persona.persona.name, 'Mo');
  });

  test(
    'a persona this phone cannot hold does not cost the name beside it',
    () async {
      SharedPreferences.setMockInitialValues({});
      final names = UserNameStore();
      await names.load();
      final persona = PersonaStore();
      await persona.load();
      await persona.apply(name: '芽芽', style: 'warm', preset: 'sprig');
      final binding = PhoneSettingsBinding(names, persona);
      await binding.write({
        'assistant_name': 'Mo',
        'persona': {'style': 'x' * (personaStyleMax + 1)},
      });
      expect(persona.persona.name, 'Mo');
      expect(persona.persona.style, 'warm');
      expect(persona.persona.preset, 'sprig');
    },
  );

  test('a record from a sender the chain does not know yet stops the pull '
      'and is read once it is known', () async {
    final (hub, a, _) = await _pair();
    final c = await _Device('c', hub, a.keys).open();
    final identity = _Gated('b', a.keys);
    final store = ConversationStore(_Memory());
    await store.open();
    await store.ensureMain();
    final log = OpLog.open(
      name: 'conversations',
      space: hub.space,
      model: ConversationSyncModel(store, opBudget: 46000),
      options: OpLogOptions(identity: identity, save: (_) {}),
    );
    List<String> texts() => [
      for (final m
          in store.conversation(ConversationStore.mainId)['messages'] as List)
        '${m['content']}',
    ];
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'from a',
    });
    await a.round();
    await c.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'from c',
    });
    await c.round();
    final unverified = throwsA(
      isA<OpLogStop>().having((e) => e.reason, 'reason', 'unverified'),
    );
    await expectLater(log.sync(hub.as('b')), unverified);
    // What came before is taken; c's record is not passed over.
    expect(texts(), ['from a']);
    final stopped = log.cursor;
    await expectLater(log.sync(hub.as('b')), unverified);
    expect(log.cursor, stopped);
    identity.known.add('c');
    await log.sync(hub.as('b'));
    expect(texts(), ['from a', 'from c']);
  });

  test('a known sender\'s record with a bad or missing signature is passed '
      'over for good', () async {
    final (hub, a, b) = await _pair();
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'forged',
    });
    await a.round();
    hub.entries.last.entry['sig'] = 'a:forged';
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'no sig',
    });
    await a.round();
    hub.entries.last.entry['sig'] = 42;
    await a.store.append(ConversationStore.mainId, {
      'role': 'user',
      'content': 'good',
    });
    await a.round();
    await b.round();
    expect(b.texts(), ['user:good']);
    expect(b.log.cursor, hub.lastSeq);
  });
}

class _Gated extends FakeIdentity {
  _Gated(super.device, super.keys);
  final known = {'a', 'b'};
  @override
  bool knows(String device) => known.contains(device);
}
