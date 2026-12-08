import 'primitives.dart';

// §5.5: a line-by-line mirror of reduceLife in
// clients/flutter/lib/personal/life_reducer.dart, with the §5.5 deltas marked.
// Mirrors runtime/src/ledger-v2/life.ts. Any rejection throws [Rejected];
// replay turns that into `dropped += 1`.

class Rejected implements Exception {
  Rejected(this.reason);
  final String reason;
  @override
  String toString() => 'Rejected($reason)';
}

Never fail(String reason) => throw Rejected(reason);

/// §2: the largest magnitude a ledger number may have.
const maxSafe = 9007199254740991;

bool isSafeInt(Object? value) =>
    value is int && value >= -maxSafe && value <= maxSafe;

class LifeContext {
  const LifeContext({
    required this.request,
    required this.at,
    required this.byUser,
  });

  /// The life.apply request; new rows take lifeId(request).
  final String request;

  /// The op's `at`; replaces the Dart clock (§5.5 delta).
  final String at;

  /// `by == 'user'` skips expected_version for update, profile and convert (§5.5 delta).
  final bool byUser;
}

const _allowed = <String, List<String>>{
  'create': [
    'op',
    'kind',
    'title',
    'note',
    'importance',
    'goal_id',
    'due',
    'remind_at',
    'success_criteria',
  ],
  'update': [
    'op',
    'kind',
    'id',
    'expected_version',
    'title',
    'note',
    'importance',
    'status',
    'goal_id',
    'due',
    'remind_at',
    'success_criteria',
  ],
  'convert': ['op', 'id', 'target', 'expected_version'],
  'undo_create': ['op', 'kind', 'id', 'expected_version'],
  'profile': ['op', 'about', 'expected_version'],
};

/// Dart `==` on decoded JSON: primitives by value, maps and lists never equal.
bool _dartEq(Object? a, Object? b) => a is! Map && a is! List && a == b;

bool _isObject(Object? value) => value is Map<String, dynamic>;

Object? _clone(Object? value) {
  if (value is Map) {
    return <String, dynamic>{
      for (final e in value.entries) e.key as String: _clone(e.value),
    };
  }
  if (value is List) return <dynamic>[for (final item in value) _clone(item)];
  return value;
}

List<dynamic> _collection(Map<String, dynamic> state, Object? kind) {
  if (kind == 'todo') return state['todos'] as List<dynamic>;
  if (kind == 'idea') return state['ideas'] as List<dynamic>;
  if (kind == 'goal') return state['goals'] as List<dynamic>;
  fail('invalid_kind');
}

Map<String, dynamic>? _lifeRow(Map<String, dynamic> state, String id) {
  if (id == 'profile') return state['profile'] as Map<String, dynamic>;
  for (final key in ['todos', 'ideas', 'goals']) {
    for (final row in state[key] as List<dynamic>) {
      if (_dartEq((row as Map<String, dynamic>)['id'], id)) return row;
    }
  }
  return null;
}

int _nextVersion(Map<String, dynamic> row) {
  final version = row['version'];
  if (version is! int || !isSafeInt(version + 1)) fail('invalid_version');
  return version + 1;
}

/// Mutates [state] (already a private copy, shaped {todos, ideas, goals,
/// profile}) and returns the result object.
Map<String, dynamic> reduceLife(
  Map<String, dynamic> state,
  Map<String, dynamic> input,
  LifeContext context,
) {
  final p = Map<String, dynamic>.from(input);
  final op = p['op'];
  final allowed = op is String && _allowed.containsKey(op)
      ? _allowed[op]!
      : fail('unsupported_local_operation');
  if (p.keys.any((key) => !allowed.contains(key))) fail('invalid_field');

  void text(String key, int max, {bool required = false, bool trim = false}) {
    if (!p.containsKey(key) && !required) return;
    final raw = p[key];
    if (raw is! String) fail('invalid_$key');
    // Legacy uses String.trim; §2 whitespace wins here (they differ at U+0085).
    final value = trim ? trimWhitespace(raw) : raw;
    // Length counts UTF-16 code units, as the legacy reducer does.
    if (value.length > max || (required && value.isEmpty)) fail('invalid_$key');
    p[key] = value;
  }

  text(
    'title',
    200,
    required: op == 'create' || p.containsKey('title'),
    trim: true,
  );
  text('note', 4000);
  text('success_criteria', 2000);
  text('about', 5000);
  if (p.containsKey('importance') &&
      p['importance'] != 'normal' &&
      p['importance'] != 'high') {
    fail('invalid_importance');
  }
  if (p['due'] != null && !isDay(p['due'])) fail('invalid_due');
  if (p['remind_at'] != null && !isMoment(p['remind_at'])) {
    fail('invalid_remind_at');
  }

  final kind = p['kind'];
  if (kind != null && kind is! String) fail('invalid_kind');
  if (kind != null) {
    _collection(state, kind);
    if (kind != 'todo' && p['due'] != null) fail('due_only_for_todo');
    if (kind != 'todo' && p.containsKey('remind_at')) {
      fail('remind_only_for_todo');
    }
    final criteria = p['success_criteria'];
    if (kind != 'goal' && criteria != null && criteria != '') {
      fail('criteria_only_for_goal');
    }
    if (kind == 'goal' && p['goal_id'] != null) fail('goal_cannot_parent');
    final goalId = p['goal_id'];
    if (goalId != null) {
      Object? previous;
      if (op == 'update') {
        final id = p['id'];
        if (id is! String) fail('invalid_id');
        previous = _lifeRow(state, id)?['goal_id'];
      }
      final found = (state['goals'] as List<dynamic>).any((goal) {
        final g = goal as Map<String, dynamic>;
        return _dartEq(g['id'], goalId) &&
            (!_dartEq(g['status'], 'archived') || _dartEq(previous, goalId));
      });
      if (!found) fail('goal_not_found');
    }
  }

  Map<String, dynamic> base(Object? title, Object? note) {
    if (title is! String || note is! String) fail('invalid_row');
    final row = <String, dynamic>{
      'id': lifeId(context.request),
      'version': 1,
      'title': title,
      'note': note,
      'created_at': context.at,
      'updated_at': context.at,
    };
    final importance = p['importance'];
    if (importance != null) row['importance'] = importance;
    return row;
  }

  Map<String, dynamic> result;
  // A conversion that made a new row, which only this operation may undo.
  var created = false;
  if (op == 'profile') {
    if (p['about'] is! String) fail('invalid_about');
    final profile = state['profile'] as Map<String, dynamic>;
    // §5.5 delta: users skip expected_version; the new version is current + 1.
    if (!context.byUser &&
        !_dartEq(profile['version'], p['expected_version'])) {
      fail('version_conflict');
    }
    state['profile'] = <String, dynamic>{
      'about': p['about'],
      'version': _nextVersion(profile),
    };
    result = {
      'id': 'profile',
      'version': (state['profile'] as Map<String, dynamic>)['version'],
    };
  } else if (op == 'create') {
    final row = base(p['title'], p['note'] ?? '');
    if (kind == 'todo') {
      row.addAll({
        'status': 'open',
        'due': p['due'],
        'goal_id': p['goal_id'],
        'idea_id': null,
        if (p['remind_at'] != null) 'remind_at': p['remind_at'],
      });
    } else if (kind == 'idea') {
      row.addAll({'status': 'active', 'goal_id': p['goal_id']});
    } else {
      row.addAll({
        'status': 'active',
        'success_criteria': p['success_criteria'] ?? '',
        'idea_id': null,
      });
    }
    _collection(state, kind).add(row);
    result = row;
  } else if (op == 'convert') {
    final target = p['target'];
    if (target != 'todo' && target != 'goal') fail('invalid_target');
    final id = p['id'];
    final idea =
        (state['ideas'] as List<dynamic>)
            .cast<Map<String, dynamic>>()
            .where((row) => _dartEq(row['id'], id))
            .firstOrNull ??
        fail('idea_not_found');
    final rows = _collection(state, target);
    final existing = rows.cast<Map<String, dynamic>>().where((row) {
      if (_dartEq(row['idea_id'], id)) return true;
      final ideaSource = idea['news_source'];
      if (ideaSource == null) return false;
      // Legacy indexes `news_source` as a map; anything else throws there.
      final rowSource = row['news_source'];
      if (rowSource != null && !_isObject(rowSource)) {
        fail('invalid_news_source');
      }
      if (!_isObject(ideaSource)) fail('invalid_news_source');
      return _dartEq(
        rowSource == null
            ? null
            : (rowSource as Map<String, dynamic>)['article_id'],
        (ideaSource as Map<String, dynamic>)['article_id'],
      );
    }).firstOrNull;
    if (existing != null) {
      result = existing;
    } else {
      // §5.5 delta: users skip expected_version.
      if (!context.byUser && !_dartEq(idea['version'], p['expected_version'])) {
        fail('version_conflict');
      }
      if (_dartEq(idea['status'], 'archived')) fail('idea_archived');
      final row = base(idea['title'], idea['note']);
      for (final key in ['provenance_refs', 'sources', 'news_source']) {
        final value = idea[key];
        if (value != null) row[key] = _clone(value);
      }
      if (target == 'todo') {
        row.addAll({
          'status': 'open',
          'due': null,
          'goal_id': idea['goal_id'],
          'idea_id': idea['id'],
        });
      } else {
        row.addAll({
          'status': 'active',
          'success_criteria': '',
          'idea_id': idea['id'],
        });
      }
      rows.add(row);
      result = row;
      created = true;
    }
  } else {
    if (op == 'undo_create' &&
        kind != 'todo' &&
        kind != 'goal' &&
        kind != null) {
      fail('invalid_kind');
    }
    if (op != 'undo_create' && kind == null) fail('invalid_kind');
    final rows = _collection(state, kind ?? 'todo');
    final index = rows.indexWhere(
      (row) => _dartEq((row as Map<String, dynamic>)['id'], p['id']),
    );
    if (index < 0) fail('item_not_found');
    final row = rows[index] as Map<String, dynamic>;
    if (op == 'undo_create') {
      // §5.5 delta: the row must be at version 1 now; the request's version is ignored.
      if (!_dartEq(row['version'], 1)) fail('version_conflict');
      if (kind == 'goal' &&
          [
            ...state['todos'] as List<dynamic>,
            ...state['ideas'] as List<dynamic>,
          ].any(
            (other) =>
                _dartEq((other as Map<String, dynamic>)['goal_id'], row['id']),
          )) {
        fail('goal_has_links');
      }
      rows.removeAt(index);
      result = row;
    } else {
      // §5.5 delta: users skip expected_version; the new version is current + 1.
      if (!context.byUser && !_dartEq(row['version'], p['expected_version'])) {
        fail('version_conflict');
      }
      final states = kind == 'todo'
          ? ['open', 'doing', 'waiting', 'done', 'cancelled']
          : kind == 'idea'
          ? ['active', 'archived']
          : ['active', 'paused', 'completed', 'archived'];
      if (p.containsKey('status') &&
          !states.any((status) => _dartEq(p['status'], status))) {
        fail('invalid_status');
      }
      if ((kind != 'todo' &&
              (p.containsKey('due') || p.containsKey('remind_at'))) ||
          (kind != 'goal' && p.containsKey('success_criteria')) ||
          (kind == 'goal' && p.containsKey('goal_id'))) {
        fail('invalid_field');
      }
      // Rows are shared with the previous state (the replayer copies only
      // the lists), so an update replaces the row instead of mutating it.
      final next = Map<String, dynamic>.of(row);
      for (final key in p.keys) {
        if (!['op', 'kind', 'id', 'expected_version'].contains(key)) {
          next[key] = p[key];
        }
      }
      next['version'] = _nextVersion(next);
      next['updated_at'] = context.at;
      rows[index] = next;
      result = next;
    }
  }
  if ((state['todos'] as List<dynamic>).length > 1000 ||
      (state['ideas'] as List<dynamic>).length > 1000 ||
      (state['goals'] as List<dynamic>).length > 200) {
    fail('store_capacity');
  }
  return {
    'id': result['id'],
    'version': result['version'],
    if (created) 'created': true,
  };
}
