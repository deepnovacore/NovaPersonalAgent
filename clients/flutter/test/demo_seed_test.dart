import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/dev/demo_seed.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/personal/local_life.dart';

class _Memory implements LifePersistence {
  _Memory([this.value]);
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
}

Map<String, dynamic> _seed() => {
  'pack_id': 'test',
  'language': 'zh',
  'assumes_today': 'thursday',
  'conversations': [
    {
      'id': 'chat:main',
      'turns': [
        {
          'days_ago': -1,
          'clock': '23:12',
          'user': '盘报警了 明天看',
          'assistant': '先看备份。',
        },
        {
          'days_ago': -3,
          'clock': '08:12',
          'user': '记一下我不吃香菜',
          'assistant': '记下了。',
        },
        {'days_ago': 0, 'clock': '23:59', 'user': '晚安', 'assistant': '晚安。'},
      ],
    },
  ],
  'memories': [
    {
      'id': 'seed_cilantro',
      'kind': 'preference',
      'text': '不吃香菜',
      'quote': '不吃香菜',
      'days_ago': -3,
      'clock': '08:13',
    },
  ],
  'life': [
    {'kind': 'goal', 'title': '文档收尾', 'days_ago': -2, 'clock': '12:00'},
    {
      'kind': 'todo',
      'title': '寄网卡',
      'note': 'SF1',
      'due_days': 2,
      'days_ago': -3,
      'clock': '12:00',
    },
  ],
};

void main() {
  // A Thursday, before the last turn's clock.
  final now = DateTime(2026, 11, 26, 9, 30);

  test('compiles to files the real stores open', () async {
    final seed = DemoSeed.compile(_seed(), now);
    expect(seed.name, 'Demo ZH');
    expect(seed.turns, 2);
    expect(seed.skipped, 1, reason: 'tonight has not happened yet');
    expect(seed.weekdayMismatch, isNull);

    final chats = ConversationStore(_Memory(seed.conversations));
    await chats.open();
    final messages =
        chats.conversation(ConversationStore.mainId)['messages'] as List;
    expect(messages.map((m) => m['content']), [
      '记一下我不吃香菜',
      '记下了。',
      '盘报警了 明天看',
      '先看备份。',
    ]);
    expect(
      DateTime.parse(messages.first['time'] as String).toLocal(),
      DateTime(2026, 11, 23, 8, 12),
    );

    final memory = LocalMemoryStore(_Memory(seed.memory));
    await memory.open();
    expect(memory.active.single.text, '不吃香菜');
    expect(memory.active.single.origin, isNull);

    final life = LocalLife(_Memory(seed.life));
    await life.open();
    final todo = (life.life['todos'] as List).single as Map;
    expect(todo['title'], '寄网卡');
    expect(todo['due'], '2026-11-28');
    expect(
      DateTime.parse(todo['created_at'] as String).toLocal(),
      DateTime(2026, 11, 23, 12),
    );
    expect((life.life['goals'] as List).single['title'], '文档收尾');
    life.dispose();
  });

  test('a quote the user never said is refused', () {
    final seed = _seed();
    (seed['memories'] as List).first['quote'] = '我爱香菜';
    expect(() => DemoSeed.compile(seed, now), throwsA(isA<FormatException>()));
  });

  test('another weekday is flagged', () {
    final seed = DemoSeed.compile(_seed(), DateTime(2026, 11, 27, 9));
    expect(seed.weekdayMismatch, 'thursday');
  });

  // The private packs live outside the repository; point at them to check.
  final packs = Platform.environment['NOVA_DEMO_PACKS'];
  test('private demo packs compile', () async {
    for (final pack in ['ios-launch-zh', 'ios-launch-en']) {
      final raw = await File('$packs/$pack/seed.json').readAsString();
      final seed = DemoSeed.compile(
        jsonDecode(raw) as Map<String, dynamic>,
        DateTime(2026, 11, 26, 21),
      );
      final memory = LocalMemoryStore(_Memory(seed.memory));
      await memory.open();
      final life = LocalLife(_Memory(seed.life));
      await life.open();
      final chats = ConversationStore(_Memory(seed.conversations));
      await chats.open();
      // ignore: avoid_print
      print(
        '$pack: ${seed.turns} turns (${seed.skipped} later), '
        '${memory.active.length} memories, '
        '${(life.life['todos'] as List).length} todos',
      );
      life.dispose();
    }
  }, skip: packs == null);

  test('rejects seeds the stores would refuse or misread', () {
    final now = DateTime(2026, 11, 26, 12);
    void rejects(String code, void Function(Map<String, dynamic>) edit) {
      final seed = jsonDecode(jsonEncode(_seed())) as Map<String, dynamic>;
      edit(seed);
      expect(
        () => DemoSeed.compile(seed, now),
        throwsA(isA<FormatException>().having((e) => e.message, 'code', code)),
      );
    }

    Map turns(Map<String, dynamic> s) =>
        (s['conversations'] as List).first as Map;
    rejects(
      'bad_time',
      (s) => (turns(s)['turns'] as List).first['clock'] = '25:00',
    );
    rejects('duplicate_turn_time', (s) {
      final rows = turns(s)['turns'] as List;
      rows.add({...rows.first as Map, 'user': '另一句'});
    });
    rejects('duplicate_conversation', (s) {
      (s['conversations'] as List).add({'turns': <dynamic>[]});
    });
    rejects('duplicate_memory', (s) {
      final rows = s['memories'] as List;
      rows.add(Map.of(rows.first as Map));
    });
    rejects('bad_due_days', (s) => (s['life'] as List).last['due_days'] = '2');
  });

  test('a turn whose reply would still be in the future is left out', () {
    final seed = _seed();
    final out = DemoSeed.compile(seed, DateTime(2026, 11, 26, 23, 59, 5));
    expect(out.skipped, 1);
  });
}
