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
    if (id == _current) {
      input.text = text;
    } else {
      _store(id, text);
    }
  }

  /// Adds [text] after what is already written for [id].
  void append(String id, String text) {
    final previous = this.text(id);
    if (previous.trim().endsWith(text.trim())) return;
    put(
      id,
      [previous, text].where((part) => part.trim().isNotEmpty).join('\n\n'),
    );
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
