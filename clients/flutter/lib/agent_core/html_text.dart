/// Elements whose content is never something to read.
const _dropped = {
  'script',
  'style',
  'nav',
  'noscript',
  'template',
  'svg',
  'iframe',
  'footer',
};

/// Tags that end a line of text.
const _breaks = {
  'p',
  'div',
  'br',
  'li',
  'tr',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'title',
  'section',
  'article',
  'blockquote',
  'pre',
  'table',
  'ul',
  'ol',
  'dd',
  'dt',
  'hr',
};

final _closers = {
  for (final name in _dropped)
    name: RegExp('</$name\\s*>', caseSensitive: false),
};

const _named = {
  'nbsp': ' ',
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'mdash': '—',
  'ndash': '–',
  'hellip': '…',
  'ldquo': '“',
  'rdquo': '”',
  'lsquo': '‘',
  'rsquo': '’',
  'middot': '·',
  'copy': '©',
};

final _entity = RegExp(r'&(#x[0-9a-fA-F]{1,6}|#[0-9]{1,7}|[a-z]{2,6});');

bool _letter(int unit) =>
    (unit >= 0x41 && unit <= 0x5a) || (unit >= 0x61 && unit <= 0x7a);

bool _nameUnit(int unit) =>
    _letter(unit) ||
    (unit >= 0x30 && unit <= 0x39) ||
    unit == 0x2d ||
    unit == 0x3a ||
    unit == 0x5f;

/// Index of the ">" that ends the tag whose name starts at [from], skipping
/// any inside a quoted attribute value; -1 when the tag never ends.
int _tagEnd(String html, int from) {
  int? quote;
  for (var i = from; i < html.length; i++) {
    final unit = html.codeUnitAt(i);
    if (quote != null) {
      if (unit == quote) quote = null;
    } else if (unit == 0x22 || unit == 0x27) {
      quote = unit;
    } else if (unit == 0x3e) {
      return i;
    }
  }
  return -1;
}

/// The readable text of an HTML page or fragment: scripts, styles and
/// navigation are dropped with their content, tags removed and entities
/// decoded. With [lines], block elements keep their line breaks; otherwise
/// all whitespace collapses to single spaces.
///
/// One pass over the input, so a page built to be slow to parse costs no more
/// than its length.
String htmlToText(String html, {bool lines = false}) {
  final out = StringBuffer();
  final length = html.length;
  var at = 0, unclosed = false;
  while (at < length) {
    final open = html.indexOf('<', at);
    if (open < 0) {
      out.write(html.substring(at));
      break;
    }
    out.write(html.substring(at, open));
    if (html.startsWith('<!--', open)) {
      final end = html.indexOf('-->', open + 4);
      at = end < 0 ? length : end + 3;
      continue;
    }
    var name = open + 1;
    final closing = name < length && html.codeUnitAt(name) == 0x2f;
    if (closing) name++;
    final markup =
        name < length &&
        (_letter(html.codeUnitAt(name)) ||
            (!closing && '!?'.contains(html[name])));
    // Once a tag has no end, every later "<" is text; do not look again.
    final close = markup && !unclosed ? _tagEnd(html, name) : -1;
    if (markup && close < 0) unclosed = true;
    if (close < 0) {
      // A bare "<", as in "a < b", is text.
      out.write('<');
      at = open + 1;
      continue;
    }
    // The whole name: <nav-card> is not <nav>.
    var end = name;
    while (end < close && _nameUnit(html.codeUnitAt(end))) {
      end++;
    }
    final tag = html.substring(name, end).toLowerCase();
    at = close + 1;
    final selfClosed = html.codeUnitAt(close - 1) == 0x2f;
    if (!closing && !selfClosed && _dropped.contains(tag)) {
      // An element that never closes swallows the rest, as it does in a
      // browser.
      final closer = _closers[tag]!.allMatches(html, at).firstOrNull;
      at = closer?.end ?? length;
    }
    out.write(_breaks.contains(tag) ? '\n' : ' ');
  }
  final text = out.toString().replaceAllMapped(_entity, (match) {
    final entity = match[1]!;
    if (!entity.startsWith('#')) return _named[entity] ?? match[0]!;
    final hex = entity.startsWith('#x');
    final code = int.tryParse(
      entity.substring(hex ? 2 : 1),
      radix: hex ? 16 : 10,
    );
    return code != null &&
            code > 0 &&
            code <= 0x10ffff &&
            !(code >= 0xd800 && code <= 0xdfff)
        ? String.fromCharCode(code)
        : '';
  });
  if (!lines) return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return text
      .replaceAll(RegExp(r'[^\S\n]+'), ' ')
      .replaceAll(RegExp(r' ?\n[ \n]*'), '\n')
      .trim();
}
