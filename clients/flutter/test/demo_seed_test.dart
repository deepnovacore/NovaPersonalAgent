import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/schedule_repository.dart';
import 'package:nova_mobile/agent_core/schedule_time.dart';
import 'package:nova_mobile/context/local_evidence_sources.dart';
import 'package:nova_mobile/context/local_publication.dart';
import 'package:nova_mobile/context/profile_repository.dart';
import 'package:nova_mobile/context/source_store.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/dev/demo_seed.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/personal/diary_material.dart';
import 'package:nova_mobile/personal/local_diary.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/ui/artifacts_page.dart' show artifactSources;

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
          'days_ago': -2,
          'clock': '19:30',
          'user': '猫砂打折顺手扛了一袋上楼',
          'assistant': '囤上省事。',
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

Future<void> _verifyCompiledSeed(DemoSeed seed, DateTime now) async {
  final chats = ConversationStore(_Memory(seed.conversations));
  await chats.open();

  final memory = LocalMemoryStore(_Memory(seed.memory));
  await memory.open();

  final life = LocalLife(_Memory(seed.life));
  await life.open();

  if (seed.diary case final diaryJson?) {
    final diary = LocalDiary(
      persistence: _Memory(diaryJson),
      material: () =>
          diaryMaterial(conversations: chats, life: life.life, memory: memory),
      model: (_, _) => throw StateError('unexpected_model_call'),
      now: () => now,
    );
    await diary.open();
    expect(diary.writtenEntries.length, seed.diaryCount);
    await diary.reconcile();
    expect(
      diary.writtenEntries.length,
      seed.diaryCount,
      reason: 'reconcile must keep every seeded diary entry',
    );
    diary.dispose();
  }

  if (seed.profileEntries != null) {
    final publication = LocalPublicationContext(
      _Memory(),
      spaceId: 'demo-space',
    );
    await publication.open();
    final sources = SourceStore(_Memory(), now: () => now);
    await sources.open();
    final snapshot = seed.profileSnapshot(
      spaceId: publication.spaceId,
      deviceId: publication.deviceId,
      generatedAt: now,
    )!;
    final repo = ProfileRepository(
      _Memory(jsonEncode(snapshot)),
      publication,
      sources,
      localSources: [
        ConversationEvidenceSource(() => chats),
        MemoryEvidenceSource(() => memory),
      ],
    );
    await repo.open();
    final value = repo.value;
    expect(value, isNotNull);
    expect(value!['historical'], isFalse);
    expect(
      (value['entries'] as List).length,
      seed.profileEntries!.length,
      reason: 'all profile and timeline entries must verify as available',
    );
    publication.dispose();
    sources.dispose();
  }

  if (seed.artifacts.isNotEmpty) {
    final dir = await Directory.systemTemp.createTemp('demo-artifacts-');
    try {
      final workspace = AgentWorkspace(dir);
      await workspace.initialize();
      for (final artifact in seed.artifacts) {
        final file = File('${dir.path}/${artifact.relativePath}');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(artifact.bytes, flush: true);
        await file.setLastModified(artifact.modified);
      }
      final listed = await workspace.listArtifacts();
      expect(listed.length, seed.artifactCount);
      final sources = artifactSources(workspace, chats.conversations);
      for (final artifact in seed.artifacts) {
        if (artifact.sourceChat != null) {
          expect(sources['/workspace/${artifact.relativePath}'], isNotNull);
        }
      }
    } finally {
      await dir.delete(recursive: true);
    }
  }

  if (seed.schedules.isNotEmpty) {
    final clock = ScheduleClock();
    final payload = await seed.buildSchedulesPayload(
      deviceId: 'demo-device',
      clock: clock,
      now: now,
    );
    final repo = ScheduleRepository(
      _Memory(payload.snapshot),
      deviceId: 'demo-device',
      clock: clock,
      now: () => now,
    );
    await repo.open();
    expect(repo.items.length, seed.scheduleCount);
    for (final item in repo.items) {
      expect(item['owner_device_id'], 'demo-device');
      // Display only: no model is bound, so a wake must never claim it.
      expect(item['enabled'], isFalse);
      final nextAt = DateTime.parse(
        item['next_slot']['scheduled_at'] as String,
      );
      expect(nextAt.isAfter(now.toUtc()), isTrue);
    }
    for (final s in seed.schedules) {
      if (s.lastRun != null) {
        final run = repo.runs.firstWhere((r) => r['schedule_id'] == s.id);
        expect(run['status'], 'completed');
        expect(
          payload.runTasks.containsKey('nova.schedule.task.${run['run_id']}'),
          isTrue,
        );
      }
    }
    repo.dispose();
  }

  life.dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // A Thursday, before the last turn's clock.
  final now = DateTime(2026, 11, 26, 9, 30);

  test('compiles to files the real stores open', () async {
    final seed = DemoSeed.compile(_seed(), now);
    expect(seed.name, 'Demo ZH');
    expect(seed.userName, isNull);
    expect(
      DemoSeed.compile({..._seed(), 'user_name': ' 小雨 '}, now).userName,
      '小雨',
    );
    expect(seed.turns, 3);
    expect(seed.skipped, 1, reason: 'tonight has not happened yet');
    expect(seed.weekdayMismatch, isNull);

    final chats = ConversationStore(_Memory(seed.conversations));
    await chats.open();
    final messages =
        chats.conversation(ConversationStore.mainId)['messages'] as List;
    expect(messages.map((m) => m['content']), [
      '记一下我不吃香菜',
      '记下了。',
      '猫砂打折顺手扛了一袋上楼',
      '囤上省事。',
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

  test(
    'compiles direct observed memory, diary, profile, timeline, artifacts, schedules and remark',
    () async {
      final base = _seed();
      (base['conversations'] as List).add({
        'id': 'chat:task-notes',
        'turns': [
          {
            'days_ago': -2,
            'clock': '20:00',
            'user': '整理个清单',
            'assistant': '写好了。',
          },
        ],
      });
      final full = base
        ..['memories'] = [
          ...(_seed()['memories'] as List),
          {
            'id': 'obs_litter',
            'kind': 'fact',
            'origin': 'observed',
            'text': '买了打折猫砂扛上楼',
            'quote': '猫砂打折顺手扛了一袋上楼',
            'days_ago': -2,
            'clock': '19:31',
          },
        ]
        ..['diary'] = [
          {'days_ago': -3, 'text': '记下不吃香菜的习惯，顺手理了下寄网卡的待办。'},
          {'days_ago': -2, 'text': '晚上拎了袋打折猫砂上楼。'},
          {'days_ago': -1, 'text': '睡前发现盘报了个警告，准备明天再细看。'},
        ]
        ..['profile'] = {
          'about': {
            'text': '记饮食禁忌也折腾本地盘的务实派。',
            'quotes': ['不吃香菜', '盘报警了 明天看'],
          },
          'work': [
            {
              'title': '本地盘维护',
              'text': '碰到报警先看备份状态。',
              'quotes': ['盘报警了 明天看'],
            },
          ],
          'interests': [
            {
              'label': '饮食忌口',
              'detail': '完全不吃香菜。',
              'quotes': ['不吃香菜'],
            },
          ],
          'keywords': [
            {
              'text': '不吃香菜',
              'quotes': ['不吃香菜'],
            },
            {
              'text': '本地盘',
              'quotes': ['盘报警了 明天看'],
            },
          ],
        }
        ..['timeline'] = [
          {
            'key': 'disk_alert',
            'kind': 'attention',
            'category': '主机',
            'title': '盘报警待排查',
            'status_label': '待处理',
            'facts': [
              {
                'text': '昨晚盘报了个警告，准备明天再看',
                'quote': '盘报警了 明天看',
                'label': '告警',
                'tone': 'warning',
              },
            ],
            'why_now': '需要确认备份是否正常。',
            'temporal_kind': 'ongoing',
          },
        ]
        ..['artifacts'] = [
          {
            'path': 'disk-panel.html',
            'content':
                '<!doctype html><html><body><h1>Panel</h1></body></html>',
            'days_ago': -2,
            'clock': '20:05',
            'source_chat': 'chat:task-notes',
          },
          {
            'path': 'outputs/checklist.pdf',
            'content_base64': base64Encode(utf8.encode('%PDF-1.4\n%demo\n')),
            'days_ago': -1,
            'clock': '10:00',
          },
        ]
        ..['schedules'] = [
          {
            'id': 'sched-morning',
            'title': '早间待办',
            'goal': '整理今日待办',
            'acceptance': '简短 3 条内',
            'permission': 'read_only',
            'context': {'life': true, 'web': false, 'workspace': false},
            'rule': {'kind': 'daily', 'time': '08:15'},
            'last_run': {
              'days_ago': -1,
              'clock': '08:15',
              'summary': '今天有 1 条待办。',
            },
          },
          {
            'id': 'sched-weekly',
            'title': '周日冷备巡检',
            'goal': '检查备份脚本',
            'acceptance': '只读汇总',
            'permission': 'read_only',
            'context': {'life': false, 'web': false, 'workspace': true},
            'rule': {
              'kind': 'weekly',
              'weekdays': [7],
              'time': '20:00',
            },
          },
        ]
        ..['remark'] = '嘴上说明天再看，备份的事还是记在心上。';

      final seed = DemoSeed.compile(full, now);
      expect(seed.diaryCount, 3);
      expect(seed.timelineCount, 1);
      expect(seed.artifactCount, 2);
      expect(seed.scheduleCount, 2);
      expect(seed.hasObservedMemories, isTrue);
      expect(seed.remark, '嘴上说明天再看，备份的事还是记在心上。');

      final memory = LocalMemoryStore(_Memory(seed.memory));
      await memory.open();
      final obs = memory.active.firstWhere((e) => e.id == 'obs_litter');
      expect(obs.origin, LocalMemoryEntry.observedOrigin);
      expect(obs.source, startsWith('local:chat:chat:main:'));

      await _verifyCompiledSeed(seed, now);
    },
  );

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
    final testNow = DateTime(2026, 11, 26, 21);
    var compiled = 0;
    for (final pack in [
      'ios-launch-zh',
      'ios-launch-en',
      'ios-everyday-zh',
      'ios-everyday-en',
    ]) {
      final file = File('$packs/$pack/seed.json');
      if (!await file.exists()) continue;
      compiled++;
      final raw = await file.readAsString();
      final seed = DemoSeed.compile(
        jsonDecode(raw) as Map<String, dynamic>,
        testNow,
      );
      await _verifyCompiledSeed(seed, testNow);
      final memory = LocalMemoryStore(_Memory(seed.memory));
      await memory.open();
      final life = LocalLife(_Memory(seed.life));
      await life.open();
      // ignore: avoid_print
      print(
        '$pack: ${seed.turns} turns (${seed.skipped} later), '
        '${memory.active.length} memories, '
        '${(life.life['todos'] as List).length} todos, '
        '${seed.timelineCount} timeline, '
        '${seed.diaryCount} diary, '
        '${seed.artifactCount} artifacts, '
        '${seed.scheduleCount} schedules',
      );
      life.dispose();
    }
    // A wrong NOVA_DEMO_PACKS must not pass by checking nothing.
    expect(compiled, greaterThan(0), reason: 'no pack found under $packs');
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
    rejects('bad_user_name', (s) => s['user_name'] = '<b>x</b>');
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
    rejects('bad_conversation', (s) {
      (s['conversations'] as List).first['id'] = '  ';
    });
    rejects('duplicate_memory', (s) {
      final rows = s['memories'] as List;
      rows.add(Map.of(rows.first as Map));
    });
    rejects('bad_memory_origin', (s) {
      (s['memories'] as List).first['origin'] = 'guessed';
    });
    rejects('bad_due_days', (s) => (s['life'] as List).last['due_days'] = '2');
    rejects('diary_no_sources', (s) {
      s['diary'] = [
        {'days_ago': -5, 'text': '没有任何发言的一天。'},
      ];
    });
    rejects('duplicate_diary_day', (s) {
      s['diary'] = [
        {'days_ago': -1, 'text': '第一篇'},
        {'days_ago': -1, 'text': '第二篇'},
      ];
    });
    rejects('quote_not_said', (s) {
      s['profile'] = {
        'about': {
          'text': '不存在的引用',
          'quotes': ['这句从未说过'],
        },
      };
    });
    rejects('artifact_must_be_in_outputs', (s) {
      s['artifacts'] = [
        {
          'path': 'notes.pdf',
          'content': 'fake',
          'days_ago': -1,
          'clock': '10:00',
        },
      ];
    });
    rejects('bad_artifact', (s) {
      s['artifacts'] = [
        {
          'path': '../escape.html',
          'content': '<html></html>',
          'days_ago': -1,
          'clock': '10:00',
        },
      ];
    });
    rejects('bad_artifact_source', (s) {
      s['artifacts'] = [
        {
          'path': 'page.html',
          'content': '<html></html>',
          'days_ago': -1,
          'clock': '10:00',
          'source_chat': 'chat:main',
        },
      ];
    });
    rejects('bad_schedule', (s) {
      s['schedules'] = [
        {
          'id': 's1',
          'title': 't',
          'goal': 'g',
          'acceptance': 'a',
          'permission': 'super_admin',
          'context': {'life': true, 'web': false},
          'rule': {'kind': 'daily', 'time': '08:00'},
        },
      ];
    });
  });

  test('a turn whose reply would still be in the future is left out', () {
    final seed = _seed();
    final out = DemoSeed.compile(seed, DateTime(2026, 11, 26, 23, 59, 5));
    expect(out.skipped, 1);
  });
}
