import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/memory/memory_tool_history.dart';

void main() {
  test('a redacted profile read keeps its completed status', () {
    final messages = [
      {
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {
            'id': 'c1',
            'function': {'name': 'profile_read', 'arguments': '{}'},
          },
        ],
      },
      {
        'role': 'tool',
        'tool_call_id': 'c1',
        'tool_name': 'profile_read',
        'content': jsonEncode({
          'status': 'completed',
          'data': {'about': 'private details'},
        }),
      },
    ];
    redactMemoryToolHistory(messages);
    final receipt = jsonDecode(messages[1]['content'] as String) as Map;
    expect(receipt['status'], 'completed');
    expect(receipt['state'], 'completed');
    expect(jsonEncode(receipt), isNot(contains('private details')));
  });

  test('a failed live-only call keeps its failed status', () {
    final messages = [
      {
        'role': 'tool',
        'tool_call_id': 'c2',
        'tool_name': 'memory_recall',
        'content': jsonEncode({'status': 'failed', 'error': 'x'}),
      },
    ];
    redactMemoryToolHistory(messages);
    final receipt = jsonDecode(messages[0]['content'] as String) as Map;
    expect(receipt['status'], 'failed');
  });
}
