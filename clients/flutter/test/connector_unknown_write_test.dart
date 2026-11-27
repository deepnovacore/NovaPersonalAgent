import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/connectors/account_connector.dart';
import 'package:nova_mobile/ui/connector_approval.dart';
import 'agent_core_test.dart' show MemoryPersistence;

class _Source implements ExternalToolSource {
  var writes = 0;
  var reads = 0;
  var failWrites = true;
  @override
  List<ToolDefinition> get definitions => const [
    ToolDefinition('github.read', 'read', false, {
      'type': 'object',
      'properties': {
        'target': {'type': 'string'},
      },
      'required': ['target'],
    }),
    ToolDefinition('github.comment', 'write', true, {
      'type': 'object',
      'properties': {
        'target': {'type': 'string'},
        'body': {'type': 'string'},
      },
      'required': ['target', 'body'],
    }, alwaysConfirm: true),
    ToolDefinition('notion.append', 'write', true, {
      'type': 'object',
      'properties': {
        'page': {'type': 'string'},
        'content': {'type': 'string'},
      },
      'required': ['page', 'content'],
    }, alwaysConfirm: true),
  ];
  @override
  Future<Map<String, dynamic>> execute(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    if (name == 'github.read') {
      reads++;
      throw const ConnectorFailure('unreachable');
    }
    writes++;
    if (failWrites) throw const ConnectorFailure('unreachable');
    return {'status': 'completed', 'text': 'ok'};
  }
}

void main() {
  late _Source source;
  late ToolJournal journal;
  late ToolRunner runner;
  final offers = <ApprovalOffer>[];

  setUp(() async {
    source = _Source();
    offers.clear();
    journal = ToolJournal(MemoryPersistence());
    await journal.open();
    runner = ToolRunner(
      registry: ToolRegistry(
        snapshot: () => {},
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        fetch: (_) async => {},
        automaticExecution: true,
        external: [source],
      ),
      journal: journal,
    );
  });

  Future<Map<String, dynamic>> comment(String turn, {bool allow = true}) =>
      runner.run(
        turnId: turn,
        callId: 'c',
        name: 'github_comment',
        arguments: {'target': 'a/b#1', 'body': 'hi'},
        approve: (offer) async {
          offers.add(offer);
          return allow;
        },
      );

  test(
    'a timed-out github write may be retried, with a warning on the card',
    () async {
      expect((await comment('t1'))['status'], 'outcome_unknown');
      expect(offers.single.priorUnknown, isFalse);
      expect(journal.hasUnresolved, isTrue);

      // Declined: the earlier attempt stays unresolved.
      expect((await comment('t2', allow: false))['status'], 'denied');
      expect(offers.last.priorUnknown, isTrue);
      expect(source.writes, 1);
      expect(journal.hasUnresolved, isTrue);

      // Confirmed: it runs, and the old unknown record stops blocking.
      source.failWrites = false;
      expect((await comment('t3'))['status'], 'completed');
      expect(offers.last.priorUnknown, isTrue);
      expect(source.writes, 2);
      expect(journal.hasUnresolved, isFalse);

      // Nothing is left to warn about on the next one.
      expect((await comment('t4'))['status'], 'completed');
      expect(offers.last.priorUnknown, isFalse);
    },
  );

  test('a notion write is retried the same way', () async {
    Future<Map<String, dynamic>> append(String turn) => runner.run(
      turnId: turn,
      callId: 'c',
      name: 'notion_append',
      arguments: {'page': 'p', 'content': 'x'},
      approve: (offer) async {
        offers.add(offer);
        return true;
      },
    );
    expect((await append('t1'))['status'], 'outcome_unknown');
    source.failWrites = false;
    expect((await append('t2'))['status'], 'completed');
    expect(offers.last.priorUnknown, isTrue);
  });

  test('a failed read is never recorded as an unknown outcome', () async {
    await expectLater(
      runner.run(
        turnId: 't',
        callId: 'c',
        name: 'github_read',
        arguments: {'target': 'a/b'},
        approve: (_) async => true,
      ),
      throwsA(isA<ConnectorFailure>()),
    );
    expect(journal.hasUnresolved, isFalse);
  });

  test('the warning reaches the card text', () {
    final card = connectorApproval(
      'github.comment',
      {'target': 'a/b#1', 'body': 'hi'},
      'en',
      priorUnknown: true,
    )!;
    expect(card.warning, contains('may already have gone through'));
  });
}
