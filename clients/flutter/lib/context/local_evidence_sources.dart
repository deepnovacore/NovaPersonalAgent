import '../conversation/local_conversation_store.dart';
import '../memory/local_memory_store.dart';
import '../personal/local_diary.dart';
import 'evidence_source.dart';

List<Map<String, dynamic>> _within(
  Iterable<Map<String, dynamic>> rows,
  DateTime from,
  DateTime to,
) => [
  for (final row in rows)
    if ((row['created_at'] as int) >= from.millisecondsSinceEpoch &&
        (row['created_at'] as int) < to.millisecondsSinceEpoch)
      row,
]..sort((a, b) => (a['created_at'] as int).compareTo(b['created_at'] as int));

List<Map<String, dynamic>> _matching(
  Iterable<Map<String, dynamic>> rows,
  Iterable<Object?> ids,
) {
  final wanted = ids.toSet();
  return [
    for (final row in rows)
      if (wanted.contains(row['evidence_id'])) row,
  ];
}

/// What the user said to NearSide on this phone. Replies, tool results and
/// delegated contexts are left out, as in the diary.
class ConversationEvidenceSource implements EvidenceSource {
  ConversationEvidenceSource(this.store);

  /// The conversation store, or null while it is not open.
  final ConversationStore? Function() store;

  @override
  String get id => 'chat';
  @override
  String name(String language) => language == 'zh' ? '对话' : 'Conversations';
  @override
  bool get ready => store() != null;
  @override
  Duration? get retention => null;

  Iterable<Map<String, dynamic>> _all() sync* {
    for (final conversation in store()?.conversations ?? const []) {
      if (conversation['delegate_origin'] is String) continue;
      for (final message in conversation['messages'] as List) {
        if (message is! Map ||
            message['role'] != 'user' ||
            message['content'] is! String ||
            message['voice_transcript_final'] == false ||
            message['voice_input_origin_verified'] == false) {
          continue;
        }
        final time = DateTime.tryParse('${message['time']}');
        final text = (message['content'] as String)
            .split(localAttachmentHeader)
            .first
            .trim();
        if (time == null || text.isEmpty) continue;
        yield localEvidenceRecord(
          source: id,
          id: '${conversation['id']}:${message['time']}',
          chat: '${conversation['id']}',
          relation: 'self',
          at: time,
          text: text,
        );
      }
    }
  }

  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      _within(_all(), from, to);
  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) =>
      _matching(_all(), ids);
}

/// What the user asked NearSide to remember. Standing facts: every memory that
/// is not forgotten is read, whatever its age.
class MemoryEvidenceSource implements EvidenceSource {
  MemoryEvidenceSource(this.store, {this.limit = 200});
  final LocalMemoryStore? Function() store;
  final int limit;

  @override
  String get id => 'memory';
  @override
  String name(String language) => language == 'zh' ? '记忆' : 'Memory';
  @override
  bool get ready => store()?.available ?? false;
  @override
  Duration? get retention => null;

  List<Map<String, dynamic>> _all() {
    // An observed memory restates a conversation message that is already
    // evidence; reading it again would count the same sentence twice.
    final active = [
      for (final entry in store()?.active ?? const <LocalMemoryEntry>[])
        if (entry.origin != LocalMemoryEntry.observedOrigin) entry,
    ];
    return [
      for (final entry in active.skip(
        active.length > limit ? active.length - limit : 0,
      ))
        localEvidenceRecord(
          source: id,
          id: entry.id,
          chat: entry.kind,
          relation: 'self',
          at: entry.createdAt,
          text: entry.text,
        ),
    ];
  }

  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      _all();
  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) =>
      _matching(_all(), ids);
}

/// The native date parser takes whole seconds only.
String _wholeSecond(DateTime time) =>
    time.toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+'), '');

String _clock(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:'
    '${time.minute.toString().padLeft(2, '0')}';

String _short(String text, int limit) =>
    text.length <= limit ? text : text.substring(0, limit);

/// The native `available: false` codes that mean no access, as opposed to a
/// read that failed (ios LocalEventTools.swift, android LocalEventTools.kt).
const _noAccess = {
  'permission_required_in_settings',
  'permission_denied',
  'foreground_required',
};

/// System Calendar events and Reminders, read without ever prompting: while
/// access is not granted the source is simply not ready.
class CalendarEvidenceSource implements StrictEvidenceSource {
  CalendarEvidenceSource(this.query, {this.language = 'en', this.getLanguage});

  /// The native read (`scope`: `calendar` or `reminders`). It throws or
  /// reports `available: false` without access.
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>) query;
  final String language;
  final String Function()? getLanguage;
  List<Map<String, dynamic>> _latest = const [];
  String? _signature;

  String get _language => getLanguage?.call() ?? language;
  String _t(String zh, String en) => _language == 'zh' ? zh : en;

  @override
  String get id => 'calendar';
  @override
  String name(String language) =>
      language == 'zh' ? '日历与提醒' : 'Calendar and reminders';

  /// Always worth a read: without access it comes back empty, and access
  /// granted later is picked up by the next one.
  @override
  bool get ready => true;
  @override
  Duration? get retention => null;

  /// Empty without access (the source is off); null when the read did not
  /// answer: the native call threw, or reported `available: false` for any
  /// other reason (a failed read). A strict read then says nothing, so the
  /// `sources` log never takes a passing failure for an emptied calendar.
  Future<List<Map>?> _rows(String scope, Map<String, dynamic> input) async {
    try {
      // Never prompts: only an explicit chat ask may.
      final result = await query(
        {'scope': scope, ...input}..remove('request_permission'),
      );
      if (result['available'] != true) {
        return _noAccess.contains(result['error']) ? const [] : null;
      }
      if (result['items'] is! List) return null;
      final rows = (result['items'] as List).whereType<Map>().toList();
      if (result['truncated'] == true) partialRead[rows] = (_) => true;
      return rows;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? _event(Map row) {
    final start = DateTime.tryParse('${row['start']}')?.toLocal();
    final title = '${row['title'] ?? ''}'.trim();
    if (start == null || title.isEmpty || row['id'] is! String) return null;
    final end = DateTime.tryParse('${row['end']}')?.toLocal();
    final day = localDay(start);
    final allDay = row['all_day'] == true;
    final time = allDay
        ? _t('全天', 'all day')
        : end == null
        ? _clock(start)
        : '${_clock(start)}–${_clock(end)}';
    final location = '${row['location'] ?? ''}'.trim();
    final note = '${row['note'] ?? ''}'.trim();
    return localEvidenceRecord(
      source: id,
      id: 'event:${row['id']}:$day',
      chat: 'calendar',
      relation: 'self',
      at: start,
      localDate: day,
      text: [
        '$day $time $title',
        if (location.isNotEmpty) location,
        if (note.isNotEmpty) note,
      ].join('\n'),
      card: {
        'kind': 'deadline',
        'category': _t('日程', 'Event'),
        'title': _short(title, 96),
        'status_label': '',
        'fact': _short(
          location.isEmpty ? '$day $time' : '$day $time · $location',
          160,
        ),
        'why_now': _t('来自你的日历。', 'From your calendar.'),
        'date': day,
        'role': 'scheduled',
      },
    );
  }

  Map<String, dynamic>? _reminder(Map row) {
    final due = DateTime.tryParse('${row['due']}')?.toLocal();
    final title = '${row['title'] ?? ''}'.trim();
    if (due == null || title.isEmpty || row['id'] is! String) return null;
    final day = localDay(due);
    final note = '${row['note'] ?? ''}'.trim();
    final done = row['completed'] == true;
    return localEvidenceRecord(
      source: id,
      id: 'reminder:${row['id']}',
      chat: 'reminders',
      relation: 'self',
      at: due,
      localDate: day,
      text: [
        '$day ${_clock(due)} $title',
        if (note.isNotEmpty) note,
        if (done) _t('已完成', 'completed'),
      ].join('\n'),
      card: {
        'kind': done ? 'progress' : 'deadline',
        'category': _t('提醒', 'Reminder'),
        'title': _short(title, 96),
        'status_label': done ? _t('已完成', 'Done') : '',
        'fact': '$day ${_clock(due)}',
        'why_now': _t('来自你的提醒事项。', 'From your reminders.'),
        'date': day,
        'role': 'deadline',
      },
    );
  }

  /// A failed native call reads as nothing, as without access.
  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      await _read(from, to, strict: false) ?? const [];

  /// A failed native call throws, so the `sources` log does not take the
  /// calendar for emptied; the last good read is kept.
  @override
  Future<List<Map<String, dynamic>>> readStrict(
    DateTime from,
    DateTime to,
  ) async =>
      await _read(from, to, strict: true) ??
      (throw StateError('calendar_read_failed'));

  Future<List<Map<String, dynamic>>?> _read(
    DateTime from,
    DateTime to, {
    required bool strict,
  }) async {
    final events = await _rows('calendar', {
      'start': _wholeSecond(from),
      'end': _wholeSecond(to),
      'limit': 200,
      // Public holidays and solar terms (元旦, 小寒) say nothing about the
      // user; the chat's calendar tool still sees them.
      'skip_holidays': true,
    });
    final reminders = await _rows('reminders', {'limit': 200});
    // A strict read that one kind did not answer still counts for the other:
    // only the silent kind's records are not taken for deleted.
    if (strict && events == null && reminders == null) return null;
    final seen = <String>{};
    final previous = _signature;
    final eventIds = '$localEvidencePrefix$id:event:';
    final reminderIds = '$localEvidencePrefix$id:reminder:';
    _latest = _within(
      [
        for (final row in events ?? const <Map>[]) ?_event(row),
        for (final row in reminders ?? const <Map>[]) ?_reminder(row),
        // A kind that did not answer keeps what its last read found.
        for (final row in _latest)
          if ((events == null &&
                  (row['evidence_id'] as String).startsWith(eventIds)) ||
              (reminders == null &&
                  (row['evidence_id'] as String).startsWith(reminderIds)))
            row,
      ].where((row) => seen.add(row['evidence_id'] as String)),
      from,
      to,
    );
    // More events or reminders than one read takes, or a kind that did not
    // answer: the rows may lack some of that kind only; the other kind's
    // read is whole.
    final eventsCut = events == null || partialRead[events] != null;
    final remindersCut = reminders == null || partialRead[reminders] != null;
    if (eventsCut || remindersCut) {
      partialRead[_latest] = (evidenceId) =>
          (eventsCut && evidenceId.startsWith(eventIds)) ||
          (remindersCut && evidenceId.startsWith(reminderIds));
    }
    // A kind that did not answer is no change.
    if (events == null || reminders == null) return _latest;
    _signature = [
      for (final row in _latest) '${row['evidence_id']}\n${row['text']}',
    ].join('\n\n');
    // The calendar has no change feed: a read that differs from the last one
    // is the change (the first read after launch is not).
    if (previous != null && previous != _signature) {
      EvidenceHub.changes.changed();
    }
    return _latest;
  }

  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) =>
      _matching(_latest, ids);
}

/// The diary NearSide wrote on this phone: one record per day. It is NearSide's own
/// text about the user, so it is background and never the user's own words.
class DiaryEvidenceSource implements EvidenceSource {
  DiaryEvidenceSource(this.entries);
  final List<DiaryEntry> Function() entries;

  @override
  String get id => 'diary';
  @override
  String name(String language) => language == 'zh' ? '日记' : 'Diary';
  @override
  bool get ready => true;
  @override
  Duration? get retention => null;

  List<Map<String, dynamic>> _all() => [
    for (final entry in entries())
      if (DateTime.tryParse('${entry.day}T12:00:00') case final noon?)
        localEvidenceRecord(
          source: id,
          id: entry.day,
          chat: 'diary',
          relation: 'app',
          at: noon,
          localDate: entry.day,
          text: entry.text,
        ),
  ];

  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      _within(_all(), from, to);
  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) =>
      _matching(_all(), ids);
}

/// The todos, goals and ideas kept in NearSide. Open ones are standing: they are
/// read whatever their age.
class ItemsEvidenceSource implements EvidenceSource {
  ItemsEvidenceSource(
    this.life, {
    this.language = 'en',
    this.getLanguage,
    this.cards = false,
  });

  /// Whether todos carry a host-written timeline card. Off where the
  /// timeline already lists the todos themselves, so nothing shows twice.
  final bool cards;

  /// The life snapshot, or null while it cannot be read.
  final Map<String, dynamic>? Function() life;
  final String language;
  final String Function()? getLanguage;

  String get _language => getLanguage?.call() ?? language;
  String _t(String zh, String en) => _language == 'zh' ? zh : en;

  @override
  String get id => 'items';
  @override
  String name(String language) => language == 'zh' ? '事项' : 'Items';
  @override
  bool get ready => life() != null;
  @override
  Duration? get retention => null;

  static const _closed = {'done', 'cancelled', 'archived'};

  List<Map<String, dynamic>> _all({DateTime? from, DateTime? to}) {
    final snapshot = life();
    if (snapshot == null) return const [];
    final rows = <Map<String, dynamic>>[];
    for (final (kind, key) in const [
      ('todo', 'todos'),
      ('goal', 'goals'),
      ('idea', 'ideas'),
    ]) {
      for (final row in snapshot[key] as List? ?? const []) {
        if (row is! Map || row['id'] is! String) continue;
        final time = DateTime.tryParse(
          '${row['updated_at'] ?? row['created_at']}',
        );
        final title = '${row['title'] ?? ''}'.trim();
        if (time == null || title.isEmpty) continue;
        final status = row['status'];
        final closed = _closed.contains(status);
        if (closed &&
            from != null &&
            to != null &&
            (time.isBefore(from) || !time.isBefore(to))) {
          continue;
        }
        final due = row['due'] is String ? row['due'] as String : null;
        final note = row['note'] is String
            ? (row['note'] as String).trim()
            : '';
        final done = status == 'done';
        rows.add(
          localEvidenceRecord(
            source: id,
            id: '$kind:${row['id']}',
            chat: kind,
            relation: 'self',
            at: time,
            text: [
              title,
              if (note.isNotEmpty) note,
              if (status is String) 'status: $status',
              if (due != null) 'due: $due',
            ].join('\n'),
            card: !cards || kind != 'todo' || status == 'cancelled'
                ? null
                : {
                    'kind': done
                        ? 'progress'
                        : due != null
                        ? 'deadline'
                        : 'insight',
                    'category': _t('待办', 'To-do'),
                    'title': _short(title, 96),
                    'status_label': done
                        ? _t('已完成', 'Done')
                        : status == 'doing'
                        ? _t('进行中', 'In progress')
                        : status == 'waiting'
                        ? _t('等待中', 'Waiting')
                        : '',
                    'fact': _short(due == null ? title : '$title · $due', 160),
                    'why_now': _t('来自你的待办。', 'From your to-dos.'),
                    'date': ?due,
                    'role': 'deadline',
                  },
          ),
        );
      }
    }
    return rows..sort(
      (a, b) => (a['created_at'] as int).compareTo(b['created_at'] as int),
    );
  }

  @override
  Future<List<Map<String, dynamic>>> read(DateTime from, DateTime to) async =>
      _all(from: from, to: to);
  @override
  List<Map<String, dynamic>> byIds(Iterable<Object?> ids) =>
      _matching(_all(), ids);
}
