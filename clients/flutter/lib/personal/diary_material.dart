import '../conversation/local_conversation_store.dart';
import '../memory/local_memory_store.dart';
import 'local_diary.dart';

/// What the on-device diary may read: what the user said on this phone, what
/// NearSide was asked to remember and the personal items kept here. Replies, tool
/// results and connected sources are never part of it.
DiaryMaterial diaryMaterial({
  required ConversationStore conversations,
  required Map<String, dynamic> life,
  required LocalMemoryStore? memory,
}) => DiaryMaterial(
  ids: {
    for (final key in conversations.messageKeys) 'message:$key',
    for (final entry in memory?.active ?? const <LocalMemoryEntry>[])
      if (entry.origin != LocalMemoryEntry.observedOrigin) 'memory:${entry.id}',
    for (final (kind, row) in _items(life)) '$kind:${row['id']}',
  },
  sources: () => [
    for (final conversation in conversations.conversations)
      // A delegated context repeats what the user already said elsewhere.
      if (conversation['delegate_origin'] is! String)
        for (final message in conversation['messages'] as List)
          if (message['role'] == 'user' &&
              message['voice_transcript_final'] != false &&
              message['voice_input_origin_verified'] != false)
            if (DateTime.tryParse('${message['time']}') case final time?)
              DiarySource(
                id: 'message:${conversation['id']}:${message['time']}',
                kind: 'user_message',
                text: (message['content'] as String)
                    .split(localAttachmentHeader)
                    .first
                    .trim(),
                time: time,
              ),
    for (final entry in memory?.active ?? const <LocalMemoryEntry>[])
      // An observed memory restates a message the diary already reads, and
      // it can be retired at any time: a diary entry must never depend on it.
      if (entry.origin != LocalMemoryEntry.observedOrigin)
        DiarySource(
          id: 'memory:${entry.id}',
          kind: 'remembered_${entry.kind}',
          text: entry.text,
          time: entry.createdAt,
        ),
    for (final (kind, row) in _items(life))
      if (DateTime.tryParse('${row['updated_at'] ?? row['created_at']}')
          case final time?)
        DiarySource(
          id: '$kind:${row['id']}',
          kind: kind,
          text: [
            row['title'],
            row['note'],
            if (row['status'] != null) 'status: ${row['status']}',
          ].whereType<String>().where((part) => part.isNotEmpty).join('\n'),
          time: time,
        ),
  ],
);

Iterable<(String, Map)> _items(Map<String, dynamic> life) sync* {
  for (final (kind, key) in const [
    ('todo', 'todos'),
    ('goal', 'goals'),
    ('idea', 'ideas'),
  ]) {
    for (final row in life[key] as List? ?? const []) {
      if (row is Map && row['id'] is String) yield (kind, row);
    }
  }
}
