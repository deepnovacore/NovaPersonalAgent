/// Removes a model's reasoning from streamed text: `<think>…</think>` blocks, an unclosed
/// `<think>` to the end, and a stray `</think>` (a small local model with thinking turned off
/// still closes a block it never opened). A tag split across deltas is held back until it is
/// whole, so nothing of it is ever shown or spoken.
class ThinkFilter {
  String _raw = '';
  int _emitted = 0;

  /// The visible text this [delta] adds.
  String feed(String delta) {
    _raw += delta;
    return _take(_visible(_raw, partial: true));
  }

  /// The rest once the stream has ended.
  String finish() => _take(_visible(_raw, partial: false));

  String _take(String visible) {
    // Visible text only grows: a hidden tag is never revealed later.
    if (visible.length <= _emitted) return '';
    final out = visible.substring(_emitted);
    _emitted = visible.length;
    return out;
  }

  static final _block = RegExp(r'<think>[\s\S]*?</think>');
  static final _open = RegExp(r'<think>[\s\S]*$');

  static String _visible(String raw, {required bool partial}) {
    var text = raw
        .replaceAll(_block, '')
        .replaceAll(_open, '')
        .replaceAll('</think>', '');
    if (partial) {
      // Hold back an end that could still become a tag.
      for (final tag in const ['<think>', '</think>']) {
        for (var n = tag.length - 1; n > 0; n--) {
          if (text.endsWith(tag.substring(0, n))) {
            text = text.substring(0, text.length - n);
            break;
          }
        }
      }
    }
    return text;
  }
}

/// "喂" stays out: on a call it asks whether anyone is listening.
const _fillers = '嗯啊哦噢唉哎呃额诶欸呀哈嘿唔呣恩哼';
final _fillerWord = RegExp(r'^(?:u+m+|u+h+|h+m+|m+|a+h+|o+h+|e+r+|e+h+)$');
final _noise = RegExp(r'[\s\p{P}\p{S}]', unicode: true);

/// Whether [text] is only interjections (嗯, 啊, 哦, um, uh…): a breath, a cough or an echo
/// heard as speech, which should not start a reply or stay in the history.
bool isFillerUtterance(String text) {
  final bare = text.toLowerCase().replaceAll(_noise, '');
  if (bare.isEmpty) return true;
  if (bare.length <= 4 &&
      bare.runes.every((r) => _fillers.contains(String.fromCharCode(r)))) {
    return true;
  }
  return _fillerWord.hasMatch(bare);
}
