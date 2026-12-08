import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/timeline_groups.dart';
import 'package:nova_mobile/context/timeline_pipeline.dart';

// The desktop reads the same file (runtime/test/timeline-groups.test.ts).
final Map<String, dynamic> vectors =
    jsonDecode(
          File(
            '../../tests/fixtures/timeline-profile/v2/incremental/vectors.json',
          ).readAsStringSync(),
        )
        as Map<String, dynamic>;

List<TimelineGroup> groupsOf(Object? value) => [
  for (final group in value as List) Map<String, dynamic>.from(group as Map),
];
List<TimelineGroupTopic> topicsOf(Object? value) => [
  for (final topic in value as List)
    TimelineGroupTopic(
      topic['title'] as String,
      List<String>.from(topic['refs'] as List),
    ),
];
List<TimelinePendingTopic> pendingOf(Object? value) => [
  for (final row in value as List)
    TimelinePendingTopic(
      row['topic'] as int,
      List<String>.from(row['overlaps'] as List),
    ),
];
TimelineGroupRecord? look(String id) {
  final row = (vectors['records'] as Map)[id];
  return row == null
      ? null
      : TimelineGroupRecord(row['at'], row['chat'], row['text']);
}

Object? plain(Object? value) => jsonDecode(jsonEncode(value));
TimelineGroup bare(String id) => {
  'group_id': id,
  'title': '',
  'refs': [id],
  'chats': <String>[],
  'first_at': '',
  'last_at': '',
  'card_ids': <String>[],
  'published_refs_hash': null,
  'last_written_at': null,
};

void main() {
  final groups = groupsOf(vectors['groups']);
  final topics = topicsOf(vectors['topics']);
  final pending = pendingOf(vectors['assign']['pending']);
  final applied = groupsOf(vectors['applied']);

  test('a source set hashes the same however it is ordered or repeated', () {
    for (final row in vectors['refs_hash'] as List) {
      expect(
        timelineRefsHash(List<String>.from(row['refs'] as List)),
        row['hash'],
      );
    }
  });

  test('a cold start makes one group per topic, named by its earliest '
      'original and that date', () {
    final cold = topicsOf(vectors['cold_start']['topics']);
    expect(
      plain(
        applyTimelineReconcile(
          [],
          cold,
          [for (var i = 0; i < cold.length; i++) TimelinePendingTopic(i, [])],
          null,
          look,
        ),
      ),
      vectors['cold_start']['expected_groups'],
    );
  });

  test('a topic inside one group joins it without a call; a partial overlap '
      'goes to the model with that group named', () {
    final result = assignTimelineTopics(groups, topics);
    expect(
      plain({
        'attached': [
          for (final row in result.attached)
            {'topic': row.topic, 'group_id': row.groupId},
        ],
        'pending': [for (final row in result.pending) row.toJson()],
      }),
      vectors['assign'],
    );
  });

  test('only the new topics are sent, with every existing group', () {
    expect(
      plain(timelineReconcileRequest(groups, topics, pending, look)),
      vectors['request'],
    );
  });

  test('a reply grows existing groups and makes the rest new groups', () {
    expect(
      plain(
        applyTimelineReconcile(
          groups,
          topics,
          pending,
          Map<String, dynamic>.from(vectors['reply'] as Map),
          look,
        ),
      ),
      vectors['applied'],
    );
  });

  test('an invalid reply is named; without a reply existing groups are '
      'unchanged', () {
    for (final row in vectors['invalid_replies'] as List) {
      final result = validateTimelineReconcile(
        row['reply'],
        row['group_count'] as int,
        row['topic_count'] as int,
      );
      expect(result.reason ?? 'ok', row['reason'], reason: '${row['reply']}');
    }
    final degraded = applyTimelineReconcile(
      groups,
      topics,
      pending,
      null,
      look,
    );
    expect(plain(degraded), vectors['degraded']);
    for (final group in groups) {
      expect(
        plain(degraded.firstWhere((g) => g['group_id'] == group['group_id'])),
        plain(group),
      );
    }
  });

  test('only groups whose sources changed are written', () {
    expect(dirtyTimelineGroups(groups), isEmpty);
    expect([
      for (final g in dirtyTimelineGroups(applied)) g['group_id'],
    ], vectors['dirty_after_apply']);
    final changed = vectors['dirty_with_changed'];
    expect([
      for (final g in dirtyTimelineGroups(
        groups,
        Set<String>.from(changed['changed'] as List),
      ))
        g['group_id'],
    ], changed['dirty']);
  });

  test('a group id that is taken gets a suffix', () {
    final collision = vectors['collision'];
    final next = applyTimelineReconcile(
      applied,
      topicsOf([collision['topic']]),
      [const TimelinePendingTopic(0, [])],
      null,
      look,
    );
    final known = {for (final g in applied) g['group_id']};
    expect(
      [
        for (final g in next)
          if (!known.contains(g['group_id'])) g['group_id'],
      ],
      [collision['new_group_id']],
    );
  });

  test('a group leaves once every one of its originals left the window', () {
    final absent = Set<String>.from(vectors['prune']['absent'] as List);
    expect([
      for (final g in pruneTimelineGroups(
        applied,
        (id) => !absent.contains(id),
      ))
        g['group_id'],
    ], vectors['prune']['remaining']);
  });

  test('batch cuts depend on the groups themselves, so one new group '
      'touches one batch', () {
    for (final row in vectors['anchors'] as List) {
      expect(timelineGroupAnchor(row['group_id'] as String), row['anchor']);
    }
    final ids = List<String>.from(vectors['batches']['groups'] as List);
    final expected = vectors['batches']['expected'];
    expect(plain(timelineGroupBatches(ids.map(bare).toList())), expected);
    final before = {for (final batch in expected as List) jsonEncode(batch)};
    for (final row in vectors['batches']['additions'] as List) {
      final after = timelineGroupBatches(
        [...ids, row['added'] as String].map(bare).toList(),
      );
      expect(plain(after), row['expected']);
      final kept = {for (final batch in after) jsonEncode(batch)};
      expect(before.where((batch) => !kept.contains(batch)).length, 1);
    }
  });

  test('a published batch records its source sets and cards', () {
    final row = vectors['record_batch'];
    final recorded = recordTimelineBatch(
      applied,
      List<String>.from(row['batch'] as List),
      [
        for (final card in row['cards'] as List)
          (
            id: card['id'] as String,
            refs: List<String>.from(card['refs'] as List),
          ),
      ],
      List<String>.from(row['retracted'] as List),
      row['now'] as String,
    );
    expect(plain(recorded), row['expected']);
  });

  test('an index of another schema version is read as empty', () {
    expect(
      plain(readTimelineGroupIndex({'schema_version': 1, 'groups': groups})),
      plain({'schema_version': 1, 'groups': groups}),
    );
    expect(
      readTimelineGroupIndex({'schema_version': 2, 'groups': groups})['groups'],
      isEmpty,
    );
  });

  test('each published card is revised by one group only, never through a '
      'shared background original', () {
    final row = vectors['prior_owners'];
    expect(
      assignTimelinePriorOwners(groupsOf(row['groups']), [
        for (final card in row['cards'] as List)
          (
            id: card['id'] as String,
            evidenceIds: List<String>.from(card['evidence_ids'] as List),
          ),
      ]),
      row['expected'],
    );
  });

  test('a card written beside another group is neither taken by nor removed '
      'from the group being recorded', () {
    final row = vectors['record_among'];
    expect(
      plain(
        recordTimelineBatch(
          applied,
          List<String>.from(row['batch'] as List),
          [
            for (final card in row['cards'] as List)
              (
                id: card['id'] as String,
                refs: List<String>.from(card['refs'] as List),
              ),
          ],
          const [],
          row['now'] as String,
          List<String>.from(row['among'] as List),
        ),
      ),
      row['expected'],
    );
  });

  test(
    'a topic listed twice keeps its first place; a group left empty goes',
    () {
      for (final row in vectors['dedupe'] as List) {
        final result = dedupeTimelineReconcile(row['reply']);
        expect(
          plain({'reply': result.reply, 'dropped': result.dropped}),
          row['expected'],
        );
      }
    },
  );

  // ---- 07 step 2: rolling chunks, candidate recall, anchors.
  TimelineGroupRecord? Function(String) lookIn(Map records) => (id) {
    final row = records[id];
    return row == null
        ? null
        : TimelineGroupRecord(
            row['at'],
            row['chat'],
            row['text'],
            row['author'],
          );
  };

  test('topics are placed in time-ordered chunks of at most four days and 25 '
      'topics', () {
    final row = vectors['chunks'];
    final chunks = timelineTopicChunks(
      topicsOf(row['topics']),
      pendingOf(row['pending']),
      lookIn(row['records'] as Map),
    );
    expect(
      plain([
        for (final chunk in chunks) [for (final entry in chunk) entry.toJson()],
      ]),
      row['expected'],
    );
  });

  test('beyond about 30 KB of summaries a chunk sees its candidate groups, '
      'overlapping ones always included', () {
    final row = vectors['candidates'];
    final look = lookIn(row['records'] as Map);
    final groups = groupsOf(row['groups']);
    final topics = topicsOf(row['topics']);
    final pending = pendingOf(row['pending']);
    final offered = timelineCandidateGroups(groups, topics, pending, look);
    expect(offered, row['expected']);
    expect(
      timelineCandidateGroups(
        groupsOf(row['small']['groups']),
        topics,
        pending,
        look,
      ),
      row['small']['expected'],
    );
    expect(
      plain(timelineReconcileRequest(groups, topics, pending, look, offered)),
      row['request'],
    );
    final applied = applyTimelineReconcile(
      groups,
      topics,
      pending,
      Map<String, dynamic>.from(row['reply'] as Map),
      look,
      offered,
    );
    expect(
      plain([
        for (final group in applied)
          if ((group['refs'] as List).contains('n-a') ||
              (group['refs'] as List).contains('n-b'))
            {'group_id': group['group_id'], 'refs': group['refs']},
      ]),
      row['applied'],
    );
  });

  test('anchors keep new messages whole and trim the old half', () {
    for (final row in vectors['history_anchors'] as List) {
      final options = row['options'] as Map;
      final result = timelineAnchoredIds(
        [
          for (final input in row['inputs'] as List)
            (
              id: input['id'] as String,
              at: input['observed_at'] as String,
              text: input['text'] as String,
            ),
        ],
        Set<String>.from(row['new_ids'] as List),
        Set<String>.from(row['anchor_ids'] as List),
        budgetChars: options['budgetChars'] as int?,
        neighbourWindow: options['neighbourWindow'] as int?,
      );
      expect(result.ids, row['expected']['ids']);
      // The desktop reports false when trimmed, and leaves it unset otherwise.
      expect(
        result.historyComplete ? null : false,
        row['expected']['history_complete'],
      );
    }
  });

  test('a group of 40 originals takes no more topics', () {
    final row = vectors['group_cap'];
    final look = lookIn(row['records'] as Map);
    final groups = groupsOf(row['groups']);
    final topics = topicsOf(row['topics']);
    // The cap is tested at its own value, whether rolling grouping is on.
    const cap = timelineGroupCapRefs;
    expect(cap, row['max']);
    final assigned = assignTimelineTopics(groups, topics);
    expect(
      plain({
        'attached': [
          for (final a in assigned.attached)
            {'topic': a.topic, 'group_id': a.groupId},
        ],
        'pending': [for (final p in assigned.pending) p.toJson()],
      }),
      row['assign'],
    );
    expect(
      plain(
        timelineReconcileRequest(
          groups,
          topics,
          assigned.pending,
          look,
          null,
          cap,
        ),
      ),
      row['request'],
    );
    expect(
      timelineCandidateGroups(groups, topics, assigned.pending, look, cap),
      row['offered'],
    );
    expect(
      plain([
        for (final g in applyTimelineReconcile(
          groups,
          topics,
          assigned.pending,
          {
            'attach': [
              {'topic': 'n1', 'to_group': 'g0'},
            ],
            'new_groups': <Object>[],
          },
          look,
          null,
          cap,
        ))
          {'group_id': g['group_id'], 'refs': g['refs']},
      ]),
      row['applied'],
    );
  });

  test('a group with an unknown start takes its first known member, and a '
      'short time string does not throw', () {
    final row = vectors['edge_times'];
    final result = applyTimelineReconcile(
      groupsOf(row['groups']),
      topicsOf(row['topics']),
      pendingOf(row['pending']),
      Map<String, dynamic>.from(row['reply'] as Map),
      lookIn(row['records'] as Map),
    );
    expect(plain(result), row['expected']);
    expect(
      result.firstWhere((g) => g['group_id'] == 'zz@')['first_at'],
      isNot(''),
    );
  });

  test('a record that leaves keeps its group; only an edited one drops it', () {
    // 07: a group goes once every member left the window. A member that
    // slid out is no edit; one still present with other content is.
    final edited = TimelinePipeline.editedRecords(
      {'kept': 'd1', 'edited': 'd2', 'slid-out': 'd3'},
      {'kept': 'd1', 'edited': 'd2-new', 'new': 'd4'},
    );
    expect(edited, {'edited'});
    Map<String, dynamic> saved(List<List<String>> groups) => {
      'recipe': TimelinePipeline.recipe,
      'response': {
        'schema_version': timelineGroupIndexVersion,
        'groups': [
          for (final (i, refs) in groups.indexed)
            {
              'group_id': 'g$i',
              'title': 't',
              'refs': refs,
              'chats': <String>[],
              'first_at': '',
              'last_at': '',
              'card_ids': <String>[],
              'published_refs_hash': null,
              'last_written_at': null,
            },
        ],
      },
    };
    final kept = TimelinePipeline.indexWithout(
      saved([
        ['kept', 'slid-out'],
        ['edited', 'other'],
      ]),
      edited,
    );
    expect(
      [for (final g in kept!['response']['groups'] as List) g['group_id']],
      ['g0'],
    );
  });

  test('the cap holds within one reply', () {
    final row = vectors['cap_in_reply'];
    expect(
      plain([
        for (final g in applyTimelineReconcile(
          groupsOf(row['groups']),
          topicsOf(row['topics']),
          pendingOf(row['pending']),
          Map<String, dynamic>.from(row['reply'] as Map),
          lookIn(row['records'] as Map),
          null,
          timelineGroupCapRefs,
        ))
          {'group_id': g['group_id'], 'size': (g['refs'] as List).length},
      ]),
      row['expected'],
    );
  });
}
