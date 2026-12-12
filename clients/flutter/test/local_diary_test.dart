import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ledger/replay.dart' show replay;
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/personal/diary_material.dart';
import 'package:nova_mobile/personal/local_diary.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

final _now = DateTime(2026, 11, 25, 9);
DiarySource _source(String id, String text, {int daysAgo = 1}) => DiarySource(
  id: id,
  kind: 'user_message',
  text: text,
  time: DateTime(2026, 11, 25 - daysAgo, 20),
);
String _reply(List<(String, List<String>)> paragraphs) => jsonEncode({
  'paragraphs': [
    for (final (text, refs) in paragraphs) {'text': text, 'refs': refs},
  ],
});

/// The diary section the stored ops replay to.
Map<String, dynamic> _storedDiary(MemoryLifePersistence disk) =>
    replay('local', (jsonDecode(disk.value!) as Map)['ops'])['diary']
        as Map<String, dynamic>;

class _Disk extends MemoryLifePersistence {
  Completer<void>? hold;
  int writes = 0;
  @override
  Future<void> write(String next) async {
    writes++;
    await hold?.future;
    await super.write(next);
  }
}

class _Fixture {
  _Fixture(this.sources, {this.reply});
  final List<DiarySource> sources;
  final disk = _Disk();
  FutureOr<String> Function(int call)? reply;
  final prompts = <List<Map<String, dynamic>>>[];
  DateTime now = _now;
  bool readable = true;
  LocalDiary? current;
  final closed = <LocalDiary>{};

  void close(LocalDiary diary) {
    closed.add(diary);
    diary.dispose();
  }

  Future<LocalDiary> open({bool enabled = true}) async {
    final diary = current = LocalDiary(
      persistence: disk,
      enabled: enabled,
      now: () => now,
      timeout: const Duration(milliseconds: 200),
      material: () => readable
          ? DiaryMaterial(
              ids: {for (final source in sources) source.id},
              sources: () => sources,
            )
          : null,
      model: (messages, cancelled) async {
        prompts.add(messages);
        return await reply!(prompts.length);
      },
    );
    addTearDown(() {
      if (!closed.contains(diary)) diary.dispose();
    });
    await diary.open();
    return diary;
  }
}

/// On-device chat selected; the support route is whatever is saved in storage.
class _OnDeviceChat extends ModelSettings {
  @override
  Future<ModelConfiguration?> read() async => ModelConfiguration(
    endpoint: localModelEndpoint,
    model: 'qwen3.5-2b-mlx',
    key: '',
    protocol: ModelProtocol.local,
  );
}

class _Recorder extends ModelClient {
  final used = <ModelConfiguration>[];
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    used.add(configuration);
    yield {'content': 'entry'};
  }
}

void main() {
  group('settingsDiaryModel', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test(
      'uses the cloud support route while on-device chat is selected',
      () async {
        final settings = _OnDeviceChat();
        final credential = await settings.credentials.save(
          endpoint: 'https://support.example/v1',
          key: 'sk-support',
        );
        await settings.saveSupport(
          endpoint: 'https://support.example/v1',
          model: 'support',
          credentialId: credential.id,
        );
        final client = _Recorder();
        final text = await settingsDiaryModel(settings, client: (_) => client)(
          const [],
          Completer<void>().future,
        );
        expect(text, 'entry');
        expect(client.used.single.endpoint, 'https://support.example/v1');
        expect(client.used.single.isLocal, isFalse);
      },
    );

    test('with no cloud route it is no_model, never on-device', () async {
      final client = _Recorder();
      await expectLater(
        settingsDiaryModel(_OnDeviceChat(), client: (_) => client)(
          const [],
          Completer<void>().future,
        ),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'no_model'),
        ),
      );
      expect(client.used, isEmpty);
    });
  });

  test('writes yesterday in first person from what the user said', () async {
    final f = _Fixture(
      [
        _source('a', '预算3万元定了，有点紧张'),
        _source('b', '前几天的事', daysAgo: 2),
        _source('today', '今天的事', daysAgo: 0),
      ],
      reply: (_) =>
          '```json\n${_reply([
            ('11月24日，你把预算3万元定下来了，我替你松了口气。', ['s1']),
            ('你花了3元。', ['s1']),
            ('没有出处的话。', ['s9']),
          ])}\n```',
    );
    final diary = await f.open();
    await diary.check();
    expect(diary.state, 'written');
    final entry = diary.entries.single;
    expect(entry.day, '2026-11-24');
    // Its own date is known; the unsupported paragraphs are dropped alone.
    expect(entry.text, '11月24日，你把预算3万元定下来了，我替你松了口气。');
    final prompt =
        jsonDecode(f.prompts.single.last['content'] as String) as Map;
    expect(prompt['day'], '2026-11-24');
    expect((prompt['items'] as List).map((row) => row['text']), [
      '预算3万元定了，有点紧张',
    ]);
    // Reopening keeps it and does not write the day twice.
    final again = await f.open();
    expect(again.entries.single.text, entry.text);
  });

  test(
    'the day keeps the mood its own line names, never as a paragraph',
    () async {
      final f = _Fixture(
        [_source('a', '预算3万元定了，有点紧张')],
        reply: (call) => [
          jsonEncode({
            'text': '你把预算定下来了，我替你松了口气。',
            'refs': ['s1'],
          }),
          jsonEncode({'mood': call == 1 ? 'warm' : 'thrilled'}),
        ].join('\n'),
      );
      final diary = await f.open();
      await diary.check();
      expect(diary.state, 'written');
      final entry = diary.entries.single;
      expect(entry.text, '你把预算定下来了，我替你松了口气。');
      expect(entry.mood, DiaryMood.warm);
      // Saved with the entry and read back.
      expect((await f.open()).entries.single.mood, DiaryMood.warm);
      // A word outside the four reads as no mood.
      expect(DiaryMood.parse('thrilled'), isNull);
      // An older entry without one stays neutral.
      expect(
        DiaryEntry.fromSnapshot([
          {'id': 'diary:2026-11-20', 'day': '2026-11-20', 'text': '旧的'},
        ]).single.mood,
        isNull,
      );
    },
  );

  test('catches up on missed days, one per run, newest first', () async {
    final f = _Fixture(
      [
        _source('a', '三天前', daysAgo: 3),
        _source('b', '前天', daysAgo: 2),
        _source('old', '太早了', daysAgo: 4),
      ],
      reply: (_) => _reply([
        ('我记得这一天。', ['s1']),
      ]),
    );
    final diary = await f.open();
    await diary.check();
    expect(diary.entries.map((row) => row.day), ['2026-11-23']);
    await diary.check();
    await diary.check();
    expect(diary.entries.map((row) => row.day), ['2026-11-23', '2026-11-22']);
    expect(f.prompts, hasLength(2));
  });

  test('no material, no model call', () async {
    final f = _Fixture([_source('today', '今天', daysAgo: 0)]);
    final diary = await f.open();
    await diary.check();
    expect(f.prompts, isEmpty);
    expect(diary.state, 'no_material');
  });

  test('a disabled diary stays silent until it is turned on', () async {
    final f = _Fixture(
      [_source('a', '昨天')],
      reply: (_) => _reply([
        ('我陪着你。', ['s1']),
      ]),
    );
    final diary = await f.open(enabled: false);
    await diary.check();
    expect(f.prompts, isEmpty);
    diary.setEnabled(true);
    await diary.check();
    expect(diary.entries, hasLength(1));
  });

  test(
    'failures name a reason, are retried later and stop after three',
    () async {
      final f = _Fixture([_source('a', '昨天花了3元')]);
      final replies = <FutureOr<String> Function()>[
        () => 'not json',
        () => _reply([
          ('你花了30元。', ['s1']),
        ]),
        () => Completer<String>().future,
      ];
      f.reply = (call) => replies[call - 1]();
      var diary = await f.open();
      for (final state in ['invalid_output', 'fact_mismatch', 'timeout']) {
        await diary.check();
        expect(diary.state, state);
        await diary.check();
        f.now = f.now.add(const Duration(minutes: 6));
        // The budget survives a restart.
        diary = await f.open();
      }
      await diary.check();
      expect(f.prompts, hasLength(3));
      expect(diary.entries, isEmpty);
    },
  );

  test('a missing model costs no attempt', () async {
    final f = _Fixture([_source('a', '昨天')]);
    f.reply = (_) => throw StateError('no_model');
    final diary = await f.open();
    for (var i = 0; i < 4; i++) {
      await diary.check();
    }
    expect(diary.state, 'no_model');
    f.reply = (_) => _reply([
      ('我在。', ['s1']),
    ]);
    await diary.check();
    expect(diary.entries, hasLength(1));
  });

  test(
    'a removed source takes its entry along, also across restarts',
    () async {
      final f = _Fixture(
        [_source('a', '昨天'), _source('b', '前天', daysAgo: 2)],
        reply: (_) => _reply([
          ('我记得。', ['s1']),
        ]),
      );
      final diary = await f.open();
      await diary.check();
      await diary.check();
      expect(diary.entries, hasLength(2));
      // An unreadable store is not proof that anything was removed.
      f.readable = false;
      await diary.reconcile();
      expect(diary.entries, hasLength(2));
      f.readable = true;
      f.sources.removeWhere((row) => row.id == 'a');
      await diary.reconcile();
      expect(diary.entries.map((row) => row.day), ['2026-11-23']);
      // Gone from the stored diary, and its day is not blocked.
      expect((_storedDiary(f.disk)['entries'] as Map).keys, ['2026-11-23']);
      expect(_storedDiary(f.disk)['closed'], isEmpty);
      f.sources.clear();
      expect((await f.open()).entries, isEmpty);
    },
  );

  test(
    'a source removed or edited while writing discards the result',
    () async {
      for (final edit in [false, true]) {
        final f = _Fixture([_source('a', '昨天'), _source('b', '也是昨天')]);
        final gate = Completer<String>();
        f.reply = (_) => gate.future;
        final diary = await f.open();
        final run = diary.check();
        await pumpEventQueue();
        expect(f.prompts, hasLength(1));
        f.sources.removeAt(0);
        if (edit) f.sources.insert(0, _source('a', '改过了'));
        await diary.reconcile();
        gate.complete(
          _reply([
            ('我记得。', ['s1']),
          ]),
        );
        await run;
        expect(diary.entries, isEmpty);
        expect(diary.state, 'stale');
      }
    },
  );

  test('a deleted day is never written again', () async {
    final f = _Fixture(
      [_source('a', '昨天')],
      reply: (_) => _reply([
        ('我记得。', ['s1']),
      ]),
    );
    final diary = await f.open();
    await diary.check();
    await diary.delete(diary.entries.single.id);
    await diary.check();
    final again = await f.open();
    await again.check();
    expect(again.entries, isEmpty);
    expect(f.prompts, hasLength(1));
    expect(f.disk.value, isNot(contains('我记得')));
  });

  test('a deletion outlives the writing window', () async {
    final f = _Fixture(
      [_source('a', '昨天')],
      reply: (_) => _reply([
        ('我记得。', ['s1']),
      ]),
    );
    final diary = await f.open();
    await diary.check();
    await diary.delete(diary.entries.single.id);
    f.now = _now.add(const Duration(days: 9));
    f.sources.add(_source('later', '后来', daysAgo: -8));
    await diary.check();
    f.now = _now;
    await (await f.open()).check();
    expect(f.prompts, hasLength(2));
    final stored = _storedDiary(f.disk);
    expect(stored['entries'], isNot(contains('2026-11-24')));
    expect(stored['closed'], contains('2026-11-24'));
  });

  test('nothing is sent once it is withdrawn while preparing', () async {
    for (final disable in [true, false]) {
      final f = _Fixture([_source('a', '昨天')], reply: (_) => '');
      final diary = await f.open();
      f.disk.hold = Completer();
      final run = diary.check();
      await pumpEventQueue();
      if (disable) {
        diary.setEnabled(false);
      } else {
        f.sources.clear();
      }
      f.disk.hold!.complete();
      await run;
      expect(f.prompts, isEmpty);
      expect(diary.state, 'stale');
    }
  });

  test('a failed deletion brings back only its own entry', () async {
    final f = _Fixture(
      [_source('a', '昨天'), _source('b', '前天', daysAgo: 2)],
      reply: (_) => _reply([
        ('我记得。', ['s1']),
      ]),
    );
    final diary = await f.open();
    await diary.check();
    await diary.check();
    f.disk
      ..hold = Completer()
      ..fail = true;
    final deletion = expectLater(
      diary.delete('diary:2026-11-24'),
      throwsStateError,
    );
    f.sources.removeWhere((row) => row.id == 'b');
    final reconcile = diary.reconcile().catchError((Object _) {});
    f.disk.hold!.complete();
    await Future.wait([deletion, reconcile]);
    expect(diary.entries.map((row) => row.day), ['2026-11-24']);
  });

  test('nothing is written once the Space is closed', () async {
    for (final sent in [false, true]) {
      final gate = Completer<String>();
      final f = _Fixture([_source('a', '昨天')], reply: (_) => gate.future);
      final diary = await f.open();
      if (!sent) f.disk.hold = Completer();
      final run = diary.check();
      await pumpEventQueue();
      f.close(diary);
      f.disk.hold?.complete();
      final writes = f.disk.writes;
      gate.complete(
        _reply([
          ('我记得。', ['s1']),
        ]),
      );
      await run;
      await pumpEventQueue();
      expect(f.disk.writes, writes);
      expect(f.prompts, hasLength(sent ? 1 : 0));
      expect(f.disk.value, isNot(contains('我记得')));
    }
  });

  test('a deletion the disk cannot take any more is reported', () async {
    final f = _Fixture(
      [_source('a', '昨天')],
      reply: (_) => _reply([
        ('我记得。', ['s1']),
      ]),
    );
    final diary = await f.open();
    await diary.check();
    f.close(diary);
    await expectLater(diary.delete('diary:2026-11-24'), throwsStateError);
  });

  test('an entry that could not be stored is withdrawn and retried', () async {
    final f = _Fixture([_source('a', '昨天')]);
    f.reply = (call) {
      f.disk.fail = call == 1;
      return _reply([
        ('我记得。', ['s1']),
      ]);
    };
    final diary = await f.open();
    await diary.check();
    expect(diary.entries, isEmpty);
    expect(diary.state, 'store_failed');
    f.disk.fail = false;
    f.now = f.now.add(const Duration(minutes: 6));
    await diary.check();
    expect(diary.entries, hasLength(1));
    expect(diary.state, 'written');
  });

  test(
    'a day whose source was removed is written again from the rest',
    () async {
      final f = _Fixture(
        [_source('a', '昨天'), _source('b', '也是昨天')],
        reply: (n) => _reply([
          ('我记得。', n == 1 ? ['s1', 's2'] : ['s1']),
        ]),
      );
      final diary = await f.open();
      await diary.check();
      expect(diary.citesConversation('a'), isFalse);
      f.sources.removeAt(0);
      await diary.reconcile();
      expect(diary.entries, isEmpty);
      f.now = f.now.add(const Duration(minutes: 6));
      await diary.check();
      // Only the entry went; the day is not blocked, and what was removed is
      // not in what NearSide reads the second time.
      expect(f.prompts, hasLength(2));
      final read = jsonEncode(f.prompts.last);
      expect(read, contains('也是昨天'));
      expect('也是昨天'.allMatches(read).length, '昨天'.allMatches(read).length);
      expect(diary.entries, hasLength(1));
    },
  );

  test('an entry knows which conversation it came from', () async {
    final f = _Fixture(
      [_source('message:chat:main:2026', '昨天')],
      reply: (_) => _reply([
        ('我记得。', ['s1']),
      ]),
    );
    final diary = await f.open();
    expect(diary.citesConversation('chat:main'), isFalse);
    await diary.check();
    expect(diary.citesConversation('chat:main'), isTrue);
    expect(diary.citesConversation('chat:other'), isFalse);
  });

  test('missed days follow each other within minutes', () {
    fakeAsync((time) {
      final f = _Fixture(
        [
          for (final back in [1, 2, 3]) _source('$back', '那天', daysAgo: back),
        ],
        reply: (_) => _reply([
          ('我记得。', ['s1']),
        ]),
      );
      late LocalDiary diary;
      unawaited(f.open().then((value) => diary = value));
      time.flushMicrotasks();
      unawaited(diary.check());
      for (var minute = 0; minute < 4; minute++) {
        time.flushMicrotasks();
        f.now = f.now.add(const Duration(minutes: 1));
        time.elapse(const Duration(minutes: 1));
      }
      time.flushMicrotasks();
      expect(diary.entries, hasLength(3));
      // With nothing left to write it waits for the end of the day.
      final writes = f.disk.writes;
      f.now = f.now.add(const Duration(minutes: 30));
      time.elapse(const Duration(minutes: 30));
      expect(f.disk.writes, writes);
      expect(f.prompts, hasLength(3));
      f.close(diary);
    });
  });

  test('a damaged file is not overwritten with an empty diary', () async {
    final f = _Fixture([_source('a', '昨天')])..disk.value = '{broken';
    await expectLater(f.open(), throwsStateError);
    await f.current!.check();
    expect(f.disk.value, '{broken');
    expect(f.prompts, isEmpty);
  });

  test('material is what the user said, kept and asked to remember', () async {
    final conversations = ConversationStore(MemoryLifePersistence());
    await conversations.open();
    await conversations.ensureMain();
    Future<void> say(Map<String, dynamic> message) =>
        conversations.append(ConversationStore.mainId, message);
    await say({
      'role': 'user',
      'content': 'Hello\n\n$localAttachmentHeader- /secret.pdf',
    });
    await say({'role': 'assistant', 'content': 'A reply'});
    await say({
      'role': 'user',
      'content': 'Misheard',
      'voice_transcript_final': false,
    });
    final memory = LocalMemoryStore(MemoryLifePersistence());
    await memory.open();
    final kept = await memory.save(
      kind: 'preference',
      text: 'Likes tea',
      quote: 'tea',
      userUtterance: 'I like tea',
    );
    DiaryMaterial read() => diaryMaterial(
      conversations: conversations,
      memory: memory,
      life: {
        'todos': [
          {
            'id': 't1',
            'title': 'Call home',
            'note': '',
            'status': 'open',
            'updated_at': '2026-11-24T10:00:00Z',
          },
        ],
      },
    );
    expect(read().sources().map((row) => row.text), [
      'Hello',
      'Likes tea',
      'Call home\nstatus: open',
    ]);
    for (final source in read().sources()) {
      expect(read().ids, contains(source.id));
    }
    final noticed = await memory.saveObserved(
      text: 'Likes coffee',
      quote: 'coffee',
      source: 'local:chat:1',
    );
    expect(read().ids, isNot(contains('memory:${noticed!.id}')));
    expect(
      read().sources().map((row) => row.text),
      isNot(contains('Likes coffee')),
    );
    // Retiring it changes nothing a diary entry could cite.
    final before = read().ids;
    expect(await memory.retireObserved({'local:chat:1'}), 1);
    expect(read().ids, before);
    await memory.forget(kept.id);
    expect(read().ids, isNot(contains('memory:${kept.id}')));
    await conversations.clearConversation(ConversationStore.mainId);
    expect(read().ids, {'todo:t1'});
    await memory.close();
  });
}
