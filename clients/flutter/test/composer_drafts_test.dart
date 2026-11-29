import 'dart:convert';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/composer_drafts.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'agent_core_test.dart' show MemoryPersistence;

void main() {
  test('each conversation keeps its own text', () {
    final input = TextEditingController(), kept = <String, String>{};
    final drafts = ComposerDrafts(input, 'main', kept: kept);
    input.text = 'half a message';
    drafts.show('task');
    expect(input.text, '');
    input.text = 'for the task';
    drafts.append('main', 'from the timeline');
    expect(input.text, 'for the task');
    drafts.show('main');
    expect(input.text, 'half a message\n\nfrom the timeline');
    drafts.append('main', 'from the timeline');
    expect(input.text, 'half a message\n\nfrom the timeline');
    drafts.keep();
    final reopened = ComposerDrafts(
      TextEditingController(),
      'main',
      kept: kept,
    );
    expect(reopened.input.text, 'half a message\n\nfrom the timeline');
    expect(reopened.text('task'), 'for the task');
  });

  test('sending removes only the text that was sent', () {
    final input = TextEditingController();
    final drafts = ComposerDrafts(input, 'main');
    input.text = 'sent';
    drafts.show('task');
    input.text = 'still typing';
    drafts.sent('main', 'sent');
    expect(drafts.text('main'), '');
    expect(input.text, 'still typing');
    drafts.sent('task', 'still');
    expect(input.text, 'still typing');
    expect(drafts.all, {'task': 'still typing'});
  });

  test('a phone draft survives a restart', () async {
    final disk = MemoryPersistence();
    final store = ConversationStore(disk);
    await store.open();
    final id = await store.ensureMain();
    await store.saveDraft(id, 'unfinished');
    await store.saveDraft('missing', 'ignored');
    final restored = ConversationStore(disk);
    await restored.open();
    expect(restored.conversation(id)['draft'], 'unfinished');
    await restored.saveDraft(id, '');
    expect(restored.conversation(id).containsKey('draft'), isFalse);
  });

  test('the local-model hint is recorded once and outlives a clear', () async {
    final disk = MemoryPersistence();
    final store = ConversationStore(disk);
    await store.open();
    final id = await store.ensureMain();
    await store.append(id, {'role': 'user', 'content': 'hi'});
    await store.append(id, {
      'role': 'assistant',
      'content': 'hello',
      'served_by': 'local',
    });
    // Writing alone does not record it: the panel does, while it shows.
    expect(store.localHintSeen, isFalse);
    await store.markLocalHintSeen();
    expect(store.localHintSeen, isTrue);
    await store.clearConversation(id);
    expect(store.localHintSeen, isTrue);

    // Validation and the backend migration on open keep it.
    final raw = jsonDecode((await disk.read())!) as Map<String, dynamic>;
    for (final row in raw['conversations'] as List) {
      if (row['id'] == id) row['backend'] = 'computer';
    }
    await disk.write(jsonEncode(raw));
    final restored = ConversationStore(disk);
    await restored.open();
    expect(restored.conversation(id)['backend'], 'local');
    expect(restored.localHintSeen, isTrue);
  });
}
