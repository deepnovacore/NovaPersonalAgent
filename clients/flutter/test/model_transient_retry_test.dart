import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';

/// A provider that answers [statuses] in turn, then streams one reply.
Future<(HttpServer, List<int>)> _provider(List<int> statuses) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seen = <int>[];
  server.listen((r) async {
    await r.drain<void>();
    final status = seen.length < statuses.length ? statuses[seen.length] : 200;
    seen.add(status);
    if (status != 200) {
      r.response.statusCode = status;
      r.response.write('{"error":{"message":"Server overloaded"}}');
      await r.response.close();
      return;
    }
    r.response.headers.contentType = ContentType('text', 'event-stream');
    r.response.write('data: {"choices":[{"delta":{"content":"ok"}}]}\n\n');
    r.response.write('data: [DONE]\n\n');
    await r.response.close();
  });
  return (server, seen);
}

ModelConfiguration _at(HttpServer server) => ModelConfiguration(
  endpoint: 'http://127.0.0.1:${server.port}',
  model: 'm',
  key: 'test',
);

void main() {
  final quick = List.filled(2, Duration.zero);

  test('a passing overload is retried before anything streams', () async {
    final (server, seen) = await _provider([503, 502]);
    addTearDown(() => server.close(force: true));
    final chunks = await ModelClient(
      retryDelays: quick,
    ).stream(_at(server), []).toList();
    expect(chunks.map((c) => c['content']).join(), 'ok');
    expect(seen, [503, 502, 200]);
  });

  test('a lasting overload still fails with its status', () async {
    final (server, seen) = await _provider([503, 503, 503, 503]);
    addTearDown(() => server.close(force: true));
    await expectLater(
      ModelClient(retryDelays: quick).stream(_at(server), []).toList(),
      throwsA(
        isA<ModelRequestFailure>()
            .having((f) => f.code, 'code', 'model_http_503')
            .having((f) => f.status, 'status', 503),
      ),
    );
    expect(seen, hasLength(3));
  });

  test('refusals and plain server errors are not retried', () async {
    for (final status in [400, 401, 429, 500]) {
      final (server, seen) = await _provider([status, status, status]);
      addTearDown(() => server.close(force: true));
      await expectLater(
        ModelClient(retryDelays: quick).stream(_at(server), []).toList(),
        throwsA(isA<ModelRequestFailure>()),
      );
      expect(seen, [status]);
    }
  });
}
