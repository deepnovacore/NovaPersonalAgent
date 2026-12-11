// 12-10 on the iPhone: every failed chat said only 「这次没做完，进度都留着。」
// The provider's answer and any exception text were dropped on the way.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/failure_detail.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/conversation/local_chat_panel.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';

import 'agent_core_test.dart' show MemoryPersistence;
import 'scheduled_agent_runner_test.dart' show FixtureSettings;

class _Failing extends ModelClient {
  _Failing(this.failure);
  final Object failure;
  @override
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    throw failure;
  }
}

const _arrearage =
    '{"code":"Arrearage","message":"Access denied, please make sure your account is in good standing.","request_id":"x"}';

Future<(AgentCoreHost, ConversationStore, String)> _failedTurn(
  Object failure,
) async {
  final store = ConversationStore(MemoryPersistence());
  await store.open();
  final id = await store.create();
  final host = AgentCoreHost(
    store: store,
    settings: FixtureSettings(),
    clientFactory: () => _Failing(failure),
  );
  await host.send(id, 'Hello');
  return (host, store, id);
}

Widget _panel(AgentCoreHost host, String id) => MaterialApp(
  home: Scaffold(
    body: LocalChatPanel(host: host, conversationId: id),
  ),
);

void main() {
  group('failureDetail', () {
    test('keeps the status, provider code, message and request id', () {
      expect(
        failureDetail(
          const ModelRequestFailure(
            'model_http_400',
            status: 400,
            body: _arrearage,
            requestId: 'req-1',
          ),
        ),
        'HTTP 400 · Arrearage · Access denied, please make sure your account '
        'is in good standing. · request req-1',
      );
      expect(
        failureDetail(
          const ModelRequestFailure(
            'insufficient_quota',
            status: 429,
            body:
                '{"error":{"code":"insufficient_quota","message":"You exceeded your current quota."}}',
          ),
        ),
        'HTTP 429 · You exceeded your current quota.',
      );
      expect(
        failureDetail(
          const ModelRequestFailure(
            'model_http_502',
            status: 502,
            body: '<html>Bad gateway</html>',
          ),
        ),
        'HTTP 502',
      );
    });

    test('a plain code says all; an exception keeps its text', () {
      expect(failureDetail(const AgentFailure('model_timeout')), isNull);
      expect(failureDetail(StateError('boom')), 'Bad state: boom');
      expect(failureDetail('x' * 1000)!.length, failureDetailLength);
    });

    test('quota and arrears read as quota, a busy moment does not', () {
      expect(isQuotaFailure('model_http_400', 'HTTP 400 · Arrearage'), true);
      expect(isQuotaFailure('insufficient_quota', null), true);
      expect(isQuotaFailure('model_http_402', null), true);
      expect(isQuotaFailure('model_http_429', 'HTTP 429 · Slow down'), false);
    });
  });

  test('an unexpected exception keeps its text in the error and the '
      'transcript', () async {
    final (host, store, id) = await _failedTurn(StateError('boom'));
    addTearDown(host.dispose);
    expect(host.error, 'local_chat_failed');
    expect(host.errorDetail, 'Bad state: boom');
    final last = (store.conversation(id)['messages'] as List).last as Map;
    expect(last['interrupted'], true);
    expect(last['error_detail'], 'Bad state: boom');
  });

  testWidgets('the transcript says the real reason once, with no bar above '
      'the input repeating it', (tester) async {
    final (host, _, id) = await _failedTurn(
      const ModelRequestFailure(
        'model_http_400',
        status: 400,
        body: _arrearage,
      ),
    );
    expect(host.errorInTranscript, true);
    await tester.pumpWidget(_panel(host, id));
    await tester.pump();
    expect(
      find.textContaining('模型服务的账户欠费或额度用完了'),
      findsOneWidget,
    );
    expect(find.textContaining('原因：HTTP 400 · Arrearage'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat.error.text')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });

  testWidgets('an unknown code shows its reason instead of the old '
      'catch-all', (tester) async {
    final (host, _, id) = await _failedTurn(StateError('boom'));
    await tester.pumpWidget(_panel(host, id));
    await tester.pump();
    expect(
      find.text('这次没做完，App 里出了意外。 原因：Bad state: boom'),
      findsOneWidget,
    );
    expect(find.textContaining('进度都留着。说「继续」'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });

  testWidgets('a code with no copy reads 这次没做完：<reason>', (tester) async {
    final (host, _, id) = await _failedTurn(
      const ModelRequestFailure(
        'invalid_request_error',
        status: 422,
        body: '{"error":{"message":"tools[3].function.parameters is invalid"}}',
      ),
    );
    await tester.pumpWidget(_panel(host, id));
    await tester.pump();
    expect(
      find.text(
        '这次没做完：HTTP 422 · tools[3].function.parameters is invalid',
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    host.dispose();
  });
}
