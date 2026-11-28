import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/conversation/message_files.dart';
import 'package:nova_mobile/conversation/share_inbox.dart';

void main() {
  test('a sent message shows the words, not the markers', () {
    final parts = splitUserMessage(
      '解读下\n\n${localAttachmentHeader}/workspace/inbox/abc/报销说明.pdf\n'
      '/workspace/inbox/def/note.txt',
    );
    expect(parts.text, '解读下');
    expect(parts.files, [
      '/workspace/inbox/abc/报销说明.pdf',
      '/workspace/inbox/def/note.txt',
    ]);
    expect(parts.quote, isEmpty);
  });

  test('text shared from another app becomes a quote', () {
    const item = SharedItem(id: 'x', text: '会议纪要：周五交报销');
    final parts = splitUserMessage(item.message('zh'));
    expect(parts.text, '帮我看看这个，能办的直接办。');
    expect(parts.quote, '会议纪要：周五交报销');
    expect(splitUserMessage('普通的一句话').text, '普通的一句话');
  });

  test('a pasted header followed by prose stays in the bubble', () {
    final pasted = '看看这段日志：\n${localAttachmentHeader}hello world';
    final parts = splitUserMessage(pasted);
    expect(parts.text, pasted);
    expect(parts.files, isEmpty);
  });

  testWidgets('a file card opens its file', (tester) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageFiles(
            paths: const ['/workspace/inbox/abc/报销说明.pdf'],
            onOpen: opened.add,
            language: 'zh',
          ),
        ),
      ),
    );
    expect(find.text('报销说明.pdf'), findsOneWidget);
    expect(find.text('PDF · 点开查看'), findsOneWidget);
    await tester.tap(find.text('报销说明.pdf'));
    expect(opened, ['/workspace/inbox/abc/报销说明.pdf']);
    // VoiceOver opens it too.
    final semantics = tester.ensureSemantics();
    tester.semantics.tap(find.semantics.byLabel('打开 报销说明.pdf'));
    expect(opened, hasLength(2));
    semantics.dispose();
  });
}
