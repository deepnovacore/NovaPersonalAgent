import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/conversation_sync.dart';

void main() {
  test('a voiced bubble carries its report across devices', () {
    final synced = syncedMessage({
      'id': 'm1',
      'role': 'assistant',
      'content': '收盘小结好啦。',
      'time': '2026-12-13T08:00:00Z',
      'nova_report': 'r' * 7000,
    })!;
    expect((synced['report'] as String).length, 6000);
    expect(localMessage(synced)['nova_report'], 'r' * 6000);
    expect(
      localMessage({...synced}..remove('report')).containsKey('nova_report'),
      isFalse,
    );
    expect(
      validConversationOp({
        'session': 'chat:main',
        'type': 'message.append',
        'message': {...synced, 'report': 1},
      }),
      isFalse,
    );
  });
}
