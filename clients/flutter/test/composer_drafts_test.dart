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
}
