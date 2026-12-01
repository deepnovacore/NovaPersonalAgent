import 'dart:convert';

/// One step of a profile/timeline run, for a progress line.
///
/// Everything here is safe to show: fixed stage names, counts, the display
/// name of a source, a local date, and labels or titles of entries that have
/// already passed validation. It never carries model output that did not
/// pass, nor the text of a message.
class ProfileStageEvent {
  const ProfileStageEvent(
    this.stage, {
    this.done,
    this.total,
    this.source,
    this.count,
    this.date,
    this.labels = const [],
  });

  /// `reading`, `host_cards`, `observing`, `profile_items`,
  /// `profile_compacting`, `timeline_selecting`, `timeline_writing`,
  /// `timeline_card`, `timeline_reviewing`, `done`; `indexing` for the
  /// photo tagger, which runs apart from the profile.
  final String stage;

  /// Batches finished and in all, where the stage has batches.
  final int? done, total;

  /// Display name of the source being read.
  final String? source;

  /// How many records, cards or items the event is about.
  final int? count;

  /// A local day (`YYYY-MM-DD`): the day a card is anchored on.
  final String? date;

  /// Validated profile item names or card titles that just appeared.
  final List<String> labels;

  @override
  String toString() => jsonEncode({
    'stage': stage,
    'done': ?done,
    'total': ?total,
    'source': ?source,
    'count': ?count,
    'date': ?date,
    if (labels.isNotEmpty) 'labels': labels,
  });
}

/// Splits a streamed reply into lines of one JSON object each.
///
/// [add] returns the lines completed by the new text: a decoded object, or
/// the raw text of a line that is not one. A model that ignores the line
/// format and answers with a single `{"timeline":[...]}` object, or wraps
/// its lines in a Markdown fence, is still read: [finish] hands over
/// whatever the lines did not.
class ProfileLineReader {
  // What is left of a wrapping `{"timeline":[ ... ]}` once every card sits
  // on a line of its own: brackets and the key, never a card.
  static final _wrapper = RegExp(
    r'^(?:[\[\]{},\s]*|\{?\s*"timeline"\s*:\s*\[?)$',
  );
  var _buffer = '';
  var _rows = 0;
  var _raw = <String>[];

  void reset() {
    _buffer = '';
    _rows = 0;
    _raw = [];
  }

  List<Object?> add(String text) {
    _buffer += text;
    final out = <Object?>[];
    for (;;) {
      final end = _buffer.indexOf('\n');
      if (end < 0) break;
      final line = _buffer.substring(0, end);
      _buffer = _buffer.substring(end + 1);
      final row = _line(line);
      if (row != null) out.add(row);
    }
    return out;
  }

  Object? _line(String line) {
    var text = line.trim();
    if (text.isEmpty || text.startsWith('```') || _wrapper.hasMatch(text)) {
      return null;
    }
    // A card on its own line inside a wrapping array ends with a comma.
    if (text.endsWith('},')) text = text.substring(0, text.length - 1);
    try {
      final value = jsonDecode(text);
      if (value is Map<String, dynamic>) {
        // A whole reply on one line is handled by [finish].
        if (value.length == 1 && value['timeline'] is List) {
          _raw.add(text);
          return null;
        }
        _rows++;
        return value;
      }
    } on FormatException {
      // Kept: it may be one line of a pretty-printed whole reply.
    }
    _raw.add(text);
    return null;
  }

  /// The rest once the reply [content] is complete.
  List<Object?> finish(String content) {
    final out = <Object?>[];
    final last = _line(_buffer);
    _buffer = '';
    if (last != null) out.add(last);
    if (_raw.isEmpty) return out;
    if (_rows == 0 && out.isEmpty) {
      // Not line by line at all: one object holding every card.
      final trimmed = content.trim();
      final fence = RegExp(
        r'^```(?:json)?\s*\n([\s\S]*?)\n```$',
        caseSensitive: false,
      ).firstMatch(trimmed);
      try {
        final value = jsonDecode(fence?.group(1) ?? trimmed);
        if (value is Map && value.length == 1 && value['timeline'] is List) {
          return [...value['timeline'] as List];
        }
      } on FormatException {
        // Falls through to the raw lines.
      }
    }
    // Lines that are not objects: together one card to ask for again, not
    // one repair per fragment.
    out.add(_raw.join('\n'));
    _raw = [];
    return out;
  }
}
