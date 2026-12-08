import 'dart:convert';
import 'package:crypto/crypto.dart';

/// Incremental grouping: groups found in
/// earlier runs stay fixed; a run only places its new topics. Pure functions,
/// mirroring `runtime/src/model/timeline-groups.ts` one for one; both ends
/// check them against
/// `tests/fixtures/timeline-profile/v2/incremental/vectors.json`.
const timelineGroupIndexVersion = 1;

/// Writing packs at most this many groups into one batch.
const timelineGroupBatchMax = 4;

/// One matter. Maps use the stored JSON shape:
/// `{group_id, title, refs, chats, first_at, last_at, card_ids,
/// published_refs_hash, last_written_at}`. `group_id` is the earliest
/// member's durable id and that member's date, never the title. `refs` are
/// durable ids only and stay after leaving the window until every member
/// has left.
typedef TimelineGroup = Map<String, dynamic>;

/// What grouping reads of one original.
class TimelineGroupRecord {
  const TimelineGroupRecord(this.at, this.chat, this.text, [this.author]);
  final String at, chat, text;

  /// A stable label of who wrote it, when that is a person other than the
  /// user; it only ranks candidate groups (07 step 2).
  final String? author;
}

class TimelineGroupTopic {
  const TimelineGroupTopic(this.title, this.refs);
  final String title;
  final List<String> refs;
}

class TimelinePendingTopic {
  const TimelinePendingTopic(this.topic, this.overlaps);
  final int topic;
  final List<String> overlaps;
  Map<String, dynamic> toJson() => {'topic': topic, 'overlaps': overlaps};
}

typedef TimelineRecords = TimelineGroupRecord? Function(String id);

String _sha256(String text) => sha256.convert(utf8.encode(text)).toString();
List<String> _sorted(Iterable<String> values) =>
    values.toSet().toList()..sort();
int _byGroupId(TimelineGroup a, TimelineGroup b) =>
    (a['group_id'] as String).compareTo(b['group_id'] as String);
List<String> _strings(Object? value) => List<String>.from(value as List);

/// 07 step 2 (rolling grouping, one card per group, group size cap) is
/// paused: on the 11-15 draft gold it cut recall. Off, a cold start places
/// every new topic in one grouping call as step 1 did, groups have no size
/// cap, and writing may give a topic several cards. Kept on both ends
/// (runtime/src/model/timeline-groups.ts `TIMELINE_ROLLING_RECONCILE`).
const timelineRollingReconcile = false;

/// With rolling grouping, a group that holds this many originals takes no
/// more topics; a new topic starts a group of its own.
const timelineGroupCapRefs = 40;

/// The size cap in force: none while rolling grouping is off.
const timelineGroupMaxRefs = timelineRollingReconcile
    ? timelineGroupCapRefs
    : 1 << 30;
bool _open(TimelineGroup group, int maxRefs) =>
    (group['refs'] as List).length < maxRefs;

/// The groups a request describes, in group id order: the offered ones (or
/// all) that still take topics.
List<TimelineGroup> _offeredGroups(
  List<TimelineGroup> groups,
  List<String>? offered,
  int maxRefs,
) {
  final wanted = offered?.toSet();
  return [
    for (final group in groups)
      if (_open(group, maxRefs) &&
          (wanted == null || wanted.contains(group['group_id'])))
        group,
  ]..sort(_byGroupId);
}

Map<String, dynamic> emptyTimelineGroupIndex() => {
  'schema_version': timelineGroupIndexVersion,
  'groups': <dynamic>[],
};

/// Identity of a source set: the sorted, distinct durable ids.
String timelineRefsHash(Iterable<String> refs) =>
    _sha256(jsonEncode(_sorted(refs)));

/// A group stays while any of its members is still in the window.
List<TimelineGroup> pruneTimelineGroups(
  List<TimelineGroup> groups,
  bool Function(String id) present,
) => [
  for (final group in groups)
    if (_strings(group['refs']).any(present)) group,
];

/// A topic whose every original is already in one group joins it without a
/// model call. Any other topic is new, including one sharing only some
/// originals with a group: those are often background or a forward, so the
/// model decides, with every overlapping group named.
({
  List<({int topic, String groupId})> attached,
  List<TimelinePendingTopic> pending,
})
assignTimelineTopics(
  List<TimelineGroup> groups,
  List<TimelineGroupTopic> topics,
) {
  final ordered = [...groups]..sort(_byGroupId);
  final members = [
    for (final group in ordered) _strings(group['refs']).toSet(),
  ];
  final attached = <({int topic, String groupId})>[];
  final pending = <TimelinePendingTopic>[];
  for (var index = 0; index < topics.length; index++) {
    final refs = topics[index].refs.toSet();
    if (refs.isEmpty) continue;
    final home = members.indexWhere((set) => set.containsAll(refs));
    if (home >= 0) {
      attached.add((
        topic: index,
        groupId: ordered[home]['group_id'] as String,
      ));
      continue;
    }
    pending.add(
      TimelinePendingTopic(index, [
        for (var i = 0; i < ordered.length; i++)
          if (refs.any(members[i].contains)) ordered[i]['group_id'] as String,
      ]),
    );
  }
  return (attached: attached, pending: pending);
}

List<({String id, TimelineGroupRecord record})> _span(
  Iterable<String> refs,
  TimelineRecords records,
) {
  final rows = [
    for (final id in refs)
      if (records(id) case final record?) (id: id, record: record),
  ];
  rows.sort((a, b) {
    final time = a.record.at.compareTo(b.record.at);
    return time != 0 ? time : a.id.compareTo(b.id);
  });
  return rows;
}

const _excerptChars = 80;
String _excerpt(String text) {
  final flat = text.replaceAll(RegExp(r'\s+', unicode: true), ' ').trim();
  // UTF-16 code units, as `String.slice` counts them on the desktop.
  return flat.length <= _excerptChars ? flat : flat.substring(0, _excerptChars);
}

/// The incremental grouping request: existing groups as `g0..gM` (group id
/// order, summaries only) and new topics as `n0..nK` with first and last
/// short excerpts. Conversations are request-local labels.
Map<String, dynamic> timelineReconcileRequest(
  List<TimelineGroup> groups,
  List<TimelineGroupTopic> topics,
  List<TimelinePendingTopic> pending,
  TimelineRecords records, [
  List<String>? offered,
  int maxRefs = timelineGroupMaxRefs,
]) {
  // Only the offered groups (candidate recall, 07 step 2) are described; all
  // of them when none is named.
  final ordered = _offeredGroups(groups, offered, maxRefs);
  final gid = {
    for (var i = 0; i < ordered.length; i++) ordered[i]['group_id']: 'g$i',
  };
  final chats = <String, String>{};
  String chat(String name) => chats.putIfAbsent(name, () => 'c${chats.length}');
  final groupRows = [
    for (var i = 0; i < ordered.length; i++)
      {
        'id': 'g$i',
        'title': ordered[i]['title'],
        'chats': [for (final name in _strings(ordered[i]['chats'])) chat(name)],
        'from': ordered[i]['first_at'],
        'to': ordered[i]['last_at'],
      },
  ];
  final topicRows = <Map<String, dynamic>>[];
  for (var i = 0; i < pending.length; i++) {
    final topic = topics[pending[i].topic];
    final rows = _span(topic.refs, records);
    topicRows.add({
      'id': 'n$i',
      'title': topic.title,
      'chats': [
        for (final name in _sorted(rows.map((row) => row.record.chat)))
          chat(name),
      ],
      'from': rows.isEmpty ? '' : rows.first.record.at,
      'to': rows.isEmpty ? '' : rows.last.record.at,
      'excerpts': rows.length > 1
          ? [_excerpt(rows.first.record.text), _excerpt(rows.last.record.text)]
          : [for (final row in rows) _excerpt(row.record.text)],
      // Only overlaps with groups the request describes: a full or unoffered
      // group is not a place this topic can go.
      if (pending[i].overlaps.any(gid.containsKey))
        'overlaps': [
          for (final id in pending[i].overlaps)
            if (gid.containsKey(id)) gid[id],
        ],
    });
  }
  return {'groups': groupRows, 'topics': topicRows};
}

/// Checks a reply against the request it answers: the usable reply, or the
/// reason it is not.
({Map<String, dynamic>? value, String? reason}) validateTimelineReconcile(
  Object? reply,
  int groupCount,
  int topicCount,
) {
  ({Map<String, dynamic>? value, String? reason}) fail(String reason) =>
      (value: null, reason: reason);
  // Strict, so a reply in another protocol's shape (`groups`) is not read as
  // "no merges". The one exception is `type`: models echo the JSON mode
  // back as "type":"json_object", which carries nothing.
  bool only(Map value, Set<String> keys) => value.keys.every(keys.contains);
  if (reply is! Map || !only(reply, {'attach', 'new_groups', 'type'})) {
    return fail('reply_schema');
  }
  // A missing collection is empty; a present one must be a list (null is
  // no answer).
  final attach = reply.containsKey('attach') ? reply['attach'] : const [];
  final created = reply.containsKey('new_groups')
      ? reply['new_groups']
      : const [];
  if (attach is! List || created is! List) return fail('reply_schema');
  // Canonical ids only (no leading zeros), so `n0` and `n00` cannot name one
  // topic twice; at most six digits, so parsing never overflows.
  final topic = RegExp(r'^n(?:0|[1-9]\d{0,5})$'),
      group = RegExp(r'^g(?:0|[1-9]\d{0,5})$');
  bool isTopic(Object? id) =>
      id is String &&
      topic.hasMatch(id) &&
      int.parse(id.substring(1)) < topicCount;
  final seen = <String>{};
  final outAttach = <Map<String, dynamic>>[];
  final outGroups = <Map<String, dynamic>>[];
  for (final row in attach) {
    if (row is! Map || !only(row, {'topic', 'to_group'})) {
      return fail('row_schema');
    }
    final id = row['topic'], to = row['to_group'];
    if (!isTopic(id)) return fail('unknown_topic');
    if (to is! String ||
        !group.hasMatch(to) ||
        int.parse(to.substring(1)) >= groupCount) {
      return fail('unknown_group');
    }
    if (!seen.add(id as String)) return fail('repeated_topic');
    outAttach.add({'topic': id, 'to_group': to});
  }
  for (final row in created) {
    final members = row is Map && only(row, {'members'})
        ? row['members']
        : null;
    if (members is! List) return fail('row_schema');
    if (members.isEmpty) return fail('empty_members');
    for (final id in members) {
      if (!isTopic(id)) return fail('unknown_topic');
      if (!seen.add(id as String)) return fail('repeated_topic');
    }
    outGroups.add({'members': List<String>.from(members)});
  }
  return (value: {'attach': outAttach, 'new_groups': outGroups}, reason: null);
}

TimelineGroup _grown(
  TimelineGroup group,
  List<String> refs,
  TimelineRecords records,
) {
  final rows = _span(refs, records);
  final first = rows.isEmpty ? null : rows.first.record.at;
  final last = rows.isEmpty ? null : rows.last.record.at;
  return {
    ...group,
    'refs': _sorted([..._strings(group['refs']), ...refs]),
    'chats': _sorted([
      ..._strings(group['chats']),
      ...rows.map((row) => row.record.chat),
    ]),
    // An empty start (no known member yet) takes the first known one.
    'first_at':
        first != null &&
            ((group['first_at'] as String).isEmpty ||
                first.compareTo(group['first_at']) < 0)
        ? first
        : group['first_at'],
    'last_at': last != null && last.compareTo(group['last_at']) > 0
        ? last
        : group['last_at'],
  };
}

TimelineGroup _created(
  Set<String> existing,
  String title,
  List<String> refs,
  TimelineRecords records,
) {
  final rows = _span(refs, records);
  final base = rows.isEmpty
      ? '${_sorted(refs).first}@'
      : '${rows.first.id}@${rows.first.record.at.length < 10 ? rows.first.record.at : rows.first.record.at.substring(0, 10)}';
  var id = base;
  for (var n = 2; existing.contains(id); n++) {
    id = '$base~$n';
  }
  existing.add(id);
  return {
    'group_id': id,
    'title': title.length <= 160 ? title : title.substring(0, 160),
    'refs': _sorted(refs),
    'chats': _sorted(rows.map((row) => row.record.chat)),
    'first_at': rows.isEmpty ? '' : rows.first.record.at,
    'last_at': rows.isEmpty ? '' : rows.last.record.at,
    'card_ids': <String>[],
    'published_refs_hash': null,
    'last_written_at': null,
  };
}

/// Applies a validated reply. Existing groups only grow (never merge or
/// split); a topic the reply does not list becomes its own group. Without a
/// reply every pending topic becomes its own group and existing groups are
/// untouched.
List<TimelineGroup> applyTimelineReconcile(
  List<TimelineGroup> groups,
  List<TimelineGroupTopic> topics,
  List<TimelinePendingTopic> pending,
  Map<String, dynamic>? reply,
  TimelineRecords records, [
  List<String>? offered,
  int maxRefs = timelineGroupMaxRefs,
]) {
  final ordered = [...groups]..sort(_byGroupId);
  final ids = {for (final group in ordered) group['group_id'] as String};
  final listed = <int>{};
  // `g` numbers index the offered groups, in the order the request used.
  final shown = [
    for (final group in _offeredGroups(groups, offered, maxRefs))
      group['group_id'],
  ];
  int topicOf(String id) => pending[int.parse(id.substring(1))].topic;
  for (final row in (reply?['attach'] as List?) ?? const []) {
    final at = ordered.indexWhere(
      (group) =>
          group['group_id'] ==
          shown[int.parse((row['to_group'] as String).substring(1))],
    );
    final topic = topicOf(row['topic'] as String);
    // The size cap holds within one reply too: an attach lands only while
    // its group is not yet full; a topic turned away stands alone.
    if (!_open(ordered[at], maxRefs)) continue;
    listed.add(topic);
    ordered[at] = _grown(ordered[at], topics[topic].refs, records);
  }
  final added = <TimelineGroup>[];
  for (final row in (reply?['new_groups'] as List?) ?? const []) {
    // A new group takes members, in order, only while it is not full.
    final members = <int>[];
    final refs = <String>{};
    for (final id in row['members'] as List) {
      final topic = topicOf(id as String);
      if (members.isNotEmpty && refs.length >= maxRefs) continue;
      members.add(topic);
      refs.addAll(topics[topic].refs);
    }
    listed.addAll(members);
    added.add(
      _created(
        ids,
        [
          for (final topic in members)
            if (topics[topic].title.isNotEmpty) topics[topic].title,
        ].join(' / '),
        [for (final topic in members) ...topics[topic].refs],
        records,
      ),
    );
  }
  for (final entry in pending) {
    if (listed.contains(entry.topic)) continue;
    final topic = topics[entry.topic];
    added.add(_created(ids, topic.title, topic.refs, records));
  }
  return [...ordered, ...added]..sort(_byGroupId);
}

/// A group is written again only when its source set differs from the one
/// its cards were published from, or one of its originals changed. A member
/// that ages into history stays in `refs`, so that is no change.
List<TimelineGroup> dirtyTimelineGroups(
  List<TimelineGroup> groups, [
  Set<String> changed = const {},
]) => [
  for (final group in [...groups]..sort(_byGroupId))
    if (group['published_refs_hash'] !=
            timelineRefsHash(_strings(group['refs'])) ||
        _strings(group['refs']).any(changed.contains))
      group,
];

/// A batch boundary follows a group whose id hashes onto it, so a cut
/// depends on that group alone.
bool timelineGroupAnchor(String groupId) =>
    int.parse(_sha256(groupId).substring(0, 8), radix: 16) % 3 == 0;

/// Changed groups in group id order, cut after every anchor group and after
/// at most four groups.
List<List<String>> timelineGroupBatches(List<TimelineGroup> groups) {
  final batches = <List<String>>[];
  var batch = <String>[];
  for (final group in [...groups]..sort(_byGroupId)) {
    final id = group['group_id'] as String;
    batch.add(id);
    if (batch.length >= timelineGroupBatchMax || timelineGroupAnchor(id)) {
      batches.add(batch);
      batch = [];
    }
  }
  if (batch.isNotEmpty) batches.add(batch);
  return batches;
}

/// After one batch was published: its groups take the published source set,
/// and each card goes to the batch group it shares the most originals with
/// (first by id on a tie). A card the review took back leaves `card_ids`.
List<TimelineGroup> recordTimelineBatch(
  List<TimelineGroup> groups,
  List<String> batch,
  List<({String id, List<String> refs})> cards,
  List<String> retracted,
  String now, [
  List<String>? among,
]) {
  // Cards compete for an owner among every group written alongside them
  // (`among`); only those won by a group of `batch` are recorded now, so a
  // card of another group in the same request is neither taken nor removed.
  final rivalIds = {...batch, ...?among};
  final inBatch = [
    for (final group in groups)
      if (rivalIds.contains(group['group_id'])) group,
  ]..sort(_byGroupId);
  final gone = retracted.toSet();
  final owner = <String, List<String>>{};
  for (final card in cards) {
    TimelineGroup? best;
    var score = 0;
    for (final group in inBatch) {
      final refs = _strings(group['refs']).toSet();
      final shared = card.refs.where(refs.contains).length;
      if (shared > score) {
        best = group;
        score = shared;
      }
    }
    if (best != null && batch.contains(best['group_id'])) {
      owner.putIfAbsent(best['group_id'] as String, () => []).add(card.id);
    }
  }
  final moved = {for (final ids in owner.values) ...ids};
  return [
    for (final group in groups)
      () {
        final id = group['group_id'] as String;
        final cardIds = _strings(group['card_ids']);
        final kept = [
          for (final card in cardIds)
            if (!gone.contains(card) &&
                (!moved.contains(card) || (owner[id]?.contains(card) ?? false)))
              card,
        ];
        if (!batch.contains(id)) {
          return kept.length == cardIds.length
              ? group
              : {...group, 'card_ids': kept};
        }
        return <String, dynamic>{
          ...group,
          'card_ids': _sorted([...kept, ...?owner[id]]),
          'published_refs_hash': timelineRefsHash(_strings(group['refs'])),
          'last_written_at': now,
        };
      }(),
  ];
}

/// Parses a stored index; anything unreadable or of another schema version
/// is an empty index (a full regroup).
Map<String, dynamic> readTimelineGroupIndex(Object? value) {
  if (value is! Map ||
      value['schema_version'] != timelineGroupIndexVersion ||
      value['groups'] is! List) {
    return emptyTimelineGroupIndex();
  }
  bool text(Object? v) => v is String;
  bool list(Object? v) => v is List && v.every(text);
  final ok = (value['groups'] as List).every(
    (group) =>
        group is Map &&
        text(group['group_id']) &&
        text(group['title']) &&
        list(group['refs']) &&
        list(group['chats']) &&
        text(group['first_at']) &&
        text(group['last_at']) &&
        list(group['card_ids']) &&
        (group['published_refs_hash'] == null ||
            text(group['published_refs_hash'])) &&
        (group['last_written_at'] == null || text(group['last_written_at'])),
  );
  if (!ok) return emptyTimelineGroupIndex();
  return {
    'schema_version': timelineGroupIndexVersion,
    'groups': [
      for (final group in value['groups'] as List)
        jsonDecode(jsonEncode(group)) as Map<String, dynamic>,
    ],
  };
}

/// Which group may revise each published card: one group per card. A card
/// in a group's `card_ids` belongs to it. A card no group recorded (the
/// first run on an index) goes to the not yet published group holding most
/// of its originals, counting only originals no other group shares (shared
/// ones are background or a forward); first by group id on a tie, none
/// without any.
Map<String, String> assignTimelinePriorOwners(
  List<TimelineGroup> groups,
  List<({String id, List<String> evidenceIds})> cards,
) {
  final ordered = [...groups]..sort(_byGroupId);
  final owner = <String, String>{};
  final known = {for (final card in cards) card.id};
  for (final group in ordered) {
    for (final id in _strings(group['card_ids'])) {
      if (known.contains(id)) owner.putIfAbsent(id, () => group['group_id']);
    }
  }
  final holders = <String, int>{};
  for (final group in ordered) {
    for (final ref in _strings(group['refs']).toSet()) {
      holders[ref] = (holders[ref] ?? 0) + 1;
    }
  }
  for (final card in cards) {
    if (owner.containsKey(card.id)) continue;
    String? best;
    var score = 0;
    for (final group in ordered) {
      if (group['published_refs_hash'] != null) continue;
      final refs = _strings(group['refs']).toSet();
      final shared = card.evidenceIds
          .where((ref) => refs.contains(ref) && holders[ref] == 1)
          .toSet()
          .length;
      if (shared > score) {
        best = group['group_id'] as String;
        score = shared;
      }
    }
    if (best != null) owner[card.id] = best;
  }
  return owner;
}

/// A topic the reply lists more than once keeps its first place (attach
/// before new_groups, in order); later mentions are dropped, and a new group
/// left empty goes with them. Grouping only arranges membership, so this
/// costs at most one topic's placement, where rejecting the reply would
/// scatter every new topic. Anything else malformed is left for the
/// validator.
({Object? reply, int dropped}) dedupeTimelineReconcile(Object? reply) {
  if (reply is! Map) return (reply: reply, dropped: 0);
  if ((reply.containsKey('attach') && reply['attach'] is! List) ||
      (reply.containsKey('new_groups') && reply['new_groups'] is! List)) {
    return (reply: reply, dropped: 0);
  }
  final seen = <Object?>{};
  var dropped = 0;
  final attach = reply['attach'] is List
      ? [
          for (final row in reply['attach'] as List)
            if (row is! Map || row['topic'] is! String)
              row
            else if (seen.add(row['topic']))
              row
            else
              ?() {
                dropped++;
                return null;
              }(),
        ]
      : null;
  final groups = reply['new_groups'] is List
      ? [
          for (final row in reply['new_groups'] as List)
            if (row is! Map || row['members'] is! List)
              row
            else
              ?() {
                final members = row['members'] as List;
                final kept = [
                  for (final id in members)
                    if (id is! String || seen.add(id))
                      id
                    else
                      ?() {
                        dropped++;
                        return null;
                      }(),
                ];
                return kept.isNotEmpty || members.isEmpty
                    ? {...row, 'members': kept}
                    : null;
              }(),
        ]
      : null;
  if (dropped == 0) return (reply: reply, dropped: 0);
  return (
    reply: {...reply, 'attach': ?attach, 'new_groups': ?groups},
    dropped: dropped,
  );
}

/// A rolling grouping chunk spans at most this many days from its first
/// topic and holds at most this many topics (07 step 2).
const timelineChunkDays = 4;
const timelineChunkTopics = 25;
const _dayMs = 86400000;

/// Splits the topics to place into chunks in time order (by first member,
/// then topic index). A chunk closes before a topic that starts more than four
/// days after the chunk's first topic, or once it holds 25 topics. Each chunk
/// is placed by one grouping call that sees the groups the earlier chunks
/// made, so a cold start or a rebuild rolls forward through the window.
List<List<TimelinePendingTopic>> timelineTopicChunks(
  List<TimelineGroupTopic> topics,
  List<TimelinePendingTopic> pending,
  TimelineRecords records,
) {
  // When a topic starts, by instant (not by how its time is written); null
  // when unknown, sorting first.
  int? start(TimelineGroupTopic topic) {
    int? earliest;
    for (final id in topic.refs) {
      final at = records(id)?.at;
      final ms = at == null
          ? null
          : DateTime.tryParse(at)?.millisecondsSinceEpoch;
      if (ms != null && (earliest == null || ms < earliest)) earliest = ms;
    }
    return earliest;
  }

  final ordered =
      [
        for (final entry in pending)
          (entry: entry, at: start(topics[entry.topic])),
      ]..sort((a, b) {
        final time = (a.at ?? -1 << 53).compareTo(b.at ?? -1 << 53);
        return time != 0 ? time : a.entry.topic.compareTo(b.entry.topic);
      });
  final chunks = <List<TimelinePendingTopic>>[];
  var chunk = <TimelinePendingTopic>[];
  int? first;
  for (final row in ordered) {
    final far =
        chunk.isNotEmpty &&
        first != null &&
        row.at != null &&
        row.at! - first > timelineChunkDays * _dayMs;
    if (chunk.isNotEmpty && (chunk.length >= timelineChunkTopics || far)) {
      chunks.add(chunk);
      chunk = [];
    }
    if (chunk.isEmpty) first = row.at;
    chunk.add(row.entry);
  }
  if (chunk.isNotEmpty) chunks.add(chunk);
  return chunks;
}

/// Above this size the existing-group summaries are not all sent: a chunk
/// gets its candidate groups instead.
const timelineCandidateBudgetChars = 30000;
const timelineCandidateMax = 60;

final _titleNoise = RegExp(r"""[\s，。、：:；（）()“”"'·\-—]+""", unicode: true);
String _normalizedTitle(String title) => title.replaceAll(_titleNoise, '');
Set<String> _titleGrams(String title) {
  // UTF-16 code units, as `String.slice` counts them on the desktop.
  final text = _normalizedTitle(title);
  return {for (var i = 0; i < text.length - 1; i++) text.substring(i, i + 2)};
}

/// Bigram Jaccard similarity of two titles, as the desktop's
/// `titleSimilarity` (runtime/src/personal-agent/timeline-cluster.ts).
double timelineTitleSimilarity(String a, String b) {
  final left = _titleGrams(a), right = _titleGrams(b);
  if (left.isEmpty || right.isEmpty) {
    final x = _normalizedTitle(a);
    return x == _normalizedTitle(b) && x.isNotEmpty ? 1 : 0;
  }
  final shared = left.where(right.contains).length;
  return shared / (left.length + right.length - shared);
}

/// The groups a chunk's grouping call describes. All of them while their
/// summaries fit in about 30 KB; beyond that, every group a chunk topic partly
/// overlaps, then the best of the rest up to 60, ranked by: a shared
/// conversation (1), time closeness (1/(1+gap in days)), title similarity to
/// a chunk topic (x2), a shared author (1); ties by group id. Returned in
/// group id order.
List<String> timelineCandidateGroups(
  List<TimelineGroup> groups,
  List<TimelineGroupTopic> topics,
  List<TimelinePendingTopic> chunk,
  TimelineRecords records, [
  int maxRefs = timelineGroupMaxRefs,
]) {
  final ordered = [...groups.where((group) => _open(group, maxRefs))]
    ..sort(_byGroupId);
  // Measured as sent: the request's own summaries, with request-local
  // conversation labels (UTF-16 length, as `JSON.stringify` on the desktop).
  final summaries = timelineReconcileRequest(
    ordered,
    topics,
    chunk,
    records,
    null,
    maxRefs,
  )['groups'];
  if (jsonEncode(summaries).length <= timelineCandidateBudgetChars) {
    return [for (final group in ordered) group['group_id'] as String];
  }
  final rows = [
    for (final entry in chunk) ..._span(topics[entry.topic].refs, records),
  ];
  final chats = {for (final row in rows) row.record.chat};
  final authors = {for (final row in rows) ?row.record.author};
  final times = [
    for (final row in rows)
      DateTime.parse(row.record.at).millisecondsSinceEpoch,
  ];
  final from = times.isEmpty ? null : times.reduce((a, b) => a < b ? a : b);
  final to = times.isEmpty ? null : times.reduce((a, b) => a > b ? a : b);
  final titles = [
    for (final entry in chunk)
      if (topics[entry.topic].title.isNotEmpty) topics[entry.topic].title,
  ];
  final forced = {for (final entry in chunk) ...entry.overlaps};
  double score(TimelineGroup group) {
    final sameChat = _strings(group['chats']).any(chats.contains) ? 1.0 : 0.0;
    final start = DateTime.tryParse(group['first_at'] as String);
    final end = DateTime.tryParse(group['last_at'] as String);
    var time = 0.0;
    if (from != null && to != null && start != null && end != null) {
      final gap = [
        0,
        start.millisecondsSinceEpoch - to,
        from - end.millisecondsSinceEpoch,
      ].reduce((a, b) => a > b ? a : b);
      time = 1 / (1 + gap / _dayMs);
    }
    var title = 0.0;
    for (final text in titles) {
      final value = timelineTitleSimilarity(group['title'] as String, text);
      if (value > title) title = value;
    }
    final people =
        authors.isNotEmpty &&
            _strings(group['refs']).any((id) {
              final author = records(id)?.author;
              return author != null && authors.contains(author);
            })
        ? 1.0
        : 0.0;
    return sameChat + time + 2 * title + people;
  }

  final ranked =
      [
        for (final group in ordered)
          if (!forced.contains(group['group_id']))
            (id: group['group_id'] as String, score: score(group)),
      ]..sort((a, b) {
        final order = b.score.compareTo(a.score);
        return order != 0 ? order : a.id.compareTo(b.id);
      });
  final room = timelineCandidateMax - forced.length;
  final chosen = {
    for (final group in ordered)
      if (forced.contains(group['group_id'])) group['group_id'] as String,
    for (final row in ranked.take(room < 0 ? 0 : room)) row.id,
  };
  return [
    for (final group in ordered)
      if (chosen.contains(group['group_id'])) group['group_id'] as String,
  ];
}

/// Old messages that name a state change are the ones a current card still
/// has to explain. Mirrors the desktop's `timeline-anchors.ts`: English words
/// match whole words only.
final _stateWords = RegExp(
  r'(?:取消|完成|已完成|延期|推迟|恢复|撤回|截止|上线|发布|失败|阻塞|结束|关闭|卡住|\b(?:cancelled|completed|postponed|resumed|reopened|blocked|failed|closed|recovered|resolved|restored|degraded|launched|released|started|ended)\b)',
  caseSensitive: false,
  unicode: true,
);
const _maxStateAnchors = 8;
const _neighbourWindow = 6;
const _minAnchorBudgetChars = 8000;

/// One original a group is written from: its id, time and text.
typedef TimelineAnchorInput = ({String id, String at, String text});

/// Trims the old half of a changed group to anchors while keeping every new
/// message whole, as the desktop's `withTimelineAnchors`. Anchors, in
/// priority order: originals the published cards were built from, the
/// group's first message, old messages that name a state change (the newest
/// eight), and the messages just before the first new one within half the new
/// messages' length (at least 8000 characters). Returns the kept ids in time
/// order and whether anything was left out.
({List<String> ids, bool historyComplete}) timelineAnchoredIds(
  List<TimelineAnchorInput> inputs,
  Set<String> newIds,
  Set<String> anchorIds, {
  int? budgetChars,
  int? neighbourWindow,
}) {
  int byTime(TimelineAnchorInput a, TimelineAnchorInput b) {
    final time = a.at.compareTo(b.at);
    return time != 0 ? time : a.id.compareTo(b.id);
  }

  final ordered = [...inputs]..sort(byTime);
  final fresh = [
    for (final input in ordered)
      if (newIds.contains(input.id)) input,
  ];
  if (fresh.isEmpty) {
    return (
      ids: [for (final input in ordered) input.id],
      historyComplete: true,
    );
  }
  final stale = [
    for (final input in ordered)
      if (!newIds.contains(input.id)) input,
  ];
  final firstIndex = ordered.indexWhere((input) => newIds.contains(input.id));
  final window = neighbourWindow ?? _neighbourWindow;
  final neighbours = [
    for (
      var i = firstIndex - window < 0 ? 0 : firstIndex - window;
      i < firstIndex;
      i++
    )
      if (!newIds.contains(ordered[i].id)) ordered[i],
  ];
  final freshChars = fresh.fold<int>(
    0,
    (sum, input) => sum + input.text.length,
  );
  final half = (freshChars * 0.5).ceil();
  final budget =
      budgetChars ??
      (half > _minAnchorBudgetChars ? half : _minAnchorBudgetChars);
  final kept = <TimelineAnchorInput>[];
  final seen = <String>{};
  var used = 0;
  void keep(TimelineAnchorInput input, bool mandatory) {
    if (seen.contains(input.id)) return;
    if (!mandatory && used + input.text.length > budget) return;
    seen.add(input.id);
    kept.add(input);
    used += input.text.length;
  }

  final stateCandidates = [
    for (final input in stale)
      if (!anchorIds.contains(input.id) &&
          !identical(input, stale.first) &&
          _stateWords.hasMatch(input.text))
        input,
  ];
  final stateAnchors = stateCandidates
      .skip(
        stateCandidates.length > _maxStateAnchors
            ? stateCandidates.length - _maxStateAnchors
            : 0,
      )
      .toSet();
  for (final input in stale) {
    if (anchorIds.contains(input.id) ||
        identical(input, stale.first) ||
        stateAnchors.contains(input)) {
      keep(input, true);
    }
  }
  for (final input in neighbours) {
    keep(input, false);
  }
  final result = [...kept, ...fresh]..sort(byTime);
  return (
    ids: [for (final input in result) input.id],
    historyComplete: result.length == ordered.length,
  );
}
