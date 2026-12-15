import 'package:flutter/foundation.dart';

import '../ledger/replay.dart' show Json;
import 'op_log.dart';

// space-source-sync §3: the `derived` log. The Space's owner computer writes
// the Timeline and the profile it made from this phone's raw sources
// (runtime/src/ledger-v2/derived-log.ts); the phone only reads them. Cards
// carry the display text and the ids of what they cite, never a quote: a
// phone that holds the original shows it itself (D13).
//
// State and snapshot share the runtime's shape: per publisher the ops that
// stated its current results, `{publishers: {device: {cards: {id: op},
// timeline: op|null, profile: op|null}}}`.

bool _isText(Object? v, [int max = 128]) =>
    v is String && v.isNotEmpty && v.length <= max;
bool _isIds(Object? v) => v is List && v.every((id) => id is String);

/// Whether [op] has the shape of a `derived` op.
bool validDerivedOp(Json op) {
  if (!_isText(op['publisher'])) return false;
  switch (op['type']) {
    case 'derived.card.set':
      return _isText(op['card_id']) &&
          op['version'] is String &&
          op['card'] is Map &&
          _isIds(op['refs'] ?? const []) &&
          _isIds(op['feishu_refs'] ?? const []) &&
          (op['foreign_refs'] ?? 0) is int;
    case 'derived.card.delete':
      return _isText(op['card_id']);
    case 'derived.timeline.set':
      return op['generation'] is int &&
          op['local_date'] is String &&
          (op['opening'] == null || op['opening'] is String) &&
          _isIds(op['card_ids']);
    case 'derived.profile.set':
      return op['generation'] is int && op['profile'] is Map;
    case 'derived.profile.clear':
      return op['generation'] is int;
  }
  return false;
}

/// One computer's latest results, as the ops that stated them.
class DerivedPublisher {
  final cards = <String, Json>{};
  Json? timeline, profile;

  Json toJson() => {'cards': cards, 'timeline': timeline, 'profile': profile};

  /// Keeps only what [device] stated for itself.
  static DerivedPublisher fromJson(String device, Object? raw) {
    final out = DerivedPublisher();
    if (raw is! Map) return out;
    Json? own(Object? op, String type) {
      if (op is! Map) return null;
      final value = Map<String, dynamic>.from(op);
      return value['type'] == type &&
              value['publisher'] == device &&
              validDerivedOp(value)
          ? value
          : null;
    }

    if (raw['cards'] case final Map cards) {
      for (final MapEntry(:key, :value) in cards.entries) {
        final op = own(value, 'derived.card.set');
        if (op != null && op['card_id'] == key) out.cards[key as String] = op;
      }
    }
    out.timeline = own(raw['timeline'], 'derived.timeline.set');
    out.profile = own(raw['profile'], 'derived.profile.set');
    return out;
  }
}

/// What the owner computers published, kept for the pages to read.
class DerivedResults extends ChangeNotifier {
  final _publishers = <String, DerivedPublisher>{};

  /// Counts changes, so a reader can keep what it derived until it moves.
  int get revision => _revision;
  int _revision = 0;

  @override
  void notifyListeners() {
    _revision++;
    super.notifyListeners();
  }

  /// The publisher's Timeline: `{generation, local_date, opening?, at?,
  /// cards: [{card_id, card, refs, feishu_refs, foreign_refs}]}` in its
  /// order; null before it wrote one.
  Json? timelineOf(String publisher) {
    final p = _publishers[publisher];
    final timeline = p?.timeline;
    if (p == null || timeline == null) return null;
    return {
      for (final key in ['generation', 'local_date', 'opening', 'at'])
        if (timeline[key] != null) key: timeline[key],
      'cards': [
        for (final id in timeline['card_ids'] as List)
          if (p.cards[id] case final op?)
            {
              'card_id': id,
              'card': op['card'],
              'refs': op['refs'] ?? const [],
              'feishu_refs': op['feishu_refs'] ?? const [],
              'foreign_refs': op['foreign_refs'] ?? 0,
            },
      ],
    };
  }

  /// The publisher's profile: `{generation, profile, at?}`; null before it
  /// wrote one.
  Json? profileOf(String publisher) {
    final profile = _publishers[publisher]?.profile;
    if (profile == null) return null;
    return {
      for (final key in ['generation', 'profile', 'at'])
        if (profile[key] != null) key: profile[key],
    };
  }

  /// When the publisher last wrote its Timeline or profile, as this device
  /// read it from the hub; null when only a snapshot said so.
  DateTime? updatedAt(String publisher) {
    final p = _publishers[publisher];
    DateTime? at(Json? op) =>
        op?['at'] is String ? DateTime.tryParse(op!['at'] as String) : null;
    final times = [?at(p?.timeline), ?at(p?.profile)]..sort();
    return times.lastOrNull;
  }

  Json toJson() => {
    'publishers': {
      for (final e in _publishers.entries) e.key: e.value.toJson(),
    },
  };

  void load(Json? state) {
    _publishers.clear();
    if (state?['publishers'] case final Map publishers) {
      for (final MapEntry(:key, :value) in publishers.entries) {
        if (key is String) {
          _publishers[key] = DerivedPublisher.fromJson(key, value);
        }
      }
    }
    notifyListeners();
  }

  void clear() => load(null);

  /// Publishers that are no longer members of the Space: their results go
  /// with them. Whether any went.
  bool forget(Iterable<String> members) {
    final keep = members.toSet();
    final before = _publishers.length;
    _publishers.removeWhere((device, _) => !keep.contains(device));
    if (_publishers.length == before) return false;
    notifyListeners();
    return true;
  }

  /// Applies confirmed ops in hub order.
  void apply(List<LoggedOp> ops) {
    var changed = false;
    for (final (:op, :from, own: _) in ops) {
      // A computer speaks only for itself.
      if (op['publisher'] != from) continue;
      final p = _publishers.putIfAbsent(from, DerivedPublisher.new);
      // `at` stays: it is when the owner last updated, for the notice.
      final value = {...op}..remove('n');
      switch (op['type']) {
        case 'derived.card.set':
          p.cards[op['card_id'] as String] = value;
        case 'derived.card.delete':
          p.cards.remove(op['card_id']);
        case 'derived.timeline.set':
          p.timeline = value;
        case 'derived.profile.set':
          p.profile = value;
        // The computer's profile is empty now: the copy shown here goes too.
        case 'derived.profile.clear':
          p.profile = null;
      }
      changed = true;
    }
    if (changed) notifyListeners();
  }
}

/// The `derived` log on a phone: read only, so it writes no snapshot either
/// (only the publishers compact their log).
class DerivedResultsModel implements LogModel, WritesNoSnapshot {
  DerivedResultsModel(this.results, {Json? state}) {
    results.load(state);
  }

  final DerivedResults results;

  @override
  Json get state => results.toJson();

  /// The phone writes nothing here.
  @override
  Future<List<Json>> changes() async => const [];

  @override
  Future<void> apply(List<LoggedOp> ops) async => results.apply(ops);

  @override
  Json snapshot() => results.toJson();

  @override
  Future<void> restore(Json snapshot) async => results.load(snapshot);

  @override
  bool erases(Json op) =>
      op['type'] == 'derived.card.delete' ||
      op['type'] == 'derived.profile.clear';

  @override
  bool valid(Json op) => validDerivedOp(op);
}
