import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/local_observer.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart'
    show LocalModelException;
import 'package:nova_mobile/memory/local_memory_observer.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;

final _now = DateTime(2026, 11, 27, 12);
final _t0 = _now.millisecondsSinceEpoch;
const _minute = 60 * 1000;

Map<String, dynamic> _msg(
  int n,
  String chat,
  int at,
  String text, {
  String relation = 'self',
}) => {
  'evidence_id': 'local:chat:$n',
  'chat': chat,
  'relation': relation,
  'created_at': at,
  'text': text,
  'source': 'chat',
};

class _FlakyPersistence extends MemoryPersistence {
  bool fail = false;
  @override
  Future<void> write(String data) async {
    if (fail) throw StateError('disk full');
    await super.write(data);
  }
}

void main() {
  late LocalMemoryStore memory;
  late MemoryPersistence watermark;
  late List<Map<String, dynamic>> messages;
  late List<({String model, List<Map<String, String>> turns, int maxTokens})>
  calls;
  late Future<String> Function(String, List<Map<String, String>>, int) engine;
  String? model;
  Object? readError;
  Completer<void>? readGate;
  var reads = 0, changed = 0;
  Set<String> published = {};
  bool Function()? busy;
  LocalMemoryStore? Function() storeFn = () => memory;

  setUp(() async {
    memory = LocalMemoryStore(MemoryPersistence());
    await memory.open();
    addTearDown(() => memory.close());
    watermark = MemoryPersistence();
    messages = [];
    calls = [];
    engine = (_, _, _) async => '无';
    model = 'local-model';
    readError = null;
    readGate = null;
    reads = 0;
    changed = 0;
    published = {};
    busy = null;
    storeFn = () => memory;
  });

  LocalMemoryObserver observer({int maxBatches = 6, Duration? backlog}) =>
      LocalMemoryObserver(
        localModel: () async => model,
        readMessages: () async {
          reads++;
          await readGate?.future;
          if (readError != null) throw readError!;
          return messages;
        },
        store: () => storeFn(),
        persistence: watermark,
        generate: (m, turns, maxTokens) {
          calls.add((model: m, turns: turns, maxTokens: maxTokens));
          return engine(m, turns, maxTokens);
        },
        publishedEvidence: () => published,
        busy: () => busy?.call() ?? false,
        onChanged: () => changed++,
        now: () => _now,
        maxBatches: maxBatches,
        backlog: backlog ?? const Duration(days: 14),
      );

  int? through() {
    final raw = watermark.value;
    return raw == null ? null : jsonDecode(raw)['through'] as int;
  }

  /// One chat per message, so every message is a batch of its own.
  void threeChats() => messages = [
    _msg(1, 'chat:a', _t0 - 30 * _minute, '我是做后端开发的'),
    _msg(2, 'chat:b', _t0 - 20 * _minute, '周末练手冲咖啡'),
    _msg(3, 'chat:c', _t0 - 10 * _minute, '最近在学古诗词朗诵'),
  ];

  group('batches', () {
    test('keeps time order and never spans two chats', () {
      final result = LocalMemoryObserver.batches([
        _msg(1, 'chat:a', 1, 'a1'),
        _msg(2, 'chat:a', 2, 'a2'),
        _msg(3, 'chat:b', 3, 'b1'),
        _msg(4, 'chat:a', 4, 'a3'),
      ]);
      expect(
        [
          for (final batch in result) [for (final m in batch) m['evidence_id']],
        ],
        [
          ['local:chat:1', 'local:chat:2'],
          ['local:chat:3'],
          ['local:chat:4'],
        ],
      );
    });

    test('splits at localObservationBatchCharacters', () {
      final result = LocalMemoryObserver.batches([
        for (var i = 0; i < 4; i++)
          _msg(i, 'chat:a', i, 'x' * (localObservationBatchCharacters ~/ 3)),
      ]);
      expect(result.map((b) => b.length), [3, 1]);
      final exact = LocalMemoryObserver.batches([
        for (var i = 0; i < 3; i++) _msg(i, 'chat:a', i, 'x' * 600),
      ]);
      expect(exact, hasLength(1), reason: 'exactly the limit still fits');
      final over = LocalMemoryObserver.batches([
        for (var i = 0; i < 3; i++) _msg(i, 'chat:a', i, 'x' * 600),
        _msg(9, 'chat:a', 9, 'y'),
      ]);
      expect(over.map((b) => b.length), [3, 1]);
    });

    test('counts a long message as at most 600 characters', () {
      expect(LocalMemoryObserver.maxMessageCharacters, 600);
      final three = LocalMemoryObserver.batches([
        for (var i = 0; i < 3; i++) _msg(i, 'chat:a', i, 'x' * 5000),
      ]);
      expect(three, hasLength(1), reason: '3 x 600 = 1800');
      final four = LocalMemoryObserver.batches([
        for (var i = 0; i < 4; i++) _msg(i, 'chat:a', i, 'x' * 5000),
      ]);
      expect(four.map((b) => b.length), [3, 1]);
    });

    test('no messages, no batches', () {
      expect(LocalMemoryObserver.batches([]), isEmpty);
    });
  });

  group('local route', () {
    test('saves each kept item as an observed memory with its quote', () async {
      messages = [
        // Out of order on purpose: the observer sorts by time.
        _msg(2, 'chat:a', _t0 - 5 * _minute, '周末都在家练手冲咖啡'),
        _msg(1, 'chat:a', _t0 - 10 * _minute, '我是做后端开发的'),
      ];
      engine = (_, _, _) async => '后端开发｜1\n手冲咖啡｜2';
      await observer().run();
      expect(calls, hasLength(1));
      expect(calls.single.model, 'local-model');
      expect(calls.single.maxTokens, 96);
      expect(calls.single.turns.last['content'], startsWith('1 我：我是做后端开发的'));
      expect(memory.active.map((e) => e.text), ['后端开发', '手冲咖啡']);
      final first = memory.active.first;
      expect(first.origin, LocalMemoryEntry.observedOrigin);
      expect(first.kind, 'fact');
      expect(first.source, 'local:chat:1');
      expect(first.quote, '我是做后端开发的');
      expect(memory.active.last.source, 'local:chat:2');
      expect(changed, 1);
      expect(through(), _t0 - 5 * _minute);
    });

    test(
      'the quote is whitespace-collapsed and at most 120 characters',
      () async {
        final text = '周末练手冲咖啡\n\n  每天一杯 ${'好' * 200}';
        messages = [_msg(1, 'chat:a', _t0 - _minute, text)];
        engine = (_, _, _) async => '手冲咖啡｜1';
        await observer().run();
        final collapsed = text.replaceAll(RegExp(r'\s+'), ' ');
        expect(memory.active.single.quote, collapsed.substring(0, 120));
        expect(memory.active.single.quote, isNot(contains('\n')));
      },
    );

    test('only user messages with text are read', () async {
      messages = [
        _msg(1, 'chat:a', _t0 - 4 * _minute, '我是做后端开发的'),
        _msg(2, 'chat:a', _t0 - 3 * _minute, '需要我看看接口吗', relation: 'app'),
        _msg(3, 'chat:a', _t0 - 2 * _minute, '   '),
        _msg(4, 'chat:a', _t0 - _minute, '他人的话', relation: 'other'),
      ];
      await observer().run();
      final input = calls.single.turns.last['content']!;
      expect(input, '1 我：我是做后端开发的');
    });

    test('onChanged fires only when something was saved', () async {
      threeChats();
      var round = 0;
      engine = (_, _, _) async => ++round == 2 ? '手冲咖啡｜1' : '无';
      await observer().run();
      expect(calls, hasLength(3));
      expect(memory.active, hasLength(1));
      expect(changed, 1);

      changed = 0;
      messages = [_msg(9, 'chat:z', _t0, '我是做后端开发的')];
      engine = (_, _, _) async => '无';
      await observer().run();
      expect(changed, 0);
    });

    test(
      'the watermark is persisted per batch and a second run reads nothing',
      () async {
        threeChats();
        engine = (_, _, _) async => '无';
        final o = observer();
        await o.run();
        expect(calls, hasLength(3));
        expect(through(), _t0 - 10 * _minute);
        await o.run();
        await observer().run();
        expect(calls, hasLength(3));
      },
    );

    test('a message at the watermark itself is not read again', () async {
      messages = [_msg(1, 'chat:a', _t0 - _minute, '我是做后端开发的')];
      watermark.value = jsonEncode({
        'schema_version': 1,
        'through': _t0 - _minute,
      });
      await observer().run();
      expect(calls, isEmpty);
    });

    test('a first run reads only messages within the backlog', () async {
      messages = [
        _msg(
          1,
          'chat:a',
          _t0 - const Duration(days: 20).inMilliseconds,
          '旧的后端开发',
        ),
        _msg(
          2,
          'chat:a',
          _t0 - const Duration(days: 1).inMilliseconds,
          '新的手冲咖啡',
        ),
      ];
      await observer().run();
      expect(calls.single.turns.last['content'], '1 我：新的手冲咖啡');
      expect(through(), _t0 - const Duration(days: 1).inMilliseconds);

      watermark.value = null;
      calls.clear();
      await observer(backlog: const Duration(days: 30)).run();
      expect(calls.single.turns.last['content'], contains('旧的后端开发'));
    });

    test('maxBatches limits a round and the next continues', () async {
      threeChats();
      final o = observer(maxBatches: 2);
      await o.run();
      expect(calls, hasLength(2));
      expect(through(), _t0 - 20 * _minute);
      await o.run();
      expect(calls, hasLength(3));
      expect(calls.last.turns.last['content'], contains('古诗词'));
      expect(through(), _t0 - 10 * _minute);
      await o.run();
      expect(calls, hasLength(3));
    });

    test(
      'a stop between two batches of one millisecond skips nothing',
      () async {
        messages = [
          _msg(1, 'chat:a', _t0 - _minute, '我是做后端开发的'),
          _msg(2, 'chat:b', _t0 - _minute, '周末练手冲咖啡'),
          _msg(3, 'chat:c', _t0, '最近在学古诗词朗诵'),
        ];
        // Interrupted between two batches of one millisecond: the
        // watermark stays before it.
        busy = () => calls.length == 1;
        await observer().run();
        expect(calls, hasLength(1));
        expect(through(), _t0 - _minute - 1);
        // The next round reads the rest; what was read carries a receipt in
        // the ledger and is not read again.
        busy = null;
        calls.clear();
        await observer().run();
        expect(
          calls.any((c) => '${c.turns.last['content']}'.contains('手冲咖啡')),
          isTrue,
        );
        expect(
          calls.any((c) => '${c.turns.last['content']}'.contains('后端开发')),
          isFalse,
        );
        expect(through(), _t0);
      },
    );

    test('busy stops before the next batch without skipping it', () async {
      threeChats();
      var asked = 0;
      busy = () => ++asked > 1;
      await observer().run();
      expect(calls, hasLength(1));
      expect(through(), _t0 - 30 * _minute);

      busy = null;
      calls.clear();
      await observer().run();
      expect(calls, hasLength(2));
      expect(calls.first.turns.last['content'], contains('手冲咖啡'));
      expect(through(), _t0 - 10 * _minute);
    });

    test(
      'dispose during generation saves nothing and keeps the mark',
      () async {
        threeChats();
        final gate = Completer<String>();
        engine = (_, _, _) => gate.future;
        final o = observer();
        final run = o.run();
        await Future<void>.delayed(Duration.zero);
        o.dispose();
        gate.complete('后端开发｜1');
        await run;
        expect(memory.active, isEmpty);
        expect(watermark.value, isNull);
        expect(calls, hasLength(1));
        await o.run();
        expect(calls, hasLength(1), reason: 'a disposed observer never runs');
      },
    );

    test('a store closed mid-run stops the round without saving', () async {
      threeChats();
      engine = (_, _, _) async {
        await memory.close();
        return '后端开发｜1';
      };
      await observer().run();
      expect(calls, hasLength(1));
      expect(watermark.value, isNull);
    });

    test('a failing store does not advance the watermark', () async {
      threeChats();
      final failing = _FlakyPersistence();
      final flaky = LocalMemoryStore(failing);
      await flaky.open();
      addTearDown(flaky.close);
      storeFn = () => flaky;
      engine = (_, _, _) async {
        failing.fail = true;
        return '后端开发｜1';
      };
      await observer().run();
      expect(calls, hasLength(1));
      expect(flaky.active, isEmpty);
      expect(watermark.value, isNull);

      failing.fail = false;
      engine = (_, _, _) async => '后端开发｜1';
      await observer().run();
      expect(flaky.active.single.text, '后端开发');
      expect(through(), _t0 - 10 * _minute);
    });

    test('a duplicate still advances the watermark', () async {
      messages = [_msg(1, 'chat:a', _t0 - _minute, '我是做后端开发的')];
      await memory.saveObserved(text: '后端开发', quote: 'q', source: 'other');
      engine = (_, _, _) async => '后端开发｜1';
      await observer().run();
      expect(memory.active, hasLength(1));
      expect(through(), _t0 - _minute);
    });

    test('busy from the start reads nothing and keeps no watermark', () async {
      threeChats();
      busy = () => true;
      await observer().run();
      expect(calls, isEmpty);
      expect(watermark.value, isNull);
    });

    test('a LocalModelException stops the round at that batch', () async {
      threeChats();
      var n = 0;
      engine = (_, _, _) async {
        if (++n == 2) throw const LocalModelException('busy', 'taken');
        return '无';
      };
      await observer().run();
      expect(calls, hasLength(2));
      expect(through(), _t0 - 30 * _minute);

      engine = (_, _, _) async => '无';
      calls.clear();
      await observer().run();
      expect(calls, hasLength(2), reason: 'batch 2 is retried, then 3');
      expect(calls.first.turns.last['content'], contains('手冲咖啡'));
      expect(through(), _t0 - 10 * _minute);
    });

    test('an answer of none or garbage saves nothing but advances', () async {
      messages = [
        _msg(1, 'chat:a', _t0 - 2 * _minute, '帮我翻成英文'),
        _msg(2, 'chat:b', _t0 - _minute, '我是做后端开发的'),
      ];
      final answers = ['无', '这是一段没有格式的话，我无法回答'];
      engine = (_, _, _) async => answers.removeAt(0);
      await observer().run();
      expect(memory.active, isEmpty);
      expect(changed, 0);
      expect(through(), _t0 - _minute);
    });

    test(
      'an item citing a line it does not share words with is dropped',
      () async {
        messages = [_msg(1, 'chat:a', _t0 - _minute, '我是做后端开发的')];
        engine = (_, _, _) async => '黑客｜1';
        await observer().run();
        expect(memory.active, isEmpty);
        expect(through(), _t0 - _minute);
      },
    );

    test('names already remembered are not saved twice', () async {
      await memory.save(
        kind: 'fact',
        text: '后端开发',
        quote: '后端',
        userUtterance: '记住 后端',
      );
      messages = [
        _msg(1, 'chat:a', _t0 - 2 * _minute, '我是做后端开发的'),
        _msg(2, 'chat:b', _t0 - _minute, '我还在做后端开发和手冲咖啡'),
      ];
      engine = (_, _, _) async => '后端开发｜1\n手冲咖啡｜1';
      var n = 0;
      engine = (_, _, _) async => ++n == 1 ? '后端开发｜1' : '后端开发｜1\n手冲咖啡｜1';
      await observer().run();
      expect(memory.active.map((e) => e.text), ['后端开发', '手冲咖啡']);
      expect(memory.active.first.origin, isNull, reason: 'the user\'s own');
      expect(memory.active.last.origin, LocalMemoryEntry.observedOrigin);
      expect(memory.active.last.source, 'local:chat:2');
    });

    test('a message over 600 characters is cut before the model', () async {
      messages = [_msg(1, 'chat:a', _t0 - _minute, '后端开发${'字' * 700}')];
      await observer().run();
      final line = calls.single.turns.last['content']!;
      expect(line, '1 我：${'后端开发${'字' * 700}'.substring(0, 600)}');
    });
  });

  group('cloud route', () {
    setUp(() => model = null);

    test('never generates, jumps the watermark and steps aside', () async {
      threeChats();
      final seen = await memory.saveObserved(
        text: '后端开发',
        quote: '我是做后端开发的',
        source: 'local:chat:1',
      );
      await memory.saveObserved(
        text: '手冲咖啡',
        quote: '周末练手冲咖啡',
        source: 'local:chat:2',
      );
      final mine = await memory.save(
        kind: 'fact',
        text: '用户自己存的',
        quote: 'q',
        userUtterance: 'q',
      );
      published = {'local:chat:1'};
      await observer().run();
      expect(calls, isEmpty);
      expect(through(), _t0 - 10 * _minute);
      expect(memory.active.map((e) => e.text), ['手冲咖啡', '用户自己存的']);
      expect(memory.active.any((e) => e.id == seen!.id), isFalse);
      expect(memory.active.any((e) => e.id == mine.id), isTrue);
      expect(changed, 1);
    });

    test('busy (a reply streaming) leaves the cloud route untouched', () async {
      threeChats();
      await memory.saveObserved(
        text: '后端开发',
        quote: 'q',
        source: 'local:chat:1',
      );
      published = {'local:chat:1'};
      busy = () => true;
      await observer().run();
      expect(memory.active, hasLength(1));
      expect(watermark.value, isNull);
      expect(changed, 0);
    });

    test('nothing published, nothing forgotten, no change signal', () async {
      threeChats();
      await memory.saveObserved(
        text: '后端开发',
        quote: 'q',
        source: 'local:chat:1',
      );
      await observer().run();
      expect(memory.active, hasLength(1));
      expect(changed, 0);
      // Nothing to step aside from: no conversation is even read.
      expect(reads, 0);
      expect(watermark.value, isNull);
    });

    test('no observed memories: nothing is read even if published', () async {
      threeChats();
      await memory.save(
        kind: 'fact',
        text: '用户自己存的',
        quote: 'q',
        userUtterance: 'q',
      );
      published = {'local:chat:1'};
      await observer().run();
      expect(reads, 0);
      expect(watermark.value, isNull);
      expect(changed, 0);
    });

    test(
      'switching back to local reads only messages newer than that',
      () async {
        threeChats();
        await memory.saveObserved(
          text: '后端开发',
          quote: 'q',
          source: 'local:chat:1',
        );
        published = {'local:chat:1'};
        await observer().run();
        expect(calls, isEmpty);

        model = 'local-model';
        messages = [...messages, _msg(4, 'chat:d', _t0 - _minute, '我在做记账小程序')];
        await observer().run();
        expect(calls, hasLength(1));
        expect(calls.single.turns.last['content'], '1 我：我在做记账小程序');
      },
    );

    test('the watermark never moves backwards', () async {
      watermark.value = jsonEncode({'schema_version': 1, 'through': _t0});
      threeChats();
      await observer().run();
      expect(through(), _t0);
    });
  });

  group('guards', () {
    test('dispose cancels the request in flight', () async {
      var cancelled = 0;
      final o = LocalMemoryObserver(
        localModel: () async => model,
        readMessages: () async => messages,
        store: () => memory,
        persistence: watermark,
        generate: (_, _, _) async => '无',
        cancel: () => cancelled++,
      );
      o.dispose();
      expect(cancelled, 1);
      final broken = LocalMemoryObserver(
        localModel: () async => model,
        readMessages: () async => messages,
        store: () => memory,
        persistence: watermark,
        generate: (_, _, _) async => '无',
        cancel: () => throw StateError('x'),
      );
      broken.dispose();
    });

    test('no store, or an unavailable one, does nothing', () async {
      threeChats();
      storeFn = () => null;
      await observer().run();
      final closed = LocalMemoryStore(MemoryPersistence());
      storeFn = () => closed;
      await observer().run();
      expect(closed.available, isFalse);
      expect(calls, isEmpty);
      expect(reads, 0);
      expect(watermark.value, isNull);
      expect(changed, 0);
    });

    test('a second run while one is in flight returns immediately', () async {
      threeChats();
      readGate = Completer<void>();
      final o = observer();
      final first = o.run();
      await pumpEventQueue();
      await o.run();
      expect(reads, 1);
      readGate!.complete();
      await first;
      expect(calls, hasLength(3));
      expect(reads, 1);
      await o.run();
      expect(reads, 2, reason: 'a finished run frees the guard');
    });

    test('run never throws when readMessages throws', () async {
      readError = StateError('boom');
      final o = observer();
      await o.run();
      expect(calls, isEmpty);
      expect(watermark.value, isNull);
      readError = null;
      threeChats();
      await o.run();
      expect(calls, hasLength(3));
    });

    test('run never throws when the model engine fails otherwise', () async {
      threeChats();
      engine = (_, _, _) async => throw StateError('boom');
      await observer().run();
      expect(watermark.value, isNull);
    });

    test('an unreadable watermark file is treated as none', () async {
      watermark.value = 'not json';
      messages = [
        _msg(1, 'chat:a', _t0 - const Duration(days: 20).inMilliseconds, '旧'),
        _msg(2, 'chat:a', _t0 - _minute, '我是做后端开发的'),
      ];
      await observer().run();
      expect(calls.single.turns.last['content'], '1 我：我是做后端开发的');
    });
  });
}
