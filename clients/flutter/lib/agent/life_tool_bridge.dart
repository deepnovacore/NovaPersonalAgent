import 'package:flutter/services.dart';
import '../personal/local_life.dart';
import '../personal/life_reducer.dart';

/// Native host owns task authority; LocalLife remains the sole Life writer.
class LifeToolBridge {
  LifeToolBridge(this.repository);
  final LocalLife repository;
  static const channel = MethodChannel('nova/local_life/v1');
  void attach() => channel.setMethodCallHandler((call) async {
    try {
      return await handle(
        call.method,
        Map<String, dynamic>.from(call.arguments as Map? ?? {}),
      );
    } on StateError catch (error) {
      throw PlatformException(
        code: 'life_conflict_or_invalid',
        message: error.message.toString(),
      );
    }
  });
  void detach() => channel.setMethodCallHandler(null);
  static String _short(String note) => note.runes.length <= 120
      ? note
      : '${String.fromCharCodes(note.runes.take(120))}…';
  Future<Map<String, dynamic>> handle(
    String method,
    Map<String, dynamic> args,
  ) async {
    if (!repository.ready) throw StateError('life_not_ready');
    if (method == 'snapshot') {
      final life = repository.life;
      return {
        'todos': (life['todos'] as List).take(100).toList(),
        // Newest first and short, so ideas cannot crowd out the request.
        'ideas': [
          for (final row
              in (life['ideas'] as List).reversed
                  .where((r) => r['status'] != 'archived')
                  .take(50))
            {
              for (final key in ['id', 'title', 'status', 'version', 'goal_id'])
                key: row[key],
              'note': _short('${row['note'] ?? ''}'),
            },
        ],
        'goals': life['goals'],
        'todo_limit': 100,
        'idea_limit': 50,
      };
    }
    if (!['validate', 'mutate'].contains(method)) {
      throw StateError('unsupported_life_tool');
    }
    final input = Map<String, dynamic>.from(args['input'] as Map);
    if (!['todo', 'idea', 'goal'].contains(input['kind']) ||
        !['create', 'update'].contains(input['op'])) {
      throw StateError('unsupported_life_tool');
    }
    if (method == 'validate') {
      reduceLife(repository.life, input, 'validation');
      return {'valid': true};
    }
    final operation = args['operation_id'];
    if (operation is! String || operation.isEmpty || operation.length > 100) {
      throw StateError('operation_id_required');
    }
    return repository.mutate(input, operationId: operation);
  }
}
