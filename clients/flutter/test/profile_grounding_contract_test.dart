import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_writer.dart';
import 'package:nova_mobile/context/timeline_pipeline.dart';

// Timeline only reads the last 14 days relative to the wall clock, so fixtures must be relative too.
final recentIso = DateTime.now()
    .toUtc()
    .subtract(const Duration(days: 1))
    .toIso8601String();

void main() {
  test(
    'sparse evidence stays brief; profile items come from observations',
    () async {
      final records = [
        for (final (id, text) in [
          ('role', '我是图书管理员。'),
          ('catalog', '今天完成了目录检索功能开发。'),
          ('return', '归还登记功能已经测试通过。'),
        ])
          <String, dynamic>{
            'evidence_id': id,
            'text': text,
            'relation': 'self',
            'created_at': recentIso,
            'chat': 'c1',
          },
      ];
      final stages = <String>[];
      Map<String, dynamic> timeline(String text) => {
        'timeline': [
          {
            'brief': {
              'kind': 'progress',
              'category': '进展',
              'title': '目录检索开发完成',
              'status_label': '开发完成',
              'facts': [
                {'text': text, 'ref': 'catalog', 'quote': records[1]['text']},
                {
                  'text': records[2]['text'],
                  'ref': 'return',
                  'quote': records[2]['text'],
                },
              ],
              'why_now': '本人完成了一项功能开发。',
              'next_steps': [],
              'uncertainty': '',
              'temporal': {'kind': 'unknown', 'dates': []},
            },
            'evidence_ids': ['catalog', 'return'],
            'time_ref': 'catalog',
          },
        ],
      };
      Future<Map<String, dynamic>> complete(
        String stage,
        String instructions,
        Map<String, dynamic> input,
      ) async {
        stages.add(stage);
        if (stage == 'observations') {
          return {
            'work': [
              {
                'title': '图书馆系统功能',
                'text': '完成目录检索开发，归还登记测试通过',
                'refs': ['catalog', 'return'],
              },
            ],
            'keywords': [
              {
                'text': '图书管理员',
                'refs': ['role'],
              },
            ],
          };
        }
        if (stage.startsWith('timeline_')) {
          expect(
            (input['messages'] as List).map((r) => r['evidence_id']).toList(),
            records.map((r) => r['evidence_id']).toList(),
          );
          expect(instructions, isNot(contains('约35至65字')));
          if (stage == 'timeline_compose') {
            return timeline('目录检索已经上线并测试通过。');
          }
          expect(stage, 'timeline_review');
          expect(jsonEncode(input['draft']), contains('目录检索已经上线并测试通过'));
          return timeline(records[1]['text'] as String);
        }
        // Compaction sees appended items only, never the original messages.
        expect(stage, 'profile_compact');
        expect(input.containsKey('messages'), isFalse);
        return {
          'about': '本人是图书管理员，近期完成图书馆系统功能。',
          for (final section in ['work', 'keywords'])
            section: [
              for (final item in input[section] as List)
                {
                  ...Map<String, dynamic>.from(item as Map)..remove('id'),
                  'from': [item['id']],
                },
            ],
        };
      }

      final writer = ProfileWriter(
        complete: complete,
        timelinePipeline: TimelinePipeline(
          complete: complete,
          authorize: () async {},
          cacheScope: 'synthetic-grounding',
        ),
      );
      final output = await writer.generate(records);
      final entries = (jsonDecode(output) as List).cast<Map>();
      expect(
        entries.singleWhere((e) => e['key'] == 'about')['text'],
        '本人是图书管理员，近期完成图书馆系统功能。',
      );
      expect(
        entries.singleWhere((e) => e['key'] == 'keywords')['evidence_ids'],
        ['role'],
      );
      final card = entries.singleWhere((e) => e['kind'] == 'timeline');
      expect(card['brief']['facts'][0]['text'], records[1]['text']);
      expect(card['brief']['facts'][1]['text'], records[2]['text']);
      expect(output, isNot(contains('已经上线')));
      expect(stages, [
        'observations',
        'profile_compact',
        'timeline_compose',
        'timeline_review',
      ]);
    },
  );
}
