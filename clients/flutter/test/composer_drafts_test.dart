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
    final reply = ConversationStore.localHintReply(store.conversation(id));
    expect(reply?['content'], 'hello');
    await store.markLocalHintShown(id);
    await store.markLocalHintShown('missing');
    expect(ConversationStore.localHintReply(store.conversation(id)), isNull);
    await store.clearConversation(id);
    expect(store.conversation(id)['local_hint_shown'], isTrue);

    // Validation and the backend migration on open keep it.
    final raw = jsonDecode((await disk.read())!) as Map<String, dynamic>;
    for (final row in raw['conversations'] as List) {
      if (row['id'] == id) row['backend'] = 'computer';
    }
    await disk.write(jsonEncode(raw));
    final restored = ConversationStore(disk);
    await restored.open();
    expect(restored.conversation(id)['backend'], 'local');
    expect(restored.conversation(id)['local_hint_shown'], isTrue);
    await restored.append(id, {
      'role': 'assistant',
      'content': 'again',
      'served_by': 'local',
    });
    expect(ConversationStore.localHintReply(restored.conversation(id)), isNull);
  });

  test('a cloud reply or another conversation leaves the hint alone', () async {
    final store = ConversationStore(MemoryPersistence());
    await store.open();
    final local = await store.create();
    final cloud = await store.create();
    await store.append(cloud, {'role': 'assistant', 'content': 'cloud'});
    await store.append(cloud, {'role': 'user', 'content': 'more'});
    expect(store.conversation(cloud)['local_hint_shown'], isNull);
    await store.append(local, {
      'role': 'assistant',
      'content': 'local',
      'served_by': 'local',
    });
    await store.append(cloud, {'role': 'user', 'content': 'still cloud'});
    expect(store.conversation(local)['local_hint_shown'], isNull);
    expect(
      ConversationStore.localHintReply(store.conversation(local)),
      isNotNull,
    );
  });
}
