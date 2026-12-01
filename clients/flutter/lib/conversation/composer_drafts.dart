import 'package:flutter/widgets.dart';

/// What the user has written but not sent, one text per conversation, behind a
/// single text field. Nothing here replaces text the user wrote.
class ComposerDrafts {
  ComposerDrafts(this.input, this._current, {Map<String, String>? kept})
    : _kept = kept ?? {} {
    input.text = _kept[_current] ?? '';
  }
  final TextEditingController input;
  final Map<String, String> _kept;
  String _current;
  String get current => _current;

  /// Everything unsent, including what is in the field.
  Map<String, String> get all =>
      {..._kept, _current: input.text}..removeWhere((_, text) => text.isEmpty);

  String text(String id) => id == _current ? input.text : _kept[id] ?? '';

  void put(String id, String text) {
    _offered.remove(id);
    if (id == _current) {
      input.text = text;
    } else {
      _store(id, text);
    }
  }

  /// The suggestion last added by `append(offered: true)` for each
  /// conversation. While it still ends the draft untouched, the next offered
  /// text replaces it: it was put there for the user, not written by them, so
  /// suggestions do not pile up.
  final _offered = <String, String>{};

  /// Adds [text] after what is already written for [id]. [offered] marks a
  /// suggestion the next suggestion may replace while it is untouched.
  void append(String id, String text, {bool offered = false}) {
    if (text.trim().isEmpty) return;
    final previous = this.text(id), last = _offered.remove(id);
    final kept = !offered || last == null
        ? previous
        : previous == last
        ? ''
        : previous.endsWith('\n\n$last')
        ? previous.substring(0, previous.length - last.length - 2)
        : previous;
    if (kept.trim().endsWith(text.trim())) {
      if (kept != previous) put(id, kept);
      return;
    }
    put(id, [kept, text].where((part) => part.trim().isNotEmpty).join('\n\n'));
    if (offered) _offered[id] = text;
  }

  /// Brings [id] into the field, keeping what was written for the other one.
  void show(String id) {
    if (id == _current) return;
    keep();
    _current = id;
    input.text = _kept[id] ?? '';
  }

  /// Removes [text] after it was sent, unless the user has changed it since.
  void sent(String id, String text) {
    if (this.text(id) == text) put(id, '');
  }

  /// Stores the visible text, for a screen that is about to go away.
  void keep() => _store(_current, input.text);

  void _store(String id, String text) {
    if (text.isEmpty) {
      _kept.remove(id);
    } else {
      _kept[id] = text;
    }
  }
}
